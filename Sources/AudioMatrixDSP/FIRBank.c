#include "AudioMatrixDSP.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define AMR_INTER_SAMPLE_FACTOR 4U
#define AMR_INTER_SAMPLE_TAPS 16U
#define AMR_PI 3.14159265358979323846
#define AMR_PROTECTION_LINEAR_LIMIT 1.00001f

struct AMRFIRBank {
    uint32_t channelCount;
    uint32_t maximumTapCount;
    uint32_t partitionSize;
    bool processing;
    AMRPartitionedFIR **channels;
    AMRPartitionedFIR **dryChannels;
    bool *configured;
    bool *correctionEnabled;
    float *linearHeadroomGain;
    float *dryReferenceGain;
    float *correctionScratch;
    float *dryScratch;
    float *wetEnvelope;
    _Atomic(uint64_t) wetCommand;
    uint64_t observedWetCommand;
    float realtimeWetMix;
    float realtimeWetStep;
    uint32_t realtimeWetFramesRemaining;
    _Atomic(uint32_t) currentWetBits;
    _Atomic(bool) interSamplePeakEnabled;
    float interSampleCoefficients[AMR_INTER_SAMPLE_FACTOR][AMR_INTER_SAMPLE_TAPS];
    float *interSampleHistory;
    uint32_t *interSampleWriteIndex;
    _Atomic(uint64_t) overloadSampleCount;
    _Atomic(uint64_t) nonFiniteSampleCount;
    _Atomic(uint32_t) peakBits;
    _Atomic(uint64_t) estimatedInterSampleOverloadCount;
    _Atomic(uint32_t) estimatedInterSamplePeakBits;
    _Atomic(uint64_t) protectionFallbackCount;
};

