#include "AudioMatrixDSP.h"

#include <math.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define AMR_PI 3.14159265358979323846
// Numerical guard for integrated float lanes, not a hardware level.
#define AMR_INTEGRATED_BASS_INTERNAL_LIMIT 1024.0f

struct AMRMatrixDSP {
    AMRBassDSP *bass;
    bool bassComparisonOnly;
    bool bassIntegratedHeadroom;
    double bassTrimDB[AMR_MAX_CHANNEL_COUNT];
    uint32_t bassSubOutput;
    bool bassMainOutputs[AMR_MAX_CHANNEL_COUNT];
    uint32_t inputChannelCount;
    uint32_t outputChannelCount;
    _Atomic(float) targetGain[AMR_MATRIX_CELL_COUNT];
    float currentGain[AMR_MATRIX_CELL_COUNT];
    AMRChannelBinding inputBindings[AMR_MAX_CHANNEL_COUNT];
    AMRChannelBinding outputBindings[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) inputPeakBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputPeakBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputRawPeakBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputCorrectedPreClipPeakBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) inputRMSBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputRMSBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) calibrationEnabled;
    _Atomic(uint32_t) calibrationOutputChannel;
    _Atomic(uint32_t) calibrationAmplitudeBits;
    _Atomic(uint32_t) calibrationFrequencyBits;
    _Atomic(uint32_t) calibrationSampleRateBits;
    float calibrationCurrentAmplitude[AMR_MAX_CHANNEL_COUNT];
    double calibrationPhase;
    float *outputDelayBuffer;
    uint32_t outputDelayBufferFrames;
    uint32_t outputDelayChannelCapacity;
    float outputCorrectionSampleRate;
    uint32_t outputDelayWriteIndex[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputDelaySamplesBits[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputPolarityInverted[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputAllPassEnabled[AMR_MAX_CHANNEL_COUNT];
    _Atomic(uint32_t) outputAllPassCoefficientBits[AMR_MAX_CHANNEL_COUNT];
    float outputCurrentDelaySamples[AMR_MAX_CHANNEL_COUNT];
    float outputCurrentPolarity[AMR_MAX_CHANNEL_COUNT];
    float outputCurrentAllPassMix[AMR_MAX_CHANNEL_COUNT];
    float outputCurrentAllPassCoefficient[AMR_MAX_CHANNEL_COUNT];
    float outputAllPassInput1[AMR_MAX_CHANNEL_COUNT];
    float outputAllPassOutput1[AMR_MAX_CHANNEL_COUNT];
    float *measurementExcitation;
    float *measurementCapture;
    uint32_t measurementCapacity;
    uint32_t measurementExcitationFrameCount;
    uint32_t measurementPreRollFrameCount;
    uint32_t measurementCaptureFrameCount;
    uint32_t measurementPosition;
    uint32_t measurementOutputChannel;
    uint32_t measurementReferenceOutputChannel;
    uint32_t measurementTargetStartFrame;
    uint32_t measurementTargetEndFrame;
    uint32_t measurementBassComponent;
    uint32_t measurementBassSubOutput;
    _Atomic(uint32_t) measurementEnabled;
    _Atomic(uint32_t) measurementComplete;
    _Atomic(uint64_t) renderCount;
    _Atomic(uint64_t) clippedSampleCount;
};

static inline uint32_t AMRFloatBits(float value) {
    uint32_t bits = 0;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static inline float AMRBitsFloat(uint32_t bits) {
    float value = 0.0f;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static inline float AMRSanitizedGain(float gain) {
    if (!isfinite(gain)) {
        return 0.0f;
    }
    if (gain < -16.0f) {
        return -16.0f;
    }
    if (gain > 16.0f) {
        return 16.0f;
    }
    return gain;
}

static inline bool AMRBindingIsValid(AMRChannelBinding binding) {
    return binding.bufferIndex >= 0 && binding.channelIndex >= 0;
}

static inline const AudioBuffer *AMRConstBufferAt(const AudioBufferList *list,
                                                   int32_t index) {
    if (list == NULL || index < 0 || (uint32_t)index >= list->mNumberBuffers) {
        return NULL;
    }
    return &list->mBuffers[index];
}

static inline AudioBuffer *AMRBufferAt(AudioBufferList *list, int32_t index) {
    if (list == NULL || index < 0 || (uint32_t)index >= list->mNumberBuffers) {
        return NULL;
    }
    return &list->mBuffers[index];
}

static inline uint32_t AMRFrameCapacity(const AudioBuffer *buffer) {
    if (buffer == NULL || buffer->mData == NULL || buffer->mNumberChannels == 0) {
        return 0;
    }
    const uint64_t bytesPerFrame = sizeof(float) * (uint64_t)buffer->mNumberChannels;
    return (uint32_t)((uint64_t)buffer->mDataByteSize / bytesPerFrame);
}

AMRMatrixDSP *AMRMatrixCreate(void) {
    AMRMatrixDSP *matrix = (AMRMatrixDSP *)calloc(1, sizeof(AMRMatrixDSP));
    if (matrix == NULL) {
        return NULL;
    }

    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        matrix->inputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        matrix->outputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        atomic_init(&matrix->inputPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputRawPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputCorrectedPreClipPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->inputRMSBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputRMSBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputDelaySamplesBits[channel], AMRFloatBits(0.0f));
        atomic_init(&matrix->outputPolarityInverted[channel], 0);
        atomic_init(&matrix->outputAllPassEnabled[channel], 0);
        atomic_init(&matrix->outputAllPassCoefficientBits[channel], AMRFloatBits(0.0f));
        matrix->outputCurrentPolarity[channel] = 1.0f;
    }

    matrix->inputChannelCount = 1;
    matrix->outputChannelCount = 1;
    for (size_t index = 0; index < AMR_MATRIX_CELL_COUNT; ++index) {
        const float initial = index == 0 ? 1.0f : 0.0f;
        atomic_init(&matrix->targetGain[index], initial);
        matrix->currentGain[index] = initial;
    }

    atomic_init(&matrix->renderCount, 0);
    atomic_init(&matrix->clippedSampleCount, 0);
    atomic_init(&matrix->calibrationEnabled, 0);
    atomic_init(&matrix->calibrationOutputChannel, UINT32_MAX);
    atomic_init(&matrix->calibrationAmplitudeBits, AMRFloatBits(0.0f));
    atomic_init(&matrix->calibrationFrequencyBits, AMRFloatBits(1000.0f));
    atomic_init(&matrix->calibrationSampleRateBits, AMRFloatBits(48000.0f));
    atomic_init(&matrix->measurementEnabled, 0);
    atomic_init(&matrix->measurementComplete, 0);
    if (!atomic_is_lock_free(&matrix->targetGain[0]) ||
        !atomic_is_lock_free(&matrix->inputPeakBits[0]) ||
        !atomic_is_lock_free(&matrix->renderCount)) {
        free(matrix);
        return NULL;
    }
    return matrix;
}

void AMRMatrixDestroy(AMRMatrixDSP *matrix) {
    if (matrix != NULL) {
        AMRBassDestroy(matrix->bass);
        free(matrix->outputDelayBuffer);
        free(matrix->measurementExcitation);
        free(matrix->measurementCapture);
    }
    free(matrix);
}

void AMRMatrixClearBass(AMRMatrixDSP *matrix) {
    AMRBassDestroy(matrix->bass); matrix->bass = NULL;
    matrix->bassComparisonOnly = false;
    matrix->bassIntegratedHeadroom = false;
    memset(matrix->bassTrimDB, 0, sizeof(matrix->bassTrimDB));
    memset(matrix->bassMainOutputs, 0, sizeof(matrix->bassMainOutputs));
}
bool AMRMatrixConfigureBass(AMRMatrixDSP *matrix, double rate, uint32_t sub,
    const uint32_t *outputs, const double *hz, uint32_t count, uint32_t hp, uint32_t lp,
    double lfeHz, double subDB, double lfeDB, double lfeReserveDB, bool routeLFE) {
    AMRBassDSP *next = AMRBassCreate(rate, matrix->outputChannelCount, sub, outputs, hz,
        count, hp, lp, lfeHz, subDB, lfeDB, lfeReserveDB, routeLFE);
    if (!next) return false;
    AMRMatrixClearBass(matrix); matrix->bass = next;
    matrix->bassSubOutput = sub;
    matrix->bassTrimDB[sub] = AMRBassSubTrimDB(next);
    for (uint32_t i = 0; i < count; ++i) {
        matrix->bassTrimDB[outputs[i]] = AMRBassMainTrimDB(next, i);
        matrix->bassMainOutputs[outputs[i]] = true;
    }
    return true;
}
double AMRMatrixBassTrimDB(const AMRMatrixDSP *matrix, uint32_t output) {
    return output < matrix->outputChannelCount && !matrix->bassIntegratedHeadroom
        ? matrix->bassTrimDB[output] : 0;
}
void AMRMatrixSetBassIntegratedHeadroom(AMRMatrixDSP *matrix, bool enabled) {
    matrix->bassIntegratedHeadroom = matrix->bass && enabled;
}
bool AMRMatrixUsesIntegratedBassHeadroom(const AMRMatrixDSP *matrix, uint32_t output) {
    return matrix->bassIntegratedHeadroom && output < matrix->outputChannelCount &&
        (output == matrix->bassSubOutput || matrix->bassMainOutputs[output]);
}
double AMRMatrixBassIntegratedPeakBound(const AMRMatrixDSP *matrix, uint32_t output,
    const double *matrixRowBounds, uint32_t count) {
    if (count != matrix->outputChannelCount || !matrixRowBounds ||
        !AMRMatrixUsesIntegratedBassHeadroom(matrix, output)) return 0;
    return AMRBassIntegratedPeakBound(matrix->bass, output, matrixRowBounds);
}
void AMRMatrixSetBassComparisonOnly(AMRMatrixDSP *matrix, bool enabled) {
    AMRBassSetComparisonOnly(matrix->bass, enabled);
    matrix->bassComparisonOnly = matrix->bass && enabled;
}

bool AMRMatrixConfigureDimensions(AMRMatrixDSP *matrix,
                                  uint32_t inputChannelCount,
                                  uint32_t outputChannelCount) {
    if (matrix == NULL || inputChannelCount == 0 || outputChannelCount == 0 ||
        inputChannelCount > AMR_MAX_CHANNEL_COUNT ||
        outputChannelCount > AMR_MAX_CHANNEL_COUNT) {
        return false;
    }
    matrix->inputChannelCount = inputChannelCount;
    matrix->outputChannelCount = outputChannelCount;
    return true;
}

uint32_t AMRMatrixGetInputChannelCount(const AMRMatrixDSP *matrix) {
    return matrix == NULL ? 0 : matrix->inputChannelCount;
}

uint32_t AMRMatrixGetOutputChannelCount(const AMRMatrixDSP *matrix) {
    return matrix == NULL ? 0 : matrix->outputChannelCount;
}

void AMRMatrixSetGain(AMRMatrixDSP *matrix,
                      uint32_t outputChannel,
                      uint32_t inputChannel,
                      float linearGain) {
    if (matrix == NULL || outputChannel >= matrix->outputChannelCount ||
        inputChannel >= matrix->inputChannelCount) {
        return;
    }
    const uint32_t index = outputChannel * AMR_MAX_CHANNEL_COUNT + inputChannel;
    atomic_store_explicit(&matrix->targetGain[index], AMRSanitizedGain(linearGain), memory_order_relaxed);
}

void AMRMatrixSetAllGains(AMRMatrixDSP *matrix,
                          const float *gains,
                          size_t count,
                          uint32_t inputChannelCount,
                          uint32_t outputChannelCount) {
    if (matrix == NULL) {
        return;
    }
    const uint32_t activeInputs = matrix->inputChannelCount;
    const uint32_t activeOutputs = matrix->outputChannelCount;
    for (uint32_t output = 0; output < activeOutputs; ++output) {
        for (uint32_t input = 0; input < activeInputs; ++input) {
            float gain = 0.0f;
            if (gains != NULL && output < outputChannelCount && input < inputChannelCount) {
                const size_t sourceIndex = (size_t)output * inputChannelCount + input;
                if (sourceIndex < count) {
                    gain = gains[sourceIndex];
                }
            }
            const size_t targetIndex = (size_t)output * AMR_MAX_CHANNEL_COUNT + input;
            atomic_store_explicit(
                &matrix->targetGain[targetIndex],
                AMRSanitizedGain(gain),
                memory_order_relaxed
            );
        }
    }
}

float AMRMatrixGetGain(const AMRMatrixDSP *matrix,
                       uint32_t outputChannel,
                       uint32_t inputChannel) {
    if (matrix == NULL || outputChannel >= matrix->outputChannelCount ||
        inputChannel >= matrix->inputChannelCount) {
        return 0.0f;
    }
    const uint32_t index = outputChannel * AMR_MAX_CHANNEL_COUNT + inputChannel;
    return atomic_load_explicit(&matrix->targetGain[index], memory_order_relaxed);
}

void AMRMatrixSetBindings(AMRMatrixDSP *matrix,
                          const AMRChannelBinding *inputBindings,
                          const AMRChannelBinding *outputBindings) {
    if (matrix == NULL || inputBindings == NULL || outputBindings == NULL) {
        return;
    }
    memcpy(matrix->inputBindings, inputBindings, sizeof(matrix->inputBindings));
    memcpy(matrix->outputBindings, outputBindings, sizeof(matrix->outputBindings));
}

float AMRMatrixGetPeak(const AMRMatrixDSP *matrix, bool inputDirection, uint32_t channel) {
    if (matrix == NULL ||
        channel >= (inputDirection ? matrix->inputChannelCount : matrix->outputChannelCount)) {
        return 0.0f;
    }
    const _Atomic(uint32_t) *meter = inputDirection
        ? &matrix->inputPeakBits[channel]
        : &matrix->outputPeakBits[channel];
    return AMRBitsFloat(atomic_load_explicit(meter, memory_order_relaxed));
}

float AMRMatrixGetRawOutputPeak(const AMRMatrixDSP *matrix, uint32_t channel) {
    if (matrix == NULL || channel >= matrix->outputChannelCount) { return 0.0f; }
    return AMRBitsFloat(atomic_load_explicit(
        &matrix->outputRawPeakBits[channel], memory_order_relaxed));
}

float AMRMatrixGetCorrectedPreClipOutputPeak(const AMRMatrixDSP *matrix,
                                             uint32_t channel) {
    if (matrix == NULL || channel >= matrix->outputChannelCount) { return 0.0f; }
    return AMRBitsFloat(atomic_load_explicit(
        &matrix->outputCorrectedPreClipPeakBits[channel], memory_order_relaxed));
}

float AMRMatrixGetRMS(const AMRMatrixDSP *matrix, bool inputDirection, uint32_t channel) {
    if (matrix == NULL ||
        channel >= (inputDirection ? matrix->inputChannelCount : matrix->outputChannelCount)) {
        return 0.0f;
    }
    const _Atomic(uint32_t) *meter = inputDirection
        ? &matrix->inputRMSBits[channel]
        : &matrix->outputRMSBits[channel];
    return AMRBitsFloat(atomic_load_explicit(meter, memory_order_relaxed));
}

void AMRMatrixSetCalibrationSignal(AMRMatrixDSP *matrix,
                                   bool enabled,
                                   uint32_t outputChannel,
                                   float amplitude,
                                   float frequencyHz,
                                   float sampleRate) {
    if (matrix == NULL) {
        return;
    }
    const float safeAmplitude = isfinite(amplitude) ? fminf(0.25f, fmaxf(0.0f, amplitude)) : 0.0f;
    const float safeFrequency = isfinite(frequencyHz) ? fminf(20000.0f, fmaxf(10.0f, frequencyHz)) : 1000.0f;
    const float safeSampleRate = isfinite(sampleRate) ? fminf(384000.0f, fmaxf(8000.0f, sampleRate)) : 48000.0f;
    atomic_store_explicit(&matrix->calibrationAmplitudeBits, AMRFloatBits(safeAmplitude), memory_order_relaxed);
    atomic_store_explicit(&matrix->calibrationFrequencyBits, AMRFloatBits(safeFrequency), memory_order_relaxed);
    atomic_store_explicit(&matrix->calibrationSampleRateBits, AMRFloatBits(safeSampleRate), memory_order_relaxed);
    atomic_store_explicit(&matrix->calibrationOutputChannel, outputChannel, memory_order_relaxed);
    atomic_store_explicit(&matrix->calibrationEnabled, enabled ? 1u : 0u, memory_order_release);
}

bool AMRMatrixConfigureOutputCorrection(AMRMatrixDSP *matrix,
                                        float sampleRate,
                                        float maximumDelayMilliseconds) {
    if (matrix == NULL || !isfinite(sampleRate) || sampleRate < 8000.0f || sampleRate > 384000.0f ||
        !isfinite(maximumDelayMilliseconds) || maximumDelayMilliseconds < 0.0f ||
        maximumDelayMilliseconds > 500.0f) {
        return false;
    }
    const uint32_t frames = (uint32_t)ceilf(sampleRate * maximumDelayMilliseconds / 1000.0f) + 2u;
    const size_t sampleCount = (size_t)frames * matrix->outputChannelCount;
    float *replacement = (float *)calloc(sampleCount, sizeof(float));
    if (replacement == NULL) {
        return false;
    }
    free(matrix->outputDelayBuffer);
    matrix->outputDelayBuffer = replacement;
    matrix->outputDelayBufferFrames = frames;
    matrix->outputDelayChannelCapacity = matrix->outputChannelCount;
    matrix->outputCorrectionSampleRate = sampleRate;
    memset(matrix->outputDelayWriteIndex, 0, sizeof(matrix->outputDelayWriteIndex));
    return true;
}

void AMRMatrixSetOutputCorrection(AMRMatrixDSP *matrix,
                                  uint32_t outputChannel,
                                  float delayMilliseconds,
                                  bool invertPolarity,
                                  bool phaseEnabled,
                                  float phaseReferenceFrequencyHz,
                                  float phaseLagDegrees) {
    if (matrix == NULL || outputChannel >= matrix->outputChannelCount) {
        return;
    }
    const float maximumDelaySamples = matrix->outputDelayBufferFrames > 1
        ? (float)(matrix->outputDelayBufferFrames - 2u)
        : 0.0f;
    const float requestedDelaySamples = isfinite(delayMilliseconds)
        ? delayMilliseconds * matrix->outputCorrectionSampleRate / 1000.0f
        : 0.0f;
    const float safeDelaySamples = fminf(maximumDelaySamples, fmaxf(0.0f, requestedDelaySamples));

    const float nyquistLimit = matrix->outputCorrectionSampleRate * 0.45f;
    const float safeFrequency = isfinite(phaseReferenceFrequencyHz)
        ? fminf(nyquistLimit, fmaxf(10.0f, phaseReferenceFrequencyHz))
        : 80.0f;
    const float safeLag = isfinite(phaseLagDegrees)
        ? fminf(179.0f, fmaxf(0.0f, phaseLagDegrees))
        : 0.0f;
    float coefficient = 0.0f;
    bool enableAllPass = phaseEnabled && safeLag >= 0.01f && matrix->outputCorrectionSampleRate > 0.0f;
    if (enableAllPass) {
        const double omegaHalf = 3.14159265358979323846 * (double)safeFrequency
            / (double)matrix->outputCorrectionSampleRate;
        const double phaseHalf = 3.14159265358979323846 * (double)safeLag / 360.0;
        const double denominator = tan(omegaHalf);
        if (fabs(denominator) < 1.0e-12) {
            enableAllPass = false;
        } else {
            const double ratio = tan(phaseHalf) / denominator;
            coefficient = (float)((1.0 - ratio) / (1.0 + ratio));
            coefficient = fminf(0.9999f, fmaxf(-0.9999f, coefficient));
        }
    }

    atomic_store_explicit(
        &matrix->outputDelaySamplesBits[outputChannel],
        AMRFloatBits(safeDelaySamples),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &matrix->outputPolarityInverted[outputChannel],
        invertPolarity ? 1u : 0u,
        memory_order_relaxed
    );
    atomic_store_explicit(
        &matrix->outputAllPassCoefficientBits[outputChannel],
        AMRFloatBits(coefficient),
        memory_order_relaxed
    );
    atomic_store_explicit(
        &matrix->outputAllPassEnabled[outputChannel],
        enableAllPass ? 1u : 0u,
        memory_order_release
    );
}

void AMRMatrixClearOutputCorrections(AMRMatrixDSP *matrix) {
    if (matrix == NULL) {
        return;
    }
    for (uint32_t output = 0; output < AMR_MAX_CHANNEL_COUNT; ++output) {
        atomic_store_explicit(&matrix->outputDelaySamplesBits[output], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->outputPolarityInverted[output], 0, memory_order_relaxed);
        atomic_store_explicit(&matrix->outputAllPassEnabled[output], 0, memory_order_release);
    }
}

bool AMRMatrixConfigureMeasurement(AMRMatrixDSP *matrix,
                                   uint32_t maximumFrameCount) {
    if (matrix == NULL || maximumFrameCount < 1024u || maximumFrameCount > 4194304u) {
        return false;
    }
    float *excitation = (float *)calloc(maximumFrameCount, sizeof(float));
    float *capture = (float *)calloc(maximumFrameCount, sizeof(float));
    if (excitation == NULL || capture == NULL) {
        free(excitation);
        free(capture);
        return false;
    }
    free(matrix->measurementExcitation);
    free(matrix->measurementCapture);
    matrix->measurementExcitation = excitation;
    matrix->measurementCapture = capture;
    matrix->measurementCapacity = maximumFrameCount;
    matrix->measurementExcitationFrameCount = 0;
    matrix->measurementCaptureFrameCount = 0;
    matrix->measurementPosition = 0;
    atomic_store_explicit(&matrix->measurementEnabled, 0, memory_order_release);
    atomic_store_explicit(&matrix->measurementComplete, 0, memory_order_release);
    return true;
}

bool AMRMatrixStartMeasurement(AMRMatrixDSP *matrix,
                               uint32_t outputChannel,
                               const float *excitation,
                               uint32_t excitationFrameCount,
                               uint32_t preRollFrameCount,
                               uint32_t tailFrameCount) {
    return AMRMatrixStartReferencedMeasurement(matrix, outputChannel, outputChannel,
        0, excitationFrameCount, excitation, excitationFrameCount, preRollFrameCount, tailFrameCount);
}

static bool AMRStartReferencedMeasurement(AMRMatrixDSP *matrix,
                               uint32_t outputChannel,
                               uint32_t referenceOutputChannel,
                               uint32_t targetStartFrame,
                               uint32_t targetEndFrame,
                               const float *excitation,
                               uint32_t excitationFrameCount,
                               uint32_t preRollFrameCount,
                               uint32_t tailFrameCount,
                               uint32_t bassComponent, uint32_t bassSubOutput) {
    if (matrix == NULL || excitation == NULL || outputChannel >= matrix->outputChannelCount ||
        referenceOutputChannel >= matrix->outputChannelCount || targetStartFrame >= targetEndFrame ||
        targetEndFrame > excitationFrameCount ||
        excitationFrameCount == 0 || matrix->measurementExcitation == NULL ||
        matrix->measurementCapture == NULL) {
        return false;
    }
    const uint64_t total = (uint64_t)preRollFrameCount
        + excitationFrameCount
        + tailFrameCount;
    if (excitationFrameCount > matrix->measurementCapacity ||
        total > matrix->measurementCapacity) {
        return false;
    }
    atomic_store_explicit(&matrix->measurementEnabled, 0, memory_order_release);
    memcpy(
        matrix->measurementExcitation,
        excitation,
        (size_t)excitationFrameCount * sizeof(float)
    );
    memset(matrix->measurementCapture, 0, (size_t)total * sizeof(float));
    matrix->measurementExcitationFrameCount = excitationFrameCount;
    matrix->measurementPreRollFrameCount = preRollFrameCount;
    matrix->measurementCaptureFrameCount = (uint32_t)total;
    matrix->measurementPosition = 0;
    matrix->measurementOutputChannel = outputChannel;
    matrix->measurementReferenceOutputChannel = referenceOutputChannel;
    matrix->measurementTargetStartFrame = targetStartFrame;
    matrix->measurementTargetEndFrame = targetEndFrame;
    matrix->measurementBassComponent = bassComponent;
    matrix->measurementBassSubOutput = bassSubOutput;
    atomic_store_explicit(&matrix->measurementComplete, 0, memory_order_relaxed);
    atomic_store_explicit(&matrix->measurementEnabled, 1, memory_order_release);
    return true;
}

bool AMRMatrixStartReferencedMeasurement(AMRMatrixDSP *matrix, uint32_t output,
    uint32_t reference, uint32_t start, uint32_t end, const float *excitation,
    uint32_t count, uint32_t pre, uint32_t tail) {
    return AMRStartReferencedMeasurement(matrix, output, reference, start, end,
        excitation, count, pre, tail, 0, 0);
}

bool AMRMatrixStartBassMeasurement(AMRMatrixDSP *matrix, uint32_t main,
    uint32_t sub, uint32_t reference, uint32_t component, uint32_t start,
    uint32_t end, const float *excitation, uint32_t count, uint32_t pre, uint32_t tail) {
    if (!matrix || !matrix->bass || matrix->bassComparisonOnly || main >= matrix->outputChannelCount ||
        !matrix->bassMainOutputs[main] || sub != matrix->bassSubOutput ||
        reference >= matrix->outputChannelCount || reference == sub ||
        component < 1 || component > 3) return false;
    return AMRStartReferencedMeasurement(matrix, main, reference, start, end,
        excitation, count, pre, tail, component, sub);
}

void AMRMatrixStopMeasurement(AMRMatrixDSP *matrix) {
    if (matrix == NULL) {
        return;
    }
    atomic_store_explicit(&matrix->measurementEnabled, 0, memory_order_release);
}

bool AMRMatrixMeasurementIsComplete(const AMRMatrixDSP *matrix) {
    return matrix != NULL && atomic_load_explicit(
        &matrix->measurementComplete,
        memory_order_acquire
    ) != 0;
}

uint32_t AMRMatrixGetMeasurementCaptureFrameCount(const AMRMatrixDSP *matrix) {
    if (matrix == NULL || !AMRMatrixMeasurementIsComplete(matrix)) {
        return 0;
    }
    return matrix->measurementCaptureFrameCount;
}

uint32_t AMRMatrixCopyMeasurementCapture(const AMRMatrixDSP *matrix,
                                         float *destination,
                                         uint32_t capacity) {
    if (matrix == NULL || destination == NULL || !AMRMatrixMeasurementIsComplete(matrix)) {
        return 0;
    }
    const uint32_t count = capacity < matrix->measurementCaptureFrameCount
        ? capacity
        : matrix->measurementCaptureFrameCount;
    memcpy(destination, matrix->measurementCapture, (size_t)count * sizeof(float));
    return count;
}

uint64_t AMRMatrixGetRenderCount(const AMRMatrixDSP *matrix) {
    return matrix == NULL ? 0 : atomic_load_explicit(&matrix->renderCount, memory_order_relaxed);
}

uint64_t AMRMatrixGetClippedSampleCount(const AMRMatrixDSP *matrix) {
    return matrix == NULL ? 0 : atomic_load_explicit(&matrix->clippedSampleCount, memory_order_relaxed);
}

void AMRMatrixReset(AMRMatrixDSP *matrix) {
    if (matrix == NULL) {
        return;
    }
    for (uint32_t output = 0; output < matrix->outputChannelCount; ++output) {
        for (uint32_t input = 0; input < matrix->inputChannelCount; ++input) {
            const size_t index = (size_t)output * AMR_MAX_CHANNEL_COUNT + input;
            matrix->currentGain[index] = atomic_load_explicit(
                &matrix->targetGain[index],
                memory_order_relaxed
            );
        }
    }
    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        atomic_store_explicit(&matrix->inputPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->outputPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->outputRawPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->outputCorrectedPreClipPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->inputRMSBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&matrix->outputRMSBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        matrix->calibrationCurrentAmplitude[channel] = 0.0f;
        matrix->outputDelayWriteIndex[channel] = 0;
        matrix->outputCurrentDelaySamples[channel] = AMRBitsFloat(atomic_load_explicit(
            &matrix->outputDelaySamplesBits[channel], memory_order_relaxed
        ));
        matrix->outputCurrentPolarity[channel] = atomic_load_explicit(
            &matrix->outputPolarityInverted[channel], memory_order_relaxed
        ) != 0 ? -1.0f : 1.0f;
        matrix->outputCurrentAllPassMix[channel] = atomic_load_explicit(
            &matrix->outputAllPassEnabled[channel], memory_order_relaxed
        ) != 0 ? 1.0f : 0.0f;
        matrix->outputCurrentAllPassCoefficient[channel] = AMRBitsFloat(atomic_load_explicit(
            &matrix->outputAllPassCoefficientBits[channel], memory_order_relaxed
        ));
        matrix->outputAllPassInput1[channel] = 0.0f;
        matrix->outputAllPassOutput1[channel] = 0.0f;
    }
    if (matrix->outputDelayBuffer != NULL) {
        memset(
            matrix->outputDelayBuffer,
            0,
            (size_t)matrix->outputDelayBufferFrames
                * matrix->outputDelayChannelCapacity
                * sizeof(float)
        );
    }
    atomic_store_explicit(&matrix->renderCount, 0, memory_order_relaxed);
    atomic_store_explicit(&matrix->clippedSampleCount, 0, memory_order_relaxed);
    atomic_store_explicit(&matrix->calibrationEnabled, 0, memory_order_release);
    atomic_store_explicit(&matrix->measurementEnabled, 0, memory_order_release);
    atomic_store_explicit(&matrix->measurementComplete, 0, memory_order_release);
    matrix->calibrationPhase = 0.0;
    AMRBassReset(matrix->bass);
}

static bool AMRRender(AMRMatrixDSP *matrix,
                      const AudioBufferList *inputData,
                      AudioBufferList *outputData,
                      bool protectedGraph) {
    if (matrix == NULL || outputData == NULL) {
        return false;
    }

    for (uint32_t bufferIndex = 0; bufferIndex < outputData->mNumberBuffers; ++bufferIndex) {
        AudioBuffer *buffer = &outputData->mBuffers[bufferIndex];
        if (buffer->mData != NULL && buffer->mDataByteSize > 0) {
            memset(buffer->mData, 0, buffer->mDataByteSize);
        }
    }

    const float *inputSamples[AMR_MAX_CHANNEL_COUNT] = {0};
    uint32_t inputStrides[AMR_MAX_CHANNEL_COUNT] = {0};
    uint32_t inputFrameCounts[AMR_MAX_CHANNEL_COUNT] = {0};
    for (uint32_t input = 0; input < matrix->inputChannelCount; ++input) {
        const AMRChannelBinding binding = matrix->inputBindings[input];
        const AudioBuffer *buffer = AMRBindingIsValid(binding)
            ? AMRConstBufferAt(inputData, binding.bufferIndex)
            : NULL;
        if (buffer != NULL && buffer->mData != NULL &&
            (uint32_t)binding.channelIndex < buffer->mNumberChannels) {
            inputSamples[input] = (const float *)buffer->mData + (uint32_t)binding.channelIndex;
            inputStrides[input] = buffer->mNumberChannels;
            inputFrameCounts[input] = AMRFrameCapacity(buffer);
        }
    }

    float *outputSamples[AMR_MAX_CHANNEL_COUNT] = {0};
    uint32_t outputStrides[AMR_MAX_CHANNEL_COUNT] = {0};
    uint32_t frameCount = UINT32_MAX;
    bool foundOutput = false;
    for (uint32_t output = 0; output < matrix->outputChannelCount; ++output) {
        const AMRChannelBinding binding = matrix->outputBindings[output];
        if (!AMRBindingIsValid(binding)) {
            continue;
        }
        AudioBuffer *buffer = AMRBufferAt(outputData, binding.bufferIndex);
        const uint32_t capacity = AMRFrameCapacity(buffer);
        if (buffer == NULL || (uint32_t)binding.channelIndex >= buffer->mNumberChannels || capacity == 0) {
            continue;
        }
        outputSamples[output] = (float *)buffer->mData + (uint32_t)binding.channelIndex;
        outputStrides[output] = buffer->mNumberChannels;
        frameCount = capacity < frameCount ? capacity : frameCount;
        foundOutput = true;
    }

    if (!foundOutput || frameCount == 0 || frameCount == UINT32_MAX) {
        return false;
    }

    const float inverseFrameCount = 1.0f / (float)frameCount;
    const bool calibrationEnabled = atomic_load_explicit(
        &matrix->calibrationEnabled,
        memory_order_acquire
    ) != 0;
    const uint32_t calibrationOutput = atomic_load_explicit(
        &matrix->calibrationOutputChannel,
        memory_order_relaxed
    );
    const float calibrationAmplitude = AMRBitsFloat(atomic_load_explicit(
        &matrix->calibrationAmplitudeBits,
        memory_order_relaxed
    ));
    const float calibrationFrequency = AMRBitsFloat(atomic_load_explicit(
        &matrix->calibrationFrequencyBits,
        memory_order_relaxed
    ));
    const float calibrationSampleRate = AMRBitsFloat(atomic_load_explicit(
        &matrix->calibrationSampleRateBits,
        memory_order_relaxed
    ));
    const double phaseStep = 6.28318530717958647692
        * (double)calibrationFrequency
        / (double)calibrationSampleRate;
    const bool measurementEnabled = atomic_load_explicit(
        &matrix->measurementEnabled,
        memory_order_acquire
    ) != 0;
    const uint32_t measurementBasePosition = matrix->measurementPosition;

    const bool bassMeasurement = measurementEnabled && matrix->measurementBassComponent != 0;
    const bool useBass = matrix->bass != NULL && !calibrationEnabled
        && (!measurementEnabled || bassMeasurement);
    const bool integratedBass = useBass && protectedGraph && matrix->bassIntegratedHeadroom;
    float preBassRawPeaks[AMR_MAX_CHANNEL_COUNT] = {0};
    if (useBass) {
        // Split mixing and output correction only when Bass Management is
        // installed. Every source row is mixed exactly once; SUB summation
        // precedes its own Timing, FIR, Loudness and final output trim.
        for (uint32_t output = 0; output < matrix->outputChannelCount; ++output) {
            float *destination = outputSamples[output];
            if (!destination) continue;
            const size_t row = (size_t)output * AMR_MAX_CHANNEL_COUNT;
            float gain[AMR_MAX_CHANNEL_COUNT], delta[AMR_MAX_CHANNEL_COUNT], targets[AMR_MAX_CHANNEL_COUNT];
            uint32_t active[AMR_MAX_CHANNEL_COUNT], count = 0;
            for (uint32_t input = 0; input < matrix->inputChannelCount; ++input) {
                gain[input] = matrix->currentGain[row+input];
                const float target = atomic_load_explicit(&matrix->targetGain[row+input], memory_order_relaxed);
                targets[input] = target;
                delta[input] = (target-gain[input])*inverseFrameCount;
                if (target != 0 || gain[input] != 0) active[count++] = input;
            }
            for (uint32_t frame = 0; frame < frameCount; ++frame) {
                float mixed = 0;
                for (uint32_t i = 0; i < count; ++i) {
                    uint32_t input = active[i];
                    if (inputSamples[input] && frame < inputFrameCounts[input])
                        mixed += inputSamples[input][frame*inputStrides[input]] * (gain[input]+delta[input]*(frame+1));
                }
                if (bassMeasurement) {
                    // No microphone monitoring or ordinary routing during
                    // verification. Inject only the target window pre-split.
                    mixed = 0;
                    const uint64_t position = (uint64_t)measurementBasePosition + frame;
                    if (position >= matrix->measurementPreRollFrameCount) {
                        const uint64_t e = position - matrix->measurementPreRollFrameCount;
                        if (output == matrix->measurementOutputChannel &&
                            e >= matrix->measurementTargetStartFrame && e < matrix->measurementTargetEndFrame)
                            mixed = matrix->measurementExcitation[e];
                    }
                }
                destination[frame*outputStrides[output]] = mixed;
                preBassRawPeaks[output] = fmaxf(preBassRawPeaks[output], fabsf(mixed));
            }
            memcpy(&matrix->currentGain[row], targets, matrix->inputChannelCount*sizeof(float));
        }
        if (integratedBass) {
            AMRBassProcessIntegrated(matrix->bass, outputSamples, outputStrides, frameCount);
        } else {
            AMRBassProcess(matrix->bass, outputSamples, outputStrides, frameCount);
        }
        if (bassMeasurement) {
            for (uint32_t output = 0; output < matrix->outputChannelCount; ++output) {
                const bool keep = (output == matrix->measurementOutputChannel && matrix->measurementBassComponent != 2)
                    || (output == matrix->measurementBassSubOutput && matrix->measurementBassComponent != 1);
                if (!keep && outputSamples[output]) {
                    for (uint32_t frame = 0; frame < frameCount; ++frame)
                        outputSamples[output][frame*outputStrides[output]] = 0;
                }
            }
        }
    }

    uint64_t clippedThisCycle = 0;
    for (uint32_t output = 0; output < matrix->outputChannelCount; ++output) {
        float *destination = outputSamples[output];
        if (destination == NULL) {
            continue;
        }
        float outputPeak = 0.0f;
        float rawOutputPeak = useBass ? preBassRawPeaks[output] : 0.0f;
        float correctedPreClipPeak = 0.0f;
        const bool floatLane = integratedBass && AMRMatrixUsesIntegratedBassHeadroom(matrix, output);
        const float sampleLimit = floatLane ? AMR_INTEGRATED_BASS_INTERNAL_LIMIT : 1.0f;
        double outputSumSquares = 0.0;
        const float calibrationTarget = calibrationEnabled && calibrationOutput == output
            ? calibrationAmplitude
            : 0.0f;
        const float calibrationAmplitudeStep = (calibrationTarget
            - matrix->calibrationCurrentAmplitude[output]) * inverseFrameCount;
        const float delayTarget = AMRBitsFloat(atomic_load_explicit(
            &matrix->outputDelaySamplesBits[output], memory_order_relaxed
        ));
        const float polarityTarget = atomic_load_explicit(
            &matrix->outputPolarityInverted[output], memory_order_relaxed
        ) != 0 ? -1.0f : 1.0f;
        const float polarityStep = (polarityTarget - matrix->outputCurrentPolarity[output])
            * inverseFrameCount;
        const bool allPassEnabled = atomic_load_explicit(
            &matrix->outputAllPassEnabled[output], memory_order_acquire
        ) != 0;
        const float allPassMixTarget = allPassEnabled ? 1.0f : 0.0f;
        const float allPassMixStep = (allPassMixTarget - matrix->outputCurrentAllPassMix[output])
            * inverseFrameCount;
        const float allPassCoefficientTarget = AMRBitsFloat(atomic_load_explicit(
            &matrix->outputAllPassCoefficientBits[output], memory_order_relaxed
        ));
        const float allPassCoefficientStep = (allPassCoefficientTarget
            - matrix->outputCurrentAllPassCoefficient[output]) * inverseFrameCount;
        float target[AMR_MAX_CHANNEL_COUNT];
        float step[AMR_MAX_CHANNEL_COUNT];
        uint32_t activeInputs[AMR_MAX_CHANNEL_COUNT];
        uint32_t activeInputCount = 0;
        const size_t rowBase = (size_t)output * AMR_MAX_CHANNEL_COUNT;
        for (uint32_t input = 0; input < matrix->inputChannelCount; ++input) {
            const size_t gainIndex = rowBase + input;
            target[input] = useBass ? matrix->currentGain[rowBase + input] : atomic_load_explicit(
                &matrix->targetGain[gainIndex],
                memory_order_relaxed
            );
            step[input] = (target[input] - matrix->currentGain[gainIndex])
                * inverseFrameCount;
            if (target[input] != 0.0f || matrix->currentGain[gainIndex] != 0.0f) {
                activeInputs[activeInputCount++] = input;
            }
        }

        for (uint32_t frame = 0; frame < frameCount; ++frame) {
            float mixed = useBass ? destination[frame * outputStrides[output]] : 0.0f;
            for (uint32_t active = 0; !useBass && active < activeInputCount; ++active) {
                const uint32_t input = activeInputs[active];
                const float *source = inputSamples[input];
                if (source == NULL || frame >= inputFrameCounts[input]) {
                    continue;
                }
                const float sample = source[frame * inputStrides[input]];
                const size_t gainIndex = rowBase + input;
                const float gain = matrix->currentGain[gainIndex]
                    + step[input] * (float)(frame + 1);
                mixed += sample * gain;
            }

            const float generatorGain = matrix->calibrationCurrentAmplitude[output]
                + calibrationAmplitudeStep * (float)(frame + 1);
            if (generatorGain != 0.0f) {
                mixed += sinf((float)matrix->calibrationPhase) * generatorGain;
                matrix->calibrationPhase += phaseStep;
                if (matrix->calibrationPhase >= 6.28318530717958647692) {
                    matrix->calibrationPhase -= 6.28318530717958647692;
                }
            }

            if (measurementEnabled) {
                const uint32_t measurementFrame = measurementBasePosition + frame;
                if (measurementFrame >= matrix->measurementPreRollFrameCount) {
                    const uint32_t excitationFrame = measurementFrame
                        - matrix->measurementPreRollFrameCount;
                    const uint32_t routedOutput = excitationFrame >= matrix->measurementTargetStartFrame
                        && excitationFrame < matrix->measurementTargetEndFrame
                        ? matrix->measurementOutputChannel : matrix->measurementReferenceOutputChannel;
                    const bool targetWindow = excitationFrame >= matrix->measurementTargetStartFrame
                        && excitationFrame < matrix->measurementTargetEndFrame;
                    if (excitationFrame < matrix->measurementExcitationFrameCount && output == routedOutput
                        && !(bassMeasurement && targetWindow)) {
                        mixed += matrix->measurementExcitation[excitationFrame];
                    }
                }
            }

            if (!useBass) rawOutputPeak = fmaxf(rawOutputPeak, fabsf(mixed));

            const float polarity = matrix->outputCurrentPolarity[output]
                + polarityStep * (float)(frame + 1);
            mixed *= polarity;

            if (matrix->outputDelayBuffer != NULL &&
                output < matrix->outputDelayChannelCapacity &&
                matrix->outputDelayBufferFrames > 1) {
                const uint32_t delayFrames = matrix->outputDelayBufferFrames;
                uint32_t writeIndex = matrix->outputDelayWriteIndex[output];
                float *delayLine = matrix->outputDelayBuffer + (size_t)output * delayFrames;
                delayLine[writeIndex] = mixed;
                const float oldDelay = matrix->outputCurrentDelaySamples[output];
                const uint32_t oldWhole = (uint32_t)floorf(oldDelay);
                const float oldFraction = oldDelay - (float)oldWhole;
                const uint32_t oldFirstIndex = (writeIndex + delayFrames - oldWhole) % delayFrames;
                const uint32_t oldSecondIndex = (oldFirstIndex + delayFrames - 1u) % delayFrames;
                const float oldTap = delayLine[oldFirstIndex] * (1.0f - oldFraction)
                    + delayLine[oldSecondIndex] * oldFraction;

                const uint32_t targetWhole = (uint32_t)floorf(delayTarget);
                const float targetFraction = delayTarget - (float)targetWhole;
                const uint32_t targetFirstIndex = (writeIndex + delayFrames - targetWhole) % delayFrames;
                const uint32_t targetSecondIndex = (targetFirstIndex + delayFrames - 1u) % delayFrames;
                const float targetTap = delayLine[targetFirstIndex] * (1.0f - targetFraction)
                    + delayLine[targetSecondIndex] * targetFraction;
                const float delayTransition = (float)(frame + 1) * inverseFrameCount;
                mixed = oldTap + (targetTap - oldTap) * delayTransition;
                matrix->outputDelayWriteIndex[output] = (writeIndex + 1u) % delayFrames;
            }

            const float coefficient = matrix->outputCurrentAllPassCoefficient[output]
                + allPassCoefficientStep * (float)(frame + 1);
            const float filtered = coefficient * mixed
                + matrix->outputAllPassInput1[output]
                - coefficient * matrix->outputAllPassOutput1[output];
            const bool invalidTiming = !isfinite(mixed) || !isfinite(filtered);
            matrix->outputAllPassInput1[output] = invalidTiming ? 0 : mixed;
            matrix->outputAllPassOutput1[output] = invalidTiming ? 0 : filtered;
            const float allPassMix = matrix->outputCurrentAllPassMix[output]
                + allPassMixStep * (float)(frame + 1);
            mixed += (filtered - mixed) * allPassMix;

            correctedPreClipPeak = fmaxf(correctedPreClipPeak, invalidTiming ? INFINITY : fabsf(mixed));

            if (!isfinite(mixed)) {
                mixed = 0;
                ++clippedThisCycle;
            } else if (mixed > sampleLimit) {
                mixed = sampleLimit;
                ++clippedThisCycle;
            } else if (mixed < -sampleLimit) {
                mixed = -sampleLimit;
                ++clippedThisCycle;
            }
            destination[frame * outputStrides[output]] = mixed;
            const float magnitude = fabsf(mixed);
            outputPeak = magnitude > outputPeak ? magnitude : outputPeak;
            outputSumSquares += (double)mixed * (double)mixed;
        }
        atomic_store_explicit(&matrix->outputPeakBits[output], AMRFloatBits(outputPeak), memory_order_relaxed);
        atomic_store_explicit(
            &matrix->outputRawPeakBits[output],
            AMRFloatBits(rawOutputPeak),
            memory_order_relaxed);
        atomic_store_explicit(
            &matrix->outputCorrectedPreClipPeakBits[output],
            AMRFloatBits(correctedPreClipPeak),
            memory_order_relaxed);
        atomic_store_explicit(
            &matrix->outputRMSBits[output],
            AMRFloatBits(sqrtf((float)(outputSumSquares * (double)inverseFrameCount))),
            memory_order_relaxed
        );
        matrix->calibrationCurrentAmplitude[output] = calibrationTarget;
        matrix->outputCurrentDelaySamples[output] = delayTarget;
        matrix->outputCurrentPolarity[output] = polarityTarget;
        matrix->outputCurrentAllPassMix[output] = allPassMixTarget;
        matrix->outputCurrentAllPassCoefficient[output] = allPassCoefficientTarget;
        memcpy(
            &matrix->currentGain[rowBase],
            target,
            (size_t)matrix->inputChannelCount * sizeof(float)
        );
    }

    for (uint32_t input = 0; input < matrix->inputChannelCount; ++input) {
        float peak = 0.0f;
        double sumSquares = 0.0;
        const float *source = inputSamples[input];
        if (source != NULL) {
            const uint32_t frames = inputFrameCounts[input] < frameCount
                ? inputFrameCounts[input]
                : frameCount;
            for (uint32_t frame = 0; frame < frames; ++frame) {
                const float magnitude = fabsf(source[frame * inputStrides[input]]);
                peak = magnitude > peak ? magnitude : peak;
                sumSquares += (double)source[frame * inputStrides[input]]
                    * (double)source[frame * inputStrides[input]];
            }
            atomic_store_explicit(
                &matrix->inputRMSBits[input],
                AMRFloatBits(frames > 0 ? sqrtf((float)(sumSquares / (double)frames)) : 0.0f),
                memory_order_relaxed
            );
        } else {
            atomic_store_explicit(&matrix->inputRMSBits[input], AMRFloatBits(0.0f), memory_order_relaxed);
        }
        atomic_store_explicit(&matrix->inputPeakBits[input], AMRFloatBits(peak), memory_order_relaxed);
    }

    if (measurementEnabled) {
        const float *captureSource = inputSamples[0];
        const uint32_t sourceFrames = inputFrameCounts[0] < frameCount
            ? inputFrameCounts[0]
            : frameCount;
        for (uint32_t frame = 0; frame < frameCount; ++frame) {
            const uint32_t captureIndex = measurementBasePosition + frame;
            if (captureIndex >= matrix->measurementCaptureFrameCount) {
                break;
            }
            matrix->measurementCapture[captureIndex] = captureSource != NULL && frame < sourceFrames
                ? captureSource[frame * inputStrides[0]]
                : 0.0f;
        }
        const uint64_t nextPosition = (uint64_t)measurementBasePosition + frameCount;
        matrix->measurementPosition = nextPosition < matrix->measurementCaptureFrameCount
            ? (uint32_t)nextPosition
            : matrix->measurementCaptureFrameCount;
        if (matrix->measurementPosition >= matrix->measurementCaptureFrameCount) {
            atomic_store_explicit(&matrix->measurementEnabled, 0, memory_order_release);
            atomic_store_explicit(&matrix->measurementComplete, 1, memory_order_release);
        }
    }

    atomic_fetch_add_explicit(&matrix->renderCount, 1, memory_order_relaxed);
    if (clippedThisCycle > 0) {
        atomic_fetch_add_explicit(&matrix->clippedSampleCount, clippedThisCycle, memory_order_relaxed);
    }
    return integratedBass;
}

OSStatus AMRMatrixIOProc(AudioObjectID inDevice,
                         const AudioTimeStamp *inNow,
                         const AudioBufferList *inInputData,
                         const AudioTimeStamp *inInputTime,
                         AudioBufferList *outOutputData,
                         const AudioTimeStamp *inOutputTime,
                         void *inClientData) {
    (void)inDevice;
    (void)inNow;
    (void)inInputTime;
    (void)inOutputTime;
    AMRRender((AMRMatrixDSP *)inClientData, inInputData, outOutputData, false);
    return noErr;
}

// MARK: - Independent AUHAL endpoints and engine-clock bridging

#define AMR_MAX_ENDPOINTS 64
#define AMR_RING_CAPACITY 32768u
#define AMR_SHADOW_PROBE_MAX_CALLBACKS 8192u
#define AMR_SHADOW_PROBE_TAPS 32768u
#define AMR_SHADOW_PROBE_PARTITION 256u

typedef struct AMRPlanarRing {
    uint32_t channels;
    uint32_t capacity;
    float *samples;
    _Atomic(uint64_t) readFrame;
    _Atomic(uint64_t) writeFrame;
} AMRPlanarRing;

struct AMRInputBridge {
    struct AMRDeviceGraph *graph;
    AudioUnit unit;
    AudioUnit converter;
    uint32_t physicalChannels;
    uint32_t logicalStart;
    uint32_t logicalChannels;
    AudioBufferList *renderData;
    AudioBufferList *convertedData;
    AMRPlanarRing ring;
    bool primed;
    _Atomic(uint64_t) callbackCount;
    _Atomic(uint64_t) capturedFrameCount;
    _Atomic(uint64_t) nonSilentCallbackCount;
    _Atomic(uint64_t) droppedFrameCount;
    _Atomic(uint64_t) underrunCount;
    _Atomic(int32_t) lastRenderStatus;
    _Atomic(int32_t) lastConverterStatus;
    _Atomic(uint32_t) capturedPeakBits;
    _Atomic(uint32_t) capturedHeldPeakBits;
    _Atomic(uint32_t) enginePeakBits;
    _Atomic(uint32_t) engineHeldPeakBits;
    _Atomic(uint64_t) capturedOverRangeCount;
    _Atomic(uint64_t) capturedNonFiniteCount;
    _Atomic(uint64_t) engineOverRangeCount;
    _Atomic(uint64_t) engineNonFiniteCount;
};

struct AMROutputBridge {
    struct AMRDeviceGraph *graph;
    AudioUnit unit;
    uint32_t physicalChannels;
    uint32_t logicalStart;
    uint32_t logicalChannels;
    bool primary;
    bool primed;
    AMRPlanarRing ring;
};

struct AMRDeviceGraph {
    AMRMatrixDSP *matrix;
    uint32_t maximumFrames;
    uint32_t logicalInputChannels;
    uint32_t logicalOutputChannels;
    uint32_t inputCount;
    uint32_t outputCount;
    AMRInputBridge *inputs[AMR_MAX_ENDPOINTS];
    AMROutputBridge *outputs[AMR_MAX_ENDPOINTS];
    AudioBufferList *inputScratch;
    AudioBufferList *outputScratch;
    float *incidentInputSamples;
    _Atomic(AMRProgramRecorder *) programRecorder;
    _Atomic(uint32_t) programRecorderReaders;
    AMRProgramRecorder *retiringProgramRecorder;
    float *incidentOutputSamples;
    uint32_t incidentCapacityFrames;
    double incidentSampleRate;
    _Atomic(uint32_t) incidentState;
    _Atomic(uint32_t) incidentInputChannel;
    _Atomic(uint32_t) incidentOutputChannel;
    _Atomic(uint64_t) incidentTotalFrames;
    _Atomic(bool) incidentOutputCapturedFromHardwareBuffer;
    double outputSampleRate;
    mach_timebase_info_data_t timebase;
    _Atomic(uint64_t) outputCallbackCount;
    _Atomic(uint64_t) outputRenderedFrameCount;
    _Atomic(uint64_t) outputDeadlineMissCount;
    _Atomic(uint64_t) outputLastCallbackNanoseconds;
    _Atomic(uint64_t) outputPeakCallbackNanoseconds;
    _Atomic(uint64_t) outputTotalCallbackNanoseconds;
    _Atomic(uint64_t) outputLastDeadlineUtilizationPPM;
    _Atomic(uint64_t) outputPeakDeadlineUtilizationPPM;
    _Atomic(uint64_t) outputProcessorOverloadCount;
    _Atomic(uint64_t) outputPreviousCallbackStartHostTime;
    _Atomic(uint64_t) outputLastCallbackIntervalNanoseconds;
    _Atomic(uint64_t) outputLastCallbackIntervalDeviationNanoseconds;
    _Atomic(uint64_t) outputPeakCallbackIntervalDeviationNanoseconds;
    _Atomic(uint64_t) outputLastInputStageNanoseconds;
    _Atomic(uint64_t) outputPeakInputStageNanoseconds;
    _Atomic(uint64_t) outputLastMatrixStageNanoseconds;
    _Atomic(uint64_t) outputPeakMatrixStageNanoseconds;
    _Atomic(uint64_t) outputLastFIRStageNanoseconds;
    _Atomic(uint64_t) outputPeakFIRStageNanoseconds;
    _Atomic(uint64_t) outputLastPrimaryCopyStageNanoseconds;
    _Atomic(uint64_t) outputPeakPrimaryCopyStageNanoseconds;
    _Atomic(uint64_t) outputLastShadowStageNanoseconds;
    _Atomic(uint64_t) outputPeakShadowStageNanoseconds;
    _Atomic(uint64_t) outputLastSecondaryStageNanoseconds;
    _Atomic(uint64_t) outputPeakSecondaryStageNanoseconds;
    _Atomic(uint64_t) outputDeadlineMissEventSequence;
    struct {
        _Atomic(uint64_t) sequence;
        _Atomic(uint64_t) callbackIndex;
        _Atomic(uint64_t) callbackStartHostTime;
        _Atomic(uint64_t) callbackNanoseconds;
        _Atomic(uint64_t) deadlineNanoseconds;
        _Atomic(uint64_t) utilizationPPM;
        _Atomic(uint64_t) inputStageNanoseconds;
        _Atomic(uint64_t) matrixStageNanoseconds;
        _Atomic(uint64_t) firStageNanoseconds;
        _Atomic(uint64_t) primaryCopyStageNanoseconds;
        _Atomic(uint64_t) shadowStageNanoseconds;
        _Atomic(uint64_t) secondaryStageNanoseconds;
    } outputDeadlineMissEvents[AMR_MAX_DEADLINE_MISS_EVENTS];
    _Atomic(uint32_t) outputLastFrameCount;
    AMRPartitionedFIR *shadowProbeFIR;
    float *shadowProbeInput;
    float *shadowProbeOutput;
    uint64_t *shadowProbeDurations;
    uint64_t *shadowProbeFullCallbackDurations;
    _Atomic(uint32_t) shadowProbeState;
    _Atomic(uint32_t) shadowProbeCompletedCallbackCount;
    _Atomic(uint64_t) shadowProbeDeadlineMissCount;
    _Atomic(uint64_t) shadowProbeNonFiniteSampleCount;
    _Atomic(uint64_t) shadowProbeFrameCapacityExceededCount;
    uint32_t shadowProbeTargetCallbackCount;
    AMRFIRComplexMACBackend shadowProbeBackend;
    _Atomic(uint32_t) shadowProbeFirstFrameCount;
    _Atomic(uint32_t) shadowProbeLastFrameCount;
    uint32_t firQualifiedCallbackFrames;
    AMRLoudnessDSP *loudness;
    AMRFIRBank *playbackFIRBanks[2];
    uint32_t playbackFIRLaneCount;
    uint32_t *playbackFIRLogicalOutputIndices;
    const float **playbackFIRInputPointers;
    float **playbackFIROutputPointers[2];
    float *playbackFIRInputStorage;
    float *playbackFIROutputStorage[2];
    uint64_t playbackFIRObservedOverloadCount[2];
    uint64_t playbackFIRObservedNonFiniteCount[2];
    uint64_t playbackFIRObservedProtectionFallbackCount[2];
    _Atomic(uint64_t) playbackFIRAutomaticDryFallbackCount;
    _Atomic(uint32_t) playbackFIRHotSwapState;
    _Atomic(uint32_t) playbackFIRActiveSlot;
    _Atomic(uint32_t) playbackFIRBankBMixBits;
    _Atomic(bool) playbackFIRCancelRequested;
    _Atomic(bool) playbackFIRRetiredAvailable;
    _Atomic(bool) playbackFIRRollbackEligible;
    _Atomic(uint64_t) playbackFIRHotSwapGeneration;
    _Atomic(uint64_t) playbackFIRCompletedSwapCount;
    _Atomic(uint64_t) playbackFIRCanceledSwapCount;
    _Atomic(uint64_t) playbackFIRFailedSwapCount;
    uint32_t playbackFIRCandidateSlot;
    _Atomic(uint32_t) playbackFIRWarmupFramesRemaining;
    _Atomic(uint32_t) playbackFIRCrossfadeFramesRemaining;
    uint32_t playbackFIRRequestedCrossfadeFrames;
    float playbackFIRBankBMix;
    float playbackFIRCrossfadeStep;
    _Atomic(bool) playbackFIRRollbackTransaction;
    _Atomic(uint64_t) *outputTrimCommands;
    uint64_t *outputTrimPendingCommands;
    uint64_t *outputTrimObservedCommands;
    _Atomic(uint64_t) outputTrimSnapshotSequence;
    uint64_t outputTrimObservedSnapshotSequence;
    _Atomic(bool) outputTrimCanPrime;
    float *outputTrimCurrentGains;
    _Atomic(uint32_t) *outputTrimCurrentBits;
    _Atomic(uint32_t) *outputPostTrimPeakBits;
    _Atomic(uint32_t) *outputPostTrimHeldPeakBits;
    _Atomic(uint32_t) *flowRawMatrixPeakBits;
    _Atomic(uint32_t) *flowCorrectedMatrixPeakBits;
    _Atomic(uint32_t) *flowPostFIRPeakBits;
    _Atomic(uint32_t) *flowRawMatrixHeldPeakBits;
    _Atomic(uint32_t) *flowCorrectedMatrixHeldPeakBits;
    _Atomic(uint32_t) *flowPostFIRHeldPeakBits;
    _Atomic(uint64_t) *flowMatrixOverRangeCount;
    _Atomic(uint64_t) *flowTimingOverRangeCount;
    _Atomic(uint64_t) *flowFIRBypassMismatchCount;
    _Atomic(uint64_t) *flowTrimViolationCount;
    _Atomic(uint64_t) *flowHardwareCopyMismatchCount;
    _Atomic(uint64_t) *flowHardwareOverRangeCount;
    _Atomic(uint64_t) *flowHardwareNonFiniteCount;
    _Atomic(uint64_t) *flowOutputUnderrunCount;
    _Atomic(uint64_t) *flowOutputDroppedFrameCount;
    _Atomic(uint32_t) *flowHardwareBufferPeakBits;
    _Atomic(uint32_t) *flowHardwareBufferHeldPeakBits;
    float *outputTrimSteps;
    uint32_t *outputTrimFramesRemaining;
    struct AMRLFEProtection *lfeProtection;
};

struct AMRLFEProtection {
    float envelope;
    uint32_t previousMode;
    _Atomic(uint64_t) limitedSamples;
    _Atomic(uint64_t) gatedBlocks;
    _Atomic(uint32_t) reductionBits;
    _Atomic(uint32_t) mode;
};

static uint64_t AMROutputTrimCommand(float linearGain, uint32_t rampFrames) {
    return ((uint64_t)AMRFloatBits(linearGain) << 32) | (uint64_t)rampFrames;
}

static float AMROutputTrimCommandGain(uint64_t command) {
    return AMRBitsFloat((uint32_t)(command >> 32));
}

static uint32_t AMROutputTrimCommandFrames(uint64_t command) {
    return (uint32_t)command & 0x3fffffffu;
}

static uint32_t AMROutputTrimCommandMode(uint64_t command) {
    return ((uint32_t)command) >> 30;
}

static void AMRDeviceGraphUpdateAtomicPeak(_Atomic(uint32_t) *peakBits,
                                            float peak) {
    if (isnan(peak) || signbit(peak)) { return; }
    const uint32_t candidateBits = AMRFloatBits(peak);
    uint32_t observedBits = atomic_load_explicit(peakBits, memory_order_relaxed);
    while (candidateBits > observedBits &&
           !atomic_compare_exchange_weak_explicit(
               peakBits,
               &observedBits,
               candidateBits,
               memory_order_relaxed,
               memory_order_relaxed)) {}
}

static void AMRDeviceGraphRecordIncidentCapture(
    AMRDeviceGraph *graph,
    const AMROutputBridge *primaryOutput,
    const AudioBufferList *hardwareOutput,
    uint32_t frameCount) {
    if (graph == NULL || frameCount == 0 || graph->incidentCapacityFrames == 0 ||
        graph->incidentInputSamples == NULL || graph->incidentOutputSamples == NULL) {
        return;
    }
    const uint32_t state = atomic_load_explicit(&graph->incidentState, memory_order_acquire);
    if (state != AMRIncidentCaptureStateRecording &&
        state != AMRIncidentCaptureStateFreezeRequested) {
        return;
    }
    const uint32_t inputChannel = atomic_load_explicit(
        &graph->incidentInputChannel, memory_order_relaxed);
    const uint32_t outputChannel = atomic_load_explicit(
        &graph->incidentOutputChannel, memory_order_relaxed);
    if (inputChannel >= graph->inputScratch->mNumberBuffers ||
        outputChannel >= graph->outputScratch->mNumberBuffers) {
        atomic_store_explicit(
            &graph->incidentState, AMRIncidentCaptureStateFrozen, memory_order_release);
        return;
    }
    const float *input = (const float *)graph->inputScratch->mBuffers[inputChannel].mData;
    const float *output = NULL;
    bool capturedFromHardwareBuffer = false;
    if (primaryOutput != NULL && hardwareOutput != NULL &&
        outputChannel >= primaryOutput->logicalStart &&
        outputChannel < primaryOutput->logicalStart + primaryOutput->logicalChannels) {
        const uint32_t localChannel = outputChannel - primaryOutput->logicalStart;
        if (localChannel < hardwareOutput->mNumberBuffers) {
            const AudioBuffer *buffer = &hardwareOutput->mBuffers[localChannel];
            if (buffer->mData != NULL && buffer->mNumberChannels == 1 &&
                buffer->mDataByteSize >= frameCount * (uint32_t)sizeof(float)) {
                output = (const float *)buffer->mData;
                capturedFromHardwareBuffer = true;
            }
        }
    }
    if (output == NULL) {
        output = (const float *)graph->outputScratch->mBuffers[outputChannel].mData;
    }
    if (input == NULL || output == NULL) {
        atomic_store_explicit(
            &graph->incidentState, AMRIncidentCaptureStateFrozen, memory_order_release);
        return;
    }
    uint64_t total = atomic_load_explicit(
        &graph->incidentTotalFrames, memory_order_relaxed);
    uint32_t index = (uint32_t)(total % graph->incidentCapacityFrames);
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        graph->incidentInputSamples[index] = input[frame];
        graph->incidentOutputSamples[index] = output[frame];
        ++index;
        if (index == graph->incidentCapacityFrames) { index = 0; }
    }
    total += frameCount;
    atomic_store_explicit(&graph->incidentTotalFrames, total, memory_order_release);
    atomic_store_explicit(
        &graph->incidentOutputCapturedFromHardwareBuffer,
        capturedFromHardwareBuffer,
        memory_order_relaxed);
    if (state == AMRIncidentCaptureStateFreezeRequested ||
        atomic_load_explicit(&graph->incidentState, memory_order_relaxed)
            == AMRIncidentCaptureStateFreezeRequested) {
        atomic_store_explicit(
            &graph->incidentState, AMRIncidentCaptureStateFrozen, memory_order_release);
    }
}

static void AMRDeviceGraphRecordMatrixFlow(AMRDeviceGraph *graph, bool integratedBass) {
    if (graph == NULL) { return; }
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        const float rawPeak = AMRMatrixGetRawOutputPeak(graph->matrix, channel);
        const float correctedPeak = AMRMatrixGetCorrectedPreClipOutputPeak(
            graph->matrix, channel);
        AMRDeviceGraphUpdateAtomicPeak(&graph->flowRawMatrixPeakBits[channel], rawPeak);
        AMRDeviceGraphUpdateAtomicPeak(&graph->flowCorrectedMatrixPeakBits[channel], correctedPeak);
        AMRDeviceGraphUpdateAtomicPeak(&graph->flowRawMatrixHeldPeakBits[channel], rawPeak);
        AMRDeviceGraphUpdateAtomicPeak(&graph->flowCorrectedMatrixHeldPeakBits[channel], correctedPeak);
        if (rawPeak > 1.0f) {
            atomic_fetch_add_explicit(
                &graph->flowMatrixOverRangeCount[channel], 1, memory_order_relaxed);
        }
        const float limit = integratedBass && AMRMatrixUsesIntegratedBassHeadroom(graph->matrix, channel)
            ? AMR_INTEGRATED_BASS_INTERNAL_LIMIT : 1.0f;
        if (correctedPeak > limit) {
            atomic_fetch_add_explicit(
                &graph->flowTimingOverRangeCount[channel], 1, memory_order_relaxed);
        }
    }
}

static void AMRDeviceGraphPrepareShadowProbe(AMRDeviceGraph *graph) {
    if (graph == NULL) { return; }
    atomic_init(&graph->shadowProbeState, AMRShadowProbeStateUnavailable);
    atomic_init(&graph->shadowProbeCompletedCallbackCount, 0);
    atomic_init(&graph->shadowProbeDeadlineMissCount, 0);
    atomic_init(&graph->shadowProbeNonFiniteSampleCount, 0);
    atomic_init(&graph->shadowProbeFrameCapacityExceededCount, 0);
    atomic_init(&graph->shadowProbeFirstFrameCount, 0);
    atomic_init(&graph->shadowProbeLastFrameCount, 0);
    if (!atomic_is_lock_free(&graph->shadowProbeState) ||
        !atomic_is_lock_free(&graph->shadowProbeCompletedCallbackCount) ||
        !atomic_is_lock_free(&graph->shadowProbeDeadlineMissCount) ||
        !atomic_is_lock_free(&graph->shadowProbeFirstFrameCount) ||
        !atomic_is_lock_free(&graph->shadowProbeLastFrameCount)) {
        return;
    }
    graph->shadowProbeFIR = AMRPartitionedFIRCreate(
        AMR_SHADOW_PROBE_TAPS, AMR_SHADOW_PROBE_PARTITION);
    graph->shadowProbeInput = (float *)calloc(graph->maximumFrames, sizeof(float));
    graph->shadowProbeOutput = (float *)calloc(graph->maximumFrames, sizeof(float));
    graph->shadowProbeDurations = (uint64_t *)calloc(
        AMR_SHADOW_PROBE_MAX_CALLBACKS, sizeof(uint64_t));
    graph->shadowProbeFullCallbackDurations = (uint64_t *)calloc(
        AMR_SHADOW_PROBE_MAX_CALLBACKS, sizeof(uint64_t));
    float *coefficients = (float *)calloc(AMR_SHADOW_PROBE_TAPS, sizeof(float));
    if (graph->shadowProbeFIR == NULL || graph->shadowProbeInput == NULL ||
        graph->shadowProbeOutput == NULL || graph->shadowProbeDurations == NULL ||
        graph->shadowProbeFullCallbackDurations == NULL || coefficients == NULL) {
        free(coefficients);
        return;
    }
    double sum = 0.0;
    const double center = ((double)AMR_SHADOW_PROBE_TAPS - 1.0) * 0.5;
    for (uint32_t index = 0; index < AMR_SHADOW_PROBE_TAPS; ++index) {
        const double distance = (double)index - center;
        const double sinc = fabs(distance) < 1.0e-12
            ? 0.16 : sin(0.16 * AMR_PI * distance) / (AMR_PI * distance);
        const double window = 0.54 - 0.46 * cos(
            2.0 * AMR_PI * (double)index / (double)(AMR_SHADOW_PROBE_TAPS - 1));
        coefficients[index] = (float)(sinc * window);
        sum += coefficients[index];
    }
    if (fabs(sum) > 1.0e-12) {
        for (uint32_t index = 0; index < AMR_SHADOW_PROBE_TAPS; ++index) {
            coefficients[index] /= (float)sum;
        }
    }
    for (uint32_t frame = 0; frame < graph->maximumFrames; ++frame) {
        graph->shadowProbeInput[frame] = sinf((float)frame * 0.017f) * 0.2f
            + cosf((float)frame * 0.071f) * 0.08f;
    }
    const bool configured = AMRPartitionedFIRConfigure(
        graph->shadowProbeFIR, coefficients, AMR_SHADOW_PROBE_TAPS);
    free(coefficients);
    if (configured) {
        atomic_store_explicit(
            &graph->shadowProbeState, AMRShadowProbeStateIdle, memory_order_release);
    }
}

static AudioBufferList *AMRPlanarBufferListCreate(uint32_t channels,
                                                   uint32_t maximumFrames) {
    if (channels == 0 || maximumFrames == 0) {
        return NULL;
    }
    const size_t listSize = offsetof(AudioBufferList, mBuffers)
        + sizeof(AudioBuffer) * (size_t)channels;
    AudioBufferList *list = (AudioBufferList *)calloc(1, listSize);
    if (list == NULL) {
        return NULL;
    }
    list->mNumberBuffers = channels;
    for (uint32_t channel = 0; channel < channels; ++channel) {
        list->mBuffers[channel].mNumberChannels = 1;
        list->mBuffers[channel].mDataByteSize = maximumFrames * (uint32_t)sizeof(float);
        list->mBuffers[channel].mData = calloc(maximumFrames, sizeof(float));
        if (list->mBuffers[channel].mData == NULL) {
            for (uint32_t previous = 0; previous < channel; ++previous) {
                free(list->mBuffers[previous].mData);
            }
            free(list);
            return NULL;
        }
    }
    return list;
}

static void AMRPlanarBufferListDestroy(AudioBufferList *list) {
    if (list == NULL) {
        return;
    }
    for (uint32_t channel = 0; channel < list->mNumberBuffers; ++channel) {
        free(list->mBuffers[channel].mData);
    }
    free(list);
}

static bool AMRPlanarRingInitialize(AMRPlanarRing *ring, uint32_t channels) {
    if (ring == NULL || channels == 0 || channels > AMR_MAX_CHANNEL_COUNT) {
        return false;
    }
    ring->channels = channels;
    ring->capacity = AMR_RING_CAPACITY;
    ring->samples = (float *)calloc((size_t)channels * ring->capacity, sizeof(float));
    if (ring->samples == NULL) {
        return false;
    }
    atomic_init(&ring->readFrame, 0);
    atomic_init(&ring->writeFrame, 0);
    return atomic_is_lock_free(&ring->readFrame)
        && atomic_is_lock_free(&ring->writeFrame);
}

static void AMRPlanarRingDestroy(AMRPlanarRing *ring) {
    if (ring == NULL) {
        return;
    }
    free(ring->samples);
    memset(ring, 0, sizeof(*ring));
}

static bool AMRPlanarRingWriteFromABL(AMRPlanarRing *ring,
                                      const AudioBufferList *source,
                                      uint32_t frames) {
    if (ring == NULL || source == NULL || frames == 0 || frames > ring->capacity) {
        return false;
    }
    uint32_t availableChannels = 0;
    for (uint32_t bufferIndex = 0; bufferIndex < source->mNumberBuffers; ++bufferIndex) {
        availableChannels += source->mBuffers[bufferIndex].mNumberChannels;
    }
    if (availableChannels < ring->channels) {
        return false;
    }
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_relaxed);
    const uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_acquire);
    if (write - read + frames > ring->capacity) {
        return false;
    }
    uint32_t logicalChannel = 0;
    for (uint32_t bufferIndex = 0;
         bufferIndex < source->mNumberBuffers && logicalChannel < ring->channels;
         ++bufferIndex) {
        const AudioBuffer *buffer = &source->mBuffers[bufferIndex];
        if (buffer->mData == NULL || buffer->mNumberChannels == 0) {
            return false;
        }
        const float *input = (const float *)buffer->mData;
        for (uint32_t channelInBuffer = 0;
             channelInBuffer < buffer->mNumberChannels && logicalChannel < ring->channels;
             ++channelInBuffer, ++logicalChannel) {
            float *plane = ring->samples + (size_t)logicalChannel * ring->capacity;
            for (uint32_t frame = 0; frame < frames; ++frame) {
                plane[(uint32_t)(write + frame) & (ring->capacity - 1)] =
                    input[(size_t)frame * buffer->mNumberChannels + channelInBuffer];
            }
        }
    }
    atomic_store_explicit(&ring->writeFrame, write + frames, memory_order_release);
    return true;
}

