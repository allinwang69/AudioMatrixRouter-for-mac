#include "AudioMatrixDSP.h"

#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define AMR_LOUDNESS_BANK_COUNT 3U
#define AMR_LOUDNESS_NONE UINT32_MAX
#define AMR_LOUDNESS_DEFAULT_CROSSFADE_MS 100.0

struct AMRLoudnessDSP {
    uint32_t channelCount;
    uint32_t maximumFrameCount;
    uint32_t maximumFIRTapCount;
    uint32_t maximumSOSSectionCount;
    double sampleRate;
    uint32_t crossfadeFrames;

    _Atomic(uint32_t) requestedBackend;
    AMRLoudnessBackend currentBackend;
    AMRLoudnessBackend transitionBackend;
    uint32_t backendTransitionFramesRemaining;
    uint32_t backendTransitionTotalFrames;

    _Atomic(bool) *channelEnabled;

    float *firCoefficients;
    uint32_t *firTapCounts;
    float *firHistory;
    float *firOutputA;
    float *firOutputB;
    float *backendOutputA;
    float *backendOutputB;
    _Atomic(uint32_t) firPendingBank;
    _Atomic(uint32_t) firFreeBank;
    uint32_t firActiveBank;
    uint32_t firTargetBank;
    float firMix;
    uint32_t firTransitionFramesRemaining;

    vDSP_biquad_Setup *sosSetups;
    double *sosCoefficients;
    uint32_t *sosSectionCounts;
    float *sosDelays;
    float *sosOutputA;
    float *sosOutputB;
    _Atomic(uint32_t) sosPendingBank;
    _Atomic(uint32_t) sosFreeBank;
    uint32_t sosActiveBank;
    uint32_t sosTargetBank;
    float sosMix;
    uint32_t sosTransitionFramesRemaining;

    uint64_t processedBlockCount;
    _Atomic(uint32_t) diagnosticCurrentFIRBank;
    _Atomic(uint32_t) diagnosticCurrentSOSBank;
    _Atomic(uint32_t) diagnosticTargetFIRBank;
    _Atomic(uint32_t) diagnosticTargetSOSBank;
    _Atomic(uint32_t) diagnosticTransitionFramesRemaining;
    _Atomic(uint64_t) diagnosticProcessedBlockCount;
    _Atomic(uint64_t) nonFiniteSampleCount;
};

static size_t AMRLoudnessFIRCoefficientIndex(
    const AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel) {
    return ((size_t)bank * processor->channelCount + channel)
        * processor->maximumFIRTapCount;
}

static size_t AMRLoudnessFIRTapIndex(
    const AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel) {
    return (size_t)bank * processor->channelCount + channel;
}

static size_t AMRLoudnessHistoryIndex(
    const AMRLoudnessDSP *processor,
    uint32_t channel) {
    return (size_t)channel
        * ((size_t)processor->maximumFIRTapCount - 1U + processor->maximumFrameCount);
}

static size_t AMRLoudnessOutputIndex(
    const AMRLoudnessDSP *processor,
    uint32_t channel) {
    return (size_t)channel * processor->maximumFrameCount;
}

static size_t AMRLoudnessSOSSetupIndex(
    const AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel) {
    return (size_t)bank * processor->channelCount + channel;
}

static size_t AMRLoudnessSOSCoefficientIndex(
    const AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel) {
    return AMRLoudnessSOSSetupIndex(processor, bank, channel)
        * (size_t)processor->maximumSOSSectionCount * 5U;
}

static size_t AMRLoudnessSOSDelayIndex(
    const AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel) {
    return AMRLoudnessSOSSetupIndex(processor, bank, channel)
        * ((size_t)processor->maximumSOSSectionCount * 2U + 2U);
}

static uint32_t AMRLoudnessSpareBank(uint32_t active, uint32_t target) {
    for (uint32_t bank = 0; bank < AMR_LOUDNESS_BANK_COUNT; ++bank) {
        if (bank != active && bank != target) { return bank; }
    }
    return AMR_LOUDNESS_NONE;
}

static void AMRLoudnessCopyOrZero(
    const float *input,
    float *output,
    uint32_t frames) {
    if (input == NULL || output == NULL) { return; }
    if (input != output) {
        memcpy(output, input, (size_t)frames * sizeof(float));
    }
}

static void AMRLoudnessMix(
    const float *first,
    const float *second,
    float *output,
    uint32_t frames,
    float *mix,
    uint32_t *remaining,
    uint32_t total) {
    if (first == NULL || second == NULL || output == NULL || mix == NULL || remaining == NULL) {
        return;
    }
    const float step = total > 0 ? 1.0f / (float)total : 1.0f;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        const float amount = fminf(1.0f, fmaxf(0.0f, *mix));
        output[frame] = first[frame] + (second[frame] - first[frame]) * amount;
        if (*remaining > 0) {
            *mix += step;
            --*remaining;
            if (*remaining == 0) { *mix = 1.0f; }
        }
    }
}

