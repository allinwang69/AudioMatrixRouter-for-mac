#include "AudioMatrixDSP.h"

void AMRMatrixProcessInterleaved(const float *input,
                                 float *output,
                                 uint32_t frameCount,
                                 uint32_t inputChannelCount,
                                 uint32_t outputChannelCount,
                                 const float *gains) {
    if (input == NULL || output == NULL || gains == NULL || inputChannelCount == 0 || outputChannelCount == 0) {
        return;
    }
    const uint32_t inputs = inputChannelCount < AMR_MAX_CHANNEL_COUNT ? inputChannelCount : AMR_MAX_CHANNEL_COUNT;
    const uint32_t outputs = outputChannelCount < AMR_MAX_CHANNEL_COUNT ? outputChannelCount : AMR_MAX_CHANNEL_COUNT;
    for (uint32_t frame = 0; frame < frameCount; ++frame) {
        for (uint32_t outputChannel = 0; outputChannel < outputChannelCount; ++outputChannel) {
            float mixed = 0.0f;
            if (outputChannel < outputs) {
                for (uint32_t inputChannel = 0; inputChannel < inputs; ++inputChannel) {
                    mixed += input[frame * inputChannelCount + inputChannel]
                        * gains[outputChannel * inputChannelCount + inputChannel];
                }
            }
            output[frame * outputChannelCount + outputChannel] = mixed;
        }
    }
}
