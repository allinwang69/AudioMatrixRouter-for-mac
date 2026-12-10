#include "AudioMatrixDSP.h"

#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct AMRPartitionedFIR {
    uint32_t partitionSize;
    uint32_t fftSize;
    uint32_t maximumPartitionCount;
    uint32_t partitionCount;
    uint32_t tapCount;
    uint32_t inputFill;
    uint32_t outputRead;
    uint32_t historyWrite;
    bool bypass;
    bool processing;
    AMRFIRComplexMACBackend complexMACBackend;
    uint64_t processedBlockCount;
    vDSP_DFT_Setup forwardSetup;
    vDSP_DFT_Setup inverseSetup;
    float *filterReal;
    float *filterImag;
    float *historyReal;
    float *historyImag;
    float *timeReal;
    float *timeImag;
    float *spectrumReal;
    float *spectrumImag;
    float *sumReal;
    float *sumImag;
    float *inverseReal;
    float *inverseImag;
    float *previousBlock;
    float *inputBlock;
    float *outputBlock;
};

static bool AMRIsPowerOfTwo(uint32_t value) {
    return value != 0 && (value & (value - 1)) == 0;
}

static bool AMRAllocateFloat(float **value, size_t count) {
    *value = (float *)calloc(count, sizeof(float));
    return *value != NULL;
}

AMRPartitionedFIR *AMRPartitionedFIRCreate(uint32_t maximumTapCount,
                                           uint32_t partitionSize) {
    if (maximumTapCount == 0 || maximumTapCount > 1048576U
        || !AMRIsPowerOfTwo(partitionSize) || partitionSize < 16 || partitionSize > 4096) {
        return NULL;
    }
    AMRPartitionedFIR *fir = (AMRPartitionedFIR *)calloc(1, sizeof(AMRPartitionedFIR));
    if (fir == NULL) {
        return NULL;
    }
    fir->partitionSize = partitionSize;
    fir->fftSize = partitionSize * 2;
    fir->maximumPartitionCount = (maximumTapCount + partitionSize - 1) / partitionSize;
    fir->forwardSetup = vDSP_DFT_zop_CreateSetup(NULL, fir->fftSize, vDSP_DFT_FORWARD);
    fir->inverseSetup = vDSP_DFT_zop_CreateSetup(NULL, fir->fftSize, vDSP_DFT_INVERSE);
    const size_t spectraCount = (size_t)fir->maximumPartitionCount * fir->fftSize;
    const bool allocated = fir->forwardSetup != NULL && fir->inverseSetup != NULL
        && AMRAllocateFloat(&fir->filterReal, spectraCount)
        && AMRAllocateFloat(&fir->filterImag, spectraCount)
        && AMRAllocateFloat(&fir->historyReal, spectraCount)
        && AMRAllocateFloat(&fir->historyImag, spectraCount)
        && AMRAllocateFloat(&fir->timeReal, fir->fftSize)
        && AMRAllocateFloat(&fir->timeImag, fir->fftSize)
        && AMRAllocateFloat(&fir->spectrumReal, fir->fftSize)
        && AMRAllocateFloat(&fir->spectrumImag, fir->fftSize)
        && AMRAllocateFloat(&fir->sumReal, fir->fftSize)
        && AMRAllocateFloat(&fir->sumImag, fir->fftSize)
        && AMRAllocateFloat(&fir->inverseReal, fir->fftSize)
        && AMRAllocateFloat(&fir->inverseImag, fir->fftSize)
        && AMRAllocateFloat(&fir->previousBlock, partitionSize)
        && AMRAllocateFloat(&fir->inputBlock, partitionSize)
        && AMRAllocateFloat(&fir->outputBlock, partitionSize);
    if (!allocated) {
        AMRPartitionedFIRDestroy(fir);
        return NULL;
    }
    fir->outputRead = partitionSize;
    return fir;
}

void AMRPartitionedFIRDestroy(AMRPartitionedFIR *fir) {
    if (fir == NULL) {
        return;
    }
    if (fir->forwardSetup != NULL) { vDSP_DFT_DestroySetup(fir->forwardSetup); }
    if (fir->inverseSetup != NULL) { vDSP_DFT_DestroySetup(fir->inverseSetup); }
    free(fir->filterReal);
    free(fir->filterImag);
    free(fir->historyReal);
    free(fir->historyImag);
    free(fir->timeReal);
    free(fir->timeImag);
    free(fir->spectrumReal);
    free(fir->spectrumImag);
    free(fir->sumReal);
    free(fir->sumImag);
    free(fir->inverseReal);
    free(fir->inverseImag);
    free(fir->previousBlock);
    free(fir->inputBlock);
    free(fir->outputBlock);
    free(fir);
}