static bool AMRABLContainsSignal(const AudioBufferList *source,
                                 uint32_t frames) {
    if (source == NULL || frames == 0) {
        return false;
    }
    for (uint32_t bufferIndex = 0; bufferIndex < source->mNumberBuffers; ++bufferIndex) {
        const AudioBuffer *buffer = &source->mBuffers[bufferIndex];
        if (buffer->mData == NULL || buffer->mNumberChannels == 0) {
            continue;
        }
        const float *samples = (const float *)buffer->mData;
        const size_t sampleCount = (size_t)frames * buffer->mNumberChannels;
        for (size_t sample = 0; sample < sampleCount; ++sample) {
            if (fabsf(samples[sample]) > 0.000001f) {
                return true;
            }
        }
    }
    return false;
}

static void AMRInputBridgeRecordPeak(AMRInputBridge *input,
                                     const AudioBufferList *source,
                                     uint32_t firstBuffer,
                                     uint32_t bufferCount,
                                     uint32_t frames,
                                     bool captured) {
    if (input == NULL || source == NULL || frames == 0 ||
        firstBuffer >= source->mNumberBuffers) {
        return;
    }
    const uint32_t endBuffer = firstBuffer + bufferCount < source->mNumberBuffers
        ? firstBuffer + bufferCount
        : source->mNumberBuffers;
    float peak = 0.0f;
    uint64_t overRangeCount = 0;
    uint64_t nonFiniteCount = 0;
    for (uint32_t bufferIndex = firstBuffer; bufferIndex < endBuffer; ++bufferIndex) {
        const AudioBuffer *buffer = &source->mBuffers[bufferIndex];
        if (buffer->mData == NULL || buffer->mNumberChannels == 0) { continue; }
        const float *samples = (const float *)buffer->mData;
        const size_t sampleCount = (size_t)frames * buffer->mNumberChannels;
        for (size_t sample = 0; sample < sampleCount; ++sample) {
            if (!isfinite(samples[sample])) {
                ++nonFiniteCount;
                continue;
            }
            const float magnitude = fabsf(samples[sample]);
            peak = fmaxf(peak, magnitude);
            overRangeCount += magnitude > 1.0f ? 1u : 0u;
        }
    }
    _Atomic(uint32_t) *peakBits = captured ? &input->capturedPeakBits : &input->enginePeakBits;
    _Atomic(uint32_t) *heldPeakBits = captured
        ? &input->capturedHeldPeakBits : &input->engineHeldPeakBits;
    _Atomic(uint64_t) *overRange = captured
        ? &input->capturedOverRangeCount : &input->engineOverRangeCount;
    _Atomic(uint64_t) *nonFinite = captured
        ? &input->capturedNonFiniteCount : &input->engineNonFiniteCount;
    AMRDeviceGraphUpdateAtomicPeak(peakBits, peak);
    AMRDeviceGraphUpdateAtomicPeak(heldPeakBits, peak);
    if (overRangeCount > 0) {
        atomic_fetch_add_explicit(overRange, overRangeCount, memory_order_relaxed);
    }
    if (nonFiniteCount > 0) {
        atomic_fetch_add_explicit(nonFinite, nonFiniteCount, memory_order_relaxed);
    }
}