static uint32_t AMRBankFloatBits(float value) {
    uint32_t bits = 0;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static float AMRBankBitsFloat(uint32_t bits) {
    float value = 0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static uint64_t AMRBankWetCommand(float targetWetMix, uint32_t rampFrames) {
    return ((uint64_t)AMRBankFloatBits(targetWetMix) << 32) | (uint64_t)rampFrames;
}

static float AMRBankWetCommandTarget(uint64_t command) {
    return AMRBankBitsFloat((uint32_t)(command >> 32));
}

static uint32_t AMRBankWetCommandRampFrames(uint64_t command) {
    return (uint32_t)command;
}

static float AMRBankSinc(double value) {
    if (fabs(value) < 1.0e-12) { return 1.0f; }
    const double angle = AMR_PI * value;
    return (float)(sin(angle) / angle);
}

static void AMRBankPrepareInterSampleCoefficients(AMRFIRBank *bank) {
    const double delay = ((double)AMR_INTER_SAMPLE_TAPS - 1.0) * 0.5;
    for (uint32_t phase = 0; phase < AMR_INTER_SAMPLE_FACTOR; ++phase) {
        const double fraction = (double)phase / (double)AMR_INTER_SAMPLE_FACTOR;
        double sum = 0.0;
        for (uint32_t tap = 0; tap < AMR_INTER_SAMPLE_TAPS; ++tap) {
            const double window = 0.42
                - 0.5 * cos(2.0 * AMR_PI * (double)tap / (double)(AMR_INTER_SAMPLE_TAPS - 1))
                + 0.08 * cos(4.0 * AMR_PI * (double)tap / (double)(AMR_INTER_SAMPLE_TAPS - 1));
            const float coefficient = AMRBankSinc((double)tap - delay + fraction)
                * (float)window;
            bank->interSampleCoefficients[phase][tap] = coefficient;
            sum += coefficient;
        }
        if (fabs(sum) > 1.0e-12) {
            for (uint32_t tap = 0; tap < AMR_INTER_SAMPLE_TAPS; ++tap) {
                bank->interSampleCoefficients[phase][tap] /= (float)sum;
            }
        }
    }
}

static void AMRBankUpdateAtomicPeak(_Atomic(uint32_t) *peakBits, float peak) {
    uint32_t observedPeakBits = atomic_load_explicit(peakBits, memory_order_relaxed);
    while (peak > AMRBankBitsFloat(observedPeakBits) && !atomic_compare_exchange_weak_explicit(
        peakBits,
        &observedPeakBits,
        AMRBankFloatBits(peak),
        memory_order_relaxed,
        memory_order_relaxed)) {}
}

static void AMRBankApplyPendingWetCommand(AMRFIRBank *bank) {
    const uint64_t command = atomic_load_explicit(&bank->wetCommand, memory_order_acquire);
    if (command == bank->observedWetCommand) { return; }
    bank->observedWetCommand = command;
    const float target = AMRBankWetCommandTarget(command);
    const uint32_t rampFrames = AMRBankWetCommandRampFrames(command);
    if (rampFrames == 0) {
        bank->realtimeWetMix = target;
        bank->realtimeWetStep = 0.0f;
        bank->realtimeWetFramesRemaining = 0;
        atomic_store_explicit(&bank->currentWetBits, AMRBankFloatBits(target), memory_order_relaxed);
        return;
    }
    bank->realtimeWetStep = (target - bank->realtimeWetMix) / (float)rampFrames;
    bank->realtimeWetFramesRemaining = rampFrames;
}

static void AMRBankBuildWetEnvelope(AMRFIRBank *bank, uint32_t frameCount) {
    AMRBankApplyPendingWetCommand(bank);
    const float target = AMRBankWetCommandTarget(bank->observedWetCommand);
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        if (bank->realtimeWetFramesRemaining > 0) {
            bank->realtimeWetMix += bank->realtimeWetStep;
            --bank->realtimeWetFramesRemaining;
            if (bank->realtimeWetFramesRemaining == 0) {
                bank->realtimeWetMix = target;
            }
        }
        bank->wetEnvelope[frame] = bank->realtimeWetMix;
    }
    atomic_store_explicit(
        &bank->currentWetBits, AMRBankFloatBits(bank->realtimeWetMix), memory_order_relaxed);
}

static uint64_t AMRBankObserveInterSamplePeak(AMRFIRBank *bank,
                                              uint32_t channel,
                                              const float *samples,
                                              uint32_t frameCount,
                                              float magnitudeLimit) {
    float peak = 0.0f;
    uint64_t overloads = 0;
    float *history = bank->interSampleHistory
        + (size_t)channel * AMR_INTER_SAMPLE_TAPS;
    uint32_t writeIndex = bank->interSampleWriteIndex[channel];
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        history[writeIndex] = samples[frame];
        writeIndex = (writeIndex + 1) % AMR_INTER_SAMPLE_TAPS;
        for (uint32_t phase = 0; phase < AMR_INTER_SAMPLE_FACTOR; ++phase) {
            float estimate = 0.0f;
            for (uint32_t tap = 0; tap < AMR_INTER_SAMPLE_TAPS; ++tap) {
                const uint32_t historyIndex =
                    (writeIndex + AMR_INTER_SAMPLE_TAPS - 1 - tap) % AMR_INTER_SAMPLE_TAPS;
                estimate += history[historyIndex] * bank->interSampleCoefficients[phase][tap];
            }
            const float magnitude = fabsf(estimate);
            if (magnitude > peak) { peak = magnitude; }
            if (magnitude > magnitudeLimit) { ++overloads; }
        }
    }
    bank->interSampleWriteIndex[channel] = writeIndex;
    if (overloads > 0) {
        atomic_fetch_add_explicit(
            &bank->estimatedInterSampleOverloadCount, overloads, memory_order_relaxed);
    }
    AMRBankUpdateAtomicPeak(&bank->estimatedInterSamplePeakBits, peak);
    return overloads;
}

static void AMRBankForceImmediateDry(AMRFIRBank *bank) {
    const uint64_t command = AMRBankWetCommand(0.0f, 0);
    atomic_store_explicit(&bank->wetCommand, command, memory_order_release);
    bank->observedWetCommand = command;
    bank->realtimeWetMix = 0.0f;
    bank->realtimeWetStep = 0.0f;
    bank->realtimeWetFramesRemaining = 0;
    atomic_store_explicit(
        &bank->currentWetBits, AMRBankFloatBits(0.0f), memory_order_relaxed);
}