static void AMRLoudnessAdvanceTransition(
    float *mix,
    uint32_t *remaining,
    uint32_t frames,
    uint32_t total) {
    if (mix == NULL || remaining == NULL || *remaining == 0) {
        return;
    }
    const float step = total > 0 ? 1.0f / (float)total : 1.0f;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        if (*remaining > 0) {
            *mix += step;
            --*remaining;
            if (*remaining == 0) { *mix = 1.0f; }
        }
    }
}

static void AMRLoudnessStartFIRTransition(AMRLoudnessDSP *processor) {
    if (processor->firTransitionFramesRemaining != 0) { return; }
    const uint32_t pending = atomic_load_explicit(
        &processor->firPendingBank, memory_order_acquire);
    if (pending == AMR_LOUDNESS_NONE || pending >= AMR_LOUDNESS_BANK_COUNT) { return; }
    if (pending == processor->firActiveBank) {
        atomic_store_explicit(&processor->firPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
        return;
    }
    processor->firTargetBank = pending;
    processor->firMix = 0.0f;
    processor->firTransitionFramesRemaining = processor->crossfadeFrames;
    // Publish the newly available spare before clearing pending. The control
    // side may observe pending == NONE immediately and must never see the
    // previous free-bank value while the callback owns this transition.
    atomic_store_explicit(
        &processor->firFreeBank,
        AMRLoudnessSpareBank(processor->firActiveBank, processor->firTargetBank),
        memory_order_release);
    atomic_store_explicit(&processor->firPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
}

static void AMRLoudnessFinishFIRTransition(AMRLoudnessDSP *processor) {
    if (processor->firTransitionFramesRemaining != 0 ||
        processor->firTargetBank == processor->firActiveBank) {
        return;
    }
    const uint32_t oldActive = processor->firActiveBank;
    processor->firActiveBank = processor->firTargetBank;
    processor->firTargetBank = processor->firActiveBank;
    processor->firMix = 0.0f;
    atomic_store_explicit(&processor->firFreeBank, oldActive, memory_order_release);
}

static void AMRLoudnessStartSOSTransition(AMRLoudnessDSP *processor) {
    if (processor->sosTransitionFramesRemaining != 0) { return; }
    const uint32_t pending = atomic_load_explicit(
        &processor->sosPendingBank, memory_order_acquire);
    if (pending == AMR_LOUDNESS_NONE || pending >= AMR_LOUDNESS_BANK_COUNT) { return; }
    if (pending == processor->sosActiveBank) {
        atomic_store_explicit(&processor->sosPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
        return;
    }
    processor->sosTargetBank = pending;
    processor->sosMix = 0.0f;
    processor->sosTransitionFramesRemaining = processor->crossfadeFrames;
    // Keep the publication order identical to the FIR bank transaction.
    atomic_store_explicit(
        &processor->sosFreeBank,
        AMRLoudnessSpareBank(processor->sosActiveBank, processor->sosTargetBank),
        memory_order_release);
    atomic_store_explicit(&processor->sosPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
}

static void AMRLoudnessFinishSOSTransition(AMRLoudnessDSP *processor) {
    if (processor->sosTransitionFramesRemaining != 0 ||
        processor->sosTargetBank == processor->sosActiveBank) {
        return;
    }
    const uint32_t oldActive = processor->sosActiveBank;
    processor->sosActiveBank = processor->sosTargetBank;
    processor->sosTargetBank = processor->sosActiveBank;
    processor->sosMix = 0.0f;
    atomic_store_explicit(&processor->sosFreeBank, oldActive, memory_order_release);
}

static void AMRLoudnessDiscardPendingIfBypassed(AMRLoudnessDSP *processor) {
    if (processor == NULL ||
        (AMRLoudnessBackend)atomic_load_explicit(
            &processor->requestedBackend, memory_order_acquire) != AMRLoudnessBackendDisabled ||
        processor->currentBackend != AMRLoudnessBackendDisabled ||
        processor->backendTransitionFramesRemaining != 0 ||
        processor->firTransitionFramesRemaining != 0 ||
        processor->sosTransitionFramesRemaining != 0) {
        return;
    }

    // A transaction staged while the stage was bypassed has no callback-side
    // consumer. Publish the spare bank before clearing pending so the control
    // side observes the same ownership ordering as Start*Transition.
    const uint32_t pendingFIR = atomic_load_explicit(
        &processor->firPendingBank, memory_order_acquire);
    if (pendingFIR != AMR_LOUDNESS_NONE) {
        atomic_store_explicit(
            &processor->firFreeBank,
            AMRLoudnessSpareBank(processor->firActiveBank, processor->firTargetBank),
            memory_order_release);
        atomic_store_explicit(
            &processor->firPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
    }
    const uint32_t pendingSOS = atomic_load_explicit(
        &processor->sosPendingBank, memory_order_acquire);
    if (pendingSOS != AMR_LOUDNESS_NONE) {
        atomic_store_explicit(
            &processor->sosFreeBank,
            AMRLoudnessSpareBank(processor->sosActiveBank, processor->sosTargetBank),
            memory_order_release);
        atomic_store_explicit(
            &processor->sosPendingBank, AMR_LOUDNESS_NONE, memory_order_release);
    }
}

static void AMRLoudnessProcessFIR(
    AMRLoudnessDSP *processor,
    const float *const *inputs,
    float *const *outputs,
    uint32_t frameCount) {
    AMRLoudnessStartFIRTransition(processor);
    const bool transitioning = processor->firTransitionFramesRemaining != 0;
    const float startMix = processor->firMix;
    const uint32_t startRemaining = processor->firTransitionFramesRemaining;
    const uint32_t activeBank = processor->firActiveBank;
    const uint32_t targetBank = processor->firTargetBank;
    for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
        const float *input = inputs[channel];
        float *output = outputs[channel];
        if (input == NULL || output == NULL) { continue; }
        if (!atomic_load_explicit(&processor->channelEnabled[channel], memory_order_relaxed)) {
            AMRLoudnessCopyOrZero(input, output, frameCount);
            continue;
        }
        const uint32_t activeTaps = processor->firTapCounts[
            AMRLoudnessFIRTapIndex(processor, activeBank, channel)];
        const uint32_t targetTaps = processor->firTapCounts[
            AMRLoudnessFIRTapIndex(processor, targetBank, channel)];
        const size_t historyOffset = AMRLoudnessHistoryIndex(processor, channel);
        const uint32_t historyFrames = processor->maximumFIRTapCount - 1U;
        float *history = processor->firHistory + historyOffset;
        memcpy(history + historyFrames, input, (size_t)frameCount * sizeof(float));
        float *activeOutput = processor->firOutputA + AMRLoudnessOutputIndex(processor, channel);
        float *targetOutput = processor->firOutputB + AMRLoudnessOutputIndex(processor, channel);
        if (activeTaps == 0) {
            AMRLoudnessCopyOrZero(input, activeOutput, frameCount);
        } else {
            const float *coefficients = processor->firCoefficients
                + AMRLoudnessFIRCoefficientIndex(processor, activeBank, channel);
            vDSP_conv(
                history + historyFrames - (activeTaps - 1U),
                1,
                coefficients + activeTaps - 1U,
                -1,
                activeOutput,
                1,
                frameCount,
                activeTaps
            );
        }
        if (transitioning) {
            if (targetTaps == 0) {
                AMRLoudnessCopyOrZero(input, targetOutput, frameCount);
            } else {
                const float *coefficients = processor->firCoefficients
                    + AMRLoudnessFIRCoefficientIndex(processor, targetBank, channel);
                vDSP_conv(
                    history + historyFrames - (targetTaps - 1U),
                    1,
                    coefficients + targetTaps - 1U,
                    -1,
                    targetOutput,
                    1,
                    frameCount,
                    targetTaps
                );
            }
            float channelMix = startMix;
            uint32_t channelRemaining = startRemaining;
            AMRLoudnessMix(
                activeOutput,
                targetOutput,
                output,
                frameCount,
                &channelMix,
                &channelRemaining,
                processor->crossfadeFrames
            );
        } else {
            memcpy(output, activeOutput, (size_t)frameCount * sizeof(float));
        }
        memmove(history, history + frameCount, (size_t)historyFrames * sizeof(float));
    }
    if (transitioning) {
        AMRLoudnessAdvanceTransition(
            &processor->firMix,
            &processor->firTransitionFramesRemaining,
            frameCount,
            processor->crossfadeFrames
        );
    }
    AMRLoudnessFinishFIRTransition(processor);
}

static void AMRLoudnessProcessSOS(
    AMRLoudnessDSP *processor,
    const float *const *inputs,
    float *const *outputs,
    uint32_t frameCount) {
    AMRLoudnessStartSOSTransition(processor);
    const bool transitioning = processor->sosTransitionFramesRemaining != 0;
    const float startMix = processor->sosMix;
    const uint32_t startRemaining = processor->sosTransitionFramesRemaining;
    const uint32_t activeBank = processor->sosActiveBank;
    const uint32_t targetBank = processor->sosTargetBank;
    for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
        const float *input = inputs[channel];
        float *output = outputs[channel];
        if (input == NULL || output == NULL) { continue; }
        if (!atomic_load_explicit(&processor->channelEnabled[channel], memory_order_relaxed)) {
            AMRLoudnessCopyOrZero(input, output, frameCount);
            continue;
        }
        float *activeOutput = processor->sosOutputA + AMRLoudnessOutputIndex(processor, channel);
        float *targetOutput = processor->sosOutputB + AMRLoudnessOutputIndex(processor, channel);
        vDSP_biquad(
            processor->sosSetups[AMRLoudnessSOSSetupIndex(processor, activeBank, channel)],
            processor->sosDelays + AMRLoudnessSOSDelayIndex(processor, activeBank, channel),
            input,
            1,
            activeOutput,
            1,
            frameCount
        );
        if (transitioning) {
            vDSP_biquad(
                processor->sosSetups[AMRLoudnessSOSSetupIndex(processor, targetBank, channel)],
                processor->sosDelays + AMRLoudnessSOSDelayIndex(processor, targetBank, channel),
                input,
                1,
                targetOutput,
                1,
                frameCount
            );
            float channelMix = startMix;
            uint32_t channelRemaining = startRemaining;
            AMRLoudnessMix(
                activeOutput,
                targetOutput,
                output,
                frameCount,
                &channelMix,
                &channelRemaining,
                processor->crossfadeFrames
            );
        } else {
            memcpy(output, activeOutput, (size_t)frameCount * sizeof(float));
        }
    }
    if (transitioning) {
        AMRLoudnessAdvanceTransition(
            &processor->sosMix,
            &processor->sosTransitionFramesRemaining,
            frameCount,
            processor->crossfadeFrames
        );
    }
    AMRLoudnessFinishSOSTransition(processor);
}

static void AMRLoudnessProcessBackend(
    AMRLoudnessDSP *processor,
    AMRLoudnessBackend backend,
    const float *const *inputs,
    float *const *outputs,
    uint32_t frameCount) {
    switch (backend) {
        case AMRLoudnessBackendFIR:
            AMRLoudnessProcessFIR(processor, inputs, outputs, frameCount);
            return;
        case AMRLoudnessBackendSOSBiquad:
            AMRLoudnessProcessSOS(processor, inputs, outputs, frameCount);
            return;
        case AMRLoudnessBackendDisabled:
        default:
            for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
                AMRLoudnessCopyOrZero(inputs[channel], outputs[channel], frameCount);
            }
            return;
    }
}

AMRLoudnessDSP *AMRLoudnessCreate(
    uint32_t channelCount,
    uint32_t maximumFrameCount,
    uint32_t maximumFIRTapCount,
    uint32_t maximumSOSSectionCount,
    double sampleRate) {
    if (channelCount == 0 || channelCount > AMR_MAX_CHANNEL_COUNT ||
        maximumFrameCount == 0 || maximumFIRTapCount < 2 || maximumFIRTapCount > 8192 ||
        maximumSOSSectionCount == 0 || maximumSOSSectionCount > 16 ||
        !isfinite(sampleRate) || sampleRate < 8000.0 || sampleRate > 384000.0) {
        return NULL;
    }
    AMRLoudnessDSP *processor = (AMRLoudnessDSP *)calloc(1, sizeof(AMRLoudnessDSP));
    if (processor == NULL) { return NULL; }
    processor->channelCount = channelCount;
    processor->maximumFrameCount = maximumFrameCount;
    processor->maximumFIRTapCount = maximumFIRTapCount;
    processor->maximumSOSSectionCount = maximumSOSSectionCount;
    processor->sampleRate = sampleRate;
    const double requestedCrossfade = sampleRate * AMR_LOUDNESS_DEFAULT_CROSSFADE_MS / 1000.0;
    processor->crossfadeFrames = (uint32_t)fmin(19200.0, fmax(256.0, requestedCrossfade));
    processor->backendTransitionTotalFrames = processor->crossfadeFrames;
    processor->currentBackend = AMRLoudnessBackendDisabled;
    processor->transitionBackend = AMRLoudnessBackendDisabled;
    processor->firActiveBank = 0;
    processor->firTargetBank = 0;
    processor->sosActiveBank = 0;
    processor->sosTargetBank = 0;
    atomic_init(&processor->requestedBackend, AMRLoudnessBackendDisabled);
    atomic_init(&processor->firPendingBank, AMR_LOUDNESS_NONE);
    atomic_init(&processor->firFreeBank, 1);
    atomic_init(&processor->sosPendingBank, AMR_LOUDNESS_NONE);
    atomic_init(&processor->sosFreeBank, 1);
    atomic_init(&processor->diagnosticCurrentFIRBank, 0);
    atomic_init(&processor->diagnosticCurrentSOSBank, 0);
    atomic_init(&processor->diagnosticTargetFIRBank, 0);
    atomic_init(&processor->diagnosticTargetSOSBank, 0);
    atomic_init(&processor->diagnosticTransitionFramesRemaining, 0);
    atomic_init(&processor->diagnosticProcessedBlockCount, 0);
    atomic_init(&processor->nonFiniteSampleCount, 0);

    if (!atomic_is_lock_free(&processor->diagnosticCurrentFIRBank) ||
        !atomic_is_lock_free(&processor->diagnosticCurrentSOSBank) ||
        !atomic_is_lock_free(&processor->diagnosticTargetFIRBank) ||
        !atomic_is_lock_free(&processor->diagnosticTargetSOSBank) ||
        !atomic_is_lock_free(&processor->diagnosticTransitionFramesRemaining) ||
        !atomic_is_lock_free(&processor->diagnosticProcessedBlockCount)) {
        AMRLoudnessDestroy(processor);
        return NULL;
    }

    const size_t historyFrames = (size_t)maximumFIRTapCount - 1U + maximumFrameCount;
    const size_t coefficientCount = (size_t)AMR_LOUDNESS_BANK_COUNT
        * channelCount * maximumFIRTapCount;
    const size_t tapCount = (size_t)AMR_LOUDNESS_BANK_COUNT * channelCount;
    const size_t outputCount = (size_t)channelCount * maximumFrameCount;
    const size_t setupCount = (size_t)AMR_LOUDNESS_BANK_COUNT * channelCount;
    const size_t sosCoefficientCount = setupCount * maximumSOSSectionCount * 5U;
    const size_t sosDelayCount = setupCount * ((size_t)maximumSOSSectionCount * 2U + 2U);
    processor->channelEnabled = (_Atomic(bool) *)calloc(channelCount, sizeof(_Atomic(bool)));
    processor->firCoefficients = (float *)calloc(coefficientCount, sizeof(float));
    processor->firTapCounts = (uint32_t *)calloc(tapCount, sizeof(uint32_t));
    processor->firHistory = (float *)calloc((size_t)channelCount * historyFrames, sizeof(float));
    processor->firOutputA = (float *)calloc(outputCount, sizeof(float));
    processor->firOutputB = (float *)calloc(outputCount, sizeof(float));
    processor->backendOutputA = (float *)calloc(outputCount, sizeof(float));
    processor->backendOutputB = (float *)calloc(outputCount, sizeof(float));
    processor->sosSetups = (vDSP_biquad_Setup *)calloc(setupCount, sizeof(vDSP_biquad_Setup));
    processor->sosCoefficients = (double *)calloc(sosCoefficientCount, sizeof(double));
    processor->sosSectionCounts = (uint32_t *)calloc(tapCount, sizeof(uint32_t));
    processor->sosDelays = (float *)calloc(sosDelayCount, sizeof(float));
    processor->sosOutputA = (float *)calloc(outputCount, sizeof(float));
    processor->sosOutputB = (float *)calloc(outputCount, sizeof(float));
    if (processor->channelEnabled == NULL || processor->firCoefficients == NULL ||
        processor->firTapCounts == NULL || processor->firHistory == NULL ||
        processor->firOutputA == NULL || processor->firOutputB == NULL ||
        processor->backendOutputA == NULL || processor->backendOutputB == NULL ||
        processor->sosSetups == NULL || processor->sosCoefficients == NULL ||
        processor->sosSectionCounts == NULL || processor->sosDelays == NULL ||
        processor->sosOutputA == NULL || processor->sosOutputB == NULL) {
        AMRLoudnessDestroy(processor);
        return NULL;
    }
    double *identity = (double *)calloc((size_t)maximumSOSSectionCount * 5U, sizeof(double));
    if (identity == NULL) {
        AMRLoudnessDestroy(processor);
        return NULL;
    }
    for (uint32_t section = 0; section < maximumSOSSectionCount; ++section) {
        identity[section * 5U] = 1.0;
    }
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        atomic_init(&processor->channelEnabled[channel], false);
    }
    for (uint32_t bank = 0; bank < AMR_LOUDNESS_BANK_COUNT; ++bank) {
        for (uint32_t channel = 0; channel < channelCount; ++channel) {
            const size_t setupIndex = AMRLoudnessSOSSetupIndex(processor, bank, channel);
            processor->sosSetups[setupIndex] = vDSP_biquad_CreateSetup(
                identity, maximumSOSSectionCount);
            if (processor->sosSetups[setupIndex] == NULL) {
                free(identity);
                AMRLoudnessDestroy(processor);
                return NULL;
            }
            memcpy(
                processor->sosCoefficients + AMRLoudnessSOSCoefficientIndex(processor, bank, channel),
                identity,
                (size_t)maximumSOSSectionCount * 5U * sizeof(double)
            );
        }
    }
    free(identity);
    return processor;
}

void AMRLoudnessDestroy(AMRLoudnessDSP *processor) {
    if (processor == NULL) { return; }
    if (processor->sosSetups != NULL) {
        const size_t count = (size_t)AMR_LOUDNESS_BANK_COUNT * processor->channelCount;
        for (size_t index = 0; index < count; ++index) {
            if (processor->sosSetups[index] != NULL) {
                vDSP_biquad_DestroySetup(processor->sosSetups[index]);
            }
        }
    }
    free(processor->channelEnabled);
    free(processor->firCoefficients);
    free(processor->firTapCounts);
    free(processor->firHistory);
    free(processor->firOutputA);
    free(processor->firOutputB);
    free(processor->backendOutputA);
    free(processor->backendOutputB);
    free(processor->sosSetups);
    free(processor->sosCoefficients);
    free(processor->sosSectionCounts);
    free(processor->sosDelays);
    free(processor->sosOutputA);
    free(processor->sosOutputB);
    free(processor);
}

void AMRLoudnessSetBackend(AMRLoudnessDSP *processor, AMRLoudnessBackend backend) {
    if (processor == NULL || backend < AMRLoudnessBackendDisabled ||
        backend > AMRLoudnessBackendFIR) { return; }
    atomic_store_explicit(&processor->requestedBackend, (uint32_t)backend, memory_order_release);
}

AMRLoudnessBackend AMRLoudnessGetBackend(const AMRLoudnessDSP *processor) {
    if (processor == NULL) { return AMRLoudnessBackendDisabled; }
    return (AMRLoudnessBackend)atomic_load_explicit(
        &processor->requestedBackend, memory_order_acquire);
}

void AMRLoudnessSetChannelEnabled(
    AMRLoudnessDSP *processor,
    uint32_t channel,
    bool enabled) {
    if (processor == NULL || channel >= processor->channelCount) { return; }
    atomic_store_explicit(&processor->channelEnabled[channel], enabled, memory_order_release);
}

static uint32_t AMRLoudnessBeginConfiguration(
    AMRLoudnessDSP *processor,
    _Atomic(uint32_t) *pending,
    _Atomic(uint32_t) *freeBank) {
    if (processor == NULL) { return AMR_LOUDNESS_NONE; }
    const uint32_t existing = atomic_load_explicit(pending, memory_order_acquire);
    // A pending bank is already visible to the realtime callback and is not
    // writable. Returning it here would let a later control update mutate a
    // bank while the callback is reading it. The caller must retry after the
    // bounded crossfade releases a spare bank.
    if (existing != AMR_LOUDNESS_NONE) { return AMR_LOUDNESS_NONE; }
    const uint32_t available = atomic_load_explicit(freeBank, memory_order_acquire);
    // active/target are callback-owned state. The atomic free-bank snapshot
    // is the control-side ownership contract during a transition.
    if (available == AMR_LOUDNESS_NONE) {
        return AMR_LOUDNESS_NONE;
    }
    return available;
}

uint32_t AMRLoudnessBeginFIRConfiguration(AMRLoudnessDSP *processor) {
    return AMRLoudnessBeginConfiguration(
        processor,
        &processor->firPendingBank,
        &processor->firFreeBank
    );
}

bool AMRLoudnessSetFIRChannel(
    AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel,
    const float *coefficients,
    uint32_t tapCount) {
    if (processor == NULL || coefficients == NULL || bank >= AMR_LOUDNESS_BANK_COUNT ||
        channel >= processor->channelCount || tapCount == 0 ||
        tapCount > processor->maximumFIRTapCount) {
        return false;
    }
    const size_t offset = AMRLoudnessFIRCoefficientIndex(processor, bank, channel);
    memcpy(processor->firCoefficients + offset, coefficients, (size_t)tapCount * sizeof(float));
    if (tapCount < processor->maximumFIRTapCount) {
        memset(
            processor->firCoefficients + offset + tapCount,
            0,
            (size_t)(processor->maximumFIRTapCount - tapCount) * sizeof(float)
        );
    }
    processor->firTapCounts[AMRLoudnessFIRTapIndex(processor, bank, channel)] = tapCount;
    return true;
}

bool AMRLoudnessCommitFIRConfiguration(AMRLoudnessDSP *processor, uint32_t bank) {
    if (processor == NULL || bank >= AMR_LOUDNESS_BANK_COUNT) {
        return false;
    }
    // Do not inspect callback-owned active/target fields here. A completed
    // configuration may only publish the spare bank returned by Begin.
    if (atomic_load_explicit(&processor->firFreeBank, memory_order_acquire) != bank) {
        return false;
    }
    const uint32_t existing = atomic_load_explicit(
        &processor->firPendingBank, memory_order_acquire);
    if (existing != AMR_LOUDNESS_NONE && existing != bank) { return false; }
    atomic_store_explicit(&processor->firPendingBank, bank, memory_order_release);
    return true;
}

uint32_t AMRLoudnessBeginSOSConfiguration(AMRLoudnessDSP *processor) {
    return AMRLoudnessBeginConfiguration(
        processor,
        &processor->sosPendingBank,
        &processor->sosFreeBank
    );
}

bool AMRLoudnessSetSOSChannel(
    AMRLoudnessDSP *processor,
    uint32_t bank,
    uint32_t channel,
    const double *coefficients,
    uint32_t sectionCount) {
    if (processor == NULL || coefficients == NULL || bank >= AMR_LOUDNESS_BANK_COUNT ||
        channel >= processor->channelCount || sectionCount == 0 ||
        sectionCount > processor->maximumSOSSectionCount) {
        return false;
    }
    const size_t offset = AMRLoudnessSOSCoefficientIndex(processor, bank, channel);
    const size_t coefficientCount = (size_t)processor->maximumSOSSectionCount * 5U;
    memset(processor->sosCoefficients + offset, 0, coefficientCount * sizeof(double));
    memcpy(
        processor->sosCoefficients + offset,
        coefficients,
        (size_t)sectionCount * 5U * sizeof(double)
    );
    for (uint32_t section = sectionCount; section < processor->maximumSOSSectionCount; ++section) {
        processor->sosCoefficients[offset + section * 5U] = 1.0;
    }
    processor->sosSectionCounts[AMRLoudnessFIRTapIndex(processor, bank, channel)] = sectionCount;
    vDSP_biquad_SetCoefficientsDouble(
        processor->sosSetups[AMRLoudnessSOSSetupIndex(processor, bank, channel)],
        processor->sosCoefficients + offset,
        0,
        processor->maximumSOSSectionCount);
    memset(
        processor->sosDelays + AMRLoudnessSOSDelayIndex(processor, bank, channel),
        0,
        ((size_t)processor->maximumSOSSectionCount * 2U + 2U) * sizeof(float)
    );
    return true;
}

bool AMRLoudnessCommitSOSConfiguration(AMRLoudnessDSP *processor, uint32_t bank) {
    if (processor == NULL || bank >= AMR_LOUDNESS_BANK_COUNT) {
        return false;
    }
    // The atomic free-bank publication is the ownership contract shared with
    // the realtime callback; active/target remain callback-only state.
    if (atomic_load_explicit(&processor->sosFreeBank, memory_order_acquire) != bank) {
        return false;
    }
    const uint32_t existing = atomic_load_explicit(
        &processor->sosPendingBank, memory_order_acquire);
    if (existing != AMR_LOUDNESS_NONE && existing != bank) { return false; }
    atomic_store_explicit(&processor->sosPendingBank, bank, memory_order_release);
    return true;
}

void AMRLoudnessProcessPlanar(
    AMRLoudnessDSP *processor,
    const float *const *inputs,
    float *const *outputs,
    uint32_t frameCount) {
    if (processor == NULL || inputs == NULL || outputs == NULL || frameCount == 0 ||
        frameCount > processor->maximumFrameCount) { return; }
    AMRLoudnessDiscardPendingIfBypassed(processor);
    const AMRLoudnessBackend requested = (AMRLoudnessBackend)atomic_load_explicit(
        &processor->requestedBackend, memory_order_acquire);
    if (requested != processor->currentBackend &&
        processor->backendTransitionFramesRemaining == 0) {
        processor->transitionBackend = requested;
        processor->backendTransitionFramesRemaining = processor->backendTransitionTotalFrames;
    }
    if (processor->backendTransitionFramesRemaining != 0) {
        float *backendOutputsA[AMR_MAX_CHANNEL_COUNT];
        float *backendOutputsB[AMR_MAX_CHANNEL_COUNT];
        for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
            backendOutputsA[channel] = processor->backendOutputA
                + AMRLoudnessOutputIndex(processor, channel);
            backendOutputsB[channel] = processor->backendOutputB
                + AMRLoudnessOutputIndex(processor, channel);
        }
        AMRLoudnessProcessBackend(
            processor, processor->currentBackend, inputs, backendOutputsA, frameCount);
        AMRLoudnessProcessBackend(
            processor, processor->transitionBackend, inputs, backendOutputsB, frameCount);
        const float step = processor->backendTransitionTotalFrames > 0
            ? 1.0f / (float)processor->backendTransitionTotalFrames : 1.0f;
        for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
            if (outputs[channel] == NULL) { continue; }
            float *first = processor->backendOutputA + AMRLoudnessOutputIndex(processor, channel);
            float *second = processor->backendOutputB + AMRLoudnessOutputIndex(processor, channel);
            for (uint32_t frame = 0; frame < frameCount; ++frame) {
                const uint32_t consumed = processor->backendTransitionTotalFrames
                    - processor->backendTransitionFramesRemaining;
                const float mix = fminf(
                    1.0f,
                    (float)(consumed + frame) * step
                );
                outputs[channel][frame] = first[frame] + (second[frame] - first[frame]) * mix;
            }
        }
        if (processor->backendTransitionFramesRemaining > frameCount) {
            processor->backendTransitionFramesRemaining -= frameCount;
        } else {
            processor->backendTransitionFramesRemaining = 0;
            processor->currentBackend = processor->transitionBackend;
        }
    } else {
        AMRLoudnessProcessBackend(processor, processor->currentBackend, inputs, outputs, frameCount);
    }
    processor->processedBlockCount += 1;
    // Publish a completed callback snapshot for the control-side diagnostics
    // reader. The realtime-owned state below is intentionally not read by
    // AMRLoudnessGetDiagnostics, avoiding a data race during transitions.
    atomic_store_explicit(
        &processor->diagnosticCurrentFIRBank,
        processor->firActiveBank,
        memory_order_relaxed);
    atomic_store_explicit(
        &processor->diagnosticCurrentSOSBank,
        processor->sosActiveBank,
        memory_order_relaxed);
    atomic_store_explicit(
        &processor->diagnosticTargetFIRBank,
        processor->firTargetBank,
        memory_order_relaxed);
    atomic_store_explicit(
        &processor->diagnosticTargetSOSBank,
        processor->sosTargetBank,
        memory_order_relaxed);
    const uint32_t transitionFrames = (uint32_t)fmax(
        processor->backendTransitionFramesRemaining,
        fmax(processor->firTransitionFramesRemaining, processor->sosTransitionFramesRemaining));
    atomic_store_explicit(
        &processor->diagnosticTransitionFramesRemaining,
        transitionFrames,
        memory_order_relaxed);
    atomic_store_explicit(
        &processor->diagnosticProcessedBlockCount,
        processor->processedBlockCount,
        memory_order_release);
}