static bool AMRPlanarRingWriteFromScratch(AMRPlanarRing *ring,
                                          const AudioBufferList *source,
                                          uint32_t logicalStart,
                                          uint32_t frames) {
    if (ring == NULL || source == NULL || logicalStart + ring->channels > source->mNumberBuffers ||
        frames == 0 || frames > ring->capacity) {
        return false;
    }
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_relaxed);
    const uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_acquire);
    if (write - read + frames > ring->capacity) {
        return false;
    }
    for (uint32_t channel = 0; channel < ring->channels; ++channel) {
        const float *input = (const float *)source->mBuffers[logicalStart + channel].mData;
        float *plane = ring->samples + (size_t)channel * ring->capacity;
        for (uint32_t frame = 0; frame < frames; ++frame) {
            plane[(uint32_t)(write + frame) & (ring->capacity - 1)] = input[frame];
        }
    }
    atomic_store_explicit(&ring->writeFrame, write + frames, memory_order_release);
    return true;
}

static void AMRPlanarRingReadToScratch(AMRPlanarRing *ring,
                                       AudioBufferList *destination,
                                       uint32_t logicalStart,
                                       uint32_t frames) {
    if (ring == NULL || destination == NULL ||
        logicalStart + ring->channels > destination->mNumberBuffers) {
        return;
    }
    const uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_relaxed);
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_acquire);
    const uint32_t available = (uint32_t)((write - read) < frames ? (write - read) : frames);
    for (uint32_t channel = 0; channel < ring->channels; ++channel) {
        float *output = (float *)destination->mBuffers[logicalStart + channel].mData;
        const float *plane = ring->samples + (size_t)channel * ring->capacity;
        if (output == NULL) {
            continue;
        }
        for (uint32_t frame = 0; frame < available; ++frame) {
            output[frame] = plane[(uint32_t)(read + frame) & (ring->capacity - 1)];
        }
    }
    atomic_store_explicit(&ring->readFrame, read + available, memory_order_release);
}