AMRFIRBank *AMRFIRBankCreate(uint32_t channelCount,
                             uint32_t maximumTapCount,
                             uint32_t partitionSize) {
    if (channelCount == 0 || channelCount > AMR_MAX_FIR_BANK_CHANNELS ||
        maximumTapCount == 0 || maximumTapCount > 1048576U ||
        partitionSize < 16 || partitionSize > 4096 ||
        (partitionSize & (partitionSize - 1)) != 0) {
        return NULL;
    }
    AMRFIRBank *bank = (AMRFIRBank *)calloc(1, sizeof(AMRFIRBank));
    if (bank == NULL) { return NULL; }
    bank->channelCount = channelCount;
    bank->maximumTapCount = maximumTapCount;
    bank->partitionSize = partitionSize;
    bank->realtimeWetMix = 1.0f;
    bank->observedWetCommand = AMRBankWetCommand(1.0f, 0);
    atomic_init(&bank->wetCommand, bank->observedWetCommand);
    atomic_init(&bank->currentWetBits, AMRBankFloatBits(1.0f));
    atomic_init(&bank->interSamplePeakEnabled, false);
    atomic_init(&bank->overloadSampleCount, 0);
    atomic_init(&bank->nonFiniteSampleCount, 0);
    atomic_init(&bank->peakBits, AMRBankFloatBits(0));
    atomic_init(&bank->estimatedInterSampleOverloadCount, 0);
    atomic_init(&bank->estimatedInterSamplePeakBits, AMRBankFloatBits(0));
    atomic_init(&bank->protectionFallbackCount, 0);
    if (!atomic_is_lock_free(&bank->overloadSampleCount) ||
        !atomic_is_lock_free(&bank->peakBits) ||
        !atomic_is_lock_free(&bank->wetCommand) ||
        !atomic_is_lock_free(&bank->currentWetBits)) {
        free(bank);
        return NULL;
    }
    bank->channels = (AMRPartitionedFIR **)calloc(channelCount, sizeof(AMRPartitionedFIR *));
    bank->dryChannels = (AMRPartitionedFIR **)calloc(channelCount, sizeof(AMRPartitionedFIR *));
    bank->configured = (bool *)calloc(channelCount, sizeof(bool));
    bank->correctionEnabled = (bool *)calloc(channelCount, sizeof(bool));
    bank->linearHeadroomGain = (float *)calloc(channelCount, sizeof(float));
    bank->dryReferenceGain = (float *)calloc(channelCount, sizeof(float));
    bank->correctionScratch = (float *)calloc(partitionSize, sizeof(float));
    bank->dryScratch = (float *)calloc(
        (size_t)channelCount * partitionSize, sizeof(float));
    bank->wetEnvelope = (float *)calloc(partitionSize, sizeof(float));
    bank->interSampleHistory = (float *)calloc(
        (size_t)channelCount * AMR_INTER_SAMPLE_TAPS, sizeof(float));
    bank->interSampleWriteIndex = (uint32_t *)calloc(channelCount, sizeof(uint32_t));
    if (bank->channels == NULL || bank->dryChannels == NULL || bank->configured == NULL ||
        bank->correctionEnabled == NULL || bank->linearHeadroomGain == NULL ||
        bank->dryReferenceGain == NULL ||
        bank->correctionScratch == NULL || bank->dryScratch == NULL ||
        bank->wetEnvelope == NULL || bank->interSampleHistory == NULL ||
        bank->interSampleWriteIndex == NULL) {
        AMRFIRBankDestroy(bank);
        return NULL;
    }
    AMRBankPrepareInterSampleCoefficients(bank);
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        bank->channels[channel] = AMRPartitionedFIRCreate(maximumTapCount, partitionSize);
        // Dry lanes only ever hold a 1-tap reference gain while preserving the exact partition latency.
        bank->dryChannels[channel] = AMRPartitionedFIRCreate(1, partitionSize);
        bank->correctionEnabled[channel] = true;
        bank->dryReferenceGain[channel] = 1.0f;
        if (bank->channels[channel] == NULL || bank->dryChannels[channel] == NULL) {
            AMRFIRBankDestroy(bank);
            return NULL;
        }
    }
    return bank;
}