void AMRPartitionedFIRReset(AMRPartitionedFIR *fir) {
    if (fir == NULL) { return; }
    const size_t spectraBytes = (size_t)fir->maximumPartitionCount * fir->fftSize * sizeof(float);
    memset(fir->historyReal, 0, spectraBytes);
    memset(fir->historyImag, 0, spectraBytes);
    memset(fir->previousBlock, 0, (size_t)fir->partitionSize * sizeof(float));
    memset(fir->inputBlock, 0, (size_t)fir->partitionSize * sizeof(float));
    memset(fir->outputBlock, 0, (size_t)fir->partitionSize * sizeof(float));
    fir->inputFill = 0;
    fir->outputRead = fir->partitionSize;
    fir->historyWrite = 0;
    fir->processedBlockCount = 0;
}

bool AMRPartitionedFIRConfigure(AMRPartitionedFIR *fir,
                                const float *coefficients,
                                uint32_t tapCount) {
    if (fir == NULL || coefficients == NULL || tapCount == 0
        || tapCount > fir->maximumPartitionCount * fir->partitionSize
        || fir->processing) {
        return false;
    }
    fir->tapCount = tapCount;
    fir->partitionCount = (tapCount + fir->partitionSize - 1) / fir->partitionSize;
    const size_t spectraBytes = (size_t)fir->maximumPartitionCount * fir->fftSize * sizeof(float);
    memset(fir->filterReal, 0, spectraBytes);
    memset(fir->filterImag, 0, spectraBytes);
    memset(fir->timeImag, 0, (size_t)fir->fftSize * sizeof(float));
    for (uint32_t partition = 0; partition < fir->partitionCount; ++partition) {
        memset(fir->timeReal, 0, (size_t)fir->fftSize * sizeof(float));
        const uint32_t start = partition * fir->partitionSize;
        const uint32_t count = tapCount - start < fir->partitionSize
            ? tapCount - start : fir->partitionSize;
        memcpy(fir->timeReal, coefficients + start, (size_t)count * sizeof(float));
        vDSP_DFT_Execute(
            fir->forwardSetup,
            fir->timeReal,
            fir->timeImag,
            fir->filterReal + (size_t)partition * fir->fftSize,
            fir->filterImag + (size_t)partition * fir->fftSize
        );
    }
    AMRPartitionedFIRReset(fir);
    return true;
}

bool AMRPartitionedFIRBeginProcessing(AMRPartitionedFIR *fir) {
    if (fir == NULL || fir->tapCount == 0 || fir->processing) { return false; }
    fir->processing = true;
    return true;
}

void AMRPartitionedFIREndProcessing(AMRPartitionedFIR *fir) {
    if (fir != NULL) { fir->processing = false; }
}

bool AMRPartitionedFIRIsProcessing(const AMRPartitionedFIR *fir) {
    return fir != NULL && fir->processing;
}

bool AMRPartitionedFIRSetComplexMACBackend(
    AMRPartitionedFIR *fir,
    AMRFIRComplexMACBackend backend) {
    if (fir == NULL || fir->processing ||
        (backend != AMRFIRComplexMACBackendScalar &&
         backend != AMRFIRComplexMACBackendVDSP)) {
        return false;
    }
    fir->complexMACBackend = backend;
    return true;
}

AMRFIRComplexMACBackend AMRPartitionedFIRGetComplexMACBackend(
    const AMRPartitionedFIR *fir) {
    return fir == NULL ? AMRFIRComplexMACBackendScalar : fir->complexMACBackend;
}

static void AMRPartitionedFIRAccumulateScalar(AMRPartitionedFIR *fir) {
    memset(fir->sumReal, 0, (size_t)fir->fftSize * sizeof(float));
    memset(fir->sumImag, 0, (size_t)fir->fftSize * sizeof(float));
    for (uint32_t partition = 0; partition < fir->partitionCount; ++partition) {
        const uint32_t historyIndex = (fir->historyWrite + fir->maximumPartitionCount - partition)
            % fir->maximumPartitionCount;
        const float *xr = fir->historyReal + (size_t)historyIndex * fir->fftSize;
        const float *xi = fir->historyImag + (size_t)historyIndex * fir->fftSize;
        const float *hr = fir->filterReal + (size_t)partition * fir->fftSize;
        const float *hi = fir->filterImag + (size_t)partition * fir->fftSize;
        for (uint32_t bin = 0; bin < fir->fftSize; ++bin) {
            fir->sumReal[bin] += xr[bin] * hr[bin] - xi[bin] * hi[bin];
            fir->sumImag[bin] += xr[bin] * hi[bin] + xi[bin] * hr[bin];
        }
    }
}