static uint64_t AMRPlanarRingAvailable(const AMRPlanarRing *ring) {
    if (ring == NULL) {
        return 0;
    }
    const uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_acquire);
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_acquire);
    return write - read;
}

static void AMRZeroABL(AudioBufferList *list) {
    if (list == NULL) {
        return;
    }
    for (uint32_t index = 0; index < list->mNumberBuffers; ++index) {
        AudioBuffer *buffer = &list->mBuffers[index];
        if (buffer->mData != NULL && buffer->mDataByteSize > 0) {
            memset(buffer->mData, 0, buffer->mDataByteSize);
        }
    }
}

AMRDeviceGraph *AMRDeviceGraphCreate(AMRMatrixDSP *matrix,
                                     uint32_t inputChannelCount,
                                     uint32_t outputChannelCount,
                                     uint32_t maximumFrames) {
    if (matrix == NULL || maximumFrames == 0 || inputChannelCount == 0 ||
        outputChannelCount == 0 || inputChannelCount > AMR_MAX_CHANNEL_COUNT ||
        outputChannelCount > AMR_MAX_CHANNEL_COUNT) {
        return NULL;
    }
    AMRDeviceGraph *graph = (AMRDeviceGraph *)calloc(1, sizeof(AMRDeviceGraph));
    if (graph == NULL) {
        return NULL;
    }
    graph->matrix = matrix;
    graph->maximumFrames = maximumFrames;
    graph->logicalInputChannels = inputChannelCount;
    graph->logicalOutputChannels = outputChannelCount;
    atomic_init(&graph->outputCallbackCount, 0);
    atomic_init(&graph->outputRenderedFrameCount, 0);
    atomic_init(&graph->outputDeadlineMissCount, 0);
    atomic_init(&graph->outputLastCallbackNanoseconds, 0);
    atomic_init(&graph->outputPeakCallbackNanoseconds, 0);
    atomic_init(&graph->outputTotalCallbackNanoseconds, 0);
    atomic_init(&graph->outputLastDeadlineUtilizationPPM, 0);
    atomic_init(&graph->outputPeakDeadlineUtilizationPPM, 0);
    atomic_init(&graph->outputProcessorOverloadCount, 0);
    atomic_init(&graph->outputPreviousCallbackStartHostTime, 0);
    atomic_init(&graph->outputLastCallbackIntervalNanoseconds, 0);
    atomic_init(&graph->outputLastCallbackIntervalDeviationNanoseconds, 0);
    atomic_init(&graph->outputPeakCallbackIntervalDeviationNanoseconds, 0);
    atomic_init(&graph->outputLastInputStageNanoseconds, 0);
    atomic_init(&graph->outputPeakInputStageNanoseconds, 0);
    atomic_init(&graph->outputLastMatrixStageNanoseconds, 0);
    atomic_init(&graph->outputPeakMatrixStageNanoseconds, 0);
    atomic_init(&graph->outputLastFIRStageNanoseconds, 0);
    atomic_init(&graph->outputPeakFIRStageNanoseconds, 0);
    atomic_init(&graph->outputLastPrimaryCopyStageNanoseconds, 0);
    atomic_init(&graph->outputPeakPrimaryCopyStageNanoseconds, 0);
    atomic_init(&graph->outputLastShadowStageNanoseconds, 0);
    atomic_init(&graph->outputPeakShadowStageNanoseconds, 0);
    atomic_init(&graph->outputLastSecondaryStageNanoseconds, 0);
    atomic_init(&graph->outputPeakSecondaryStageNanoseconds, 0);
    atomic_init(&graph->outputDeadlineMissEventSequence, 0);
    for (uint32_t index = 0; index < AMR_MAX_DEADLINE_MISS_EVENTS; ++index) {
        atomic_init(&graph->outputDeadlineMissEvents[index].sequence, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].callbackIndex, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].callbackStartHostTime, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].callbackNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].deadlineNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].utilizationPPM, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].inputStageNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].matrixStageNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].firStageNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].primaryCopyStageNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].shadowStageNanoseconds, 0);
        atomic_init(&graph->outputDeadlineMissEvents[index].secondaryStageNanoseconds, 0);
    }
    atomic_init(&graph->outputLastFrameCount, 0);
    atomic_init(&graph->playbackFIRAutomaticDryFallbackCount, 0);
    atomic_init(&graph->playbackFIRHotSwapState, AMRPlaybackFIRHotSwapStateUnavailable);
    atomic_init(&graph->playbackFIRActiveSlot, 0);
    atomic_init(&graph->playbackFIRBankBMixBits, AMRFloatBits(0.0f));
    atomic_init(&graph->playbackFIRCancelRequested, false);
    atomic_init(&graph->playbackFIRRetiredAvailable, false);
    atomic_init(&graph->playbackFIRRollbackEligible, false);
    atomic_init(&graph->playbackFIRHotSwapGeneration, 0);
    atomic_init(&graph->playbackFIRCompletedSwapCount, 0);
    atomic_init(&graph->playbackFIRCanceledSwapCount, 0);
    atomic_init(&graph->playbackFIRFailedSwapCount, 0);
    atomic_init(&graph->playbackFIRWarmupFramesRemaining, 0);
    atomic_init(&graph->playbackFIRCrossfadeFramesRemaining, 0);
    atomic_init(&graph->playbackFIRRollbackTransaction, false);
    atomic_init(&graph->incidentState, AMRIncidentCaptureStateUnavailable);
    atomic_init(&graph->programRecorder, NULL);
    atomic_init(&graph->programRecorderReaders, 0);
    atomic_init(&graph->incidentInputChannel, 0);
    atomic_init(&graph->incidentOutputChannel, 0);
    atomic_init(&graph->incidentTotalFrames, 0);
    atomic_init(&graph->incidentOutputCapturedFromHardwareBuffer, false);
    if (!atomic_is_lock_free(&graph->programRecorder) ||
        !atomic_is_lock_free(&graph->programRecorderReaders) ||
        !atomic_is_lock_free(&graph->outputCallbackCount) ||
        !atomic_is_lock_free(&graph->outputLastFrameCount) ||
        !atomic_is_lock_free(&graph->outputProcessorOverloadCount) ||
        !atomic_is_lock_free(&graph->outputDeadlineMissEventSequence) ||
        !atomic_is_lock_free(&graph->outputDeadlineMissEvents[0].sequence) ||
        !atomic_is_lock_free(&graph->playbackFIRHotSwapState) ||
        !atomic_is_lock_free(&graph->playbackFIRActiveSlot) ||
        !atomic_is_lock_free(&graph->playbackFIRBankBMixBits) ||
        !atomic_is_lock_free(&graph->playbackFIRCancelRequested) ||
        !atomic_is_lock_free(&graph->playbackFIRRetiredAvailable) ||
        !atomic_is_lock_free(&graph->playbackFIRRollbackEligible) ||
        !atomic_is_lock_free(&graph->playbackFIRHotSwapGeneration) ||
        !atomic_is_lock_free(&graph->playbackFIRCompletedSwapCount) ||
        !atomic_is_lock_free(&graph->playbackFIRCanceledSwapCount) ||
        !atomic_is_lock_free(&graph->playbackFIRFailedSwapCount) ||
        !atomic_is_lock_free(&graph->playbackFIRWarmupFramesRemaining) ||
        !atomic_is_lock_free(&graph->playbackFIRCrossfadeFramesRemaining) ||
        !atomic_is_lock_free(&graph->playbackFIRRollbackTransaction) ||
        !atomic_is_lock_free(&graph->incidentState) ||
        !atomic_is_lock_free(&graph->incidentTotalFrames) ||
        !atomic_is_lock_free(&graph->incidentOutputCapturedFromHardwareBuffer)) {
        free(graph);
        return NULL;
    }
    mach_timebase_info(&graph->timebase);
    graph->inputScratch = AMRPlanarBufferListCreate(inputChannelCount, maximumFrames);
    graph->outputScratch = AMRPlanarBufferListCreate(outputChannelCount, maximumFrames);
    graph->loudness = AMRLoudnessCreate(
        outputChannelCount,
        maximumFrames,
        257,
        8,
        48000.0);
    graph->outputTrimCommands = (_Atomic(uint64_t) *)calloc(
        outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->outputTrimObservedCommands = (uint64_t *)calloc(
        outputChannelCount, sizeof(uint64_t));
    graph->outputTrimPendingCommands = (uint64_t *)calloc(
        outputChannelCount, sizeof(uint64_t));
    graph->outputTrimCurrentGains = (float *)calloc(outputChannelCount, sizeof(float));
    graph->lfeProtection = calloc(outputChannelCount, sizeof(struct AMRLFEProtection));
    graph->outputTrimCurrentBits = (_Atomic(uint32_t) *)calloc(
        outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->outputPostTrimPeakBits = (_Atomic(uint32_t) *)calloc(
        outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->outputPostTrimHeldPeakBits = (_Atomic(uint32_t) *)calloc(
        outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowRawMatrixPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowCorrectedMatrixPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowPostFIRPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowRawMatrixHeldPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowCorrectedMatrixHeldPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowPostFIRHeldPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowMatrixOverRangeCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowTimingOverRangeCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowFIRBypassMismatchCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowTrimViolationCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowHardwareCopyMismatchCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowHardwareOverRangeCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowHardwareNonFiniteCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowOutputUnderrunCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowOutputDroppedFrameCount = (_Atomic(uint64_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint64_t)));
    graph->flowHardwareBufferPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->flowHardwareBufferHeldPeakBits = (_Atomic(uint32_t) *)calloc(outputChannelCount, sizeof(_Atomic(uint32_t)));
    graph->outputTrimSteps = (float *)calloc(outputChannelCount, sizeof(float));
    graph->outputTrimFramesRemaining = (uint32_t *)calloc(
        outputChannelCount, sizeof(uint32_t));
    if (graph->inputScratch == NULL || graph->outputScratch == NULL ||
        graph->loudness == NULL ||
        graph->outputTrimCommands == NULL ||
        graph->outputTrimPendingCommands == NULL ||
        graph->outputTrimObservedCommands == NULL ||
        graph->outputTrimCurrentGains == NULL || graph->outputTrimCurrentBits == NULL ||
        graph->outputPostTrimPeakBits == NULL ||
        graph->outputPostTrimHeldPeakBits == NULL ||
        graph->flowRawMatrixPeakBits == NULL ||
        graph->flowCorrectedMatrixPeakBits == NULL ||
        graph->flowPostFIRPeakBits == NULL ||
        graph->flowRawMatrixHeldPeakBits == NULL ||
        graph->flowCorrectedMatrixHeldPeakBits == NULL ||
        graph->flowPostFIRHeldPeakBits == NULL ||
        graph->flowMatrixOverRangeCount == NULL ||
        graph->flowTimingOverRangeCount == NULL ||
        graph->flowFIRBypassMismatchCount == NULL ||
        graph->flowTrimViolationCount == NULL ||
        graph->flowHardwareCopyMismatchCount == NULL ||
        graph->flowHardwareOverRangeCount == NULL ||
        graph->flowHardwareNonFiniteCount == NULL ||
        graph->flowOutputUnderrunCount == NULL ||
        graph->flowOutputDroppedFrameCount == NULL ||
        graph->flowHardwareBufferPeakBits == NULL ||
        graph->flowHardwareBufferHeldPeakBits == NULL ||
        graph->outputTrimSteps == NULL ||
        graph->outputTrimFramesRemaining == NULL || graph->lfeProtection == NULL) {
        AMRDeviceGraphDestroy(graph);
        return NULL;
    }
    const uint64_t unityTrimCommand = AMROutputTrimCommand(1.0f, 0);
    atomic_init(&graph->outputTrimSnapshotSequence, 0);
    atomic_init(&graph->outputTrimCanPrime, true);
    graph->outputTrimObservedSnapshotSequence = 0;
    for (uint32_t channel = 0; channel < outputChannelCount; ++channel) {
        graph->lfeProtection[channel].envelope = 1.0f;
        atomic_init(&graph->lfeProtection[channel].limitedSamples, 0);
        atomic_init(&graph->lfeProtection[channel].gatedBlocks, 0);
        atomic_init(&graph->lfeProtection[channel].reductionBits, AMRFloatBits(0));
        atomic_init(&graph->lfeProtection[channel].mode, 0);
        atomic_init(&graph->outputTrimCommands[channel], unityTrimCommand);
        graph->outputTrimPendingCommands[channel] = unityTrimCommand;
        graph->outputTrimObservedCommands[channel] = unityTrimCommand;
        graph->outputTrimCurrentGains[channel] = 1.0f;
        atomic_init(&graph->outputTrimCurrentBits[channel], AMRFloatBits(1.0f));
        atomic_init(&graph->outputPostTrimPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->outputPostTrimHeldPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowRawMatrixPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowCorrectedMatrixPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowPostFIRPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowRawMatrixHeldPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowCorrectedMatrixHeldPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowPostFIRHeldPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowMatrixOverRangeCount[channel], 0);
        atomic_init(&graph->flowTimingOverRangeCount[channel], 0);
        atomic_init(&graph->flowFIRBypassMismatchCount[channel], 0);
        atomic_init(&graph->flowTrimViolationCount[channel], 0);
        atomic_init(&graph->flowHardwareCopyMismatchCount[channel], 0);
        atomic_init(&graph->flowHardwareOverRangeCount[channel], 0);
        atomic_init(&graph->flowHardwareNonFiniteCount[channel], 0);
        atomic_init(&graph->flowOutputUnderrunCount[channel], 0);
        atomic_init(&graph->flowOutputDroppedFrameCount[channel], 0);
        atomic_init(&graph->flowHardwareBufferPeakBits[channel], AMRFloatBits(0.0f));
        atomic_init(&graph->flowHardwareBufferHeldPeakBits[channel], AMRFloatBits(0.0f));
        if (!atomic_is_lock_free(&graph->outputTrimCommands[channel]) ||
            !atomic_is_lock_free(&graph->lfeProtection[channel].limitedSamples) ||
            !atomic_is_lock_free(&graph->lfeProtection[channel].gatedBlocks) ||
            !atomic_is_lock_free(&graph->lfeProtection[channel].reductionBits) ||
            !atomic_is_lock_free(&graph->lfeProtection[channel].mode) ||
            !atomic_is_lock_free(&graph->outputTrimSnapshotSequence) ||
            !atomic_is_lock_free(&graph->outputTrimCanPrime) ||
            !atomic_is_lock_free(&graph->outputTrimCurrentBits[channel]) ||
            !atomic_is_lock_free(&graph->outputPostTrimPeakBits[channel]) ||
            !atomic_is_lock_free(&graph->outputPostTrimHeldPeakBits[channel]) ||
            !atomic_is_lock_free(&graph->flowRawMatrixPeakBits[channel]) ||
            !atomic_is_lock_free(&graph->flowMatrixOverRangeCount[channel]) ||
            !atomic_is_lock_free(&graph->flowTimingOverRangeCount[channel]) ||
            !atomic_is_lock_free(&graph->flowHardwareCopyMismatchCount[channel]) ||
            !atomic_is_lock_free(&graph->flowHardwareBufferPeakBits[channel])) {
            AMRDeviceGraphDestroy(graph);
            return NULL;
        }
    }
    AMRChannelBinding bindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        bindings[channel] = channel < inputChannelCount || channel < outputChannelCount
            ? (AMRChannelBinding){ .bufferIndex = (int32_t)channel, .channelIndex = 0 }
            : (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
    }
    AMRMatrixSetBindings(matrix, bindings, bindings);
    AMRDeviceGraphPrepareShadowProbe(graph);
    return graph;
}

void AMRDeviceGraphSetLoudnessBackend(
    AMRDeviceGraph *graph,
    AMRLoudnessBackend backend) {
    if (graph == NULL || graph->loudness == NULL) { return; }
    AMRLoudnessSetBackend(graph->loudness, backend);
}

bool AMRDeviceGraphSetLoudnessChannelEnabled(
    AMRDeviceGraph *graph,
    uint32_t channel,
    bool enabled) {
    if (graph == NULL || graph->loudness == NULL ||
        channel >= graph->logicalOutputChannels) {
        return false;
    }
    AMRLoudnessSetChannelEnabled(graph->loudness, channel, enabled);
    return true;
}

uint32_t AMRDeviceGraphBeginLoudnessFIRConfiguration(AMRDeviceGraph *graph) {
    return graph == NULL || graph->loudness == NULL
        ? UINT32_MAX
        : AMRLoudnessBeginFIRConfiguration(graph->loudness);
}

bool AMRDeviceGraphSetLoudnessFIRChannel(
    AMRDeviceGraph *graph,
    uint32_t bank,
    uint32_t channel,
    const float *coefficients,
    uint32_t tapCount) {
    if (graph == NULL || graph->loudness == NULL) { return false; }
    return AMRLoudnessSetFIRChannel(
        graph->loudness, bank, channel, coefficients, tapCount);
}

bool AMRDeviceGraphCommitLoudnessFIRConfiguration(
    AMRDeviceGraph *graph,
    uint32_t bank) {
    if (graph == NULL || graph->loudness == NULL) { return false; }
    return AMRLoudnessCommitFIRConfiguration(graph->loudness, bank);
}

uint32_t AMRDeviceGraphBeginLoudnessSOSConfiguration(AMRDeviceGraph *graph) {
    return graph == NULL || graph->loudness == NULL
        ? UINT32_MAX
        : AMRLoudnessBeginSOSConfiguration(graph->loudness);
}

bool AMRDeviceGraphSetLoudnessSOSChannel(
    AMRDeviceGraph *graph,
    uint32_t bank,
    uint32_t channel,
    const double *coefficients,
    uint32_t sectionCount) {
    if (graph == NULL || graph->loudness == NULL) { return false; }
    return AMRLoudnessSetSOSChannel(
        graph->loudness, bank, channel, coefficients, sectionCount);
}

bool AMRDeviceGraphCommitLoudnessSOSConfiguration(
    AMRDeviceGraph *graph,
    uint32_t bank) {
    if (graph == NULL || graph->loudness == NULL) { return false; }
    return AMRLoudnessCommitSOSConfiguration(graph->loudness, bank);
}

void AMRDeviceGraphGetLoudnessDiagnostics(
    const AMRDeviceGraph *graph,
    AMRLoudnessRuntimeDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    if (graph == NULL || graph->loudness == NULL) {
        memset(diagnostics, 0, sizeof(*diagnostics));
        return;
    }
    AMRLoudnessGetDiagnostics(graph->loudness, diagnostics);
}

void AMRDeviceGraphConfigureOutputDiagnostics(AMRDeviceGraph *graph,
                                               double sampleRate) {
    if (graph == NULL) { return; }
    graph->outputSampleRate = isfinite(sampleRate) && sampleRate > 0 ? sampleRate : 0;
    mach_timebase_info(&graph->timebase);
    atomic_store_explicit(&graph->outputCallbackCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputRenderedFrameCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputDeadlineMissCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastCallbackNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakCallbackNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputTotalCallbackNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastDeadlineUtilizationPPM, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakDeadlineUtilizationPPM, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputProcessorOverloadCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPreviousCallbackStartHostTime, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastCallbackIntervalNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->outputLastCallbackIntervalDeviationNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->outputPeakCallbackIntervalDeviationNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastInputStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakInputStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastMatrixStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakMatrixStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastFIRStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakFIRStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->outputLastPrimaryCopyStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->outputPeakPrimaryCopyStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastShadowStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakShadowStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastSecondaryStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputPeakSecondaryStageNanoseconds, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->outputDeadlineMissEventSequence, 0, memory_order_relaxed);
    for (uint32_t slot = 0; slot < AMR_MAX_DEADLINE_MISS_EVENTS; ++slot) {
        atomic_store_explicit(
            &graph->outputDeadlineMissEvents[slot].sequence, 0, memory_order_relaxed);
    }
    atomic_store_explicit(&graph->outputLastFrameCount, 0, memory_order_relaxed);
}

bool AMRDeviceGraphAttachProgramRecorder(AMRDeviceGraph *graph, AMRProgramRecorder *recorder) {
    if (graph && graph->retiringProgramRecorder) {
        AMRDeviceGraphDetachProgramRecorder(graph, graph->retiringProgramRecorder);
    }
    if (!graph || !recorder || graph->retiringProgramRecorder ||
        atomic_load_explicit(&graph->programRecorder, memory_order_seq_cst) ||
        AMRProgramRecorderIsDetached(recorder) ||
        AMRProgramRecorderMaximumOutput(recorder) >= graph->logicalOutputChannels) return false;
    AMRProgramRecorderRetain(recorder);
    atomic_store_explicit(&graph->programRecorder, recorder, memory_order_seq_cst);
    return true;
}
bool AMRDeviceGraphDetachProgramRecorder(AMRDeviceGraph *graph, AMRProgramRecorder *recorder) {
    if (!graph || !recorder) return recorder && AMRProgramRecorderIsDetached(recorder);
    AMRProgramRecorder *current = atomic_load_explicit(&graph->programRecorder, memory_order_seq_cst);
    if (current == recorder) {
        graph->retiringProgramRecorder = atomic_exchange_explicit(&graph->programRecorder, NULL, memory_order_seq_cst);
    }
    if (graph->retiringProgramRecorder != recorder) return AMRProgramRecorderIsDetached(recorder);
    if (atomic_load_explicit(&graph->programRecorderReaders, memory_order_seq_cst) != 0) return false;
    graph->retiringProgramRecorder = NULL;
    AMRProgramRecorderSetDetached(recorder);
    AMRProgramRecorderRelease(recorder);
    return true;
}

bool AMRDeviceGraphConfigureIncidentCapture(AMRDeviceGraph *graph,
                                             double sampleRate,
                                             double durationSeconds) {
    if (graph == NULL || !isfinite(sampleRate) || sampleRate < 8000.0 ||
        sampleRate > 384000.0 || !isfinite(durationSeconds) ||
        durationSeconds < 1.0 || durationSeconds > 30.0) {
        return false;
    }
    const double requestedFrames = ceil(sampleRate * durationSeconds);
    if (requestedFrames < 1.0 || requestedFrames > (double)UINT32_MAX) {
        return false;
    }
    const uint32_t capacityFrames = (uint32_t)requestedFrames;
    float *inputSamples = (float *)calloc(capacityFrames, sizeof(float));
    float *outputSamples = (float *)calloc(capacityFrames, sizeof(float));
    if (inputSamples == NULL || outputSamples == NULL) {
        free(inputSamples);
        free(outputSamples);
        return false;
    }
    free(graph->incidentInputSamples);
    free(graph->incidentOutputSamples);
    graph->incidentInputSamples = inputSamples;
    graph->incidentOutputSamples = outputSamples;
    graph->incidentCapacityFrames = capacityFrames;
    graph->incidentSampleRate = sampleRate;
    atomic_store_explicit(&graph->incidentTotalFrames, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->incidentOutputCapturedFromHardwareBuffer, false, memory_order_relaxed);
    atomic_store_explicit(
        &graph->incidentState, AMRIncidentCaptureStateIdle, memory_order_release);
    return true;
}

bool AMRDeviceGraphStartIncidentCapture(AMRDeviceGraph *graph,
                                         uint32_t logicalInputChannel,
                                         uint32_t logicalOutputChannel) {
    if (graph == NULL || graph->incidentInputSamples == NULL ||
        graph->incidentOutputSamples == NULL || graph->incidentCapacityFrames == 0 ||
        logicalInputChannel >= graph->logicalInputChannels ||
        logicalOutputChannel >= graph->logicalOutputChannels) {
        return false;
    }
    const uint32_t state = atomic_load_explicit(&graph->incidentState, memory_order_acquire);
    if (state == AMRIncidentCaptureStateRecording ||
        state == AMRIncidentCaptureStateFreezeRequested) {
        return false;
    }
    atomic_store_explicit(
        &graph->incidentInputChannel, logicalInputChannel, memory_order_relaxed);
    atomic_store_explicit(
        &graph->incidentOutputChannel, logicalOutputChannel, memory_order_relaxed);
    atomic_store_explicit(&graph->incidentTotalFrames, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->incidentOutputCapturedFromHardwareBuffer, false, memory_order_relaxed);
    atomic_store_explicit(
        &graph->incidentState, AMRIncidentCaptureStateRecording, memory_order_release);
    return true;
}

bool AMRDeviceGraphFreezeIncidentCapture(AMRDeviceGraph *graph) {
    if (graph == NULL) { return false; }
    uint32_t expected = AMRIncidentCaptureStateRecording;
    if (atomic_compare_exchange_strong_explicit(
            &graph->incidentState,
            &expected,
            AMRIncidentCaptureStateFreezeRequested,
            memory_order_acq_rel,
            memory_order_acquire)) {
        return true;
    }
    return expected == AMRIncidentCaptureStateFreezeRequested ||
        expected == AMRIncidentCaptureStateFrozen;
}

void AMRDeviceGraphGetIncidentCaptureDiagnostics(
    const AMRDeviceGraph *graph,
    AMRIncidentCaptureDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL) { return; }
    diagnostics->state = atomic_load_explicit(&graph->incidentState, memory_order_acquire);
    diagnostics->inputChannel = atomic_load_explicit(
        &graph->incidentInputChannel, memory_order_relaxed);
    diagnostics->outputChannel = atomic_load_explicit(
        &graph->incidentOutputChannel, memory_order_relaxed);
    diagnostics->capacityFrames = graph->incidentCapacityFrames;
    const uint64_t total = atomic_load_explicit(
        &graph->incidentTotalFrames, memory_order_acquire);
    diagnostics->validFrames = (uint32_t)(total < graph->incidentCapacityFrames
        ? total : graph->incidentCapacityFrames);
    diagnostics->outputCapturedFromHardwareBuffer = atomic_load_explicit(
        &graph->incidentOutputCapturedFromHardwareBuffer, memory_order_relaxed);
    diagnostics->sampleRate = graph->incidentSampleRate;
}

uint32_t AMRDeviceGraphCopyIncidentCapture(const AMRDeviceGraph *graph,
                                            float *inputDestination,
                                            float *outputDestination,
                                            uint32_t capacityFrames) {
    if (graph == NULL || inputDestination == NULL || outputDestination == NULL ||
        atomic_load_explicit(&graph->incidentState, memory_order_acquire)
            != AMRIncidentCaptureStateFrozen) {
        return 0;
    }
    const uint64_t total = atomic_load_explicit(
        &graph->incidentTotalFrames, memory_order_acquire);
    const uint32_t valid = (uint32_t)(total < graph->incidentCapacityFrames
        ? total : graph->incidentCapacityFrames);
    if (capacityFrames < valid || valid == 0) { return 0; }
    const uint64_t firstFrame = total - valid;
    for (uint32_t index = 0; index < valid; ++index) {
        const uint32_t ringIndex = (uint32_t)((firstFrame + index)
            % graph->incidentCapacityFrames);
        inputDestination[index] = graph->incidentInputSamples[ringIndex];
        outputDestination[index] = graph->incidentOutputSamples[ringIndex];
    }
    return valid;
}

void AMRDeviceGraphGetOutputDiagnostics(
    const AMRDeviceGraph *graph,
    AMROutputRuntimeDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL) { return; }
    diagnostics->callbackCount = atomic_load_explicit(
        &graph->outputCallbackCount, memory_order_relaxed);
    diagnostics->renderedFrameCount = atomic_load_explicit(
        &graph->outputRenderedFrameCount, memory_order_relaxed);
    diagnostics->deadlineMissCount = atomic_load_explicit(
        &graph->outputDeadlineMissCount, memory_order_relaxed);
    diagnostics->lastCallbackNanoseconds = atomic_load_explicit(
        &graph->outputLastCallbackNanoseconds, memory_order_relaxed);
    diagnostics->peakCallbackNanoseconds = atomic_load_explicit(
        &graph->outputPeakCallbackNanoseconds, memory_order_relaxed);
    diagnostics->totalCallbackNanoseconds = atomic_load_explicit(
        &graph->outputTotalCallbackNanoseconds, memory_order_relaxed);
    diagnostics->lastDeadlineUtilizationPPM = atomic_load_explicit(
        &graph->outputLastDeadlineUtilizationPPM, memory_order_relaxed);
    diagnostics->peakDeadlineUtilizationPPM = atomic_load_explicit(
        &graph->outputPeakDeadlineUtilizationPPM, memory_order_relaxed);
    diagnostics->processorOverloadCount = atomic_load_explicit(
        &graph->outputProcessorOverloadCount, memory_order_relaxed);
    diagnostics->lastCallbackIntervalNanoseconds = atomic_load_explicit(
        &graph->outputLastCallbackIntervalNanoseconds, memory_order_relaxed);
    diagnostics->lastCallbackIntervalDeviationNanoseconds = atomic_load_explicit(
        &graph->outputLastCallbackIntervalDeviationNanoseconds, memory_order_relaxed);
    diagnostics->peakCallbackIntervalDeviationNanoseconds = atomic_load_explicit(
        &graph->outputPeakCallbackIntervalDeviationNanoseconds, memory_order_relaxed);
    diagnostics->lastInputStageNanoseconds = atomic_load_explicit(
        &graph->outputLastInputStageNanoseconds, memory_order_relaxed);
    diagnostics->peakInputStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakInputStageNanoseconds, memory_order_relaxed);
    diagnostics->lastMatrixStageNanoseconds = atomic_load_explicit(
        &graph->outputLastMatrixStageNanoseconds, memory_order_relaxed);
    diagnostics->peakMatrixStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakMatrixStageNanoseconds, memory_order_relaxed);
    diagnostics->lastFIRStageNanoseconds = atomic_load_explicit(
        &graph->outputLastFIRStageNanoseconds, memory_order_relaxed);
    diagnostics->peakFIRStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakFIRStageNanoseconds, memory_order_relaxed);
    diagnostics->lastPrimaryCopyStageNanoseconds = atomic_load_explicit(
        &graph->outputLastPrimaryCopyStageNanoseconds, memory_order_relaxed);
    diagnostics->peakPrimaryCopyStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakPrimaryCopyStageNanoseconds, memory_order_relaxed);
    diagnostics->lastShadowStageNanoseconds = atomic_load_explicit(
        &graph->outputLastShadowStageNanoseconds, memory_order_relaxed);
    diagnostics->peakShadowStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakShadowStageNanoseconds, memory_order_relaxed);
    diagnostics->lastSecondaryStageNanoseconds = atomic_load_explicit(
        &graph->outputLastSecondaryStageNanoseconds, memory_order_relaxed);
    diagnostics->peakSecondaryStageNanoseconds = atomic_load_explicit(
        &graph->outputPeakSecondaryStageNanoseconds, memory_order_relaxed);
    diagnostics->lastFrameCount = atomic_load_explicit(
        &graph->outputLastFrameCount, memory_order_relaxed);
    diagnostics->sampleRate = graph->outputSampleRate;
}