void AMRFIRBankDestroy(AMRFIRBank *bank) {
    if (bank == NULL) { return; }
    if (bank->channels != NULL) {
        for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
            AMRPartitionedFIRDestroy(bank->channels[channel]);
            if (bank->dryChannels != NULL) {
                AMRPartitionedFIRDestroy(bank->dryChannels[channel]);
            }
        }
    }
    free(bank->channels);
    free(bank->dryChannels);
    free(bank->configured);
    free(bank->correctionEnabled);
    free(bank->linearHeadroomGain);
    free(bank->dryReferenceGain);
    free(bank->correctionScratch);
    free(bank->dryScratch);
    free(bank->wetEnvelope);
    free(bank->interSampleHistory);
    free(bank->interSampleWriteIndex);
    free(bank);
}

bool AMRFIRBankConfigureChannel(AMRFIRBank *bank,
                                uint32_t channel,
                                const float *coefficients,
                                uint32_t tapCount,
                                float linearHeadroomGain) {
    if (bank == NULL || bank->processing || channel >= bank->channelCount ||
        coefficients == NULL || tapCount == 0 || tapCount > bank->maximumTapCount ||
        !isfinite(linearHeadroomGain) || linearHeadroomGain <= 0.0f ||
        linearHeadroomGain > 1.0f) {
        return false;
    }
    for (uint32_t index = 0; index < tapCount; ++index) {
        if (!isfinite(coefficients[index])) { return false; }
    }
    float *scaled = (float *)malloc((size_t)tapCount * sizeof(float));
    if (scaled == NULL) { return false; }
    for (uint32_t index = 0; index < tapCount; ++index) {
        scaled[index] = coefficients[index] * linearHeadroomGain;
    }
    // A staged playback bank must be transparent until the user explicitly
    // engages correction. Headroom is folded into the correction FIR only;
    // the latency-matched dry path remains unity gain.
    const float dryCoefficient[] = {1.0f};
    const bool dryResult = AMRPartitionedFIRConfigure(
        bank->dryChannels[channel], dryCoefficient, 1);
    const bool correctionResult = dryResult && AMRPartitionedFIRConfigure(
        bank->channels[channel], scaled, tapCount);
    free(scaled);
    bank->configured[channel] = correctionResult;
    if (correctionResult) {
        bank->configured[channel] = true;
        bank->linearHeadroomGain[channel] = linearHeadroomGain;
        bank->dryReferenceGain[channel] = 1.0f;
    }
    return correctionResult;
}

bool AMRFIRBankSetDryReferenceGain(AMRFIRBank *bank,
                                   uint32_t channel,
                                   float linearGain) {
    if (bank == NULL || bank->processing || channel >= bank->channelCount ||
        !isfinite(linearGain) || linearGain <= 0.0f || linearGain > 1.0f) {
        return false;
    }
    const float coefficient[] = {linearGain};
    if (!AMRPartitionedFIRConfigure(bank->dryChannels[channel], coefficient, 1)) {
        return false;
    }
    bank->dryReferenceGain[channel] = linearGain;
    return true;
}

float AMRFIRBankGetDryReferenceGain(const AMRFIRBank *bank, uint32_t channel) {
    if (bank == NULL || channel >= bank->channelCount) { return 0.0f; }
    return bank->dryReferenceGain[channel];
}

bool AMRFIRBankSetCorrectionEnabled(AMRFIRBank *bank, uint32_t channel, bool enabled) {
    if (bank == NULL || bank->processing || channel >= bank->channelCount) { return false; }
    bank->correctionEnabled[channel] = enabled;
    return true;
}

bool AMRFIRBankGetCorrectionEnabled(const AMRFIRBank *bank, uint32_t channel) {
    return bank != NULL && channel < bank->channelCount && bank->correctionEnabled[channel];
}

bool AMRFIRBankBeginProcessing(AMRFIRBank *bank) {
    if (bank == NULL || bank->processing) { return false; }
    for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
        if (!bank->configured[channel]) { return false; }
    }
    for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
        if (!AMRPartitionedFIRBeginProcessing(bank->dryChannels[channel])) { goto fail; }
        if (bank->correctionEnabled[channel] &&
            !AMRPartitionedFIRBeginProcessing(bank->channels[channel])) { goto fail; }
    }
    bank->processing = true;
    return true;