static void AMRPartitionedFIRAccumulateVDSP(AMRPartitionedFIR *fir) {
    memset(fir->sumReal, 0, (size_t)fir->fftSize * sizeof(float));
    memset(fir->sumImag, 0, (size_t)fir->fftSize * sizeof(float));
    float *accumulatedReal = fir->sumReal;
    float *accumulatedImag = fir->sumImag;
    float *nextReal = fir->spectrumReal;
    float *nextImag = fir->spectrumImag;
    for (uint32_t partition = 0; partition < fir->partitionCount; ++partition) {
        const uint32_t historyIndex = (fir->historyWrite + fir->maximumPartitionCount - partition)
            % fir->maximumPartitionCount;
        DSPSplitComplex history = {
            .realp = fir->historyReal + (size_t)historyIndex * fir->fftSize,
            .imagp = fir->historyImag + (size_t)historyIndex * fir->fftSize
        };
        DSPSplitComplex filter = {
            .realp = fir->filterReal + (size_t)partition * fir->fftSize,
            .imagp = fir->filterImag + (size_t)partition * fir->fftSize
        };
        DSPSplitComplex accumulated = { .realp = accumulatedReal, .imagp = accumulatedImag };
        DSPSplitComplex next = { .realp = nextReal, .imagp = nextImag };
        vDSP_zvma(&history, 1, &filter, 1, &accumulated, 1, &next, 1, fir->fftSize);
        float *swapReal = accumulatedReal;
        float *swapImag = accumulatedImag;
        accumulatedReal = nextReal;
        accumulatedImag = nextImag;
        nextReal = swapReal;
        nextImag = swapImag;
    }
    if (accumulatedReal != fir->sumReal) {
        memcpy(fir->sumReal, accumulatedReal, (size_t)fir->fftSize * sizeof(float));
        memcpy(fir->sumImag, accumulatedImag, (size_t)fir->fftSize * sizeof(float));
    }
}

static void AMRPartitionedFIRProcessBlock(AMRPartitionedFIR *fir) {
    memcpy(fir->timeReal, fir->previousBlock, (size_t)fir->partitionSize * sizeof(float));
    memcpy(fir->timeReal + fir->partitionSize, fir->inputBlock,
           (size_t)fir->partitionSize * sizeof(float));
    vDSP_DFT_Execute(fir->forwardSetup, fir->timeReal, fir->timeImag,
                     fir->spectrumReal, fir->spectrumImag);
    float *historyReal = fir->historyReal + (size_t)fir->historyWrite * fir->fftSize;
    float *historyImag = fir->historyImag + (size_t)fir->historyWrite * fir->fftSize;
    memcpy(historyReal, fir->spectrumReal, (size_t)fir->fftSize * sizeof(float));
    memcpy(historyImag, fir->spectrumImag, (size_t)fir->fftSize * sizeof(float));
    if (fir->complexMACBackend == AMRFIRComplexMACBackendVDSP) {
        AMRPartitionedFIRAccumulateVDSP(fir);
    } else {
        AMRPartitionedFIRAccumulateScalar(fir);
    }
    vDSP_DFT_Execute(fir->inverseSetup, fir->sumReal, fir->sumImag,
                     fir->inverseReal, fir->inverseImag);
    const float scale = 1.0f / (float)fir->fftSize;
    for (uint32_t frame = 0; frame < fir->partitionSize; ++frame) {
        fir->outputBlock[frame] = fir->inverseReal[fir->partitionSize + frame] * scale;
    }
    memcpy(fir->previousBlock, fir->inputBlock, (size_t)fir->partitionSize * sizeof(float));
    fir->historyWrite = (fir->historyWrite + 1) % fir->maximumPartitionCount;
    fir->processedBlockCount += 1;
}

void AMRPartitionedFIRSetBypass(AMRPartitionedFIR *fir, bool bypass) {
    if (fir != NULL) { fir->bypass = bypass; }
}

void AMRPartitionedFIRProcess(AMRPartitionedFIR *fir,
                              const float *input,
                              float *output,
                              uint32_t frameCount) {
    if (fir == NULL || input == NULL || output == NULL || fir->tapCount == 0) { return; }
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        const float inputSample = isfinite(input[frame]) ? input[frame] : 0.0f;
        const float filtered = fir->outputRead < fir->partitionSize
            ? fir->outputBlock[fir->outputRead++] : 0.0f;
        output[frame] = fir->bypass ? inputSample : filtered;
        fir->inputBlock[fir->inputFill++] = inputSample;
        if (fir->inputFill == fir->partitionSize) {
            AMRPartitionedFIRProcessBlock(fir);
            fir->inputFill = 0;
            fir->outputRead = 0;
        }
    }
}

uint32_t AMRPartitionedFIRGetLatency(const AMRPartitionedFIR *fir) {
    return fir == NULL ? 0 : fir->partitionSize;
}

uint32_t AMRPartitionedFIRGetTapCount(const AMRPartitionedFIR *fir) {
    return fir == NULL ? 0 : fir->tapCount;
}

uint64_t AMRPartitionedFIRGetProcessedBlockCount(const AMRPartitionedFIR *fir) {
    return fir == NULL ? 0 : fir->processedBlockCount;
}