void AMRDeviceGraphRecordProcessorOverload(AMRDeviceGraph *graph) {
    if (graph == NULL) { return; }
    atomic_fetch_add_explicit(
        &graph->outputProcessorOverloadCount, 1, memory_order_relaxed);
}

uint32_t AMRDeviceGraphCopyDeadlineMissEvents(
    const AMRDeviceGraph *graph,
    AMRDeadlineMissEvent *events,
    uint32_t capacity) {
    if (graph == NULL || events == NULL || capacity == 0) { return 0; }
    const uint64_t newest = atomic_load_explicit(
        &graph->outputDeadlineMissEventSequence, memory_order_acquire);
    const uint64_t available = newest < AMR_MAX_DEADLINE_MISS_EVENTS
        ? newest : AMR_MAX_DEADLINE_MISS_EVENTS;
    uint64_t requested = capacity < available ? capacity : available;
    const uint64_t first = newest - requested + 1;
    uint32_t copied = 0;
    for (uint64_t wanted = first; wanted <= newest; ++wanted) {
        const uint32_t slotIndex = (uint32_t)((wanted - 1) % AMR_MAX_DEADLINE_MISS_EVENTS);
        const uint64_t published = atomic_load_explicit(
            &graph->outputDeadlineMissEvents[slotIndex].sequence, memory_order_acquire);
        if (published != wanted) { continue; }
        AMRDeadlineMissEvent event = {
            .sequence = published,
            .callbackIndex = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackIndex, memory_order_relaxed),
            .callbackStartHostTime = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackStartHostTime,
                memory_order_relaxed),
            .callbackNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackNanoseconds,
                memory_order_relaxed),
            .deadlineNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].deadlineNanoseconds,
                memory_order_relaxed),
            .utilizationPPM = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].utilizationPPM,
                memory_order_relaxed),
            .inputStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].inputStageNanoseconds,
                memory_order_relaxed),
            .matrixStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].matrixStageNanoseconds,
                memory_order_relaxed),
            .firStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].firStageNanoseconds,
                memory_order_relaxed),
            .primaryCopyStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].primaryCopyStageNanoseconds,
                memory_order_relaxed),
            .shadowStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].shadowStageNanoseconds,
                memory_order_relaxed),
            .secondaryStageNanoseconds = atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].secondaryStageNanoseconds,
                memory_order_relaxed)
        };
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].sequence,
                memory_order_acquire) != wanted) {
            continue;
        }
        events[copied++] = event;
    }
    return copied;
}

bool AMRDeviceGraphStartShadowProbe(
    AMRDeviceGraph *graph,
    AMRFIRComplexMACBackend backend,
    uint32_t targetCallbackCount) {
    if (graph == NULL || graph->shadowProbeFIR == NULL ||
        graph->playbackFIRBanks[0] != NULL || graph->playbackFIRBanks[1] != NULL ||
        targetCallbackCount == 0 ||
        targetCallbackCount > AMR_SHADOW_PROBE_MAX_CALLBACKS ||
        (backend != AMRFIRComplexMACBackendScalar &&
         backend != AMRFIRComplexMACBackendVDSP) ||
        atomic_load_explicit(&graph->shadowProbeState, memory_order_acquire)
            == AMRShadowProbeStateRunning) {
        return false;
    }
    AMRPartitionedFIREndProcessing(graph->shadowProbeFIR);
    AMRPartitionedFIRReset(graph->shadowProbeFIR);
    if (!AMRPartitionedFIRSetComplexMACBackend(graph->shadowProbeFIR, backend) ||
        !AMRPartitionedFIRBeginProcessing(graph->shadowProbeFIR)) {
        return false;
    }
    memset(graph->shadowProbeDurations, 0,
           AMR_SHADOW_PROBE_MAX_CALLBACKS * sizeof(uint64_t));
    memset(graph->shadowProbeFullCallbackDurations, 0,
           AMR_SHADOW_PROBE_MAX_CALLBACKS * sizeof(uint64_t));
    graph->shadowProbeTargetCallbackCount = targetCallbackCount;
    graph->shadowProbeBackend = backend;
    atomic_store_explicit(&graph->shadowProbeFirstFrameCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->shadowProbeLastFrameCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->shadowProbeCompletedCallbackCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->shadowProbeDeadlineMissCount, 0, memory_order_relaxed);
    atomic_store_explicit(&graph->shadowProbeNonFiniteSampleCount, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->shadowProbeFrameCapacityExceededCount, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->shadowProbeState, AMRShadowProbeStateRunning, memory_order_release);
    return true;
}

bool AMRDeviceGraphInstallPlaybackFIRBank(
    AMRDeviceGraph *graph,
    AMRFIRBank *bank,
    const uint32_t *logicalOutputIndices,
    uint32_t laneCount) {
    if (graph == NULL || bank == NULL || logicalOutputIndices == NULL || laneCount == 0 ||
        laneCount > graph->logicalOutputChannels ||
        laneCount != AMRFIRBankGetChannelCount(bank) ||
        graph->playbackFIRBanks[0] != NULL || graph->playbackFIRBanks[1] != NULL) {
        return false;
    }
    uint32_t *indices = (uint32_t *)calloc(laneCount, sizeof(uint32_t));
    const float **inputs = (const float **)calloc(laneCount, sizeof(float *));
    float **outputsA = (float **)calloc(laneCount, sizeof(float *));
    float **outputsB = (float **)calloc(laneCount, sizeof(float *));
    const size_t sampleCount = (size_t)laneCount * graph->maximumFrames;
    float *inputStorage = (float *)calloc(sampleCount, sizeof(float));
    float *outputStorageA = (float *)calloc(sampleCount, sizeof(float));
    float *outputStorageB = (float *)calloc(sampleCount, sizeof(float));
    if (indices == NULL || inputs == NULL || outputsA == NULL || outputsB == NULL ||
        inputStorage == NULL || outputStorageA == NULL || outputStorageB == NULL) {
        free(indices);
        free(inputs);
        free(outputsA);
        free(outputsB);
        free(inputStorage);
        free(outputStorageA);
        free(outputStorageB);
        return false;
    }
    for (uint32_t lane = 0; lane < laneCount; ++lane) {
        const uint32_t logical = logicalOutputIndices[lane];
        if (logical >= graph->logicalOutputChannels ||
            graph->outputScratch->mBuffers[logical].mData == NULL) {
            free(indices);
            free(inputs);
            free(outputsA);
            free(outputsB);
            free(inputStorage);
            free(outputStorageA);
            free(outputStorageB);
            return false;
        }
        for (uint32_t previous = 0; previous < lane; ++previous) {
            if (indices[previous] == logical) {
                free(indices);
                free(inputs);
                free(outputsA);
                free(outputsB);
                free(inputStorage);
                free(outputStorageA);
                free(outputStorageB);
                return false;
            }
        }
        indices[lane] = logical;
        inputs[lane] = inputStorage + (size_t)lane * graph->maximumFrames;
        outputsA[lane] = outputStorageA + (size_t)lane * graph->maximumFrames;
        outputsB[lane] = outputStorageB + (size_t)lane * graph->maximumFrames;
    }
    AMRFIRBankSetWetMix(bank, 0.0f, 0);
    if (!AMRFIRBankBeginProcessing(bank)) {
        free(indices);
        free(inputs);
        free(outputsA);
        free(outputsB);
        free(inputStorage);
        free(outputStorageA);
        free(outputStorageB);
        return false;
    }
    graph->playbackFIRBanks[0] = bank;
    graph->playbackFIRLaneCount = laneCount;
    graph->playbackFIRLogicalOutputIndices = indices;
    graph->playbackFIRInputPointers = inputs;
    graph->playbackFIROutputPointers[0] = outputsA;
    graph->playbackFIROutputPointers[1] = outputsB;
    graph->playbackFIRInputStorage = inputStorage;
    graph->playbackFIROutputStorage[0] = outputStorageA;
    graph->playbackFIROutputStorage[1] = outputStorageB;
    graph->playbackFIRObservedOverloadCount[0] = 0;
    graph->playbackFIRObservedOverloadCount[1] = 0;
    graph->playbackFIRObservedNonFiniteCount[0] = 0;
    graph->playbackFIRObservedNonFiniteCount[1] = 0;
    graph->playbackFIRObservedProtectionFallbackCount[0] = 0;
    graph->playbackFIRObservedProtectionFallbackCount[1] = 0;
    graph->playbackFIRBankBMix = 0.0f;
    atomic_store_explicit(&graph->playbackFIRActiveSlot, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRBankBMixBits, AMRFloatBits(0.0f), memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRetiredAvailable, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRHotSwapGeneration, 1, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRAutomaticDryFallbackCount, 0, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRHotSwapState, AMRPlaybackFIRHotSwapStateStable,
        memory_order_release);
    return true;
}

static uint32_t AMRPlaybackFIRMaximumTapCount(const AMRFIRBank *bank) {
    if (bank == NULL) { return 0; }
    uint32_t maximum = 0;
    for (uint32_t lane = 0; lane < AMRFIRBankGetChannelCount(bank); ++lane) {
        const uint32_t taps = AMRFIRBankGetTapCount(bank, lane);
        if (taps > maximum) { maximum = taps; }
    }
    return maximum;
}

static bool AMRDeviceGraphPlaybackFIRTopologyMatches(
    const AMRDeviceGraph *graph,
    const AMRFIRBank *bank,
    const uint32_t *logicalOutputIndices,
    uint32_t laneCount) {
    if (graph == NULL || bank == NULL || logicalOutputIndices == NULL ||
        laneCount == 0 || laneCount != graph->playbackFIRLaneCount ||
        laneCount != AMRFIRBankGetChannelCount(bank)) {
        return false;
    }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    const AMRFIRBank *active = graph->playbackFIRBanks[activeSlot];
    if (active == NULL || AMRFIRBankGetLatency(active) != AMRFIRBankGetLatency(bank)) {
        return false;
    }
    for (uint32_t lane = 0; lane < laneCount; ++lane) {
        if (logicalOutputIndices[lane] != graph->playbackFIRLogicalOutputIndices[lane]) {
            return false;
        }
    }
    return true;
}

bool AMRDeviceGraphInstallPlaybackFIRCandidate(
    AMRDeviceGraph *graph,
    AMRFIRBank *bank,
    const uint32_t *logicalOutputIndices,
    uint32_t laneCount,
    uint32_t crossfadeFrames) {
    if (graph == NULL || bank == NULL || crossfadeFrames == 0 ||
        !AMRDeviceGraphPlaybackFIRTopologyMatches(
            graph, bank, logicalOutputIndices, laneCount)) {
        return false;
    }
    uint32_t expected = AMRPlaybackFIRHotSwapStateStable;
    if (!atomic_compare_exchange_strong_explicit(
            &graph->playbackFIRHotSwapState,
            &expected,
            AMRPlaybackFIRHotSwapStatePreparing,
            memory_order_acq_rel,
            memory_order_acquire)) {
        return false;
    }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    const uint32_t candidateSlot = 1U - activeSlot;
    AMRFIRBank *active = graph->playbackFIRBanks[activeSlot];
    if (graph->playbackFIRBanks[candidateSlot] != NULL ||
        atomic_load_explicit(&graph->playbackFIRRetiredAvailable, memory_order_acquire) ||
        AMRFIRBankGetCurrentWetMix(active) < 0.999f ||
        AMRFIRBankGetTargetWetMix(active) < 0.999f) {
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return false;
    }
    AMRFIRBankSetWetMix(bank, 1.0f, 0);
    if (!AMRFIRBankBeginProcessing(bank)) {
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return false;
    }
    const uint32_t maximumTaps = AMRPlaybackFIRMaximumTapCount(bank);
    const uint32_t latency = AMRFIRBankGetLatency(bank);
    if (maximumTaps == 0 || maximumTaps > UINT32_MAX - latency) {
        AMRFIRBankEndProcessing(bank);
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return false;
    }
    graph->playbackFIRBanks[candidateSlot] = bank;
    graph->playbackFIRCandidateSlot = candidateSlot;
    graph->playbackFIRWarmupFramesRemaining = maximumTaps + latency;
    graph->playbackFIRRequestedCrossfadeFrames = crossfadeFrames;
    graph->playbackFIRCrossfadeFramesRemaining = 0;
    graph->playbackFIRObservedOverloadCount[candidateSlot] = 0;
    graph->playbackFIRObservedNonFiniteCount[candidateSlot] = 0;
    graph->playbackFIRObservedProtectionFallbackCount[candidateSlot] = 0;
    graph->playbackFIRRollbackTransaction = false;
    atomic_store_explicit(&graph->playbackFIRCancelRequested, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRetiredAvailable, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRHotSwapState,
        AMRPlaybackFIRHotSwapStateWarming,
        memory_order_release);
    return true;
}

bool AMRDeviceGraphCancelPlaybackFIRHotSwap(AMRDeviceGraph *graph) {
    if (graph == NULL) { return false; }
    const uint32_t state = atomic_load_explicit(
        &graph->playbackFIRHotSwapState, memory_order_acquire);
    if (state != AMRPlaybackFIRHotSwapStateWarming &&
        state != AMRPlaybackFIRHotSwapStateCrossfading &&
        state != AMRPlaybackFIRHotSwapStateCanceling) {
        return false;
    }
    atomic_store_explicit(&graph->playbackFIRCancelRequested, true, memory_order_release);
    return true;
}

AMRFIRBank *AMRDeviceGraphCollectRetiredPlaybackFIRBank(AMRDeviceGraph *graph) {
    if (graph == NULL || atomic_load_explicit(
            &graph->playbackFIRHotSwapState, memory_order_acquire)
            != AMRPlaybackFIRHotSwapStateStable) {
        return NULL;
    }
    bool expected = true;
    if (!atomic_compare_exchange_strong_explicit(
            &graph->playbackFIRRetiredAvailable,
            &expected,
            false,
            memory_order_acq_rel,
            memory_order_acquire)) {
        return NULL;
    }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    const uint32_t retiredSlot = 1U - activeSlot;
    AMRFIRBank *retired = graph->playbackFIRBanks[retiredSlot];
    graph->playbackFIRBanks[retiredSlot] = NULL;
    atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
    if (retired != NULL) { AMRFIRBankEndProcessing(retired); }
    return retired;
}

bool AMRDeviceGraphRollbackPlaybackFIRBank(
    AMRDeviceGraph *graph,
    uint32_t crossfadeFrames) {
    if (graph == NULL || crossfadeFrames == 0 || !atomic_load_explicit(
            &graph->playbackFIRRollbackEligible, memory_order_acquire)) {
        return false;
    }
    uint32_t expected = AMRPlaybackFIRHotSwapStateStable;
    if (!atomic_compare_exchange_strong_explicit(
            &graph->playbackFIRHotSwapState,
            &expected,
            AMRPlaybackFIRHotSwapStatePreparing,
            memory_order_acq_rel,
            memory_order_acquire)) {
        return false;
    }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    const uint32_t candidateSlot = 1U - activeSlot;
    AMRFIRBank *candidate = graph->playbackFIRBanks[candidateSlot];
    if (candidate == NULL) {
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return false;
    }
    const uint32_t maximumTaps = AMRPlaybackFIRMaximumTapCount(candidate);
    const uint32_t latency = AMRFIRBankGetLatency(candidate);
    if (maximumTaps == 0 || maximumTaps > UINT32_MAX - latency) {
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return false;
    }
    graph->playbackFIRCandidateSlot = candidateSlot;
    graph->playbackFIRWarmupFramesRemaining = maximumTaps + latency;
    graph->playbackFIRRequestedCrossfadeFrames = crossfadeFrames;
    graph->playbackFIRCrossfadeFramesRemaining = 0;
    graph->playbackFIRObservedOverloadCount[candidateSlot] =
        AMRFIRBankGetOverloadSampleCount(candidate);
    graph->playbackFIRObservedNonFiniteCount[candidateSlot] =
        AMRFIRBankGetNonFiniteSampleCount(candidate);
    graph->playbackFIRObservedProtectionFallbackCount[candidateSlot] =
        AMRFIRBankGetProtectionFallbackCount(candidate);
    graph->playbackFIRRollbackTransaction = true;
    atomic_store_explicit(&graph->playbackFIRCancelRequested, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRetiredAvailable, false, memory_order_relaxed);
    atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRHotSwapState,
        AMRPlaybackFIRHotSwapStateWarming,
        memory_order_release);
    return true;
}

void AMRDeviceGraphSetFIRQualifiedCallbackFrames(AMRDeviceGraph *graph, uint32_t frames) {
    graph->firQualifiedCallbackFrames = frames;
}

void AMRDeviceGraphSetPlaybackFIRWetMix(
    AMRDeviceGraph *graph,
    float targetWetMix,
    uint32_t rampFrames) {
    if (graph != NULL && atomic_load_explicit(
            &graph->playbackFIRHotSwapState, memory_order_acquire)
            == AMRPlaybackFIRHotSwapStateStable) {
        const uint32_t activeSlot = atomic_load_explicit(
            &graph->playbackFIRActiveSlot, memory_order_acquire);
        if (graph->playbackFIRBanks[activeSlot] != NULL) {
            AMRFIRBankSetWetMix(
                graph->playbackFIRBanks[activeSlot], targetWetMix, rampFrames);
        }
    }
}

void AMRDeviceGraphEmergencyDryPlaybackFIR(AMRDeviceGraph *graph) {
    if (graph == NULL) { return; }
    for (uint32_t slot = 0; slot < 2; ++slot) {
        if (graph->playbackFIRBanks[slot] != NULL) {
            AMRFIRBankSetWetMix(graph->playbackFIRBanks[slot], 0.0f, 0);
        }
    }
}

void AMRDeviceGraphGetPlaybackFIRDiagnostics(
    const AMRDeviceGraph *graph,
    AMRPlaybackFIRDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL) { return; }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    AMRFIRBank *active = graph->playbackFIRBanks[activeSlot];
    if (active == NULL) { return; }
    diagnostics->installed = true;
    diagnostics->laneCount = graph->playbackFIRLaneCount;
    diagnostics->latencySamples = AMRFIRBankGetLatency(active);
    diagnostics->currentWetMix = AMRFIRBankGetCurrentWetMix(active);
    diagnostics->targetWetMix = AMRFIRBankGetTargetWetMix(active);
    diagnostics->automaticDryFallbackCount = atomic_load_explicit(
        &graph->playbackFIRAutomaticDryFallbackCount, memory_order_relaxed);
    diagnostics->overloadSampleCount = AMRFIRBankGetOverloadSampleCount(
        active);
    diagnostics->nonFiniteSampleCount = AMRFIRBankGetNonFiniteSampleCount(
        active);
    diagnostics->estimatedInterSampleOverloadCount =
        AMRFIRBankGetEstimatedInterSampleOverloadCount(active);
    diagnostics->protectionFallbackCount =
        AMRFIRBankGetProtectionFallbackCount(active);
}

void AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(
    const AMRDeviceGraph *graph,
    AMRPlaybackFIRHotSwapDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL) { return; }
    diagnostics->state = atomic_load_explicit(
        &graph->playbackFIRHotSwapState, memory_order_acquire);
    diagnostics->activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    diagnostics->candidateInstalled = diagnostics->state
        == AMRPlaybackFIRHotSwapStateWarming
        || diagnostics->state == AMRPlaybackFIRHotSwapStateCrossfading
        || diagnostics->state == AMRPlaybackFIRHotSwapStateCanceling;
    diagnostics->rollbackBankAvailable = atomic_load_explicit(
        &graph->playbackFIRRollbackEligible, memory_order_acquire);
    diagnostics->rollbackTransaction = atomic_load_explicit(
        &graph->playbackFIRRollbackTransaction, memory_order_relaxed);
    diagnostics->warmupFramesRemaining = atomic_load_explicit(
        &graph->playbackFIRWarmupFramesRemaining, memory_order_relaxed);
    diagnostics->crossfadeFramesRemaining = atomic_load_explicit(
        &graph->playbackFIRCrossfadeFramesRemaining, memory_order_relaxed);
    diagnostics->bankBMix = AMRBitsFloat(atomic_load_explicit(
        &graph->playbackFIRBankBMixBits, memory_order_relaxed));
    diagnostics->generation = atomic_load_explicit(
        &graph->playbackFIRHotSwapGeneration, memory_order_relaxed);
    diagnostics->completedSwapCount = atomic_load_explicit(
        &graph->playbackFIRCompletedSwapCount, memory_order_relaxed);
    diagnostics->canceledSwapCount = atomic_load_explicit(
        &graph->playbackFIRCanceledSwapCount, memory_order_relaxed);
    diagnostics->failedSwapCount = atomic_load_explicit(
        &graph->playbackFIRFailedSwapCount, memory_order_relaxed);
}

static void AMRDeviceGraphCopyPlaybackFIRSlotToOutput(
    AMRDeviceGraph *graph,
    uint32_t slot,
    uint32_t frames) {
    for (uint32_t lane = 0; lane < graph->playbackFIRLaneCount; ++lane) {
        const uint32_t logical = graph->playbackFIRLogicalOutputIndices[lane];
        memcpy(
            graph->outputScratch->mBuffers[logical].mData,
            graph->playbackFIROutputPointers[slot][lane],
            (size_t)frames * sizeof(float));
    }
}