fail:
    for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
        AMRPartitionedFIREndProcessing(bank->dryChannels[channel]);
        AMRPartitionedFIREndProcessing(bank->channels[channel]);
    }
    return false;
}

void AMRFIRBankEndProcessing(AMRFIRBank *bank) {
    if (bank == NULL) { return; }
    for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
        AMRPartitionedFIREndProcessing(bank->channels[channel]);
        AMRPartitionedFIREndProcessing(bank->dryChannels[channel]);
    }
    bank->processing = false;
}

bool AMRFIRBankIsProcessing(const AMRFIRBank *bank) {
    return bank != NULL && bank->processing;
}

void AMRFIRBankReset(AMRFIRBank *bank) {
    if (bank == NULL || bank->processing) { return; }
    for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
        AMRPartitionedFIRReset(bank->channels[channel]);
        AMRPartitionedFIRReset(bank->dryChannels[channel]);
    }
    memset(bank->interSampleHistory, 0,
           (size_t)bank->channelCount * AMR_INTER_SAMPLE_TAPS * sizeof(float));
    memset(bank->interSampleWriteIndex, 0,
           (size_t)bank->channelCount * sizeof(uint32_t));
    const uint64_t command = atomic_load_explicit(&bank->wetCommand, memory_order_relaxed);
    bank->observedWetCommand = command;
    bank->realtimeWetMix = AMRBankWetCommandTarget(command);
    bank->realtimeWetStep = 0.0f;
    bank->realtimeWetFramesRemaining = 0;
    atomic_store_explicit(
        &bank->currentWetBits, AMRBankFloatBits(bank->realtimeWetMix), memory_order_relaxed);
    AMRFIRBankResetDiagnostics(bank);
}

static float AMRBankLaneLimit(const float *laneLimits, uint32_t channel) {
    const float limit = laneLimits ? laneLimits[channel] : 0;
    return isfinite(limit) && limit > 1.0f ? limit : 1.0f;
}