void AMRLoudnessGetDiagnostics(
    const AMRLoudnessDSP *processor,
    AMRLoudnessRuntimeDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (processor == NULL) { return; }
    diagnostics->processedBlockCount = atomic_load_explicit(
        &processor->diagnosticProcessedBlockCount, memory_order_acquire);
    diagnostics->backend = (uint32_t)atomic_load_explicit(
        &processor->requestedBackend, memory_order_acquire);
    for (uint32_t channel = 0; channel < processor->channelCount; ++channel) {
        if (atomic_load_explicit(&processor->channelEnabled[channel], memory_order_relaxed)) {
            diagnostics->enabledChannelCount += 1;
        }
    }
    diagnostics->currentFIRBank = atomic_load_explicit(
        &processor->diagnosticCurrentFIRBank, memory_order_relaxed);
    diagnostics->currentSOSBank = atomic_load_explicit(
        &processor->diagnosticCurrentSOSBank, memory_order_relaxed);
    diagnostics->targetFIRBank = atomic_load_explicit(
        &processor->diagnosticTargetFIRBank, memory_order_relaxed);
    diagnostics->targetSOSBank = atomic_load_explicit(
        &processor->diagnosticTargetSOSBank, memory_order_relaxed);
    diagnostics->pendingFIRBank = atomic_load_explicit(
        &processor->firPendingBank, memory_order_acquire);
    diagnostics->pendingSOSBank = atomic_load_explicit(
        &processor->sosPendingBank, memory_order_acquire);
    diagnostics->freeFIRBank = atomic_load_explicit(
        &processor->firFreeBank, memory_order_acquire);
    diagnostics->freeSOSBank = atomic_load_explicit(
        &processor->sosFreeBank, memory_order_acquire);
    diagnostics->firTapCount = processor->maximumFIRTapCount;
    diagnostics->sosSectionCount = processor->maximumSOSSectionCount;
    diagnostics->transitionFramesRemaining = atomic_load_explicit(
        &processor->diagnosticTransitionFramesRemaining, memory_order_relaxed);
    diagnostics->nonFiniteSampleCount = atomic_load_explicit(
        &processor->nonFiniteSampleCount, memory_order_relaxed);
}