static bool AMRDeviceGraphPlaybackFIRBankFaulted(
    AMRDeviceGraph *graph,
    uint32_t slot,
    uint32_t frames) {
    AMRFIRBank *bank = graph->playbackFIRBanks[slot];
    if (bank == NULL) { return true; }
    const uint64_t overloads = AMRFIRBankGetOverloadSampleCount(bank);
    const uint64_t nonFinite = AMRFIRBankGetNonFiniteSampleCount(bank);
    const uint64_t protectionFallbacks = AMRFIRBankGetProtectionFallbackCount(bank);
    const bool faulted = overloads > graph->playbackFIRObservedOverloadCount[slot]
        || nonFinite > graph->playbackFIRObservedNonFiniteCount[slot]
        || protectionFallbacks
            > graph->playbackFIRObservedProtectionFallbackCount[slot];
    if (protectionFallbacks
        > graph->playbackFIRObservedProtectionFallbackCount[slot]) {
        atomic_fetch_add_explicit(
            &graph->playbackFIRAutomaticDryFallbackCount,
            protectionFallbacks
                - graph->playbackFIRObservedProtectionFallbackCount[slot],
            memory_order_relaxed);
    } else if (faulted && AMRFIRBankGetTargetWetMix(bank) > 0.0f) {
        AMRFIRBankSetWetMix(bank, 0.0f, frames);
        atomic_fetch_add_explicit(
            &graph->playbackFIRAutomaticDryFallbackCount, 1, memory_order_relaxed);
    }
    graph->playbackFIRObservedOverloadCount[slot] = overloads;
    graph->playbackFIRObservedNonFiniteCount[slot] = nonFinite;
    graph->playbackFIRObservedProtectionFallbackCount[slot] = protectionFallbacks;
    return faulted;
}

static void AMRDeviceGraphProcessPlaybackFIR(AMRDeviceGraph *graph, uint32_t frames, bool integratedBass) {
    if (graph == NULL || frames == 0 || frames > graph->maximumFrames) { return; }
    uint32_t state = atomic_load_explicit(
        &graph->playbackFIRHotSwapState, memory_order_acquire);
    if (state == AMRPlaybackFIRHotSwapStateUnavailable) { return; }
    const uint32_t activeSlot = atomic_load_explicit(
        &graph->playbackFIRActiveSlot, memory_order_acquire);
    AMRFIRBank *active = graph->playbackFIRBanks[activeSlot];
    if (active == NULL) { return; }
    const bool frameMismatch = graph->firQualifiedCallbackFrames != 0
        && frames != graph->firQualifiedCallbackFrames;
    if (frameMismatch && (AMRFIRBankGetTargetWetMix(active) > 0.0f
                          || AMRFIRBankGetCurrentWetMix(active) > 0.0f)) {
        AMRFIRBankSetWetMix(active, 0.0f, 0);
        atomic_fetch_add_explicit(
            &graph->playbackFIRAutomaticDryFallbackCount, 1, memory_order_relaxed);
    }
    float laneLimits[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t lane = 0; lane < graph->playbackFIRLaneCount; ++lane) {
        const uint32_t logical = graph->playbackFIRLogicalOutputIndices[lane];
        if (integratedBass) {
            laneLimits[lane] = AMRMatrixUsesIntegratedBassHeadroom(graph->matrix, logical)
                ? AMR_INTEGRATED_BASS_INTERNAL_LIMIT : 0;
        }
        memcpy(
            (float *)graph->playbackFIRInputPointers[lane],
            graph->outputScratch->mBuffers[logical].mData,
            (size_t)frames * sizeof(float));
    }
    AMRFIRBankProcessPlanarWithLimits(
        active,
        graph->playbackFIRInputPointers,
        graph->playbackFIROutputPointers[activeSlot],
        frames, integratedBass ? laneLimits : NULL);
    (void)AMRDeviceGraphPlaybackFIRBankFaulted(graph, activeSlot, frames);

    if (state == AMRPlaybackFIRHotSwapStatePreparing ||
        state == AMRPlaybackFIRHotSwapStateStable) {
        AMRDeviceGraphCopyPlaybackFIRSlotToOutput(graph, activeSlot, frames);
        return;
    }
    const uint32_t candidateSlot = graph->playbackFIRCandidateSlot;
    AMRFIRBank *candidate = graph->playbackFIRBanks[candidateSlot];
    if (candidate == NULL) {
        AMRDeviceGraphCopyPlaybackFIRSlotToOutput(graph, activeSlot, frames);
        graph->playbackFIRWarmupFramesRemaining = 0;
        graph->playbackFIRCrossfadeFramesRemaining = 0;
        atomic_store_explicit(
            &graph->playbackFIRRollbackTransaction, false, memory_order_relaxed);
        atomic_fetch_add_explicit(
            &graph->playbackFIRFailedSwapCount, 1, memory_order_relaxed);
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return;
    }
    if (frameMismatch) { AMRFIRBankSetWetMix(candidate, 0.0f, 0); }
    AMRFIRBankProcessPlanarWithLimits(
        candidate,
        graph->playbackFIRInputPointers,
        graph->playbackFIROutputPointers[candidateSlot],
        frames, integratedBass ? laneLimits : NULL);
    const bool candidateFaulted = AMRDeviceGraphPlaybackFIRBankFaulted(
        graph, candidateSlot, frames) || frameMismatch;
    const bool cancelRequested = atomic_exchange_explicit(
        &graph->playbackFIRCancelRequested, false, memory_order_acq_rel);

    if (state == AMRPlaybackFIRHotSwapStateWarming) {
        AMRDeviceGraphCopyPlaybackFIRSlotToOutput(graph, activeSlot, frames);
        if (cancelRequested || candidateFaulted) {
            graph->playbackFIRWarmupFramesRemaining = 0;
            graph->playbackFIRCrossfadeFramesRemaining = 0;
            atomic_store_explicit(
                &graph->playbackFIRRollbackTransaction, false, memory_order_relaxed);
            atomic_store_explicit(&graph->playbackFIRRetiredAvailable, true, memory_order_release);
            atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
            atomic_fetch_add_explicit(
                candidateFaulted ? &graph->playbackFIRFailedSwapCount
                    : &graph->playbackFIRCanceledSwapCount,
                1,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->playbackFIRHotSwapState,
                AMRPlaybackFIRHotSwapStateStable,
                memory_order_release);
            return;
        }
        graph->playbackFIRWarmupFramesRemaining =
            frames >= graph->playbackFIRWarmupFramesRemaining
                ? 0 : graph->playbackFIRWarmupFramesRemaining - frames;
        if (graph->playbackFIRWarmupFramesRemaining == 0) {
            const float target = candidateSlot == 1 ? 1.0f : 0.0f;
            graph->playbackFIRCrossfadeFramesRemaining =
                graph->playbackFIRRequestedCrossfadeFrames;
            graph->playbackFIRCrossfadeStep =
                (target - graph->playbackFIRBankBMix)
                / (float)graph->playbackFIRRequestedCrossfadeFrames;
            atomic_store_explicit(
                &graph->playbackFIRHotSwapState,
                AMRPlaybackFIRHotSwapStateCrossfading,
                memory_order_release);
        }
        return;
    }

    if (candidateFaulted) {
        // Never blend a candidate block that has just tripped overload or
        // non-finite diagnostics. Safety takes precedence over a smooth abort.
        AMRDeviceGraphCopyPlaybackFIRSlotToOutput(graph, activeSlot, frames);
        graph->playbackFIRBankBMix = activeSlot == 1 ? 1.0f : 0.0f;
        graph->playbackFIRWarmupFramesRemaining = 0;
        graph->playbackFIRCrossfadeFramesRemaining = 0;
        atomic_store_explicit(
            &graph->playbackFIRRollbackTransaction, false, memory_order_relaxed);
        atomic_store_explicit(
            &graph->playbackFIRBankBMixBits,
            AMRFloatBits(graph->playbackFIRBankBMix),
            memory_order_relaxed);
        atomic_store_explicit(
            &graph->playbackFIRRetiredAvailable, true, memory_order_release);
        atomic_store_explicit(
            &graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
        atomic_fetch_add_explicit(
            &graph->playbackFIRFailedSwapCount, 1, memory_order_relaxed);
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
        return;
    } else if (cancelRequested && state != AMRPlaybackFIRHotSwapStateCanceling) {
        atomic_fetch_add_explicit(
            &graph->playbackFIRCanceledSwapCount, 1, memory_order_relaxed);
        state = AMRPlaybackFIRHotSwapStateCanceling;
    }
    if (state == AMRPlaybackFIRHotSwapStateCanceling) {
        const float activeMix = activeSlot == 1 ? 1.0f : 0.0f;
        if (atomic_load_explicit(
                &graph->playbackFIRHotSwapState, memory_order_relaxed)
                != AMRPlaybackFIRHotSwapStateCanceling) {
            graph->playbackFIRCrossfadeFramesRemaining =
                graph->playbackFIRRequestedCrossfadeFrames;
            graph->playbackFIRCrossfadeStep =
                (activeMix - graph->playbackFIRBankBMix)
                / (float)graph->playbackFIRRequestedCrossfadeFrames;
            atomic_store_explicit(
                &graph->playbackFIRHotSwapState,
                AMRPlaybackFIRHotSwapStateCanceling,
                memory_order_release);
        }
    }

    const float targetMix = state == AMRPlaybackFIRHotSwapStateCanceling
        ? (activeSlot == 1 ? 1.0f : 0.0f)
        : (candidateSlot == 1 ? 1.0f : 0.0f);
    uint32_t crossfadeRemaining = atomic_load_explicit(
        &graph->playbackFIRCrossfadeFramesRemaining, memory_order_relaxed);
    for (uint32_t frame = 0; frame < frames; ++frame) {
        if (crossfadeRemaining > 0) {
            graph->playbackFIRBankBMix += graph->playbackFIRCrossfadeStep;
            --crossfadeRemaining;
            if (crossfadeRemaining == 0) {
                graph->playbackFIRBankBMix = targetMix;
            }
        }
        const float mixB = graph->playbackFIRBankBMix;
        for (uint32_t lane = 0; lane < graph->playbackFIRLaneCount; ++lane) {
            const float a = graph->playbackFIROutputPointers[0][lane][frame];
            const float b = graph->playbackFIROutputPointers[1][lane][frame];
            const uint32_t logical = graph->playbackFIRLogicalOutputIndices[lane];
            ((float *)graph->outputScratch->mBuffers[logical].mData)[frame]
                = a + (b - a) * mixB;
        }
    }
    atomic_store_explicit(
        &graph->playbackFIRCrossfadeFramesRemaining, crossfadeRemaining, memory_order_relaxed);
    atomic_store_explicit(
        &graph->playbackFIRBankBMixBits,
        AMRFloatBits(graph->playbackFIRBankBMix),
        memory_order_relaxed);
    if (crossfadeRemaining == 0) {
        if (state == AMRPlaybackFIRHotSwapStateCanceling) {
            atomic_store_explicit(&graph->playbackFIRRetiredAvailable, true, memory_order_release);
            atomic_store_explicit(&graph->playbackFIRRollbackEligible, false, memory_order_relaxed);
        } else {
            atomic_store_explicit(
                &graph->playbackFIRActiveSlot, candidateSlot, memory_order_release);
            atomic_store_explicit(&graph->playbackFIRRetiredAvailable, true, memory_order_release);
            atomic_store_explicit(&graph->playbackFIRRollbackEligible, true, memory_order_release);
            atomic_fetch_add_explicit(
                &graph->playbackFIRHotSwapGeneration, 1, memory_order_relaxed);
            atomic_fetch_add_explicit(
                &graph->playbackFIRCompletedSwapCount, 1, memory_order_relaxed);
        }
        atomic_store_explicit(
            &graph->playbackFIRRollbackTransaction, false, memory_order_relaxed);
        atomic_store_explicit(
            &graph->playbackFIRHotSwapState,
            AMRPlaybackFIRHotSwapStateStable,
            memory_order_release);
    }
}

bool AMRDeviceGraphSetOutputTrim(AMRDeviceGraph *graph,
                                 uint32_t logicalOutputChannel,
                                 float linearGain,
                                 uint32_t rampFrames) {
    if (graph == NULL || logicalOutputChannel >= graph->logicalOutputChannels ||
        !isfinite(linearGain) || linearGain <= 0.0f || linearGain > 1.0f ||
        rampFrames == 0 || rampFrames > 0x3fffffffu) {
        return false;
    }
    atomic_store_explicit(&graph->outputTrimCanPrime, false, memory_order_release);
    uint64_t sequence = atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) != 0 || !atomic_compare_exchange_strong_explicit(
            &graph->outputTrimSnapshotSequence, &sequence, sequence + 1,
            memory_order_acq_rel, memory_order_acquire)) {
        return false;
    }
    atomic_store_explicit(&graph->outputTrimCommands[logicalOutputChannel],
                          AMROutputTrimCommand(linearGain, rampFrames),
                          memory_order_relaxed);
    atomic_store_explicit(
        &graph->outputTrimSnapshotSequence, sequence + 2, memory_order_release);
    return true;
}

bool AMRDeviceGraphSetLFEPlaybackSnapshot(AMRDeviceGraph *graph,
                                        const float *linearGains,
                                        const uint32_t *modes,
                                        uint32_t channelCount,
                                        uint32_t rampFrames,
                                        bool prime) {
    if (!graph || !linearGains || !modes || channelCount != graph->logicalOutputChannels ||
        (!prime && rampFrames == 0) || rampFrames > 0x3fffffffu) { return false; }
    for (uint32_t ch = 0; ch < channelCount; ++ch) {
        if (modes[ch] > 2 || !isfinite(linearGains[ch]) || linearGains[ch] <= 0 ||
            linearGains[ch] > (modes[ch] == 2 ? 3.1622777f : 1.0f)) { return false; }
    }
    if (prime) {
        bool canPrime = true;
        if (!atomic_compare_exchange_strong_explicit(&graph->outputTrimCanPrime,
            &canPrime, false, memory_order_acq_rel, memory_order_acquire)) { return false; }
    } else {
        atomic_store_explicit(&graph->outputTrimCanPrime, false, memory_order_release);
    }
    uint64_t sequence = atomic_load_explicit(&graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) || !atomic_compare_exchange_strong_explicit(
        &graph->outputTrimSnapshotSequence, &sequence, sequence + 1,
        memory_order_acq_rel, memory_order_acquire)) { return false; }
    for (uint32_t ch = 0; ch < channelCount; ++ch) {
        const uint64_t command = AMROutputTrimCommand(linearGains[ch],
            (prime ? 0 : rampFrames) | (modes[ch] << 30));
        atomic_store_explicit(&graph->outputTrimCommands[ch], command, memory_order_relaxed);
        if (prime) {
            graph->outputTrimPendingCommands[ch] = command;
            graph->outputTrimObservedCommands[ch] = command;
            graph->outputTrimCurrentGains[ch] = linearGains[ch];
            graph->outputTrimSteps[ch] = 0;
            graph->outputTrimFramesRemaining[ch] = 0;
            atomic_store_explicit(&graph->outputTrimCurrentBits[ch], AMRFloatBits(linearGains[ch]), memory_order_relaxed);
            atomic_store_explicit(&graph->lfeProtection[ch].mode, modes[ch], memory_order_relaxed);
        }
    }
    if (prime) { graph->outputTrimObservedSnapshotSequence = sequence + 2; }
    atomic_store_explicit(&graph->outputTrimSnapshotSequence, sequence + 2, memory_order_release);
    return true;
}

void AMRDeviceGraphGetLFEProtectionDiagnostics(const AMRDeviceGraph *graph,
                                              uint32_t channel,
                                              uint64_t *limitedSamples,
                                              uint64_t *gatedBlocks,
                                              float *reductionDB,
                                              uint32_t *mode) {
    if (limitedSamples) { *limitedSamples = 0; }
    if (gatedBlocks) { *gatedBlocks = 0; }
    if (reductionDB) { *reductionDB = 0; }
    if (mode) { *mode = 0; }
    if (!graph || channel >= graph->logicalOutputChannels) { return; }
    const struct AMRLFEProtection *state = &graph->lfeProtection[channel];
    if (limitedSamples) { *limitedSamples = atomic_load_explicit(&state->limitedSamples, memory_order_relaxed); }
    if (gatedBlocks) { *gatedBlocks = atomic_load_explicit(&state->gatedBlocks, memory_order_relaxed); }
    if (reductionDB) { *reductionDB = AMRBitsFloat(atomic_load_explicit(&state->reductionBits, memory_order_relaxed)); }
    if (mode) { *mode = atomic_load_explicit(&state->mode, memory_order_relaxed); }
}

bool AMRDeviceGraphSetOutputTrimSnapshot(AMRDeviceGraph *graph,
                                         const float *linearGains,
                                         uint32_t channelCount,
                                         uint32_t rampFrames) {
    if (graph == NULL || linearGains == NULL || rampFrames == 0 || rampFrames > 0x3fffffffu ||
        channelCount != graph->logicalOutputChannels) {
        return false;
    }
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        if (!isfinite(linearGains[channel]) || linearGains[channel] <= 0.0f ||
            linearGains[channel] > 1.0f) {
            return false;
        }
    }
    atomic_store_explicit(&graph->outputTrimCanPrime, false, memory_order_release);
    uint64_t sequence = atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) != 0 || !atomic_compare_exchange_strong_explicit(
            &graph->outputTrimSnapshotSequence, &sequence, sequence + 1,
            memory_order_acq_rel, memory_order_acquire)) {
        return false;
    }
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        atomic_store_explicit(&graph->outputTrimCommands[channel],
                              AMROutputTrimCommand(linearGains[channel], rampFrames),
                              memory_order_relaxed);
    }
    atomic_store_explicit(
        &graph->outputTrimSnapshotSequence, sequence + 2, memory_order_release);
    return true;
}

bool AMRDeviceGraphPrimeOutputTrimSnapshot(AMRDeviceGraph *graph,
                                           const float *linearGains,
                                           uint32_t channelCount) {
    if (graph == NULL || linearGains == NULL ||
        channelCount != graph->logicalOutputChannels) {
        return false;
    }
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        if (!isfinite(linearGains[channel]) || linearGains[channel] <= 0.0f ||
            linearGains[channel] > 1.0f) {
            return false;
        }
    }
    bool canPrime = true;
    if (!atomic_compare_exchange_strong_explicit(
            &graph->outputTrimCanPrime, &canPrime, false,
            memory_order_acq_rel, memory_order_acquire)) {
        return false;
    }
    uint64_t sequence = atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) != 0 || !atomic_compare_exchange_strong_explicit(
            &graph->outputTrimSnapshotSequence, &sequence, sequence + 1,
            memory_order_acq_rel, memory_order_acquire)) {
        return false;
    }
    for (uint32_t channel = 0; channel < channelCount; ++channel) {
        const uint64_t command = AMROutputTrimCommand(linearGains[channel], 0);
        atomic_store_explicit(
            &graph->outputTrimCommands[channel], command, memory_order_relaxed);
        graph->outputTrimPendingCommands[channel] = command;
        graph->outputTrimObservedCommands[channel] = command;
        graph->outputTrimCurrentGains[channel] = linearGains[channel];
        graph->outputTrimSteps[channel] = 0.0f;
        graph->outputTrimFramesRemaining[channel] = 0;
        atomic_store_explicit(
            &graph->outputTrimCurrentBits[channel],
            AMRFloatBits(linearGains[channel]),
            memory_order_relaxed);
    }
    graph->outputTrimObservedSnapshotSequence = sequence + 2;
    atomic_store_explicit(
        &graph->outputTrimSnapshotSequence, sequence + 2, memory_order_release);
    return true;
}

void AMRDeviceGraphClearOutputTrims(AMRDeviceGraph *graph, uint32_t rampFrames) {
    if (graph == NULL || rampFrames == 0 || rampFrames > 0x3fffffffu) { return; }
    atomic_store_explicit(&graph->outputTrimCanPrime, false, memory_order_release);
    uint64_t sequence = atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) != 0 || !atomic_compare_exchange_strong_explicit(
            &graph->outputTrimSnapshotSequence, &sequence, sequence + 1,
            memory_order_acq_rel, memory_order_acquire)) {
        return;
    }
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        atomic_store_explicit(
            &graph->outputTrimCommands[channel],
            AMROutputTrimCommand(1.0f, rampFrames),
            memory_order_relaxed);
    }
    atomic_store_explicit(
        &graph->outputTrimSnapshotSequence, sequence + 2, memory_order_release);
}

float AMRDeviceGraphGetOutputTrim(const AMRDeviceGraph *graph,
                                  uint32_t logicalOutputChannel,
                                  bool target) {
    if (graph == NULL || logicalOutputChannel >= graph->logicalOutputChannels) {
        return 0.0f;
    }
    if (target) {
        return AMROutputTrimCommandGain(atomic_load_explicit(
            &graph->outputTrimCommands[logicalOutputChannel], memory_order_acquire));
    }
    return AMRBitsFloat(atomic_load_explicit(
        &graph->outputTrimCurrentBits[logicalOutputChannel], memory_order_relaxed));
}

float AMRDeviceGraphConsumeOutputPostTrimPeak(AMRDeviceGraph *graph,
                                               uint32_t logicalOutputChannel) {
    if (graph == NULL || logicalOutputChannel >= graph->logicalOutputChannels) {
        return 0.0f;
    }
    return AMRBitsFloat(atomic_exchange_explicit(
        &graph->outputPostTrimPeakBits[logicalOutputChannel],
        AMRFloatBits(0.0f),
        memory_order_relaxed));
}

float AMRDeviceGraphGetOutputPostTrimHeldPeak(const AMRDeviceGraph *graph,
                                              uint32_t logicalOutputChannel) {
    if (graph == NULL || logicalOutputChannel >= graph->logicalOutputChannels) {
        return 0.0f;
    }
    return AMRBitsFloat(atomic_load_explicit(
        &graph->outputPostTrimHeldPeakBits[logicalOutputChannel],
        memory_order_relaxed));
}

void AMRDeviceGraphResetOutputPostTrimHeldPeaks(AMRDeviceGraph *graph) {
    if (graph == NULL) { return; }
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        atomic_store_explicit(
            &graph->outputPostTrimHeldPeakBits[channel],
            AMRFloatBits(0.0f),
            memory_order_relaxed);
        atomic_store_explicit(&graph->flowRawMatrixPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowCorrectedMatrixPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowPostFIRPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowRawMatrixHeldPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowCorrectedMatrixHeldPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowPostFIRHeldPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowMatrixOverRangeCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowTimingOverRangeCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowFIRBypassMismatchCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowTrimViolationCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowHardwareCopyMismatchCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowHardwareOverRangeCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowHardwareNonFiniteCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowOutputUnderrunCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowOutputDroppedFrameCount[channel], 0, memory_order_relaxed);
        atomic_store_explicit(&graph->flowHardwareBufferPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
        atomic_store_explicit(&graph->flowHardwareBufferHeldPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed);
    }
}

void AMRDeviceGraphConsumeAudioFlowDiagnostics(
    AMRDeviceGraph *graph,
    uint32_t logicalOutputChannel,
    AMRAudioFlowChannelDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL || logicalOutputChannel >= graph->logicalOutputChannels) { return; }
    const uint32_t channel = logicalOutputChannel;
    diagnostics->integratedBassHeadroom = AMRMatrixUsesIntegratedBassHeadroom(graph->matrix, channel);
    diagnostics->callbackIndex = atomic_load_explicit(
        &graph->outputCallbackCount, memory_order_relaxed);
    diagnostics->matrixOverRangeCount = atomic_load_explicit(
        &graph->flowMatrixOverRangeCount[channel], memory_order_relaxed);
    diagnostics->timingOverRangeCount = atomic_load_explicit(
        &graph->flowTimingOverRangeCount[channel], memory_order_relaxed);
    diagnostics->firBypassMismatchCount = atomic_load_explicit(
        &graph->flowFIRBypassMismatchCount[channel], memory_order_relaxed);
    diagnostics->trimViolationCount = atomic_load_explicit(
        &graph->flowTrimViolationCount[channel], memory_order_relaxed);
    diagnostics->hardwareCopyMismatchCount = atomic_load_explicit(
        &graph->flowHardwareCopyMismatchCount[channel], memory_order_relaxed);
    diagnostics->hardwareOverRangeCount = atomic_load_explicit(
        &graph->flowHardwareOverRangeCount[channel], memory_order_relaxed);
    diagnostics->hardwareNonFiniteCount = atomic_load_explicit(
        &graph->flowHardwareNonFiniteCount[channel], memory_order_relaxed);
    diagnostics->outputUnderrunCount = atomic_load_explicit(
        &graph->flowOutputUnderrunCount[channel], memory_order_relaxed);
    diagnostics->outputDroppedFrameCount = atomic_load_explicit(
        &graph->flowOutputDroppedFrameCount[channel], memory_order_relaxed);
    diagnostics->rawMatrixPeak = AMRBitsFloat(atomic_exchange_explicit(
        &graph->flowRawMatrixPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->correctedMatrixPeak = AMRBitsFloat(atomic_exchange_explicit(
        &graph->flowCorrectedMatrixPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->postFIRPeak = AMRBitsFloat(atomic_exchange_explicit(
        &graph->flowPostFIRPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->postTrimPeak = AMRDeviceGraphConsumeOutputPostTrimPeak(graph, channel);
    diagnostics->hardwareBufferPeak = AMRBitsFloat(atomic_exchange_explicit(
        &graph->flowHardwareBufferPeakBits[channel], AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->rawMatrixHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &graph->flowRawMatrixHeldPeakBits[channel], memory_order_relaxed));
    diagnostics->correctedMatrixHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &graph->flowCorrectedMatrixHeldPeakBits[channel], memory_order_relaxed));
    diagnostics->postFIRHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &graph->flowPostFIRHeldPeakBits[channel], memory_order_relaxed));
    diagnostics->postTrimHeldPeak = AMRDeviceGraphGetOutputPostTrimHeldPeak(graph, channel);
    diagnostics->hardwareBufferHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &graph->flowHardwareBufferHeldPeakBits[channel], memory_order_relaxed));
}

uint64_t AMRDeviceGraphGetOutputTrimSnapshotGeneration(const AMRDeviceGraph *graph) {
    if (graph == NULL) { return 0; }
    return atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire) / 2;
}