void AMRFIRBankProcessPlanarWithLimits(AMRFIRBank *bank,
                             const float *const *inputChannels,
                             float *const *outputChannels,
                             uint32_t frameCount,
                             const float *laneLimits) {
    if (bank == NULL || inputChannels == NULL || outputChannels == NULL || frameCount == 0) {
        return;
    }
    if (!bank->processing) {
        for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
            if (outputChannels[channel] != NULL) {
                memset(outputChannels[channel], 0, (size_t)frameCount * sizeof(float));
            }
        }
        return;
    }
    const bool estimateInterSamplePeak = atomic_load_explicit(
        &bank->interSamplePeakEnabled, memory_order_relaxed);
    uint32_t offset = 0;
    while (offset < frameCount) {
        const uint32_t chunkFrames = frameCount - offset < bank->partitionSize
            ? frameCount - offset : bank->partitionSize;
        const bool protectionWasArmed = bank->realtimeWetMix > 0.0f
            || AMRBankWetCommandTarget(atomic_load_explicit(
                &bank->wetCommand, memory_order_relaxed)) > 0.0f;
        bool chunkFaulted = false;
        AMRBankBuildWetEnvelope(bank, chunkFrames);
        for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
            float *output = outputChannels[channel] == NULL ? NULL : outputChannels[channel] + offset;
            const float *input = inputChannels[channel] == NULL ? NULL : inputChannels[channel] + offset;
            float *dry = bank->dryScratch + (size_t)channel * bank->partitionSize;
            if (output == NULL) { continue; }
            if (input == NULL) {
                memset(output, 0, (size_t)chunkFrames * sizeof(float));
                memset(dry, 0, (size_t)chunkFrames * sizeof(float));
                continue;
            }
            uint64_t overloads = 0;
            uint64_t nonFinite = 0;
            for (uint32_t frame = 0; frame < chunkFrames; ++frame) {
                if (!isfinite(input[frame])) { ++nonFinite; }
            }
            if (bank->correctionEnabled[channel]) {
                AMRPartitionedFIRProcess(
                    bank->dryChannels[channel], input, dry, chunkFrames);
                AMRPartitionedFIRProcess(
                    bank->channels[channel], input, bank->correctionScratch, chunkFrames);
                for (uint32_t frame = 0; frame < chunkFrames; ++frame) {
                    const float drySample = dry[frame];
                    output[frame] = drySample
                        + (bank->correctionScratch[frame] - drySample) * bank->wetEnvelope[frame];
                }
            } else {
                AMRPartitionedFIRProcess(
                    bank->dryChannels[channel], input, dry, chunkFrames);
                memcpy(output, dry, (size_t)chunkFrames * sizeof(float));
            }
            float peak = 0.0f;
            const float magnitudeLimit = AMRBankLaneLimit(laneLimits, channel) * AMR_PROTECTION_LINEAR_LIMIT;
            for (uint32_t frame = 0; frame < chunkFrames; ++frame) {
                float sample = output[frame];
                if (!isfinite(sample)) {
                    output[frame] = 0.0f;
                    ++nonFinite;
                    continue;
                }
                const float magnitude = fabsf(sample);
                if (magnitude > peak) { peak = magnitude; }
                if (magnitude > magnitudeLimit) { ++overloads; }
            }
            if (overloads > 0) {
                chunkFaulted = true;
                atomic_fetch_add_explicit(
                    &bank->overloadSampleCount, overloads, memory_order_relaxed);
            }
            if (nonFinite > 0) {
                chunkFaulted = true;
                atomic_fetch_add_explicit(
                    &bank->nonFiniteSampleCount, nonFinite, memory_order_relaxed);
            }
            AMRBankUpdateAtomicPeak(&bank->peakBits, peak);
        }
        if (estimateInterSamplePeak) {
            for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
                const float *output = outputChannels[channel] == NULL
                    ? NULL : outputChannels[channel] + offset;
                const float magnitudeLimit = AMRBankLaneLimit(laneLimits, channel) * AMR_PROTECTION_LINEAR_LIMIT;
                if (output != NULL && AMRBankObserveInterSamplePeak(
                        bank, channel, output, chunkFrames, magnitudeLimit) > 0) {
                    chunkFaulted = true;
                }
            }
        }
        if (chunkFaulted) {
            for (uint32_t channel = 0; channel < bank->channelCount; ++channel) {
                float *output = outputChannels[channel] == NULL
                    ? NULL : outputChannels[channel] + offset;
                const float *dry = bank->dryScratch
                    + (size_t)channel * bank->partitionSize;
                if (output == NULL) { continue; }
                const float limit = AMRBankLaneLimit(laneLimits, channel);
                for (uint32_t frame = 0; frame < chunkFrames; ++frame) {
                    const float sample = dry[frame];
                    output[frame] = !isfinite(sample) ? 0.0f
                        : fminf(limit, fmaxf(-limit, sample));
                }
            }
            if (protectionWasArmed) {
                AMRBankForceImmediateDry(bank);
                atomic_fetch_add_explicit(
                    &bank->protectionFallbackCount, 1, memory_order_relaxed);
            }
        }
        offset += chunkFrames;
    }
}

void AMRFIRBankProcessPlanar(AMRFIRBank *bank,
                             const float *const *inputChannels,
                             float *const *outputChannels,
                             uint32_t frameCount) {
    AMRFIRBankProcessPlanarWithLimits(bank, inputChannels, outputChannels, frameCount, NULL);
}

uint32_t AMRFIRBankGetChannelCount(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : bank->channelCount;
}

uint32_t AMRFIRBankGetLatency(const AMRFIRBank *bank) {
    if (bank == NULL || bank->channelCount == 0) { return 0; }
    return AMRPartitionedFIRGetLatency(bank->channels[0]);
}

uint32_t AMRFIRBankGetTapCount(const AMRFIRBank *bank, uint32_t channel) {
    if (bank == NULL || channel >= bank->channelCount) { return 0; }
    return AMRPartitionedFIRGetTapCount(bank->channels[channel]);
}

float AMRFIRBankGetLinearHeadroomGain(const AMRFIRBank *bank, uint32_t channel) {
    if (bank == NULL || channel >= bank->channelCount) { return 0.0f; }
    return bank->linearHeadroomGain[channel];
}

