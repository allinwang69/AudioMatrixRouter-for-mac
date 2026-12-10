#define ACCELERATE_NEW_LAPACK 1
#include "AudioMatrixDSP.h"
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct AMRMatrixMixBenchmark {
    uint32_t inputChannelCount;
    uint32_t outputChannelCount;
    uint32_t frameCount;
    uint32_t activeCrosspointCount;
    float *gains;
    uint32_t *sparseOffsets;
    uint32_t *sparseInputIndices;
    float *sparseGains;
};

AMRMatrixMixBenchmark *AMRMatrixMixBenchmarkCreate(
    uint32_t inputChannelCount,
    uint32_t outputChannelCount,
    uint32_t frameCount,
    const float *gains,
    size_t gainCount) {
    if (inputChannelCount == 0 || outputChannelCount == 0 || frameCount == 0 ||
        inputChannelCount > AMR_MAX_CHANNEL_COUNT ||
        outputChannelCount > AMR_MAX_CHANNEL_COUNT || gains == NULL ||
        gainCount != (size_t)inputChannelCount * outputChannelCount) {
        return NULL;
    }
    AMRMatrixMixBenchmark *benchmark = calloc(1, sizeof(*benchmark));
    if (benchmark == NULL) { return NULL; }
    benchmark->inputChannelCount = inputChannelCount;
    benchmark->outputChannelCount = outputChannelCount;
    benchmark->frameCount = frameCount;
    benchmark->gains = malloc(gainCount * sizeof(float));
    benchmark->sparseOffsets = calloc((size_t)outputChannelCount + 1, sizeof(uint32_t));
    if (benchmark->gains == NULL || benchmark->sparseOffsets == NULL) {
        AMRMatrixMixBenchmarkDestroy(benchmark);
        return NULL;
    }
    memcpy(benchmark->gains, gains, gainCount * sizeof(float));
    for (size_t index = 0; index < gainCount; ++index) {
        if (isfinite(gains[index]) && gains[index] != 0.0f) {
            ++benchmark->activeCrosspointCount;
        }
    }
    if (benchmark->activeCrosspointCount > 0) {
        benchmark->sparseInputIndices = malloc(
            (size_t)benchmark->activeCrosspointCount * sizeof(uint32_t));
        benchmark->sparseGains = malloc(
            (size_t)benchmark->activeCrosspointCount * sizeof(float));
        if (benchmark->sparseInputIndices == NULL || benchmark->sparseGains == NULL) {
            AMRMatrixMixBenchmarkDestroy(benchmark);
            return NULL;
        }
    }
    uint32_t active = 0;
    for (uint32_t output = 0; output < outputChannelCount; ++output) {
        benchmark->sparseOffsets[output] = active;
        for (uint32_t input = 0; input < inputChannelCount; ++input) {
            const float gain = gains[(size_t)output * inputChannelCount + input];
            if (!isfinite(gain) || gain == 0.0f) { continue; }
            benchmark->sparseInputIndices[active] = input;
            benchmark->sparseGains[active] = gain;
            ++active;
        }
    }
    benchmark->sparseOffsets[outputChannelCount] = active;
    return benchmark;
}

void AMRMatrixMixBenchmarkDestroy(AMRMatrixMixBenchmark *benchmark) {
    if (benchmark == NULL) { return; }
    free(benchmark->gains);
    free(benchmark->sparseOffsets);
    free(benchmark->sparseInputIndices);
    free(benchmark->sparseGains);
    free(benchmark);
}

static void AMRMatrixMixScalarDense(
    const AMRMatrixMixBenchmark *benchmark,
    const float *input,
    float *output) {
    for (uint32_t out = 0; out < benchmark->outputChannelCount; ++out) {
        float *destination = output + (size_t)out * benchmark->frameCount;
        const float *row = benchmark->gains + (size_t)out * benchmark->inputChannelCount;
        for (uint32_t frame = 0; frame < benchmark->frameCount; ++frame) {
            float mixed = 0.0f;
            for (uint32_t in = 0; in < benchmark->inputChannelCount; ++in) {
                mixed += row[in] * input[(size_t)in * benchmark->frameCount + frame];
            }
            destination[frame] = mixed;
        }
    }
}

static void AMRMatrixMixScalarSparse(
    const AMRMatrixMixBenchmark *benchmark,
    const float *input,
    float *output) {
    for (uint32_t out = 0; out < benchmark->outputChannelCount; ++out) {
        float *destination = output + (size_t)out * benchmark->frameCount;
        memset(destination, 0, (size_t)benchmark->frameCount * sizeof(float));
        const uint32_t start = benchmark->sparseOffsets[out];
        const uint32_t end = benchmark->sparseOffsets[out + 1];
        for (uint32_t active = start; active < end; ++active) {
            const float gain = benchmark->sparseGains[active];
            const float *source = input
                + (size_t)benchmark->sparseInputIndices[active] * benchmark->frameCount;
            for (uint32_t frame = 0; frame < benchmark->frameCount; ++frame) {
                destination[frame] += source[frame] * gain;
            }
        }
    }
}

bool AMRMatrixMixBenchmarkProcess(
    AMRMatrixMixBenchmark *benchmark,
    AMRMatrixMixBenchmarkBackend backend,
    const float *planarInput,
    float *planarOutput) {
    if (benchmark == NULL || planarInput == NULL || planarOutput == NULL) { return false; }
    switch (backend) {
    case AMRMatrixMixBenchmarkBackendScalarDense:
        AMRMatrixMixScalarDense(benchmark, planarInput, planarOutput);
        return true;
    case AMRMatrixMixBenchmarkBackendScalarSparse:
        AMRMatrixMixScalarSparse(benchmark, planarInput, planarOutput);
        return true;
    case AMRMatrixMixBenchmarkBackendVDSPDense:
        vDSP_mmul(
            benchmark->gains,
            1,
            planarInput,
            1,
            planarOutput,
            1,
            benchmark->outputChannelCount,
            benchmark->frameCount,
            benchmark->inputChannelCount);
        return true;
    case AMRMatrixMixBenchmarkBackendBLASDense:
        cblas_sgemm(
            CblasRowMajor,
            CblasNoTrans,
            CblasNoTrans,
            (int)benchmark->outputChannelCount,
            (int)benchmark->frameCount,
            (int)benchmark->inputChannelCount,
            1.0f,
            benchmark->gains,
            (int)benchmark->inputChannelCount,
            planarInput,
            (int)benchmark->frameCount,
            0.0f,
            planarOutput,
            (int)benchmark->frameCount);
        return true;
    default:
        return false;
    }
}

uint32_t AMRMatrixMixBenchmarkGetActiveCrosspointCount(
    const AMRMatrixMixBenchmark *benchmark) {
    return benchmark == NULL ? 0 : benchmark->activeCrosspointCount;
}