static void AMRDeviceGraphProcessLoudness(AMRDeviceGraph *graph, uint32_t frames) {
    if (graph == NULL || graph->loudness == NULL || graph->outputScratch == NULL ||
        frames == 0 || frames > graph->maximumFrames) {
        return;
    }
    const float *inputs[AMR_MAX_CHANNEL_COUNT];
    float *outputs[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        float *samples = (float *)graph->outputScratch->mBuffers[channel].mData;
        inputs[channel] = samples;
        outputs[channel] = samples;
    }
    AMRLoudnessProcessPlanar(graph->loudness, inputs, outputs, frames);
}

static void AMRDeviceGraphApplyOutputTrims(AMRDeviceGraph *graph, uint32_t frames) {
    if (graph == NULL || frames == 0) { return; }
    AMRLoudnessRuntimeDiagnostics loudnessDiagnostics = {0};
    AMRLoudnessGetDiagnostics(graph->loudness, &loudnessDiagnostics);
    const uint64_t sequence = atomic_load_explicit(
        &graph->outputTrimSnapshotSequence, memory_order_acquire);
    if ((sequence & 1u) == 0 && sequence != graph->outputTrimObservedSnapshotSequence) {
        for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
            graph->outputTrimPendingCommands[channel] = atomic_load_explicit(
                &graph->outputTrimCommands[channel], memory_order_relaxed);
        }
        atomic_thread_fence(memory_order_acquire);
        const uint64_t verifiedSequence = atomic_load_explicit(
            &graph->outputTrimSnapshotSequence, memory_order_acquire);
        if (verifiedSequence == sequence) {
            for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
                const uint64_t command = graph->outputTrimPendingCommands[channel];
                if (command == graph->outputTrimObservedCommands[channel]) { continue; }
                graph->lfeProtection[channel].previousMode = atomic_load_explicit(
                    &graph->lfeProtection[channel].mode, memory_order_relaxed);
                graph->outputTrimObservedCommands[channel] = command;
                const float target = AMROutputTrimCommandGain(command);
                const uint32_t rampFrames = AMROutputTrimCommandFrames(command);
                if (rampFrames == 0) {
                    graph->outputTrimCurrentGains[channel] = target;
                    graph->outputTrimSteps[channel] = 0.0f;
                    graph->outputTrimFramesRemaining[channel] = 0;
                } else {
                    graph->outputTrimSteps[channel] =
                        (target - graph->outputTrimCurrentGains[channel]) / (float)rampFrames;
                    graph->outputTrimFramesRemaining[channel] = rampFrames;
                }
            }
            graph->outputTrimObservedSnapshotSequence = sequence;
        }
    }
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        float *samples = (float *)graph->outputScratch->mBuffers[channel].mData;
        if (samples == NULL) { continue; }
        float preTrimPeak = 0.0f;
        float postTrimPeak = 0.0f;
        float maximumAppliedGain = graph->outputTrimCurrentGains[channel];
        const float target = AMROutputTrimCommandGain(
            graph->outputTrimObservedCommands[channel]);
        struct AMRLFEProtection *protection = &graph->lfeProtection[channel];
        const uint32_t requestedMode = AMROutputTrimCommandMode(
            graph->outputTrimObservedCommands[channel]);
        const bool integratedBass = AMRMatrixUsesIntegratedBassHeadroom(graph->matrix, channel);
        const uint32_t mode = integratedBass ? 2 : graph->outputTrimFramesRemaining[channel] > 0
            ? (requestedMode > protection->previousMode ? requestedMode : protection->previousMode)
            : requestedMode;
        const float release = mode == 2
            ? expf(-1.0f / (0.080f * (float)fmax(8000, graph->outputSampleRate))) : 0;
        float minimumEnvelope = 1;
        uint64_t limitedSampleCount = 0;
        bool nonFinite = false;
        for (uint32_t frame = 0; frame < frames; ++frame) {
            preTrimPeak = fmaxf(preTrimPeak, fabsf(samples[frame]));
            if (graph->outputTrimFramesRemaining[channel] > 0) {
                graph->outputTrimCurrentGains[channel] += graph->outputTrimSteps[channel];
                --graph->outputTrimFramesRemaining[channel];
                if (graph->outputTrimFramesRemaining[channel] == 0) {
                    graph->outputTrimCurrentGains[channel] = target;
                }
            }
            samples[frame] *= graph->outputTrimCurrentGains[channel];
            if (!isfinite(samples[frame])) {
                nonFinite = true;
                samples[frame] = 0;
            }
            if (mode == 2) {
                const float magnitude = fabsf(samples[frame]);
                const float required = magnitude > 0.999f ? 0.999f / magnitude : 1.0f;
                protection->envelope = fminf(required,
                    1.0f - (1.0f - protection->envelope) * release);
                if (protection->envelope < 0.99999f) {
                    ++limitedSampleCount;
                    minimumEnvelope = fminf(minimumEnvelope, protection->envelope);
                }
                samples[frame] *= protection->envelope;
            } else {
                protection->envelope = 1;
            }
            maximumAppliedGain = fmaxf(
                maximumAppliedGain, graph->outputTrimCurrentGains[channel]);
            postTrimPeak = fmaxf(postTrimPeak, fabsf(samples[frame]));
        }
        // No compression in strict mode. Unexpected overload fails closed
        // for the LFE block and is exposed to the UI, not silently clipped.
        if ((mode == 1 && postTrimPeak > 1.000001f) || (mode != 0 && nonFinite)) {
            memset(samples, 0, frames * sizeof(float));
            postTrimPeak = 0;
            atomic_fetch_add_explicit(&protection->gatedBlocks, 1, memory_order_relaxed);
        }
        atomic_store_explicit(&protection->mode, mode, memory_order_relaxed);
        if (limitedSampleCount) {
            atomic_fetch_add_explicit(&protection->limitedSamples, limitedSampleCount, memory_order_relaxed);
        }
        const float reduction = minimumEnvelope < 1 ? -20.0f * log10f(fmaxf(1e-12f, minimumEnvelope)) : 0;
        atomic_store_explicit(&protection->reductionBits, AMRFloatBits(reduction), memory_order_relaxed);
        AMRDeviceGraphUpdateAtomicPeak(
            &graph->flowPostFIRPeakBits[channel], preTrimPeak);
        AMRDeviceGraphUpdateAtomicPeak(
            &graph->flowPostFIRHeldPeakBits[channel], preTrimPeak);
        if (graph->playbackFIRBanks[0] == NULL && graph->playbackFIRBanks[1] == NULL &&
            loudnessDiagnostics.backend == AMRLoudnessBackendDisabled &&
            loudnessDiagnostics.transitionFramesRemaining == 0) {
            const float correctedPeak = AMRMatrixGetPeak(graph->matrix, false, channel);
            if (fabsf(preTrimPeak - correctedPeak) > 0.000001f) {
                atomic_fetch_add_explicit(
                    &graph->flowFIRBypassMismatchCount[channel], 1, memory_order_relaxed);
            }
        }
        const float permittedPostPeak = preTrimPeak * maximumAppliedGain + 0.000001f;
        if (postTrimPeak > permittedPostPeak) {
            atomic_fetch_add_explicit(
                &graph->flowTrimViolationCount[channel], 1, memory_order_relaxed);
        }
        AMRDeviceGraphUpdateAtomicPeak(
            &graph->outputPostTrimPeakBits[channel], postTrimPeak);
        AMRDeviceGraphUpdateAtomicPeak(
            &graph->outputPostTrimHeldPeakBits[channel], postTrimPeak);
        atomic_store_explicit(
            &graph->outputTrimCurrentBits[channel],
            AMRFloatBits(graph->outputTrimCurrentGains[channel]),
            memory_order_relaxed);
    }
}

void AMRDeviceGraphGetShadowProbeDiagnostics(
    const AMRDeviceGraph *graph,
    AMRShadowProbeDiagnostics *diagnostics) {
    if (diagnostics == NULL) { return; }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (graph == NULL) { return; }
    diagnostics->state = atomic_load_explicit(&graph->shadowProbeState, memory_order_acquire);
    diagnostics->backend = (uint32_t)graph->shadowProbeBackend;
    diagnostics->targetCallbackCount = graph->shadowProbeTargetCallbackCount;
    diagnostics->completedCallbackCount = atomic_load_explicit(
        &graph->shadowProbeCompletedCallbackCount, memory_order_acquire);
    diagnostics->deadlineMissCount = atomic_load_explicit(
        &graph->shadowProbeDeadlineMissCount, memory_order_relaxed);
    diagnostics->nonFiniteSampleCount = atomic_load_explicit(
        &graph->shadowProbeNonFiniteSampleCount, memory_order_relaxed);
    diagnostics->frameCapacityExceededCount = atomic_load_explicit(
        &graph->shadowProbeFrameCapacityExceededCount, memory_order_relaxed);
    diagnostics->firstFrameCount = atomic_load_explicit(
        &graph->shadowProbeFirstFrameCount, memory_order_relaxed);
    diagnostics->lastFrameCount = atomic_load_explicit(
        &graph->shadowProbeLastFrameCount, memory_order_relaxed);
    diagnostics->sampleRate = graph->outputSampleRate;
}

uint32_t AMRDeviceGraphCopyShadowProbeDurations(
    const AMRDeviceGraph *graph,
    uint64_t *probeNanoseconds,
    uint64_t *fullCallbackNanoseconds,
    uint32_t capacity) {
    if (graph == NULL || capacity == 0 ||
        atomic_load_explicit(&graph->shadowProbeState, memory_order_acquire)
            == AMRShadowProbeStateRunning) {
        return 0;
    }
    uint32_t count = atomic_load_explicit(
        &graph->shadowProbeCompletedCallbackCount, memory_order_acquire);
    if (count > capacity) { count = capacity; }
    if (probeNanoseconds != NULL) {
        memcpy(probeNanoseconds, graph->shadowProbeDurations, (size_t)count * sizeof(uint64_t));
    }
    if (fullCallbackNanoseconds != NULL) {
        memcpy(fullCallbackNanoseconds, graph->shadowProbeFullCallbackDurations,
               (size_t)count * sizeof(uint64_t));
    }
    return count;
}

static void AMRDeviceGraphRunShadowProbe(AMRDeviceGraph *graph, uint32_t frames) {
    if (graph == NULL || atomic_load_explicit(
        &graph->shadowProbeState, memory_order_acquire) != AMRShadowProbeStateRunning) {
        return;
    }
    const uint32_t index = atomic_load_explicit(
        &graph->shadowProbeCompletedCallbackCount, memory_order_relaxed);
    if (index >= graph->shadowProbeTargetCallbackCount ||
        index >= AMR_SHADOW_PROBE_MAX_CALLBACKS) {
        atomic_store_explicit(
            &graph->shadowProbeState, AMRShadowProbeStateComplete, memory_order_release);
        return;
    }
    if (frames == 0 || frames > graph->maximumFrames) {
        atomic_fetch_add_explicit(
            &graph->shadowProbeFrameCapacityExceededCount, 1, memory_order_relaxed);
        atomic_store_explicit(
            &graph->shadowProbeState, AMRShadowProbeStateComplete, memory_order_release);
        return;
    }
    const uint32_t firstFrames = atomic_load_explicit(
        &graph->shadowProbeFirstFrameCount, memory_order_relaxed);
    atomic_store_explicit(&graph->shadowProbeLastFrameCount, frames, memory_order_relaxed);
    if (firstFrames == 0) {
        atomic_store_explicit(&graph->shadowProbeFirstFrameCount, frames, memory_order_relaxed);
    } else if (firstFrames != frames) {
        // Finish in the timing recorder without counting a mixed-size sample.
        return;
    }
    const uint64_t start = mach_absolute_time();
    AMRPartitionedFIRProcess(
        graph->shadowProbeFIR,
        graph->shadowProbeInput,
        graph->shadowProbeOutput,
        frames
    );
    const uint64_t ticks = mach_absolute_time() - start;
    graph->shadowProbeDurations[index] = graph->timebase.denom != 0
        ? ticks * graph->timebase.numer / graph->timebase.denom
        : 0;
    uint64_t nonFinite = 0;
    for (uint32_t frame = 0; frame < frames; ++frame) {
        if (!isfinite(graph->shadowProbeOutput[frame])) { ++nonFinite; }
    }
    if (nonFinite > 0) {
        atomic_fetch_add_explicit(
            &graph->shadowProbeNonFiniteSampleCount, nonFinite, memory_order_relaxed);
    }
}

typedef struct AMROutputStageTimings {
    uint64_t inputNanoseconds;
    uint64_t matrixNanoseconds;
    uint64_t firNanoseconds;
    uint64_t primaryCopyNanoseconds;
    uint64_t shadowNanoseconds;
    uint64_t secondaryNanoseconds;
} AMROutputStageTimings;

static uint64_t AMRHostDurationNanoseconds(
    const AMRDeviceGraph *graph,
    uint64_t startHostTime,
    uint64_t endHostTime) {
    if (graph == NULL || endHostTime < startHostTime || graph->timebase.denom == 0) {
        return 0;
    }
    return (endHostTime - startHostTime) * graph->timebase.numer / graph->timebase.denom;
}

static void AMRRecordLastAndPeak(
    _Atomic(uint64_t) *last,
    _Atomic(uint64_t) *peak,
    uint64_t nanoseconds) {
    atomic_store_explicit(last, nanoseconds, memory_order_relaxed);
    uint64_t observed = atomic_load_explicit(peak, memory_order_relaxed);
    while (nanoseconds > observed && !atomic_compare_exchange_weak_explicit(
        peak,
        &observed,
        nanoseconds,
        memory_order_relaxed,
        memory_order_relaxed)) {}
}

static void AMRDeviceGraphRecordOutputTiming(AMRDeviceGraph *graph,
                                             uint64_t startHostTime,
                                             uint32_t frames,
                                             const AMROutputStageTimings *stages) {
    if (graph == NULL || startHostTime == 0 || graph->timebase.denom == 0) { return; }
    const uint64_t elapsedTicks = mach_absolute_time() - startHostTime;
    const uint64_t nanoseconds = elapsedTicks * graph->timebase.numer / graph->timebase.denom;
    const uint64_t callbackIndex = atomic_fetch_add_explicit(
        &graph->outputCallbackCount, 1, memory_order_relaxed) + 1;
    atomic_fetch_add_explicit(&graph->outputRenderedFrameCount, frames, memory_order_relaxed);
    atomic_fetch_add_explicit(&graph->outputTotalCallbackNanoseconds, nanoseconds, memory_order_relaxed);
    atomic_store_explicit(&graph->outputLastCallbackNanoseconds, nanoseconds, memory_order_relaxed);
    const AMROutputStageTimings emptyStages = {0};
    if (stages == NULL) { stages = &emptyStages; }
    AMRRecordLastAndPeak(
        &graph->outputLastInputStageNanoseconds,
        &graph->outputPeakInputStageNanoseconds,
        stages->inputNanoseconds);
    AMRRecordLastAndPeak(
        &graph->outputLastMatrixStageNanoseconds,
        &graph->outputPeakMatrixStageNanoseconds,
        stages->matrixNanoseconds);
    AMRRecordLastAndPeak(
        &graph->outputLastFIRStageNanoseconds,
        &graph->outputPeakFIRStageNanoseconds,
        stages->firNanoseconds);
    AMRRecordLastAndPeak(
        &graph->outputLastPrimaryCopyStageNanoseconds,
        &graph->outputPeakPrimaryCopyStageNanoseconds,
        stages->primaryCopyNanoseconds);
    AMRRecordLastAndPeak(
        &graph->outputLastShadowStageNanoseconds,
        &graph->outputPeakShadowStageNanoseconds,
        stages->shadowNanoseconds);
    AMRRecordLastAndPeak(
        &graph->outputLastSecondaryStageNanoseconds,
        &graph->outputPeakSecondaryStageNanoseconds,
        stages->secondaryNanoseconds);
    const uint32_t previousFrameCount = atomic_exchange_explicit(
        &graph->outputLastFrameCount, frames, memory_order_relaxed);
    uint64_t observedPeak = atomic_load_explicit(
        &graph->outputPeakCallbackNanoseconds, memory_order_relaxed);
    while (nanoseconds > observedPeak && !atomic_compare_exchange_weak_explicit(
        &graph->outputPeakCallbackNanoseconds,
        &observedPeak,
        nanoseconds,
        memory_order_relaxed,
        memory_order_relaxed)) {}
    if (graph->outputSampleRate > 0 && frames > 0) {
        const double deadlineNanoseconds = (double)frames / graph->outputSampleRate * 1.0e9;
        const double utilizationPPMDouble = (double)nanoseconds / deadlineNanoseconds * 1.0e6;
        const uint64_t utilizationPPM = utilizationPPMDouble < (double)UINT64_MAX
            ? (uint64_t)utilizationPPMDouble : UINT64_MAX;
        atomic_store_explicit(
            &graph->outputLastDeadlineUtilizationPPM, utilizationPPM, memory_order_relaxed);
        uint64_t observedUtilization = atomic_load_explicit(
            &graph->outputPeakDeadlineUtilizationPPM, memory_order_relaxed);
        while (utilizationPPM > observedUtilization && !atomic_compare_exchange_weak_explicit(
            &graph->outputPeakDeadlineUtilizationPPM,
            &observedUtilization,
            utilizationPPM,
            memory_order_relaxed,
            memory_order_relaxed)) {}
        const uint64_t previousStart = atomic_exchange_explicit(
            &graph->outputPreviousCallbackStartHostTime, startHostTime, memory_order_relaxed);
        if (previousStart != 0 && startHostTime > previousStart) {
            const uint64_t intervalTicks = startHostTime - previousStart;
            const uint64_t intervalNanoseconds =
                intervalTicks * graph->timebase.numer / graph->timebase.denom;
            const uint32_t intervalFrameCount = previousFrameCount > 0
                ? previousFrameCount : frames;
            const uint64_t expectedNanoseconds = (uint64_t)(
                (double)intervalFrameCount / graph->outputSampleRate * 1.0e9);
            const uint64_t deviationNanoseconds = intervalNanoseconds > expectedNanoseconds
                ? intervalNanoseconds - expectedNanoseconds
                : expectedNanoseconds - intervalNanoseconds;
            atomic_store_explicit(
                &graph->outputLastCallbackIntervalNanoseconds,
                intervalNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputLastCallbackIntervalDeviationNanoseconds,
                deviationNanoseconds,
                memory_order_relaxed);
            uint64_t observedDeviation = atomic_load_explicit(
                &graph->outputPeakCallbackIntervalDeviationNanoseconds,
                memory_order_relaxed);
            while (deviationNanoseconds > observedDeviation &&
                   !atomic_compare_exchange_weak_explicit(
                       &graph->outputPeakCallbackIntervalDeviationNanoseconds,
                       &observedDeviation,
                       deviationNanoseconds,
                       memory_order_relaxed,
                       memory_order_relaxed)) {}
        }
        if ((double)nanoseconds > deadlineNanoseconds) {
            atomic_fetch_add_explicit(&graph->outputDeadlineMissCount, 1, memory_order_relaxed);
            const uint64_t sequence = atomic_fetch_add_explicit(
                &graph->outputDeadlineMissEventSequence, 1, memory_order_relaxed) + 1;
            const uint32_t slotIndex =
                (uint32_t)((sequence - 1) % AMR_MAX_DEADLINE_MISS_EVENTS);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].sequence,
                0,
                memory_order_release);
            atomic_thread_fence(memory_order_release);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackIndex,
                callbackIndex,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackStartHostTime,
                startHostTime,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].callbackNanoseconds,
                nanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].deadlineNanoseconds,
                (uint64_t)deadlineNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].utilizationPPM,
                utilizationPPM,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].inputStageNanoseconds,
                stages->inputNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].matrixStageNanoseconds,
                stages->matrixNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].firStageNanoseconds,
                stages->firNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].primaryCopyStageNanoseconds,
                stages->primaryCopyNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].shadowStageNanoseconds,
                stages->shadowNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].secondaryStageNanoseconds,
                stages->secondaryNanoseconds,
                memory_order_relaxed);
            atomic_store_explicit(
                &graph->outputDeadlineMissEvents[slotIndex].sequence,
                sequence,
                memory_order_release);
        }
        if (atomic_load_explicit(
                &graph->shadowProbeState, memory_order_acquire) == AMRShadowProbeStateRunning) {
            const uint32_t probeFrames = atomic_load_explicit(
                &graph->shadowProbeFirstFrameCount, memory_order_relaxed);
            if (probeFrames == 0) { return; } // Probe started after this slice passed its DSP.
            if (frames != probeFrames) {
                atomic_store_explicit(
                    &graph->shadowProbeState, AMRShadowProbeStateComplete, memory_order_release);
                return;
            }
            const uint32_t index = atomic_load_explicit(
                &graph->shadowProbeCompletedCallbackCount, memory_order_relaxed);
            if (index < graph->shadowProbeTargetCallbackCount &&
                index < AMR_SHADOW_PROBE_MAX_CALLBACKS) {
                graph->shadowProbeFullCallbackDurations[index] = nanoseconds;
                const bool missedDeadline = (double)nanoseconds > deadlineNanoseconds;
                if (missedDeadline) {
                    atomic_fetch_add_explicit(
                        &graph->shadowProbeDeadlineMissCount, 1, memory_order_relaxed);
                }
                const uint32_t completed = index + 1;
                atomic_store_explicit(
                    &graph->shadowProbeCompletedCallbackCount, completed, memory_order_release);
                if (missedDeadline || completed >= graph->shadowProbeTargetCallbackCount) {
                    atomic_store_explicit(
                        &graph->shadowProbeState,
                        AMRShadowProbeStateComplete,
                        memory_order_release);
                }
            }
        }
    }
}

void AMRDeviceGraphDestroy(AMRDeviceGraph *graph) {
    if (graph == NULL) {
        return;
    }
    // The owner has already stopped all output callbacks before destruction.
    AMRProgramRecorder *program = atomic_load_explicit(&graph->programRecorder, memory_order_seq_cst);
    if (program) {
        AMRProgramRecorderRequestStop(program);
        AMRDeviceGraphDetachProgramRecorder(graph, program);
    }
    if (graph->retiringProgramRecorder) {
        AMRProgramRecorderSetDetached(graph->retiringProgramRecorder);
        AMRProgramRecorderRelease(graph->retiringProgramRecorder);
        graph->retiringProgramRecorder = NULL;
    }
    for (uint32_t index = 0; index < graph->inputCount; ++index) {
        AMRInputBridge *input = graph->inputs[index];
        if (input != NULL) {
            AMRPlanarBufferListDestroy(input->renderData);
            AMRPlanarBufferListDestroy(input->convertedData);
            AMRPlanarRingDestroy(&input->ring);
            free(input);
        }
    }
    for (uint32_t index = 0; index < graph->outputCount; ++index) {
        AMROutputBridge *output = graph->outputs[index];
        if (output != NULL) {
            AMRPlanarRingDestroy(&output->ring);
            free(output);
        }
    }
    AMRPlanarBufferListDestroy(graph->inputScratch);
    AMRPlanarBufferListDestroy(graph->outputScratch);
    AMRLoudnessDestroy(graph->loudness);
    AMRPartitionedFIRDestroy(graph->shadowProbeFIR);
    free(graph->shadowProbeInput);
    free(graph->shadowProbeOutput);
    free(graph->shadowProbeDurations);
    free(graph->shadowProbeFullCallbackDurations);
    free(graph->incidentInputSamples);
    free(graph->incidentOutputSamples);
    for (uint32_t slot = 0; slot < 2; ++slot) {
        if (graph->playbackFIRBanks[slot] != NULL) {
            AMRFIRBankEndProcessing(graph->playbackFIRBanks[slot]);
            AMRFIRBankDestroy(graph->playbackFIRBanks[slot]);
        }
    }
    free(graph->playbackFIRLogicalOutputIndices);
    free(graph->playbackFIRInputPointers);
    free(graph->playbackFIROutputPointers[0]);
    free(graph->playbackFIROutputPointers[1]);
    free(graph->playbackFIRInputStorage);
    free(graph->playbackFIROutputStorage[0]);
    free(graph->playbackFIROutputStorage[1]);
    free(graph->outputTrimCommands);
    free(graph->outputTrimPendingCommands);
    free(graph->outputTrimObservedCommands);
    free(graph->outputTrimCurrentGains);
    free(graph->outputTrimCurrentBits);
    free(graph->outputPostTrimPeakBits);
    free(graph->outputPostTrimHeldPeakBits);
    free(graph->flowRawMatrixPeakBits);
    free(graph->flowCorrectedMatrixPeakBits);
    free(graph->flowPostFIRPeakBits);
    free(graph->flowRawMatrixHeldPeakBits);
    free(graph->flowCorrectedMatrixHeldPeakBits);
    free(graph->flowPostFIRHeldPeakBits);
    free(graph->flowMatrixOverRangeCount);
    free(graph->flowTimingOverRangeCount);
    free(graph->flowFIRBypassMismatchCount);
    free(graph->flowTrimViolationCount);
    free(graph->flowHardwareCopyMismatchCount);
    free(graph->flowHardwareOverRangeCount);
    free(graph->flowHardwareNonFiniteCount);
    free(graph->flowOutputUnderrunCount);
    free(graph->flowOutputDroppedFrameCount);
    free(graph->flowHardwareBufferPeakBits);
    free(graph->flowHardwareBufferHeldPeakBits);
    free(graph->outputTrimSteps);
    free(graph->outputTrimFramesRemaining);
    free(graph->lfeProtection);
    free(graph);
}

static void AMRInitializeInputDiagnostics(AMRInputBridge *input) {
    atomic_init(&input->callbackCount, 0);
    atomic_init(&input->capturedFrameCount, 0);
    atomic_init(&input->nonSilentCallbackCount, 0);
    atomic_init(&input->droppedFrameCount, 0);
    atomic_init(&input->underrunCount, 0);
    atomic_init(&input->lastRenderStatus, noErr);
    atomic_init(&input->lastConverterStatus, noErr);
    atomic_init(&input->capturedPeakBits, AMRFloatBits(0.0f));
    atomic_init(&input->capturedHeldPeakBits, AMRFloatBits(0.0f));
    atomic_init(&input->enginePeakBits, AMRFloatBits(0.0f));
    atomic_init(&input->engineHeldPeakBits, AMRFloatBits(0.0f));
    atomic_init(&input->capturedOverRangeCount, 0);
    atomic_init(&input->capturedNonFiniteCount, 0);
    atomic_init(&input->engineOverRangeCount, 0);
    atomic_init(&input->engineNonFiniteCount, 0);
}

