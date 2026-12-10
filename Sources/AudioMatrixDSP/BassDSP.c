#include "AudioMatrixDSP.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { double b0, b1, b2, a1, a2, z1, z2; } BassSection;
typedef struct { BassSection section[2]; uint32_t count; } BassFilter;
typedef struct {
    uint32_t output;
    BassFilter hp, lp;
    double trim, highBound, redirectedBound;
} BassMain;
struct AMRBassDSP {
    uint32_t sub, mainCount;
    BassMain mains[AMR_MAX_BASS_MAINS];
    BassFilter lfe;
    double subGain, lfeGain, subTrim, redirectedSign, lfeBound;
    bool routeLFE, comparisonOnly;
};
static BassFilter filter(double rate, double hz, uint32_t order, bool high) {
    const double w = 6.283185307179586 * hz / rate, c = cos(w);
    const double alpha = sin(w) / (2 * (order == 4 ? sqrt(0.5) : 0.5));
    const double a0 = 1 + alpha, b = (high ? 1 + c : 1 - c) / 2;
    BassSection section = { b/a0, (high ? -2 : 2)*b/a0, b/a0,
                           -2*c/a0, (1-alpha)/a0, 0, 0 };
    BassFilter result = { {section, section}, order == 4 ? 2 : 1 };
    return result;
}
static double tick(BassFilter *filter, double x) {
    for (uint32_t i = 0; i < filter->count; ++i) {
        BassSection *s = &filter->section[i];
        const double y = s->b0*x + s->z1;
        s->z1 = s->b1*x - s->a1*y + s->z2;
        s->z2 = s->b2*x - s->a2*y;
        if (fabs(s->z1) < 1e-30) s->z1 = 0;
        if (fabs(s->z2) < 1e-30) s->z2 = 0;
        x = y;
    }
    return isfinite(x) ? x : 0;
}
// Off-callback impulse absolute sum. At the supported minimum 30 Hz and
// maximum 192 kHz, this window covers >40 decay constants; keep tail margin.
static double bound(BassFilter f) {
    double sum = 0;
    for (uint32_t i = 0; i < 262144; ++i) sum += fabs(tick(&f, i == 0 ? 1 : 0));
    return sum + 1e-6;
}
AMRBassDSP *AMRBassCreate(double rate, uint32_t channels, uint32_t sub,
    const uint32_t *outputs, const double *frequencies, uint32_t count,
    uint32_t hp, uint32_t lp, double lfeHz, double subDB, double lfeDB, double lfeReserveDB, bool routeLFE) {
    if (!isfinite(rate) || rate < 32000 || rate > 192000 || sub >= channels ||
        channels > AMR_MAX_CHANNEL_COUNT || count > AMR_MAX_BASS_MAINS ||
        (count && (!outputs || !frequencies)) || (hp != 2 && hp != 4) || (lp != 2 && lp != 4) ||
        !isfinite(lfeHz) || lfeHz < 30 || lfeHz > 200 ||
        !isfinite(subDB) || subDB < -24 || subDB > 12 ||
        !isfinite(lfeDB) || lfeDB < -24 || lfeDB > 22 ||
        !isfinite(lfeReserveDB) || lfeReserveDB < lfeDB || lfeReserveDB > 22) return NULL;
    for (uint32_t i = 0; i < count; ++i) {
        if (outputs[i] >= channels || outputs[i] == sub || !isfinite(frequencies[i]) ||
            frequencies[i] < 30 || frequencies[i] > 200) return NULL;
        for (uint32_t j = 0; j < i; ++j) if (outputs[i] == outputs[j]) return NULL;
    }
    AMRBassDSP *p = calloc(1, sizeof(*p));
    if (!p) return NULL;
    p->sub = sub; p->mainCount = count; p->routeLFE = routeLFE;
    p->subGain = pow(10, subDB/20); p->lfeGain = pow(10, lfeDB/20);
    p->redirectedSign = hp == 2 && lp == 2 ? -1 : 1;
    p->lfe = filter(rate, lfeHz, lp, false);
    // Reserve does not move when Dolby toggles: LFE changes by exactly 10 dB,
    // and redirected main bass retains the same level reference.
    p->lfeBound = routeLFE ? bound(p->lfe)*pow(10, lfeReserveDB/20) : 0;
    double sum = p->lfeBound;
    for (uint32_t i = 0; i < count; ++i) {
        BassMain *m = &p->mains[i]; m->output = outputs[i];
        m->hp = filter(rate, frequencies[i], hp, true);
        m->lp = filter(rate, frequencies[i], lp, false);
        m->highBound = bound(m->hp);
        const double lowBound = bound(m->lp);
        m->trim = 1 / fmax(1, fmax(m->highBound, lowBound));
        m->redirectedBound = lowBound * p->subGain;
        sum += lowBound * m->trim * p->subGain;
    }
    p->subTrim = 1 / fmax(1, sum);
    return p;
}
void AMRBassDestroy(AMRBassDSP *p) { free(p); }
// Control plane only: called before callbacks start, never a live toggle.
void AMRBassSetComparisonOnly(AMRBassDSP *p, bool enabled) {
    if (p) p->comparisonOnly = enabled;
}
static void resetFilter(BassFilter *f) {
    for (uint32_t i = 0; i < f->count; ++i) f->section[i].z1 = f->section[i].z2 = 0;
}
void AMRBassReset(AMRBassDSP *p) {
    if (!p) return;
    resetFilter(&p->lfe);
    for (uint32_t i = 0; i < p->mainCount; ++i) { resetFilter(&p->mains[i].hp); resetFilter(&p->mains[i].lp); }
}
double AMRBassSubTrimDB(const AMRBassDSP *p) { return 20*log10(p->subTrim); }
double AMRBassMainTrimDB(const AMRBassDSP *p, uint32_t i) {
    return i < p->mainCount ? 20*log10(p->mains[i].trim) : 0;
}
double AMRBassIntegratedPeakBound(const AMRBassDSP *p, uint32_t output, const double *matrixRowBounds) {
    if (output == p->sub) {
        double peak = p->lfeBound * matrixRowBounds[output];
        for (uint32_t i = 0; i < p->mainCount; ++i) {
            const BassMain *m = &p->mains[i];
            peak += m->redirectedBound * matrixRowBounds[m->output];
        }
        // Bound both Wet and comparison Dry from the same settings.
        return fmax(peak, matrixRowBounds[output]);
    }
    for (uint32_t i = 0; i < p->mainCount; ++i) {
        const BassMain *m = &p->mains[i];
        if (m->output == output) return fmax(1, m->highBound) * matrixRowBounds[output];
    }
    return 0;
}
static void AMRBassProcessPath(AMRBassDSP *p, float * const *channels,
    const uint32_t *strides, uint32_t frames, bool integrated) {
    const double subTrim = integrated ? 1.0 : p->subTrim;
    if (p->comparisonOnly) {
        // No filtering, summing, delay or redirect. Preserve the SAME trims
        // from the full design, and the independent LFE gain/Dolby owner.
        // Do not mute the dry SUB merely because wet routeLFE is disabled.
        for (uint32_t frame = 0; frame < frames; ++frame) {
            for (uint32_t i = 0; i < p->mainCount; ++i) {
                BassMain *m = &p->mains[i];
                if (integrated || !channels[m->output]) continue;
                float *x = &channels[m->output][frame * strides[m->output]];
                *x = isfinite(*x) ? (float)(*x * m->trim) : 0;
            }
            if (channels[p->sub]) {
                float *x = &channels[p->sub][frame * strides[p->sub]];
                *x = isfinite(*x) ? (float)(*x * subTrim * (p->routeLFE ? p->lfeGain : 1)) : 0;
            }
        }
        return;
    }
    // Read all source samples before writing the summed SUB; unique endpoints
    // are validated at creation. No allocation, locks or filter design here.
    for (uint32_t frame = 0; frame < frames; ++frame) {
        double sub = channels[p->sub] ? channels[p->sub][frame*strides[p->sub]] : 0;
        if (!isfinite(sub)) sub = 0;
        sub = p->routeLFE ? tick(&p->lfe, sub)*p->lfeGain : 0;
        for (uint32_t i = 0; i < p->mainCount; ++i) {
            BassMain *m = &p->mains[i]; float *samples = channels[m->output];
            const double input = samples ? samples[frame*strides[m->output]] : 0;
            const double x = isfinite(input) ? input : 0;
            const double mainTrim = integrated ? 1.0 : m->trim;
            sub += p->redirectedSign*tick(&m->lp, x)*mainTrim*p->subGain;
            const double high = tick(&m->hp, x)*mainTrim;
            if (samples) samples[frame*strides[m->output]] = (float)high;
        }
        if (channels[p->sub]) channels[p->sub][frame*strides[p->sub]] = (float)(sub*subTrim);
    }
}
void AMRBassProcess(AMRBassDSP *p, float * const *channels, const uint32_t *strides, uint32_t frames) {
    AMRBassProcessPath(p, channels, strides, frames, false);
}
void AMRBassProcessIntegrated(AMRBassDSP *p, float * const *channels, const uint32_t *strides, uint32_t frames) {
    AMRBassProcessPath(p, channels, strides, frames, true);
}
