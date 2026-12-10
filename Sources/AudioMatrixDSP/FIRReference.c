#include "AudioMatrixDSP.h"

#include <stdlib.h>
#include <string.h>

struct AMRFIRReference {
    float *coefficients;
    float *history;
    uint32_t capacity;
    uint32_t tapCount;
    uint32_t writeIndex;
    bool bypass;
};

AMRFIRReference *AMRFIRReferenceCreate(uint32_t maximumTapCount) {
    if (maximumTapCount == 0 || maximumTapCount > 1048576U) {
        return NULL;
    }
    AMRFIRReference *convolver = (AMRFIRReference *)calloc(1, sizeof(AMRFIRReference));
    if (convolver == NULL) {
        return NULL;
    }
    convolver->coefficients = (float *)calloc(maximumTapCount, sizeof(float));
    convolver->history = (float *)calloc(maximumTapCount, sizeof(float));
    if (convolver->coefficients == NULL || convolver->history == NULL) {
        AMRFIRReferenceDestroy(convolver);
        return NULL;
    }
    convolver->capacity = maximumTapCount;
    return convolver;
}

void AMRFIRReferenceDestroy(AMRFIRReference *convolver) {
    if (convolver == NULL) {
        return;
    }
    free(convolver->history);
    free(convolver->coefficients);
    free(convolver);
}

bool AMRFIRReferenceConfigure(AMRFIRReference *convolver,
                              const float *coefficients,
                              uint32_t tapCount) {
    if (convolver == NULL || coefficients == NULL || tapCount == 0 || tapCount > convolver->capacity) {
        return false;
    }
    memcpy(convolver->coefficients, coefficients, (size_t)tapCount * sizeof(float));
    if (tapCount < convolver->capacity) {
        memset(convolver->coefficients + tapCount, 0,
               (size_t)(convolver->capacity - tapCount) * sizeof(float));
    }
    convolver->tapCount = tapCount;
    AMRFIRReferenceReset(convolver);
    return true;
}

void AMRFIRReferenceReset(AMRFIRReference *convolver) {
    if (convolver == NULL) {
        return;
    }
    memset(convolver->history, 0, (size_t)convolver->capacity * sizeof(float));
    convolver->writeIndex = 0;
}

void AMRFIRReferenceSetBypass(AMRFIRReference *convolver, bool bypass) {
    if (convolver != NULL) {
        convolver->bypass = bypass;
    }
}

void AMRFIRReferenceProcess(AMRFIRReference *convolver,
                            const float *input,
                            float *output,
                            uint32_t frameCount) {
    if (convolver == NULL || input == NULL || output == NULL || convolver->tapCount == 0) {
        return;
    }
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        convolver->history[convolver->writeIndex] = input[frame];
        float value = 0.0f;
        uint32_t readIndex = convolver->writeIndex;
        for (uint32_t tap = 0; tap < convolver->tapCount; ++tap) {
            value += convolver->coefficients[tap] * convolver->history[readIndex];
            readIndex = readIndex == 0 ? convolver->capacity - 1 : readIndex - 1;
        }
        output[frame] = convolver->bypass ? input[frame] : value;
        convolver->writeIndex += 1;
        if (convolver->writeIndex == convolver->capacity) {
            convolver->writeIndex = 0;
        }
    }
}

uint32_t AMRFIRReferenceGetTapCount(const AMRFIRReference *convolver) {
    return convolver == NULL ? 0 : convolver->tapCount;
}