AMRInputBridge *AMRDeviceGraphAddInput(AMRDeviceGraph *graph,
                                       AudioUnit unit,
                                       uint32_t physicalChannels,
                                       uint32_t logicalStart,
                                       uint32_t logicalChannels) {
    if (graph == NULL || unit == NULL || physicalChannels == 0 || logicalChannels == 0 ||
        logicalChannels > physicalChannels ||
        logicalStart + logicalChannels > graph->logicalInputChannels ||
        graph->inputCount >= AMR_MAX_ENDPOINTS) {
        return NULL;
    }
    AMRInputBridge *input = (AMRInputBridge *)calloc(1, sizeof(AMRInputBridge));
    if (input == NULL) {
        return NULL;
    }
    input->graph = graph;
    input->unit = unit;
    input->physicalChannels = physicalChannels;
    input->logicalStart = logicalStart;
    input->logicalChannels = logicalChannels;
    AMRInitializeInputDiagnostics(input);
    input->renderData = AMRPlanarBufferListCreate(physicalChannels, graph->maximumFrames);
    input->convertedData = AMRPlanarBufferListCreate(logicalChannels, graph->maximumFrames);
    if (input->renderData == NULL || input->convertedData == NULL ||
        !AMRPlanarRingInitialize(&input->ring, logicalChannels)) {
        AMRPlanarBufferListDestroy(input->renderData);
        AMRPlanarBufferListDestroy(input->convertedData);
        AMRPlanarRingDestroy(&input->ring);
        free(input);
        return NULL;
    }
    graph->inputs[graph->inputCount++] = input;
    return input;
}

AMRInputBridge *AMRDeviceGraphAddDeviceInput(AMRDeviceGraph *graph,
                                             uint32_t physicalChannels,
                                             uint32_t logicalStart,
                                             uint32_t logicalChannels) {
    if (graph == NULL || physicalChannels == 0 || logicalChannels == 0 ||
        logicalChannels > physicalChannels ||
        logicalStart + logicalChannels > graph->logicalInputChannels ||
        graph->inputCount >= AMR_MAX_ENDPOINTS) {
        return NULL;
    }
    AMRInputBridge *input = (AMRInputBridge *)calloc(1, sizeof(AMRInputBridge));
    if (input == NULL) {
        return NULL;
    }
    input->graph = graph;
    input->physicalChannels = physicalChannels;
    input->logicalStart = logicalStart;
    input->logicalChannels = logicalChannels;
    AMRInitializeInputDiagnostics(input);
    input->convertedData = AMRPlanarBufferListCreate(logicalChannels, graph->maximumFrames);
    if (input->convertedData == NULL || !AMRPlanarRingInitialize(&input->ring, logicalChannels)) {
        AMRPlanarBufferListDestroy(input->convertedData);
        AMRPlanarRingDestroy(&input->ring);
        free(input);
        return NULL;
    }
    graph->inputs[graph->inputCount++] = input;
    return input;
}

void AMRInputBridgeGetDiagnostics(AMRInputBridge *bridge,
                                  AMRInputBridgeDiagnostics *diagnostics) {
    if (diagnostics == NULL) {
        return;
    }
    memset(diagnostics, 0, sizeof(*diagnostics));
    if (bridge == NULL) {
        return;
    }
    diagnostics->callbackCount = atomic_load_explicit(&bridge->callbackCount, memory_order_relaxed);
    diagnostics->capturedFrameCount = atomic_load_explicit(&bridge->capturedFrameCount, memory_order_relaxed);
    diagnostics->nonSilentCallbackCount = atomic_load_explicit(&bridge->nonSilentCallbackCount, memory_order_relaxed);
    diagnostics->droppedFrameCount = atomic_load_explicit(&bridge->droppedFrameCount, memory_order_relaxed);
    diagnostics->underrunCount = atomic_load_explicit(&bridge->underrunCount, memory_order_relaxed);
    diagnostics->availableFrameCount = AMRPlanarRingAvailable(&bridge->ring);
    diagnostics->ringCapacityFrameCount = bridge->ring.capacity;
    diagnostics->lastRenderStatus = atomic_load_explicit(&bridge->lastRenderStatus, memory_order_relaxed);
    diagnostics->lastConverterStatus = atomic_load_explicit(&bridge->lastConverterStatus, memory_order_relaxed);
    diagnostics->capturedOverRangeCount = atomic_load_explicit(
        &bridge->capturedOverRangeCount, memory_order_relaxed);
    diagnostics->capturedNonFiniteCount = atomic_load_explicit(
        &bridge->capturedNonFiniteCount, memory_order_relaxed);
    diagnostics->engineOverRangeCount = atomic_load_explicit(
        &bridge->engineOverRangeCount, memory_order_relaxed);
    diagnostics->engineNonFiniteCount = atomic_load_explicit(
        &bridge->engineNonFiniteCount, memory_order_relaxed);
    diagnostics->capturedPeak = AMRBitsFloat(atomic_exchange_explicit(
        &bridge->capturedPeakBits, AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->capturedHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &bridge->capturedHeldPeakBits, memory_order_relaxed));
    diagnostics->enginePeak = AMRBitsFloat(atomic_exchange_explicit(
        &bridge->enginePeakBits, AMRFloatBits(0.0f), memory_order_relaxed));
    diagnostics->engineHeldPeak = AMRBitsFloat(atomic_load_explicit(
        &bridge->engineHeldPeakBits, memory_order_relaxed));
}

void AMRInputBridgeResetFlowDiagnostics(AMRInputBridge *bridge) {
    if (bridge == NULL) { return; }
    atomic_store_explicit(&bridge->capturedPeakBits, AMRFloatBits(0.0f), memory_order_relaxed);
    atomic_store_explicit(&bridge->capturedHeldPeakBits, AMRFloatBits(0.0f), memory_order_relaxed);
    atomic_store_explicit(&bridge->enginePeakBits, AMRFloatBits(0.0f), memory_order_relaxed);
    atomic_store_explicit(&bridge->engineHeldPeakBits, AMRFloatBits(0.0f), memory_order_relaxed);
    atomic_store_explicit(&bridge->capturedOverRangeCount, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->capturedNonFiniteCount, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->engineOverRangeCount, 0, memory_order_relaxed);
    atomic_store_explicit(&bridge->engineNonFiniteCount, 0, memory_order_relaxed);
}

bool AMRInputBridgeSetConverter(AMRInputBridge *bridge, AudioUnit converter) {
    if (bridge == NULL || converter == NULL) {
        return false;
    }
    bridge->converter = converter;
    return true;
}

OSStatus AMRInputConverterPullIOProc(void *inRefCon,
                                     AudioUnitRenderActionFlags *ioActionFlags,
                                     const AudioTimeStamp *inTimeStamp,
                                     UInt32 inBusNumber,
                                     UInt32 inNumberFrames,
                                     AudioBufferList *ioData) {
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;
    AMRInputBridge *input = (AMRInputBridge *)inRefCon;
    if (input == NULL || input->graph == NULL || ioData == NULL ||
        inNumberFrames > input->graph->maximumFrames) {
        return kAudio_ParamError;
    }
    AMRZeroABL(ioData);
    const uint64_t availableFrames = AMRPlanarRingAvailable(&input->ring);
    if (availableFrames < inNumberFrames) {
        atomic_fetch_add_explicit(&input->underrunCount, 1, memory_order_relaxed);
    }
    AMRPlanarRingReadToScratch(&input->ring, ioData, 0, inNumberFrames);
    return noErr;
}

AMROutputBridge *AMRDeviceGraphAddOutput(AMRDeviceGraph *graph,
                                         AudioUnit unit,
                                         uint32_t physicalChannels,
                                         uint32_t logicalStart,
                                         uint32_t logicalChannels,
                                         bool primary) {
    if (graph == NULL || unit == NULL || physicalChannels == 0 || logicalChannels == 0 ||
        logicalChannels > physicalChannels ||
        logicalStart + logicalChannels > graph->logicalOutputChannels ||
        graph->outputCount >= AMR_MAX_ENDPOINTS) {
        return NULL;
    }
    AMROutputBridge *output = (AMROutputBridge *)calloc(1, sizeof(AMROutputBridge));
    if (output == NULL) {
        return NULL;
    }
    output->graph = graph;
    output->unit = unit;
    output->physicalChannels = physicalChannels;
    output->logicalStart = logicalStart;
    output->logicalChannels = logicalChannels;
    output->primary = primary;
    if (!primary && !AMRPlanarRingInitialize(&output->ring, logicalChannels)) {
        free(output);
        return NULL;
    }
    graph->outputs[graph->outputCount++] = output;
    return output;
}

OSStatus AMRInputBridgeIOProc(void *inRefCon,
                              AudioUnitRenderActionFlags *ioActionFlags,
                              const AudioTimeStamp *inTimeStamp,
                              UInt32 inBusNumber,
                              UInt32 inNumberFrames,
                              AudioBufferList *ioData) {
    (void)inBusNumber;
    (void)ioData;
    AMRInputBridge *input = (AMRInputBridge *)inRefCon;
    if (input == NULL || input->graph == NULL || inNumberFrames > input->graph->maximumFrames) {
        return kAudio_ParamError;
    }
    atomic_fetch_add_explicit(&input->callbackCount, 1, memory_order_relaxed);
    for (uint32_t channel = 0; channel < input->renderData->mNumberBuffers; ++channel) {
        input->renderData->mBuffers[channel].mDataByteSize = inNumberFrames * (uint32_t)sizeof(float);
    }
    const OSStatus status = AudioUnitRender(
        input->unit,
        ioActionFlags,
        inTimeStamp,
        1,
        inNumberFrames,
        input->renderData
    );
    atomic_store_explicit(&input->lastRenderStatus, status, memory_order_relaxed);
    if (status == noErr) {
        atomic_fetch_add_explicit(&input->capturedFrameCount, inNumberFrames, memory_order_relaxed);
        AMRInputBridgeRecordPeak(
            input, input->renderData, 0, input->renderData->mNumberBuffers,
            inNumberFrames, true);
        if (AMRABLContainsSignal(input->renderData, inNumberFrames)) {
            atomic_fetch_add_explicit(&input->nonSilentCallbackCount, 1, memory_order_relaxed);
        }
        if (!AMRPlanarRingWriteFromABL(&input->ring, input->renderData, inNumberFrames)) {
            atomic_fetch_add_explicit(&input->droppedFrameCount, inNumberFrames, memory_order_relaxed);
        }
    }
    return status;
}

OSStatus AMRDeviceInputIOProc(AudioObjectID inDevice,
                              const AudioTimeStamp *inNow,
                              const AudioBufferList *inInputData,
                              const AudioTimeStamp *inInputTime,
                              AudioBufferList *outOutputData,
                              const AudioTimeStamp *inOutputTime,
                              void *inClientData) {
    (void)inDevice;
    (void)inNow;
    (void)inInputTime;
    (void)outOutputData;
    (void)inOutputTime;
    AMRInputBridge *input = (AMRInputBridge *)inClientData;
    if (input == NULL || input->graph == NULL || inInputData == NULL) {
        return kAudio_ParamError;
    }
    atomic_fetch_add_explicit(&input->callbackCount, 1, memory_order_relaxed);
    uint32_t frames = 0;
    bool hasBufferFrames = false;
    for (uint32_t index = 0; index < inInputData->mNumberBuffers; ++index) {
        const AudioBuffer *buffer = &inInputData->mBuffers[index];
        if (buffer->mData != NULL && buffer->mNumberChannels > 0) {
            const uint32_t candidate = buffer->mDataByteSize
                / ((uint32_t)sizeof(float) * buffer->mNumberChannels);
            if (!hasBufferFrames || candidate < frames) {
                frames = candidate;
                hasBufferFrames = true;
            }
        }
    }
    if (!hasBufferFrames || frames == 0) {
        return noErr;
    }
    if (frames > input->graph->maximumFrames) {
        return kAudio_ParamError;
    }
    atomic_fetch_add_explicit(&input->capturedFrameCount, frames, memory_order_relaxed);
    AMRInputBridgeRecordPeak(
        input, inInputData, 0, inInputData->mNumberBuffers, frames, true);
    if (AMRABLContainsSignal(inInputData, frames)) {
        atomic_fetch_add_explicit(&input->nonSilentCallbackCount, 1, memory_order_relaxed);
    }
    if (!AMRPlanarRingWriteFromABL(&input->ring, inInputData, frames)) {
        atomic_fetch_add_explicit(&input->droppedFrameCount, frames, memory_order_relaxed);
    }
    return noErr;
}

static void AMRRecordHardwareBufferPeak(AMRDeviceGraph *graph,
                                        uint32_t logicalChannel,
                                        float peak,
                                        uint64_t overRangeCount,
                                        uint64_t nonFiniteCount) {
    if (graph == NULL || logicalChannel >= graph->logicalOutputChannels) { return; }
    AMRDeviceGraphUpdateAtomicPeak(
        &graph->flowHardwareBufferPeakBits[logicalChannel], peak);
    AMRDeviceGraphUpdateAtomicPeak(
        &graph->flowHardwareBufferHeldPeakBits[logicalChannel], peak);
    if (overRangeCount > 0) {
        atomic_fetch_add_explicit(
            &graph->flowHardwareOverRangeCount[logicalChannel],
            overRangeCount,
            memory_order_relaxed);
    }
    if (nonFiniteCount > 0) {
        atomic_fetch_add_explicit(
            &graph->flowHardwareNonFiniteCount[logicalChannel],
            nonFiniteCount,
            memory_order_relaxed);
    }
}

static void AMRCopyScratchToOutput(const AMROutputBridge *output,
                                   const AudioBufferList *scratch,
                                   AudioBufferList *destination,
                                   uint32_t frames) {
    if (output == NULL || scratch == NULL || destination == NULL) {
        return;
    }
    const uint32_t channels = output->logicalChannels < destination->mNumberBuffers
        ? output->logicalChannels
        : destination->mNumberBuffers;
    for (uint32_t channel = 0; channel < channels; ++channel) {
        AudioBuffer *target = &destination->mBuffers[channel];
        const AudioBuffer *source = &scratch->mBuffers[output->logicalStart + channel];
        const uint32_t logicalChannel = output->logicalStart + channel;
        if (target->mData != NULL && source->mData != NULL && target->mNumberChannels == 1 &&
            target->mDataByteSize >= frames * (uint32_t)sizeof(float) &&
            source->mDataByteSize >= frames * (uint32_t)sizeof(float)) {
            memcpy(target->mData, source->mData, (size_t)frames * sizeof(float));
            const float *sourceSamples = (const float *)source->mData;
            const float *targetSamples = (const float *)target->mData;
            float peak = 0.0f;
            bool mismatch = false;
            uint64_t overRangeCount = 0;
            uint64_t nonFiniteCount = 0;
            for (uint32_t frame = 0; frame < frames; ++frame) {
                if (isfinite(targetSamples[frame])) {
                    const float magnitude = fabsf(targetSamples[frame]);
                    peak = fmaxf(peak, magnitude);
                    overRangeCount += magnitude > 1.0f ? 1u : 0u;
                } else {
                    ++nonFiniteCount;
                }
                mismatch = mismatch || targetSamples[frame] != sourceSamples[frame];
            }
            AMRRecordHardwareBufferPeak(
                output->graph, logicalChannel, peak, overRangeCount, nonFiniteCount);
            if (mismatch) {
                atomic_fetch_add_explicit(
                    &output->graph->flowHardwareCopyMismatchCount[logicalChannel],
                    1,
                    memory_order_relaxed);
            }
        } else {
            atomic_fetch_add_explicit(
                &output->graph->flowHardwareCopyMismatchCount[logicalChannel],
                1,
                memory_order_relaxed);
        }
    }
    for (uint32_t channel = channels; channel < output->logicalChannels; ++channel) {
        atomic_fetch_add_explicit(
            &output->graph->flowHardwareCopyMismatchCount[output->logicalStart + channel],
            1,
            memory_order_relaxed);
    }
}

static void AMRReadSecondaryOutput(AMROutputBridge *output,
                                   AudioBufferList *destination,
                                   uint32_t frames) {
    if (output == NULL || destination == NULL) {
        return;
    }
    const uint64_t read = atomic_load_explicit(&output->ring.readFrame, memory_order_relaxed);
    const uint64_t write = atomic_load_explicit(&output->ring.writeFrame, memory_order_acquire);
    const uint32_t available = (uint32_t)((write - read) < frames ? (write - read) : frames);
    if (!output->primed && available < frames) {
        return;
    }
    output->primed = true;
    const uint32_t channels = output->logicalChannels < destination->mNumberBuffers
        ? output->logicalChannels
        : destination->mNumberBuffers;
    for (uint32_t channel = 0; channel < channels; ++channel) {
        AudioBuffer *target = &destination->mBuffers[channel];
        const uint32_t logicalChannel = output->logicalStart + channel;
        if (available < frames) {
            atomic_fetch_add_explicit(
                &output->graph->flowOutputUnderrunCount[logicalChannel],
                1,
                memory_order_relaxed);
        }
        if (target->mData == NULL || target->mNumberChannels != 1 ||
            target->mDataByteSize < frames * (uint32_t)sizeof(float)) {
            atomic_fetch_add_explicit(
                &output->graph->flowHardwareCopyMismatchCount[logicalChannel],
                1,
                memory_order_relaxed);
            continue;
        }
        float *samples = (float *)target->mData;
        const float *plane = output->ring.samples + (size_t)channel * output->ring.capacity;
        float peak = 0.0f;
        bool mismatch = false;
        uint64_t overRangeCount = 0;
        uint64_t nonFiniteCount = 0;
        for (uint32_t frame = 0; frame < available; ++frame) {
            const float source = plane[(uint32_t)(read + frame) & (output->ring.capacity - 1)];
            samples[frame] = source;
            if (isfinite(samples[frame])) {
                const float magnitude = fabsf(samples[frame]);
                peak = fmaxf(peak, magnitude);
                overRangeCount += magnitude > 1.0f ? 1u : 0u;
            } else {
                ++nonFiniteCount;
            }
            mismatch = mismatch || samples[frame] != source;
        }
        AMRRecordHardwareBufferPeak(
            output->graph, logicalChannel, peak, overRangeCount, nonFiniteCount);
        if (mismatch) {
            atomic_fetch_add_explicit(
                &output->graph->flowHardwareCopyMismatchCount[logicalChannel],
                1,
                memory_order_relaxed);
        }
    }
    for (uint32_t channel = channels; channel < output->logicalChannels; ++channel) {
        const uint32_t logicalChannel = output->logicalStart + channel;
        atomic_fetch_add_explicit(
            &output->graph->flowHardwareCopyMismatchCount[logicalChannel],
            1,
            memory_order_relaxed);
        if (available < frames) {
            atomic_fetch_add_explicit(
                &output->graph->flowOutputUnderrunCount[logicalChannel],
                1,
                memory_order_relaxed);
        }
    }
    atomic_store_explicit(&output->ring.readFrame, read + available, memory_order_release);
}

OSStatus AMROutputBridgeIOProc(void *inRefCon,
                               AudioUnitRenderActionFlags *ioActionFlags,
                               const AudioTimeStamp *inTimeStamp,
                               UInt32 inBusNumber,
                               UInt32 inNumberFrames,
                               AudioBufferList *ioData) {
    (void)ioActionFlags;
    (void)inTimeStamp;
    (void)inBusNumber;
    AMROutputBridge *output = (AMROutputBridge *)inRefCon;
    if (output == NULL || output->graph == NULL || ioData == NULL) {
        return kAudio_ParamError;
    }
    AMRZeroABL(ioData);
    AMRDeviceGraph *graph = output->graph;
    atomic_store_explicit(&graph->outputTrimCanPrime, false, memory_order_release);
    const uint64_t primaryStartHostTime = output->primary ? mach_absolute_time() : 0;
    if (inNumberFrames > graph->maximumFrames) {
        if (output->primary) {
            AMRDeviceGraphRecordOutputTiming(
                graph, primaryStartHostTime, inNumberFrames, NULL);
        }
        return noErr;
    }
    if (!output->primary) {
        AMRReadSecondaryOutput(output, ioData, inNumberFrames);
        return noErr;
    }

    AMROutputStageTimings stages = {0};
    uint64_t stageStartHostTime = mach_absolute_time();
    // Capture and playback callbacks are independent clock domains. Do not
    // consume a partial slice: prefill a few slices on startup/underrun so a
    // short scheduling skew cannot turn into alternating audio and zeroes.
    for (uint32_t channel = 0; channel < graph->logicalInputChannels; ++channel) {
        graph->inputScratch->mBuffers[channel].mDataByteSize = inNumberFrames * (uint32_t)sizeof(float);
    }
    for (uint32_t channel = 0; channel < graph->logicalOutputChannels; ++channel) {
        graph->outputScratch->mBuffers[channel].mDataByteSize = inNumberFrames * (uint32_t)sizeof(float);
    }
    AMRZeroABL(graph->inputScratch);
    for (uint32_t index = 0; index < graph->inputCount; ++index) {
        AMRInputBridge *input = graph->inputs[index];
        const uint64_t availableFrames = AMRPlanarRingAvailable(&input->ring);
        if (!input->primed && availableFrames < inNumberFrames) {
            continue;
        }
        input->primed = true;
        if (input->converter != NULL) {
            for (uint32_t channel = 0; channel < input->convertedData->mNumberBuffers; ++channel) {
                input->convertedData->mBuffers[channel].mDataByteSize =
                    inNumberFrames * (uint32_t)sizeof(float);
            }
            AMRZeroABL(input->convertedData);
            AudioUnitRenderActionFlags converterFlags = 0;
            const OSStatus converterStatus = AudioUnitRender(
                input->converter,
                &converterFlags,
                inTimeStamp,
                0,
                inNumberFrames,
                input->convertedData
            );
            atomic_store_explicit(
                &input->lastConverterStatus,
                converterStatus,
                memory_order_relaxed
            );
            if (converterStatus == noErr) {
                AMRInputBridgeRecordPeak(
                    input,
                    input->convertedData,
                    0,
                    input->convertedData->mNumberBuffers,
                    inNumberFrames,
                    false);
                for (uint32_t channel = 0; channel < input->logicalChannels; ++channel) {
                    AudioBuffer *target = &graph->inputScratch->mBuffers[input->logicalStart + channel];
                    const AudioBuffer *source = &input->convertedData->mBuffers[channel];
                    if (target->mData != NULL && source->mData != NULL) {
                        memcpy(target->mData, source->mData, (size_t)inNumberFrames * sizeof(float));
                    }
                }
            }
            continue;
        }
        if (availableFrames < inNumberFrames) {
            atomic_fetch_add_explicit(&input->underrunCount, 1, memory_order_relaxed);
        }
        AMRPlanarRingReadToScratch(
            &input->ring,
            graph->inputScratch,
            input->logicalStart,
            inNumberFrames
        );
        AMRInputBridgeRecordPeak(
            input,
            graph->inputScratch,
            input->logicalStart,
            input->logicalChannels,
            inNumberFrames,
            false);
    }
    uint64_t stageEndHostTime = mach_absolute_time();
    stages.inputNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);

    stageStartHostTime = stageEndHostTime;
    const bool integratedBass = AMRRender(graph->matrix, graph->inputScratch, graph->outputScratch, true);
    AMRDeviceGraphRecordMatrixFlow(graph, integratedBass);
    stageEndHostTime = mach_absolute_time();
    stages.matrixNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);

    stageStartHostTime = stageEndHostTime;
    AMRDeviceGraphProcessPlaybackFIR(graph, inNumberFrames, integratedBass);
    AMRDeviceGraphProcessLoudness(graph, inNumberFrames);
    AMRDeviceGraphApplyOutputTrims(graph, inNumberFrames);
    stageEndHostTime = mach_absolute_time();
    stages.firNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);

    stageStartHostTime = stageEndHostTime;
    AMRCopyScratchToOutput(output, graph->outputScratch, ioData, inNumberFrames);
    AMRDeviceGraphRecordIncidentCapture(graph, output, ioData, inNumberFrames);
    // Passive output tap: no matrix, gain, FIR, limiter or routing mutation.
    if (atomic_load_explicit(&graph->programRecorder, memory_order_relaxed)) {
        atomic_fetch_add_explicit(&graph->programRecorderReaders, 1, memory_order_seq_cst);
        AMRProgramRecorder *program = atomic_load_explicit(&graph->programRecorder, memory_order_seq_cst);
        if (program) AMRProgramRecorderRecordOutput(program, graph->outputScratch, ioData,
            output->logicalStart, output->logicalChannels, inTimeStamp, inNumberFrames);
        atomic_fetch_sub_explicit(&graph->programRecorderReaders, 1, memory_order_seq_cst);
    }
    stageEndHostTime = mach_absolute_time();
    stages.primaryCopyNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);

    stageStartHostTime = stageEndHostTime;
    AMRDeviceGraphRunShadowProbe(graph, inNumberFrames);
    stageEndHostTime = mach_absolute_time();
    stages.shadowNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);

    stageStartHostTime = stageEndHostTime;
    for (uint32_t index = 0; index < graph->outputCount; ++index) {
        AMROutputBridge *secondary = graph->outputs[index];
        if (!secondary->primary) {
            const bool written = AMRPlanarRingWriteFromScratch(
                &secondary->ring,
                graph->outputScratch,
                secondary->logicalStart,
                inNumberFrames
            );
            if (!written) {
                for (uint32_t channel = 0; channel < secondary->logicalChannels; ++channel) {
                    atomic_fetch_add_explicit(
                        &graph->flowOutputDroppedFrameCount[secondary->logicalStart + channel],
                        inNumberFrames,
                        memory_order_relaxed);
                }
            }
        }
    }
    stageEndHostTime = mach_absolute_time();
    stages.secondaryNanoseconds = AMRHostDurationNanoseconds(
        graph, stageStartHostTime, stageEndHostTime);
    AMRDeviceGraphRecordOutputTiming(
        graph, primaryStartHostTime, inNumberFrames, &stages);
    return noErr;
}