uint64_t AMRFIRBankGetProcessedBlockCount(const AMRFIRBank *bank, uint32_t channel) {
    if (bank == NULL || channel >= bank->channelCount) { return 0; }
    return AMRPartitionedFIRGetProcessedBlockCount(bank->dryChannels[channel]);
}

void AMRFIRBankSetWetMix(AMRFIRBank *bank, float targetWetMix, uint32_t rampFrames) {
    if (bank == NULL) { return; }
    const float target = !isfinite(targetWetMix) ? 0.0f
        : fminf(1.0f, fmaxf(0.0f, targetWetMix));
    const uint64_t command = AMRBankWetCommand(target, rampFrames);
    atomic_store_explicit(&bank->wetCommand, command, memory_order_release);
    if (!bank->processing) {
        bank->observedWetCommand = command;
        bank->realtimeWetMix = target;
        bank->realtimeWetStep = 0.0f;
        bank->realtimeWetFramesRemaining = 0;
        atomic_store_explicit(
            &bank->currentWetBits, AMRBankFloatBits(target), memory_order_relaxed);
    }
}

float AMRFIRBankGetCurrentWetMix(const AMRFIRBank *bank) {
    return bank == NULL ? 0.0f : AMRBankBitsFloat(atomic_load_explicit(
        &bank->currentWetBits, memory_order_relaxed));
}

float AMRFIRBankGetTargetWetMix(const AMRFIRBank *bank) {
    return bank == NULL ? 0.0f : AMRBankWetCommandTarget(atomic_load_explicit(
        &bank->wetCommand, memory_order_acquire));
}

void AMRFIRBankSetInterSamplePeakEstimatorEnabled(AMRFIRBank *bank, bool enabled) {
    if (bank != NULL) {
        atomic_store_explicit(&bank->interSamplePeakEnabled, enabled, memory_order_relaxed);
    }
}

bool AMRFIRBankGetInterSamplePeakEstimatorEnabled(const AMRFIRBank *bank) {
    return bank != NULL && atomic_load_explicit(
        &bank->interSamplePeakEnabled, memory_order_relaxed);
}

uint64_t AMRFIRBankGetOverloadSampleCount(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : atomic_load_explicit(
        &bank->overloadSampleCount, memory_order_relaxed);
}

uint64_t AMRFIRBankGetNonFiniteSampleCount(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : atomic_load_explicit(
        &bank->nonFiniteSampleCount, memory_order_relaxed);
}

float AMRFIRBankGetPeak(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : AMRBankBitsFloat(atomic_load_explicit(
        &bank->peakBits, memory_order_relaxed));
}

uint64_t AMRFIRBankGetEstimatedInterSampleOverloadCount(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : atomic_load_explicit(
        &bank->estimatedInterSampleOverloadCount, memory_order_relaxed);
}

float AMRFIRBankGetEstimatedInterSamplePeak(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : AMRBankBitsFloat(atomic_load_explicit(
        &bank->estimatedInterSamplePeakBits, memory_order_relaxed));
}

uint64_t AMRFIRBankGetProtectionFallbackCount(const AMRFIRBank *bank) {
    return bank == NULL ? 0 : atomic_load_explicit(
        &bank->protectionFallbackCount, memory_order_relaxed);
}

void AMRFIRBankResetDiagnostics(AMRFIRBank *bank) {
    if (bank == NULL) { return; }
    atomic_store_explicit(&bank->overloadSampleCount, 0, memory_order_relaxed);
    atomic_store_explicit(&bank->nonFiniteSampleCount, 0, memory_order_relaxed);
    atomic_store_explicit(&bank->peakBits, AMRBankFloatBits(0), memory_order_relaxed);
    atomic_store_explicit(
        &bank->estimatedInterSampleOverloadCount, 0, memory_order_relaxed);
    atomic_store_explicit(
        &bank->estimatedInterSamplePeakBits, AMRBankFloatBits(0), memory_order_relaxed);
    atomic_store_explicit(&bank->protectionFallbackCount, 0, memory_order_relaxed);
}
