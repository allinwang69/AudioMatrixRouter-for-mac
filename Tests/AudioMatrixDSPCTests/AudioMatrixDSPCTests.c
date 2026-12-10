#include "AudioMatrixDSP.h"

#include <assert.h>
#include <complex.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void test_identity(void) {
    float gains[16 * 16] = {0};
    for (uint32_t channel = 0; channel < 16; ++channel) {
        gains[channel * 16 + channel] = 1.0f;
    }

    float input[3 * 16];
    float output[3 * 16] = {0};
    for (uint32_t index = 0; index < 3 * 16; ++index) {
        input[index] = (float)index / 100.0f;
    }
    AMRMatrixProcessInterleaved(input, output, 3, 16, 16, gains);
    assert(memcmp(input, output, sizeof(input)) == 0);
}

static void test_crosspoint_sum_and_phase(void) {
    const float input[] = {
        1, 2, 3, 4,
        5, 6, 7, 8
    };
    float output[4] = {0};
    float gains[2 * 4] = {0};
    gains[0 * 4 + 0] = 0.5f;
    gains[0 * 4 + 1] = 0.25f;
    gains[1 * 4 + 2] = -1.0f;

    AMRMatrixProcessInterleaved(input, output, 2, 4, 2, gains);
    assert(fabsf(output[0] - 1.0f) < 0.0001f);
    assert(fabsf(output[1] + 3.0f) < 0.0001f);
    assert(fabsf(output[2] - 4.0f) < 0.0001f);
    assert(fabsf(output[3] + 7.0f) < 0.0001f);
}

static void test_atomic_control_surface(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 16, 16));
    AMRMatrixSetGain(matrix, 5, 9, -0.75f);
    assert(fabsf(AMRMatrixGetGain(matrix, 5, 9) + 0.75f) < 0.0001f);
    AMRMatrixSetGain(matrix, 5, 9, INFINITY);
    assert(AMRMatrixGetGain(matrix, 5, 9) == 0.0f);
    AMRMatrixDestroy(matrix);
}

static void test_device_graph_allocation(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 104, 96));
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 104, 96, 8192);
    assert(graph != NULL);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 48000.0);
    AMROutputRuntimeDiagnostics initialDiagnostics = {0};
    AMRDeviceGraphGetOutputDiagnostics(graph, &initialDiagnostics);
    assert(initialDiagnostics.sampleRate == 48000.0);
    assert(initialDiagnostics.callbackCount == 0);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_primary_output_callback_timing(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 256);
    assert(graph != NULL);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 48000.0);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    float samples[64] = {0};
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(samples),
            .mData = samples
        }}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    assert(AMROutputBridgeIOProc(output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMROutputRuntimeDiagnostics diagnostics = {0};
    AMRDeviceGraphGetOutputDiagnostics(graph, &diagnostics);
    assert(diagnostics.callbackCount == 1);
    assert(diagnostics.renderedFrameCount == 64);
    assert(diagnostics.lastFrameCount == 64);
    assert(diagnostics.totalCallbackNanoseconds >= diagnostics.lastCallbackNanoseconds);
    assert(diagnostics.peakCallbackNanoseconds >= diagnostics.lastCallbackNanoseconds);
    assert(diagnostics.lastInputStageNanoseconds
        + diagnostics.lastMatrixStageNanoseconds
        + diagnostics.lastFIRStageNanoseconds
        + diagnostics.lastPrimaryCopyStageNanoseconds
        + diagnostics.lastShadowStageNanoseconds
        + diagnostics.lastSecondaryStageNanoseconds
        <= diagnostics.lastCallbackNanoseconds);
    AMRDeviceGraphRecordProcessorOverload(graph);
    AMRDeviceGraphRecordProcessorOverload(graph);
    AMRDeviceGraphGetOutputDiagnostics(graph, &diagnostics);
    assert(diagnostics.processorOverloadCount == 2);

    AMRDeviceGraphConfigureOutputDiagnostics(graph, 1.0e12);
    assert(AMROutputBridgeIOProc(output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetOutputDiagnostics(graph, &diagnostics);
    assert(diagnostics.deadlineMissCount == 1);
    AMRDeadlineMissEvent missEvents[AMR_MAX_DEADLINE_MISS_EVENTS] = {0};
    const uint32_t missEventCount = AMRDeviceGraphCopyDeadlineMissEvents(
        graph, missEvents, AMR_MAX_DEADLINE_MISS_EVENTS);
    assert(missEventCount == 1);
    assert(missEvents[0].callbackIndex == 1);
    assert(missEvents[0].callbackNanoseconds > missEvents[0].deadlineNanoseconds);
    assert(missEvents[0].utilizationPPM > 1000000);
    assert(missEvents[0].inputStageNanoseconds
        + missEvents[0].matrixStageNanoseconds
        + missEvents[0].firStageNanoseconds
        + missEvents[0].primaryCopyStageNanoseconds
        + missEvents[0].shadowStageNanoseconds
        + missEvents[0].secondaryStageNanoseconds
        <= missEvents[0].callbackNanoseconds);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_input_source_and_engine_boundary_diagnostics(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetGain(matrix, 0, 0, 1.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 128);
    assert(graph != NULL);
    AMRInputBridge *input = AMRDeviceGraphAddDeviceInput(graph, 1, 0, 1);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(input != NULL && output != NULL);

    float sourceSamples[64];
    float outputSamples[64] = {0};
    for (uint32_t frame = 0; frame < 64; ++frame) { sourceSamples[frame] = 0.25f; }
    AudioBufferList sourceList = {
        .mNumberBuffers = 1,
        .mBuffers = {{.mNumberChannels = 1, .mDataByteSize = sizeof(sourceSamples), .mData = sourceSamples}}
    };
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{.mNumberChannels = 1, .mDataByteSize = sizeof(outputSamples), .mData = outputSamples}}
    };
    AudioTimeStamp timestamp = {0};
    assert(AMRDeviceInputIOProc(
        0, &timestamp, &sourceList, &timestamp, &outputList, &timestamp, input) == noErr);
    AMRInputBridgeDiagnostics diagnostics = {0};
    AMRInputBridgeGetDiagnostics(input, &diagnostics);
    assert(fabsf(diagnostics.capturedPeak - 0.25f) < 0.000001f);
    assert(fabsf(diagnostics.capturedHeldPeak - 0.25f) < 0.000001f);
    assert(diagnostics.enginePeak == 0.0f);
    assert(diagnostics.capturedOverRangeCount == 0);
    assert(diagnostics.capturedNonFiniteCount == 0);

    AudioUnitRenderActionFlags flags = 0;
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRInputBridgeGetDiagnostics(input, &diagnostics);
    assert(diagnostics.capturedPeak == 0.0f);
    assert(fabsf(diagnostics.enginePeak - 0.25f) < 0.000001f);
    assert(fabsf(diagnostics.engineHeldPeak - 0.25f) < 0.000001f);

    AMRInputBridgeResetFlowDiagnostics(input);
    AMRInputBridgeGetDiagnostics(input, &diagnostics);
    assert(diagnostics.capturedHeldPeak == 0.0f);
    assert(diagnostics.engineHeldPeak == 0.0f);
    sourceSamples[0] = 1.25f;
    sourceSamples[1] = NAN;
    assert(AMRDeviceInputIOProc(
        0, &timestamp, &sourceList, &timestamp, &outputList, &timestamp, input) == noErr);
    AMRInputBridgeGetDiagnostics(input, &diagnostics);
    assert(diagnostics.capturedOverRangeCount == 1);
    assert(diagnostics.capturedNonFiniteCount == 1);
    assert(fabsf(diagnostics.capturedPeak - 1.25f) < 0.000001f);

    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_calibration_signal_and_rms(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRChannelBinding inputBindings[AMR_MAX_CHANNEL_COUNT];
    AMRChannelBinding outputBindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        inputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        outputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
    }
    inputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    outputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    AMRMatrixSetBindings(matrix, inputBindings, outputBindings);
    AMRMatrixSetGain(matrix, 0, 0, 0.0f);

    float input[480];
    float output[480] = {0};
    for (uint32_t frame = 0; frame < 480; ++frame) {
        input[frame] = 0.25f;
    }
    AudioBufferList inputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(input),
            .mData = input
        }}
    };
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(output),
            .mData = output
        }}
    };
    AudioTimeStamp timestamp = {0};
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.1f, 1000.0f, 48000.0f);
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    memset(output, 0, sizeof(output));
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(fabsf(AMRMatrixGetRMS(matrix, true, 0) - 0.25f) < 0.0001f);
    assert(AMRMatrixGetRMS(matrix, false, 0) > 0.06f);
    assert(AMRMatrixGetPeak(matrix, false, 0) > 0.09f);
    AMRMatrixSetCalibrationSignal(matrix, false, 0, 0, 1000, 48000);
    AMRMatrixDestroy(matrix);
}

static void test_output_delay_polarity_and_allpass(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    assert(AMRMatrixConfigureOutputCorrection(matrix, 48000.0f, 100.0f));
    AMRChannelBinding inputBindings[AMR_MAX_CHANNEL_COUNT];
    AMRChannelBinding outputBindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        inputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        outputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
    }
    inputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    outputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    AMRMatrixSetBindings(matrix, inputBindings, outputBindings);
    AMRMatrixSetGain(matrix, 0, 0, 1.0f);

    float input[480] = {0};
    float output[480] = {0};
    AudioBufferList inputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(input), .mData = input }}
    };
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(output), .mData = output }}
    };
    AudioTimeStamp timestamp = {0};

    input[0] = 1.0f;
    AMRMatrixSetOutputCorrection(matrix, 0, 2.5f / 48.0f, false, false, 1000, 0);
    AMRMatrixReset(matrix);
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(fabsf(output[2] - 0.5f) < 0.0001f);
    assert(fabsf(output[3] - 0.5f) < 0.0001f);

    for (uint32_t frame = 0; frame < 480; ++frame) {
        input[frame] = 0.25f;
        output[frame] = 0.0f;
    }
    AMRMatrixSetOutputCorrection(matrix, 0, 0, true, false, 1000, 0);
    AMRMatrixReset(matrix);
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(fabsf(output[100] + 0.25f) < 0.0001f);

    for (uint32_t frame = 0; frame < 480; ++frame) {
        input[frame] = sinf(2.0f * 3.14159265358979323846f * 1000.0f * (float)frame / 48000.0f);
        output[frame] = 0.0f;
    }
    AMRMatrixSetOutputCorrection(matrix, 0, 0, false, true, 1000, 90);
    AMRMatrixReset(matrix);
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(AMRMatrixGetRMS(matrix, false, 0) > 0.65f);
    assert(AMRMatrixGetRMS(matrix, false, 0) < 0.75f);
    assert(fabsf(output[100] - input[100]) > 0.1f);

    AMRMatrixDestroy(matrix);
}

static void test_realtime_measurement_excitation_and_capture(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    assert(AMRMatrixConfigureOutputCorrection(matrix, 48000.0f, 100.0f));
    assert(AMRMatrixConfigureMeasurement(matrix, 1024));
    AMRChannelBinding inputBindings[AMR_MAX_CHANNEL_COUNT];
    AMRChannelBinding outputBindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t channel = 0; channel < AMR_MAX_CHANNEL_COUNT; ++channel) {
        inputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        outputBindings[channel] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
    }
    inputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    outputBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    AMRMatrixSetBindings(matrix, inputBindings, outputBindings);
    AMRMatrixSetGain(matrix, 0, 0, 0.0f);
    AMRMatrixReset(matrix);

    float input[64];
    float output[64] = {0};
    for (uint32_t frame = 0; frame < 64; ++frame) {
        input[frame] = 0.25f;
    }
    AudioBufferList inputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(input), .mData = input }}
    };
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(output), .mData = output }}
    };
    const float excitation[4] = {0.1f, -0.2f, 0.3f, -0.4f};
    assert(AMRMatrixStartMeasurement(matrix, 0, excitation, 4, 2, 2));
    AudioTimeStamp timestamp = {0};
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(AMRMatrixMeasurementIsComplete(matrix));
    assert(AMRMatrixGetMeasurementCaptureFrameCount(matrix) == 8);
    assert(fabsf(output[0]) < 0.0001f);
    assert(fabsf(output[2] - 0.1f) < 0.0001f);
    assert(fabsf(output[5] + 0.4f) < 0.0001f);
    float captured[8] = {0};
    assert(AMRMatrixCopyMeasurementCapture(matrix, captured, 8) == 8);
    for (uint32_t frame = 0; frame < 8; ++frame) {
        assert(fabsf(captured[frame] - 0.25f) < 0.0001f);
    }
    // Reference and target must switch at exact sample boundaries within the
    // same callback/capture; the target must not emit the reference pilots.
    assert(AMRMatrixConfigureDimensions(matrix, 1, 2));
    assert(AMRMatrixConfigureOutputCorrection(matrix, 48000.0f, 100.0f));
    outputBindings[1] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 1 };
    AMRMatrixSetBindings(matrix, inputBindings, outputBindings);
    AMRMatrixReset(matrix);
    float routed[128] = {0};
    outputList.mBuffers[0].mNumberChannels = 2;
    outputList.mBuffers[0].mDataByteSize = sizeof(routed);
    outputList.mBuffers[0].mData = routed;
    assert(!AMRMatrixStartReferencedMeasurement(matrix, 1, 2, 1, 3, excitation, 4, 2, 2));
    assert(!AMRMatrixStartReferencedMeasurement(matrix, 1, 0, 3, 3, excitation, 4, 2, 2));
    assert(!AMRMatrixStartReferencedMeasurement(matrix, 1, 0, 1, 5, excitation, 4, 2, 2));
    assert(AMRMatrixStartReferencedMeasurement(matrix, 1, 0, 1, 3, excitation, 4, 2, 2));
    assert(AMRMatrixIOProc(0, &timestamp, &inputList, &timestamp, &outputList, &timestamp, matrix) == noErr);
    assert(fabsf(routed[2 * 2] - 0.1f) < 0.0001f && fabsf(routed[2 * 2 + 1]) < 0.0001f);
    assert(fabsf(routed[3 * 2]) < 0.0001f && fabsf(routed[3 * 2 + 1] + 0.2f) < 0.0001f);
    assert(fabsf(routed[4 * 2]) < 0.0001f && fabsf(routed[4 * 2 + 1] - 0.3f) < 0.0001f);
    assert(fabsf(routed[5 * 2] + 0.4f) < 0.0001f && fabsf(routed[5 * 2 + 1]) < 0.0001f);
    assert(AMRMatrixMeasurementIsComplete(matrix));
    AMRMatrixDestroy(matrix);
}

static void test_104_by_96_dense_layout(void) {
    const uint32_t inputs = 104;
    const uint32_t outputs = 96;
    const uint32_t frames = 4;
    float *gains = (float *)calloc((size_t)inputs * outputs, sizeof(float));
    float *input = (float *)calloc((size_t)frames * inputs, sizeof(float));
    float *output = (float *)calloc((size_t)frames * outputs, sizeof(float));
    assert(gains != NULL && input != NULL && output != NULL);
    for (uint32_t channel = 0; channel < outputs; ++channel) {
        gains[(size_t)channel * inputs + channel] = 1.0f;
    }
    for (uint32_t frame = 0; frame < frames; ++frame) {
        for (uint32_t channel = 0; channel < inputs; ++channel) {
            input[(size_t)frame * inputs + channel] = (float)(frame * inputs + channel) / 1000.0f;
        }
    }
    AMRMatrixProcessInterleaved(input, output, frames, inputs, outputs, gains);
    for (uint32_t frame = 0; frame < frames; ++frame) {
        for (uint32_t channel = 0; channel < outputs; ++channel) {
            assert(output[(size_t)frame * outputs + channel]
                == input[(size_t)frame * inputs + channel]);
        }
    }

    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, inputs, outputs));
    AMRMatrixSetAllGains(matrix, gains, (size_t)inputs * outputs, inputs, outputs);
    assert(AMRMatrixGetGain(matrix, 95, 95) == 1.0f);
    assert(AMRMatrixGetGain(matrix, 95, 103) == 0.0f);
    AMRMatrixDestroy(matrix);
    free(output);
    free(input);
    free(gains);
}

static void test_fir_reference_delta_delay_boundaries_reset_and_bypass(void) {
    AMRFIRReference *fir = AMRFIRReferenceCreate(16);
    assert(fir != NULL);

    const float delta[1] = {1.0f};
    assert(AMRFIRReferenceConfigure(fir, delta, 1));
    assert(AMRFIRReferenceGetTapCount(fir) == 1);
    const float input[8] = {1.0f, -0.5f, 0.25f, 0.0f, 0.1f, 0.2f, 0.3f, 0.4f};
    float output[8] = {0};
    AMRFIRReferenceProcess(fir, input, output, 3);
    AMRFIRReferenceProcess(fir, input + 3, output + 3, 1);
    AMRFIRReferenceProcess(fir, input + 4, output + 4, 4);
    assert(memcmp(input, output, sizeof(input)) == 0);

    const float delay[5] = {0, 0, 0, 0, 1};
    assert(AMRFIRReferenceConfigure(fir, delay, 5));
    const float impulse[10] = {1, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    memset(output, 0, sizeof(output));
    float delayed[10] = {0};
    AMRFIRReferenceProcess(fir, impulse, delayed, 2);
    AMRFIRReferenceProcess(fir, impulse + 2, delayed + 2, 3);
    AMRFIRReferenceProcess(fir, impulse + 5, delayed + 5, 5);
    for (uint32_t index = 0; index < 10; ++index) {
        assert(delayed[index] == (index == 4 ? 1.0f : 0.0f));
    }

    AMRFIRReferenceReset(fir);
    memset(delayed, 0, sizeof(delayed));
    AMRFIRReferenceProcess(fir, impulse, delayed, 10);
    assert(delayed[4] == 1.0f);

    AMRFIRReferenceSetBypass(fir, true);
    AMRFIRReferenceProcess(fir, input, output, 8);
    assert(memcmp(input, output, sizeof(input)) == 0);
    AMRFIRReferenceDestroy(fir);
}

static void test_partitioned_fir_matches_reference(void) {
    const uint32_t partitionSize = 16;
    AMRPartitionedFIR *partitioned = AMRPartitionedFIRCreate(128, partitionSize);
    AMRFIRReference *reference = AMRFIRReferenceCreate(128);
    assert(partitioned != NULL && reference != NULL);
    float coefficients[37] = {0};
    coefficients[0] = 0.5f;
    coefficients[3] = -0.25f;
    coefficients[16] = 0.125f;
    coefficients[36] = 0.0625f;
    assert(AMRPartitionedFIRConfigure(partitioned, coefficients, 37));
    assert(AMRFIRReferenceConfigure(reference, coefficients, 37));
    assert(AMRPartitionedFIRGetLatency(partitioned) == partitionSize);
    assert(AMRPartitionedFIRGetTapCount(partitioned) == 37);
    assert(!AMRPartitionedFIRIsProcessing(partitioned));
    assert(AMRPartitionedFIRBeginProcessing(partitioned));
    assert(AMRPartitionedFIRIsProcessing(partitioned));
    assert(!AMRPartitionedFIRConfigure(partitioned, coefficients, 37));

    float input[192] = {0};
    float expected[192] = {0};
    float actual[192] = {0};
    for (uint32_t index = 0; index < 128; ++index) {
        input[index] = sinf((float)index * 0.173f) * 0.4f;
    }
    input[0] += 1.0f;
    AMRFIRReferenceProcess(reference, input, expected, 192);
    const uint32_t pattern[] = {1, 7, 3, 19, 2, 31, 5};
    uint32_t offset = 0;
    uint32_t patternIndex = 0;
    while (offset < 192) {
        uint32_t frames = pattern[patternIndex % 7];
        if (frames > 192 - offset) { frames = 192 - offset; }
        AMRPartitionedFIRProcess(partitioned, input + offset, actual + offset, frames);
        offset += frames;
        patternIndex += 1;
    }
    for (uint32_t index = 0; index < 192; ++index) {
        const float delayedReference = index < partitionSize ? 0.0f : expected[index - partitionSize];
        assert(fabsf(actual[index] - delayedReference) < 0.0001f);
    }
    assert(AMRPartitionedFIRGetProcessedBlockCount(partitioned) == 12);
    AMRPartitionedFIREndProcessing(partitioned);
    assert(!AMRPartitionedFIRIsProcessing(partitioned));
    assert(AMRPartitionedFIRConfigure(partitioned, coefficients, 37));

    AMRPartitionedFIRReset(partitioned);
    AMRPartitionedFIRSetBypass(partitioned, true);
    memset(actual, 0, sizeof(actual));
    AMRPartitionedFIRProcess(partitioned, input, actual, 192);
    assert(memcmp(input, actual, sizeof(input)) == 0);

    AMRFIRReferenceDestroy(reference);
    AMRPartitionedFIRDestroy(partitioned);
}

static void test_long_partitioned_fir_tail_is_not_truncated(void) {
    const uint32_t tapCounts[] = {65536, 131072};
    const uint32_t partitionSize = 256;
    for (uint32_t test = 0; test < 2; ++test) {
        const uint32_t taps = tapCounts[test];
        const uint32_t frames = taps + partitionSize * 2;
        float *coefficients = calloc(taps, sizeof(float));
        float *input = calloc(frames, sizeof(float));
        float *output = calloc(frames, sizeof(float));
        assert(coefficients != NULL && input != NULL && output != NULL);
        coefficients[0] = 0.5f;
        coefficients[32768] = -0.125f;
        coefficients[taps - 1] = 0.25f;
        input[0] = 1.0f;
        AMRPartitionedFIR *fir = AMRPartitionedFIRCreate(taps, partitionSize);
        assert(fir != NULL && AMRPartitionedFIRConfigure(fir, coefficients, taps));
        assert(AMRPartitionedFIRGetTapCount(fir) == taps);
        assert(AMRPartitionedFIRGetLatency(fir) == partitionSize);
        assert(AMRPartitionedFIRBeginProcessing(fir));
        const uint32_t pattern[] = {1, 255, 513, 64, 127};
        for (uint32_t offset = 0, chunk = 0; offset < frames; ++chunk) {
            uint32_t count = pattern[chunk % 5];
            if (count > frames - offset) { count = frames - offset; }
            AMRPartitionedFIRProcess(fir, input + offset, output + offset, count);
            offset += count;
        }
        for (uint32_t index = 0; index < frames; ++index) {
            float expected = 0;
            if (index == partitionSize) { expected = 0.5f; }
            if (index == 32768 + partitionSize) { expected = -0.125f; }
            if (index == taps - 1 + partitionSize) { expected = 0.25f; }
            assert(isfinite(output[index]) && fabsf(output[index] - expected) < 0.0001f);
        }
        AMRPartitionedFIREndProcessing(fir);
        AMRPartitionedFIRReset(fir);
        memset(input, 0, frames * sizeof(float));
        AMRPartitionedFIRProcess(fir, input, output, frames);
        for (uint32_t index = 0; index < frames; ++index) {
            assert(fabsf(output[index]) < 0.0001f);
        }
        AMRPartitionedFIRDestroy(fir);
        // The bank wrapper must accept the same length, not just the oracle.
        AMRFIRBank *bank = AMRFIRBankCreate(1, taps, partitionSize);
        assert(bank != NULL && AMRFIRBankConfigureChannel(bank, 0, coefficients, taps, 0.5f));
        assert(AMRFIRBankBeginProcessing(bank));
        AMRFIRBankEndProcessing(bank);
        AMRFIRBankDestroy(bank);
        free(coefficients); free(input); free(output);
    }
}

static void test_bounded_fir_bank_common_latency_and_headroom(void) {
    const uint32_t partitionSize = 16;
    AMRFIRBank *bank = AMRFIRBankCreate(3, 128, partitionSize);
    assert(bank != NULL);
    assert(AMRFIRBankCreate(AMR_MAX_FIR_BANK_CHANNELS + 1, 128, partitionSize) == NULL);
    assert(AMRFIRBankGetChannelCount(bank) == 3);
    assert(AMRFIRBankGetLatency(bank) == partitionSize);
    const float delta[] = {1.0f};
    const float oneSampleDelay[] = {0.0f, 1.0f};
    assert(AMRFIRBankConfigureChannel(bank, 0, delta, 1, 0.5f));
    assert(AMRFIRBankConfigureChannel(bank, 1, oneSampleDelay, 2, 1.0f));
    assert(!AMRFIRBankBeginProcessing(bank));
    assert(AMRFIRBankConfigureChannel(bank, 2, delta, 1, 0.25f));
    assert(fabsf(AMRFIRBankGetLinearHeadroomGain(bank, 0) - 0.5f) < 0.0001f);
    assert(!AMRFIRBankConfigureChannel(bank, 0, delta, 1, 1.1f));
    const float invalidFilter[] = {NAN};
    assert(!AMRFIRBankConfigureChannel(bank, 0, invalidFilter, 1, 1.0f));
    assert(AMRFIRBankBeginProcessing(bank));
    assert(AMRFIRBankIsProcessing(bank));
    assert(!AMRFIRBankConfigureChannel(bank, 0, delta, 1, 1.0f));

    float input0[96] = {0};
    float input1[96] = {0};
    float input2[96] = {0};
    float output0[96] = {0};
    float output1[96] = {0};
    float output2[96] = {0};
    input0[0] = 1.0f;
    input1[0] = 1.0f;
    input2[0] = 1.0f;
    const float *inputs[] = {input0, input1, input2};
    float *outputs[] = {output0, output1, output2};
    const uint32_t pattern[] = {7, 1, 19, 3, 29, 11};
    uint32_t offset = 0;
    uint32_t patternIndex = 0;
    while (offset < 96) {
        uint32_t frames = pattern[patternIndex % 6];
        if (frames > 96 - offset) { frames = 96 - offset; }
        const float *inputSlices[] = {input0 + offset, input1 + offset, input2 + offset};
        float *outputSlices[] = {output0 + offset, output1 + offset, output2 + offset};
        AMRFIRBankProcessPlanar(bank, inputSlices, outputSlices, frames);
        offset += frames;
        ++patternIndex;
    }
    assert(fabsf(output0[partitionSize] - 0.5f) < 0.0001f);
    assert(fabsf(output1[partitionSize + 1] - 1.0f) < 0.0001f);
    assert(fabsf(output2[partitionSize] - 0.25f) < 0.0001f);
    assert(AMRFIRBankGetProcessedBlockCount(bank, 0) == 6);
    assert(AMRFIRBankGetProcessedBlockCount(bank, 1) == 6);
    assert(AMRFIRBankGetProcessedBlockCount(bank, 2) == 6);

    AMRFIRBankEndProcessing(bank);
    assert(!AMRFIRBankIsProcessing(bank));
    const float boostedDelta[] = {2.0f};
    assert(AMRFIRBankConfigureChannel(bank, 0, boostedDelta, 1, 1.0f));
    AMRFIRBankReset(bank);
    memset(input0, 0, sizeof(input0));
    memset(input1, 0, sizeof(input1));
    memset(input2, 0, sizeof(input2));
    memset(output0, 0, sizeof(output0));
    memset(output1, 0, sizeof(output1));
    memset(output2, 0, sizeof(output2));
    input0[0] = 1.0f;
    input1[0] = 0.5f;
    input2[0] = 0.25f;
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 32);
    assert(AMRFIRBankGetOverloadSampleCount(bank) == 1);
    assert(AMRFIRBankGetNonFiniteSampleCount(bank) == 0);
    assert(fabsf(AMRFIRBankGetPeak(bank) - 2.0f) < 0.0001f);
    assert(AMRFIRBankGetProtectionFallbackCount(bank) == 1);
    assert(AMRFIRBankGetCurrentWetMix(bank) == 0.0f);
    assert(AMRFIRBankGetTargetWetMix(bank) == 0.0f);
    // Any lane fault substitutes latency-matched dry for the entire bank in
    // the same callback; a safe neighbouring lane cannot leak wet samples.
    assert(fabsf(output0[partitionSize] - 1.0f) < 0.0001f);
    assert(fabsf(output1[partitionSize] - 0.5f) < 0.0001f);
    assert(fabsf(output1[partitionSize + 1]) < 0.0001f);
    assert(fabsf(output2[partitionSize] - 0.25f) < 0.0001f);
    AMRFIRBankEndProcessing(bank);
    AMRFIRBankResetDiagnostics(bank);
    assert(AMRFIRBankGetOverloadSampleCount(bank) == 0);
    assert(AMRFIRBankGetProtectionFallbackCount(bank) == 0);
    AMRFIRBankReset(bank);
    assert(AMRFIRBankConfigureChannel(bank, 0, delta, 1, 1.0f));
    memset(input0, 0, sizeof(input0));
    memset(output0, 0, sizeof(output0));
    input0[0] = NAN;
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 32);
    assert(AMRFIRBankGetNonFiniteSampleCount(bank) == 1);
    for (uint32_t index = 0; index < 32; ++index) {
        assert(isfinite(output0[index]));
    }
    AMRFIRBankEndProcessing(bank);
    memset(output0, 1, sizeof(output0));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 96);
    for (uint32_t index = 0; index < 96; ++index) {
        assert(output0[index] == 0.0f);
    }
    AMRFIRBankDestroy(bank);
}

static void test_partitioned_fir_scalar_vdsp_complex_mac_equivalence(void) {
    const uint32_t partitionSize = 32;
    const uint32_t tapCount = 257;
    const uint32_t frameCount = 777;
    AMRPartitionedFIR *scalar = AMRPartitionedFIRCreate(tapCount, partitionSize);
    AMRPartitionedFIR *vdsp = AMRPartitionedFIRCreate(tapCount, partitionSize);
    assert(scalar != NULL && vdsp != NULL);
    float coefficients[tapCount];
    float input[frameCount];
    float scalarOutput[frameCount];
    float vdspOutput[frameCount];
    for (uint32_t index = 0; index < tapCount; ++index) {
        coefficients[index] = sinf((float)index * 0.071f) * expf(-(float)index / 90.0f) * 0.02f;
    }
    for (uint32_t index = 0; index < frameCount; ++index) {
        input[index] = sinf((float)index * 0.031f) * 0.4f
            + cosf((float)index * 0.113f) * 0.1f;
    }
    memset(scalarOutput, 0, sizeof(scalarOutput));
    memset(vdspOutput, 0, sizeof(vdspOutput));
    assert(AMRPartitionedFIRConfigure(scalar, coefficients, tapCount));
    assert(AMRPartitionedFIRConfigure(vdsp, coefficients, tapCount));
    assert(AMRPartitionedFIRGetComplexMACBackend(scalar) == AMRFIRComplexMACBackendScalar);
    assert(AMRPartitionedFIRSetComplexMACBackend(vdsp, AMRFIRComplexMACBackendVDSP));
    assert(AMRPartitionedFIRGetComplexMACBackend(vdsp) == AMRFIRComplexMACBackendVDSP);
    assert(!AMRPartitionedFIRSetComplexMACBackend(vdsp, (AMRFIRComplexMACBackend)99));
    assert(AMRPartitionedFIRBeginProcessing(scalar));
    assert(AMRPartitionedFIRBeginProcessing(vdsp));
    assert(!AMRPartitionedFIRSetComplexMACBackend(vdsp, AMRFIRComplexMACBackendScalar));
    const uint32_t pattern[] = {1, 7, 61, 3, 32, 95, 11};
    uint32_t offset = 0;
    uint32_t patternIndex = 0;
    while (offset < frameCount) {
        uint32_t frames = pattern[patternIndex % 7];
        if (frames > frameCount - offset) { frames = frameCount - offset; }
        AMRPartitionedFIRProcess(scalar, input + offset, scalarOutput + offset, frames);
        AMRPartitionedFIRProcess(vdsp, input + offset, vdspOutput + offset, frames);
        offset += frames;
        ++patternIndex;
    }
    float maximumResidual = 0.0f;
    for (uint32_t index = 0; index < frameCount; ++index) {
        const float residual = fabsf(scalarOutput[index] - vdspOutput[index]);
        if (residual > maximumResidual) { maximumResidual = residual; }
    }
    assert(maximumResidual < 0.00001f);
    AMRPartitionedFIREndProcessing(scalar);
    AMRPartitionedFIREndProcessing(vdsp);
    AMRPartitionedFIRDestroy(scalar);
    AMRPartitionedFIRDestroy(vdsp);
}

static void test_shadow_ioproc_probe_is_bounded_and_does_not_replace_audio(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.1f, 440.0f, 8000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 128);
    assert(graph != NULL);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 8000.0);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    AMRShadowProbeDiagnostics diagnostics = {0};
    AMRDeviceGraphGetShadowProbeDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRShadowProbeStateIdle);
    assert(!AMRDeviceGraphStartShadowProbe(
        graph, AMRFIRComplexMACBackendVDSP, 8193));
    assert(AMRDeviceGraphStartShadowProbe(
        graph, AMRFIRComplexMACBackendVDSP, 8));
    assert(!AMRDeviceGraphStartShadowProbe(
        graph, AMRFIRComplexMACBackendScalar, 8));

    float samples[64] = {0};
    AudioBufferList list = {0};
    list.mNumberBuffers = 1;
    list.mBuffers[0].mNumberChannels = 1;
    list.mBuffers[0].mDataByteSize = sizeof(samples);
    list.mBuffers[0].mData = samples;
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    for (uint32_t callback = 0; callback < 8; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &list) == noErr);
    }
    AMRDeviceGraphGetShadowProbeDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRShadowProbeStateComplete);
    assert(diagnostics.completedCallbackCount == 8);
    assert(diagnostics.backend == AMRFIRComplexMACBackendVDSP);
    assert(diagnostics.nonFiniteSampleCount == 0);
    assert(diagnostics.frameCapacityExceededCount == 0);
    bool audioWasRendered = false;
    for (uint32_t frame = 0; frame < 64; ++frame) {
        if (fabsf(samples[frame]) > 0.000001f) { audioWasRendered = true; }
    }
    assert(audioWasRendered);
    uint64_t probeDurations[8] = {0};
    uint64_t fullDurations[8] = {0};
    assert(AMRDeviceGraphCopyShadowProbeDurations(
        graph, probeDurations, fullDurations, 8) == 8);
    uint64_t totalFullDuration = 0;
    for (uint32_t index = 0; index < 8; ++index) {
        assert(fullDurations[index] >= probeDurations[index]);
        totalFullDuration += fullDurations[index];
    }
    assert(totalFullDuration > 0);
    assert(AMRDeviceGraphStartShadowProbe(graph, AMRFIRComplexMACBackendScalar, 8));
    assert(AMROutputBridgeIOProc(output, &flags, &timestamp, 0, 64, &list) == noErr);
    assert(AMROutputBridgeIOProc(output, &flags, &timestamp, 0, 32, &list) == noErr);
    AMRDeviceGraphGetShadowProbeDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRShadowProbeStateComplete);
    assert(diagnostics.firstFrameCount == 64 && diagnostics.lastFrameCount == 32);
    assert(diagnostics.completedCallbackCount == 1);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static float mean_absolute_value(const float *samples, uint32_t count) {
    float sum = 0.0f;
    for (uint32_t index = 0; index < count; ++index) { sum += fabsf(samples[index]); }
    return count > 0 ? sum / (float)count : 0.0f;
}

static void test_live_output_trim_unity_attenuation_and_segmented_ramp(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 1000.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 128);
    assert(graph != NULL);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, false) == 1.0f);
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, true) == 1.0f);
    assert(!AMRDeviceGraphSetOutputTrim(graph, 0, NAN, 96));
    assert(!AMRDeviceGraphSetOutputTrim(graph, 0, 1.01f, 96));
    assert(!AMRDeviceGraphSetOutputTrim(graph, 0, 0.0f, 96));
    assert(!AMRDeviceGraphSetOutputTrim(graph, 0, 0.5f, 0));
    assert(!AMRDeviceGraphSetOutputTrim(graph, 1, 0.5f, 96));

    float samples[96] = {0};
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(samples),
            .mData = samples
        }}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    // Let the existing calibration-generator fade reach its target before the
    // independent final-output trim is evaluated.
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    const float unityLevel = mean_absolute_value(samples, 96);
    assert(unityLevel > 0.1f);
    const float unityPeak = AMRDeviceGraphConsumeOutputPostTrimPeak(graph, 0);
    assert(unityPeak > 0.19f && unityPeak <= 0.201f);
    const float unityHeldPeak = AMRDeviceGraphGetOutputPostTrimHeldPeak(graph, 0);
    assert(unityHeldPeak > 0.19f && unityHeldPeak <= 0.201f);
    AMRDeviceGraphResetOutputPostTrimHeldPeaks(graph);
    assert(AMRDeviceGraphGetOutputPostTrimHeldPeak(graph, 0) == 0.0f);
    assert(AMRDeviceGraphConsumeOutputPostTrimPeak(graph, 0) == 0.0f);

    assert(AMRDeviceGraphSetOutputTrim(graph, 0, 0.5f, 96));
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, true) == 0.5f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    const float rampLevel = mean_absolute_value(samples, 96);
    assert(rampLevel > unityLevel * 0.55f && rampLevel < unityLevel * 0.95f);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 0.5f) < 0.0001f);
    const float rampPeak = AMRDeviceGraphConsumeOutputPostTrimPeak(graph, 0);
    assert(rampPeak > 0.1f && rampPeak <= 0.201f);
    AMRDeviceGraphResetOutputPostTrimHeldPeaks(graph);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    const float attenuatedLevel = mean_absolute_value(samples, 96);
    assert(fabsf(attenuatedLevel / unityLevel - 0.5f) < 0.001f);
    const float attenuatedPeak = AMRDeviceGraphConsumeOutputPostTrimPeak(graph, 0);
    assert(attenuatedPeak > 0.099f && attenuatedPeak <= 0.101f);
    const float attenuatedHeldPeak = AMRDeviceGraphGetOutputPostTrimHeldPeak(graph, 0);
    assert(attenuatedHeldPeak > 0.099f && attenuatedHeldPeak <= 0.101f);
    assert(AMRDeviceGraphGetOutputTrimSnapshotGeneration(graph) >= 1);

    assert(AMRDeviceGraphSetOutputTrim(graph, 0, 0.25f, 192));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - (5.0f / 12.0f)) < 0.0001f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 32, &outputList) == noErr);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 0.375f) < 0.0001f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 0.25f) < 0.0001f);

    AMRDeviceGraphClearOutputTrims(graph, 96);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 96, &outputList) == noErr);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 1.0f) < 0.0001f);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_output_trim_snapshot_is_complete_and_fail_closed(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 2));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 500.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 2, 128);
    assert(graph != NULL);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 2, 0, 2, true);
    assert(output != NULL);

    const float firstSnapshot[] = {0.25f, 0.5f};
    const float invalidSnapshot[] = {0.125f, NAN};
    assert(!AMRDeviceGraphPrimeOutputTrimSnapshot(graph, invalidSnapshot, 2));
    assert(!AMRDeviceGraphPrimeOutputTrimSnapshot(graph, firstSnapshot, 1));
    assert(AMRDeviceGraphPrimeOutputTrimSnapshot(graph, firstSnapshot, 2));
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, true) == 0.25f);
    assert(AMRDeviceGraphGetOutputTrim(graph, 1, true) == 0.5f);
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, false) == 0.25f);
    assert(AMRDeviceGraphGetOutputTrim(graph, 1, false) == 0.5f);

    float first[64] = {0};
    float second[64] = {0};
    struct {
        UInt32 numberBuffers;
        AudioBuffer buffers[2];
    } storage = {
        .numberBuffers = 2,
        .buffers = {
            {.mNumberChannels = 1, .mDataByteSize = sizeof(first), .mData = first},
            {.mNumberChannels = 1, .mDataByteSize = sizeof(second), .mData = second}
        }
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, (AudioBufferList *)&storage) == noErr);
    AMRAudioFlowChannelDiagnostics flow0 = {0};
    AMRAudioFlowChannelDiagnostics flow1 = {0};
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 0, &flow0);
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow1);
    assert(flow0.rawMatrixPeak > 0.1f && flow0.rawMatrixPeak <= 0.201f);
    assert(flow0.correctedMatrixPeak == flow0.rawMatrixPeak);
    assert(flow0.postFIRPeak == flow0.correctedMatrixPeak);
    assert(fabsf(flow0.postTrimPeak / flow0.postFIRPeak - 0.25f) < 0.001f);
    assert(flow1.postTrimPeak == 0.0f);
    assert(flow0.matrixOverRangeCount == 0);
    assert(flow0.firBypassMismatchCount == 0);
    assert(flow0.trimViolationCount == 0);
    assert(fabsf(flow0.hardwareBufferPeak - flow0.postTrimPeak) < 0.000001f);
    assert(flow0.hardwareCopyMismatchCount == 0);
    assert(flow0.hardwareOverRangeCount == 0);
    assert(flow0.hardwareNonFiniteCount == 0);
    assert(flow0.outputUnderrunCount == 0);
    assert(flow0.outputDroppedFrameCount == 0);
    assert(!AMRDeviceGraphPrimeOutputTrimSnapshot(graph, firstSnapshot, 2));
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 0.25f) < 0.0001f);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 1, false) - 0.5f) < 0.0001f);

    assert(!AMRDeviceGraphSetOutputTrimSnapshot(graph, invalidSnapshot, 2, 64));
    assert(!AMRDeviceGraphSetOutputTrimSnapshot(graph, firstSnapshot, 1, 64));
    assert(AMRDeviceGraphGetOutputTrim(graph, 0, true) == 0.25f);
    assert(AMRDeviceGraphGetOutputTrim(graph, 1, true) == 0.5f);

    const float secondSnapshot[] = {0.125f, 0.25f};
    assert(AMRDeviceGraphSetOutputTrimSnapshot(graph, secondSnapshot, 2, 64));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, (AudioBufferList *)&storage) == noErr);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 0, false) - 0.125f) < 0.0001f);
    assert(fabsf(AMRDeviceGraphGetOutputTrim(graph, 1, false) - 0.25f) < 0.0001f);

    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_hardware_output_boundary_and_secondary_ring_diagnostics(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 2));
    AMRMatrixSetCalibrationSignal(matrix, true, 1, 0.2f, 500.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 2, 128);
    assert(graph != NULL);
    AMROutputBridge *primary = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    AMROutputBridge *secondary = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)2, 1, 1, 1, false);
    assert(primary != NULL && secondary != NULL);

    float primarySamples[64] = {0};
    float secondarySamples[64] = {0};
    AudioBufferList primaryList = {
        .mNumberBuffers = 1,
        .mBuffers = {{.mNumberChannels = 1, .mDataByteSize = sizeof(primarySamples), .mData = primarySamples}}
    };
    AudioBufferList secondaryList = {
        .mNumberBuffers = 1,
        .mBuffers = {{.mNumberChannels = 1, .mDataByteSize = sizeof(secondarySamples), .mData = secondarySamples}}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    assert(AMROutputBridgeIOProc(
        primary, &flags, &timestamp, 0, 64, &primaryList) == noErr);
    assert(AMROutputBridgeIOProc(
        secondary, &flags, &timestamp, 0, 64, &secondaryList) == noErr);
    assert(mean_absolute_value(secondarySamples, 64) > 0.05f);

    AMRAudioFlowChannelDiagnostics flow = {0};
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(flow.hardwareBufferPeak > 0.1f);
    assert(flow.hardwareCopyMismatchCount == 0);
    assert(flow.hardwareOverRangeCount == 0);
    assert(flow.hardwareNonFiniteCount == 0);
    assert(flow.outputUnderrunCount == 0);
    assert(flow.outputDroppedFrameCount == 0);

    assert(AMROutputBridgeIOProc(
        secondary, &flags, &timestamp, 0, 64, &secondaryList) == noErr);
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(flow.hardwareBufferPeak == 0.0f);
    assert(flow.outputUnderrunCount == 1);

    for (uint32_t callback = 0; callback < 513; ++callback) {
        assert(AMROutputBridgeIOProc(
            primary, &flags, &timestamp, 0, 64, &primaryList) == noErr);
    }
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(flow.outputDroppedFrameCount == 64);

    AudioBufferList malformed = {.mNumberBuffers = 0};
    assert(AMROutputBridgeIOProc(
        primary, &flags, &timestamp, 0, 64, &malformed) == noErr);
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 0, &flow);
    assert(flow.hardwareCopyMismatchCount == 1);

    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_lfe_playback_modes_atomic_gain_and_peak_protection(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(AMRMatrixConfigureDimensions(matrix, 1, 2));
    AMRMatrixSetCalibrationSignal(matrix, true, 1, 0.25f, 500.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 2, 128);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(graph, (AudioUnit)(uintptr_t)1, 2, 0, 2, true);
    // An intentionally unsafe upstream loudness filter exercises overload
    // protection without weakening the generator's 0.25 amplitude cap.
    const uint32_t bank = AMRDeviceGraphBeginLoudnessFIRConfiguration(graph);
    const float identity[] = {1}, excessive[] = {5};
    assert(bank != UINT32_MAX);
    assert(AMRDeviceGraphSetLoudnessFIRChannel(graph, bank, 0, identity, 1));
    assert(AMRDeviceGraphSetLoudnessFIRChannel(graph, bank, 1, excessive, 1));
    assert(AMRDeviceGraphCommitLoudnessFIRConfiguration(graph, bank));
    assert(AMRDeviceGraphSetLoudnessChannelEnabled(graph, 1, true));
    AMRDeviceGraphSetLoudnessBackend(graph, AMRLoudnessBackendFIR);
    const float gains[] = {0.5f, 3.1622777f};
    const uint32_t limitedModes[] = {0, 2}, ordinaryModes[] = {0, 0}, strictModes[] = {0, 1};
    assert(!AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, ordinaryModes, 2, 64, true));
    assert(!AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, strictModes, 2, 64, true));
    assert(!AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, limitedModes, 1, 64, true));
    assert(!AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, limitedModes, 2, UINT32_MAX, false));
    assert(AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, limitedModes, 2, 0, true));
    assert(!AMRDeviceGraphSetLFEPlaybackSnapshot(graph, gains, limitedModes, 2, 0, true));
    assert(AMRDeviceGraphGetOutputTrim(graph, 1, false) == gains[1]);
    float first[64] = {0}, second[64] = {0};
    struct { UInt32 count; AudioBuffer buffers[2]; } list = {
        .count = 2, .buffers = {
            {.mNumberChannels = 1, .mDataByteSize = sizeof(first), .mData = first},
            {.mNumberChannels = 1, .mDataByteSize = sizeof(second), .mData = second}
        }
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp time = {0};
    for (int block = 0; block < 80; ++block) {
        assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
        for (int i = 0; i < 64; ++i) { assert(isfinite(second[i]) && fabsf(second[i]) <= 1.000001f); }
    }
    uint64_t limited = 0, gated = 0;
    float reduction = 0;
    uint32_t mode = 0;
    AMRDeviceGraphGetLFEProtectionDiagnostics(graph, 1, &limited, &gated, &reduction, &mode);
    assert(limited > 0 && gated == 0 && reduction > 8 && mode == 2);
    AMRAudioFlowChannelDiagnostics flow = {0};
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(flow.hardwareOverRangeCount == 0 && flow.hardwareCopyMismatchCount == 0 && flow.trimViolationCount == 0);

    // Interrupt a ramp out of positive gain twice. Protection must survive
    // even though the previous command already requested ordinary trim.
    const float down[] = {0.5f, 0.9f}, lower[] = {0.5f, 0.5f};
    assert(AMRDeviceGraphSetLFEPlaybackSnapshot(graph, down, ordinaryModes, 2, 256, false));
    assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
    assert(AMRDeviceGraphSetLFEPlaybackSnapshot(graph, lower, ordinaryModes, 2, 256, false));
    for (int block = 0; block < 6; ++block) {
        assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
        for (int i = 0; i < 64; ++i) { assert(fabsf(second[i]) <= 1.000001f); }
    }
    AMRDeviceGraphGetLFEProtectionDiagnostics(graph, 1, NULL, NULL, NULL, &mode);
    assert(mode == 0 && AMRDeviceGraphGetOutputTrim(graph, 1, false) == 0.5f);

    // Ordinary channel has exactly its original trim, not a common reserve.
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.25f, 500.0f, 48000.0f);
    for (int block = 0; block < 8; ++block) {
        assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
    }
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 0, &flow);
    assert(flow.postTrimPeak > 0.124f && flow.postTrimPeak <= 0.12501f);

    // Full alignment does not compress: unexpected upstream over-range is
    // gated for the LFE block and reported, never silently called success.
    AMRMatrixSetCalibrationSignal(matrix, true, 1, 0.25f, 500.0f, 48000.0f);
    const float strictGains[] = {0.5f, 1.0f};
    assert(AMRDeviceGraphSetLFEPlaybackSnapshot(graph, strictGains, strictModes, 2, 64, false));
    for (int block = 0; block < 8; ++block) {
        assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
    }
    AMRDeviceGraphGetLFEProtectionDiagnostics(graph, 1, NULL, &gated, NULL, &mode);
    assert(mode == 1 && gated > 0);
    assert(mean_absolute_value(second, 64) == 0);
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    const float safeStrict[] = {0.5f, 0.25f};
    assert(AMRDeviceGraphSetLFEPlaybackSnapshot(graph, safeStrict, strictModes, 2, 64, false));
    for (int block = 0; block < 8; ++block) {
        assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
    }
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(AMROutputBridgeIOProc(output, &flags, &time, 0, 64, (AudioBufferList *)&list) == noErr);
    AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 1, &flow);
    assert(mean_absolute_value(second, 64) > 0.15f && flow.postTrimPeak <= 0.313f);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_playback_fir_boundary_dry_engage_and_automatic_fallback(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 750.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 256);
    assert(graph != NULL);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 48000.0);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);

    AMRDeviceGraphSetFIRQualifiedCallbackFrames(graph, 64);
    AMRFIRBank *bank = AMRFIRBankCreate(1, 64, 16);
    assert(bank != NULL);
    const float halfGain[] = {0.5f};
    assert(AMRFIRBankConfigureChannel(bank, 0, halfGain, 1, 1.0f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, true));
    const uint32_t lane[] = {0};
    assert(AMRDeviceGraphInstallPlaybackFIRBank(graph, bank, lane, 1));
    assert(!AMRDeviceGraphStartShadowProbe(
        graph, AMRFIRComplexMACBackendScalar, 8));

    AMRPlaybackFIRDiagnostics diagnostics = {0};
    AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &diagnostics);
    assert(diagnostics.installed);
    assert(diagnostics.laneCount == 1);
    assert(diagnostics.latencySamples == 16);
    assert(diagnostics.currentWetMix == 0.0f);
    assert(diagnostics.targetWetMix == 0.0f);

    float samples[64] = {0};
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(samples),
            .mData = samples
        }}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    for (uint32_t warmup = 0; warmup < 3; ++warmup) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    }
    const float dryLevel = mean_absolute_value(samples, 64);
    assert(dryLevel > 0.1f);

    assert(AMRDeviceGraphSetOutputTrim(graph, 0, 0.5f, 64));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    const float trimmedDryLevel = mean_absolute_value(samples, 64);
    assert(fabsf(trimmedDryLevel / dryLevel - 0.5f) < 0.02f);

    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1.0f, 0);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    const float wetLevel = mean_absolute_value(samples, 64);
    assert(fabsf(wetLevel / trimmedDryLevel - 0.5f) < 0.02f);
    AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &diagnostics);
    assert(diagnostics.currentWetMix == 1.0f);
    assert(diagnostics.targetWetMix == 1.0f);

    assert(AMROutputBridgeIOProc(output, &flags, &timestamp, 0, 32, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &diagnostics);
    assert(diagnostics.currentWetMix == 0.0f && diagnostics.targetWetMix == 0.0f);
    assert(diagnostics.automaticDryFallbackCount == 1);

    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 0.0f, 0);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    const float restoredDryLevel = mean_absolute_value(samples, 64);
    assert(fabsf(restoredDryLevel / trimmedDryLevel - 1.0f) < 0.02f);
    AMRDeviceGraphDestroy(graph); // graph owns bank after successful install
    AMRMatrixDestroy(matrix);

    matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.25f, 750.0f, 48000.0f);
    graph = AMRDeviceGraphCreate(matrix, 1, 1, 256);
    assert(graph != NULL);
    output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    bank = AMRFIRBankCreate(1, 64, 16);
    assert(bank != NULL);
    const float overloadGain[] = {8.0f};
    assert(AMRFIRBankConfigureChannel(bank, 0, overloadGain, 1, 1.0f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, true));
    assert(AMRDeviceGraphInstallPlaybackFIRBank(graph, bank, lane, 1));
    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1.0f, 0);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &diagnostics);
    assert(diagnostics.overloadSampleCount > 0);
    assert(diagnostics.automaticDryFallbackCount == 1);
    assert(diagnostics.protectionFallbackCount == 1);
    assert(diagnostics.targetWetMix == 0.0f);
    assert(diagnostics.currentWetMix == 0.0f);
    assert(mean_absolute_value(samples, 64) > 0.08f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &diagnostics);
    assert(diagnostics.currentWetMix == 0.0f);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static AMRFIRBank *make_single_lane_fir_bank(float gain, uint32_t partitionSize) {
    AMRFIRBank *bank = AMRFIRBankCreate(1, 64, partitionSize);
    assert(bank != NULL);
    const float taps[] = {gain};
    assert(AMRFIRBankConfigureChannel(bank, 0, taps, 1, 1.0f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, true));
    return bank;
}

static void test_live_playback_fir_identical_bank_sample_continuity(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    AMRMatrixDSP *referenceMatrix = AMRMatrixCreate();
    assert(matrix != NULL && referenceMatrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    assert(AMRMatrixConfigureDimensions(referenceMatrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 750.0f, 48000.0f);
    AMRMatrixSetCalibrationSignal(referenceMatrix, true, 0, 0.2f, 750.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 256);
    AMRDeviceGraph *referenceGraph = AMRDeviceGraphCreate(referenceMatrix, 1, 1, 256);
    assert(graph != NULL && referenceGraph != NULL);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    AMROutputBridge *referenceOutput = AMRDeviceGraphAddOutput(
        referenceGraph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL && referenceOutput != NULL);
    const uint32_t lane[] = {0};
    assert(AMRDeviceGraphInstallPlaybackFIRBank(
        graph, make_single_lane_fir_bank(0.5f, 16), lane, 1));
    assert(AMRDeviceGraphInstallPlaybackFIRBank(
        referenceGraph, make_single_lane_fir_bank(0.5f, 16), lane, 1));
    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1.0f, 0);
    AMRDeviceGraphSetPlaybackFIRWetMix(referenceGraph, 1.0f, 0);

    float samples[64] = {0};
    float referenceSamples[64] = {0};
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{.mNumberChannels = 1, .mDataByteSize = sizeof(samples), .mData = samples}}
    };
    AudioBufferList referenceList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(referenceSamples),
            .mData = referenceSamples
        }}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    for (uint32_t callback = 0; callback < 3; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &outputList) == noErr);
        assert(AMROutputBridgeIOProc(
            referenceOutput, &flags, &timestamp, 0, 64, &referenceList) == noErr);
    }
    AMRFIRBank *identical = make_single_lane_fir_bank(0.5f, 16);
    assert(AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, identical, lane, 1, 37));
    for (uint32_t callback = 0; callback < 8; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &outputList) == noErr);
        assert(AMROutputBridgeIOProc(
            referenceOutput, &flags, &timestamp, 0, 64, &referenceList) == noErr);
        for (uint32_t frame = 0; frame < 64; ++frame) {
            assert(fabsf(samples[frame] - referenceSamples[frame]) < 0.000001f);
        }
    }
    AMRPlaybackFIRHotSwapDiagnostics hotSwap = {0};
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.generation == 2);
    assert(hotSwap.completedSwapCount == 1);

    AMRDeviceGraphDestroy(graph);
    AMRDeviceGraphDestroy(referenceGraph);
    AMRMatrixDestroy(matrix);
    AMRMatrixDestroy(referenceMatrix);
}

static void test_live_playback_fir_hot_swap_cancel_and_rollback(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 750.0f, 48000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 256);
    assert(graph != NULL);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    const uint32_t lane[] = {0};
    AMRFIRBank *initial = make_single_lane_fir_bank(0.5f, 16);
    assert(AMRDeviceGraphInstallPlaybackFIRBank(graph, initial, lane, 1));

    AMRPlaybackFIRHotSwapDiagnostics hotSwap = {0};
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.activeSlot == 0);
    assert(hotSwap.generation == 1);
    assert(!hotSwap.rollbackBankAvailable);

    AMRFIRBank *tooEarly = make_single_lane_fir_bank(0.25f, 16);
    assert(!AMRDeviceGraphInstallPlaybackFIRCandidate(graph, tooEarly, lane, 1, 32));
    AMRFIRBankDestroy(tooEarly);
    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1.0f, 0);

    float samples[64] = {0};
    AudioBufferList outputList = {
        .mNumberBuffers = 1,
        .mBuffers = {{
            .mNumberChannels = 1,
            .mDataByteSize = sizeof(samples),
            .mData = samples
        }}
    };
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    for (uint32_t callback = 0; callback < 3; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    }
    const float initialLevel = mean_absolute_value(samples, 64);
    assert(initialLevel > 0.05f);

    AMRFIRBank *wrongLatency = make_single_lane_fir_bank(0.25f, 32);
    assert(!AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, wrongLatency, lane, 1, 32));
    AMRFIRBankDestroy(wrongLatency);
    AMRFIRBank *candidate = make_single_lane_fir_bank(0.25f, 16);
    const uint32_t staleLane[] = {1};
    assert(!AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, candidate, staleLane, 1, 32));
    assert(!AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, candidate, lane, 1, 0));
    assert(AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, candidate, lane, 1, 32));
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateWarming);
    assert(hotSwap.candidateInstalled);
    assert(hotSwap.warmupFramesRemaining == 17);

    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateCrossfading);
    assert(hotSwap.activeSlot == 0);
    assert(fabsf(mean_absolute_value(samples, 64) / initialLevel - 1.0f) < 0.02f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.activeSlot == 1);
    assert(hotSwap.generation == 2);
    assert(hotSwap.completedSwapCount == 1);
    assert(hotSwap.rollbackBankAvailable);
    assert(fabsf(hotSwap.bankBMix - 1.0f) < 0.0001f);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    const float candidateLevel = mean_absolute_value(samples, 64);
    assert(fabsf(candidateLevel / initialLevel - 0.5f) < 0.02f);

    assert(AMRDeviceGraphRollbackPlaybackFIRBank(graph, 32));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.activeSlot == 0);
    assert(hotSwap.generation == 3);
    assert(hotSwap.completedSwapCount == 2);
    assert(hotSwap.rollbackBankAvailable);
    AMRFIRBank *rolledBackCandidate = AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph);
    assert(rolledBackCandidate == candidate);
    AMRFIRBankDestroy(rolledBackCandidate);

    AMRFIRBank *canceled = make_single_lane_fir_bank(0.75f, 16);
    assert(AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, canceled, lane, 1, 256));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateCrossfading);
    assert(hotSwap.bankBMix > 0.0f && hotSwap.bankBMix < 1.0f);
    assert(AMRDeviceGraphCancelPlaybackFIRHotSwap(graph));
    for (uint32_t callback = 0; callback < 4; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    }
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.activeSlot == 0);
    assert(hotSwap.generation == 3);
    assert(hotSwap.canceledSwapCount == 1);
    assert(!hotSwap.rollbackBankAvailable);
    AMRFIRBank *collectedCanceled = AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph);
    assert(collectedCanceled == canceled);
    AMRFIRBankDestroy(collectedCanceled);
    assert(AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph) == NULL);
    assert(!AMRDeviceGraphCancelPlaybackFIRHotSwap(graph));

    AMRFIRBank *faulted = make_single_lane_fir_bank(8.0f, 16);
    assert(AMRDeviceGraphInstallPlaybackFIRCandidate(
        graph, faulted, lane, 1, 32));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &outputList) == noErr);
    AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &hotSwap);
    assert(hotSwap.state == AMRPlaybackFIRHotSwapStateStable);
    assert(hotSwap.activeSlot == 0);
    assert(hotSwap.generation == 3);
    assert(hotSwap.failedSwapCount == 1);
    for (uint32_t frame = 0; frame < 64; ++frame) {
        assert(isfinite(samples[frame]));
        assert(fabsf(samples[frame]) <= 0.101f);
    }
    AMRFIRBank *collectedFaulted = AMRDeviceGraphCollectRetiredPlaybackFIRBank(graph);
    assert(collectedFaulted == faulted);
    AMRFIRBankDestroy(collectedFaulted);

    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_maximum_legal_fir_bank_allocation(void) {
    AMRFIRBank *bank = AMRFIRBankCreate(AMR_MAX_FIR_BANK_CHANNELS, 32768, 256);
    assert(bank != NULL);
    const float delta[] = {1.0f};
    for (uint32_t channel = 0; channel < AMR_MAX_FIR_BANK_CHANNELS; ++channel) {
        assert(AMRFIRBankConfigureChannel(bank, channel, delta, 1, 0.5f));
    }
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankEndProcessing(bank);
    AMRFIRBankDestroy(bank);
}

static void test_fir_bank_latency_matched_dry_wet_and_ramp(void) {
    const uint32_t partitionSize = 16;
    AMRFIRBank *bank = AMRFIRBankCreate(2, 64, partitionSize);
    assert(bank != NULL);
    const float halved[] = {0.5f};
    assert(AMRFIRBankConfigureChannel(bank, 0, halved, 1, 1.0f));
    assert(AMRFIRBankConfigureChannel(bank, 1, halved, 1, 1.0f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, true));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 1, false));
    assert(AMRFIRBankGetCorrectionEnabled(bank, 0));
    assert(!AMRFIRBankGetCorrectionEnabled(bank, 1));

    float input0[64];
    float input1[64];
    float output0[64] = {0};
    float output1[64] = {0};
    for (uint32_t frame = 0; frame < 64; ++frame) {
        input0[frame] = 1.0f;
        input1[frame] = 1.0f;
    }
    const float *inputs[] = {input0, input1};
    float *outputs[] = {output0, output1};

    AMRFIRBankSetWetMix(bank, 0.0f, 0);
    assert(AMRFIRBankGetCurrentWetMix(bank) == 0.0f);
    assert(AMRFIRBankGetTargetWetMix(bank) == 0.0f);
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, partitionSize);
    AMRFIRBankSetWetMix(bank, 1.0f, 4);
    AMRFIRBankProcessPlanar(
        bank,
        (const float *const[]){input0 + partitionSize, input1 + partitionSize},
        (float *const[]){output0 + partitionSize, output1 + partitionSize},
        partitionSize);
    const float expectedRamp[] = {0.875f, 0.75f, 0.625f, 0.5f};
    for (uint32_t frame = 0; frame < 4; ++frame) {
        assert(fabsf(output0[partitionSize + frame] - expectedRamp[frame]) < 0.0001f);
        assert(fabsf(output1[partitionSize + frame] - 1.0f) < 0.0001f);
    }
    assert(fabsf(AMRFIRBankGetCurrentWetMix(bank) - 1.0f) < 0.0001f);
    assert(AMRFIRBankGetProcessedBlockCount(bank, 0) == 2);
    assert(AMRFIRBankGetProcessedBlockCount(bank, 1) == 2);
    AMRFIRBankEndProcessing(bank);

    AMRFIRBankReset(bank);
    memset(output0, 0, sizeof(output0));
    memset(output1, 0, sizeof(output1));
    AMRFIRBankSetWetMix(bank, 1.0f, 0);
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 32);
    assert(fabsf(output0[partitionSize] - 0.5f) < 0.0001f);
    assert(fabsf(output1[partitionSize] - 1.0f) < 0.0001f);
    AMRFIRBankEndProcessing(bank);

    // User-facing A/B reference: the no-FIR side can share the correction
    // lane's measured attenuation without changing the correction FIR itself.
    assert(AMRFIRBankSetDryReferenceGain(bank, 0, 0.5f));
    AMRFIRBankReset(bank);
    memset(output0, 0, sizeof(output0));
    memset(output1, 0, sizeof(output1));
    AMRFIRBankSetWetMix(bank, 0.0f, 0);
    assert(AMRFIRBankBeginProcessing(bank));
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 32);
    assert(fabsf(output0[partitionSize] - 0.5f) < 0.0001f);
    assert(fabsf(output1[partitionSize] - 1.0f) < 0.0001f);
    AMRFIRBankSetWetMix(bank, 1.0f, 0);
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 32);
    assert(fabsf(output0[partitionSize] - 0.5f) < 0.0001f);
    assert(fabsf(AMRFIRBankGetDryReferenceGain(bank, 0) - 0.5f) < 0.0001f);
    AMRFIRBankEndProcessing(bank);
    AMRFIRBankDestroy(bank);
}

static void test_fir_bank_optional_inter_sample_peak_estimator(void) {
    const uint32_t partitionSize = 16;
    AMRFIRBank *bank = AMRFIRBankCreate(1, 32, partitionSize);
    assert(bank != NULL);
    const float delta[] = {1.0f};
    assert(AMRFIRBankConfigureChannel(bank, 0, delta, 1, 1.0f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, false));
    AMRFIRBankSetInterSamplePeakEstimatorEnabled(bank, true);
    assert(AMRFIRBankGetInterSamplePeakEstimatorEnabled(bank));
    assert(AMRFIRBankBeginProcessing(bank));

    float input[256];
    float output[256] = {0};
    for (uint32_t frame = 0; frame < 256; ++frame) {
        input[frame] = ((frame / 4) & 1U) == 0 ? 0.95f : -0.95f;
    }
    const float *inputs[] = {input};
    float *outputs[] = {output};
    AMRFIRBankProcessPlanar(bank, inputs, outputs, 256);
    assert(fabsf(AMRFIRBankGetPeak(bank) - 0.95f) < 0.0001f);
    assert(AMRFIRBankGetEstimatedInterSamplePeak(bank) > 1.0f);
    assert(AMRFIRBankGetEstimatedInterSampleOverloadCount(bank) > 0);
    assert(AMRFIRBankGetProtectionFallbackCount(bank) == 1);
    assert(AMRFIRBankGetCurrentWetMix(bank) == 0.0f);
    AMRFIRBankEndProcessing(bank);
    AMRFIRBankResetDiagnostics(bank);
    assert(AMRFIRBankGetEstimatedInterSamplePeak(bank) == 0.0f);
    assert(AMRFIRBankGetEstimatedInterSampleOverloadCount(bank) == 0);
    assert(AMRFIRBankGetProtectionFallbackCount(bank) == 0);
    AMRFIRBankDestroy(bank);
}

static void test_incident_capture_records_input_and_post_trim_output(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRMatrixSetCalibrationSignal(matrix, true, 0, 0.2f, 1000.0f, 8000.0f);
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 64);
    assert(graph != NULL);
    assert(!AMRDeviceGraphConfigureIncidentCapture(graph, 1000.0, 10.0));
    assert(AMRDeviceGraphConfigureIncidentCapture(graph, 8000.0, 1.0));
    AMRIncidentCaptureDiagnostics diagnostics = {0};
    AMRDeviceGraphGetIncidentCaptureDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRIncidentCaptureStateIdle);
    assert(diagnostics.capacityFrames == 8000);
    assert(!AMRDeviceGraphStartIncidentCapture(graph, 1, 0));
    assert(AMRDeviceGraphStartIncidentCapture(graph, 0, 0));
    assert(!AMRDeviceGraphStartIncidentCapture(graph, 0, 0));

    AMROutputBridge *output = AMRDeviceGraphAddOutput(
        graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true);
    assert(output != NULL);
    float samples[64] = {0};
    AudioBufferList list = {0};
    list.mNumberBuffers = 1;
    list.mBuffers[0].mNumberChannels = 1;
    list.mBuffers[0].mDataByteSize = sizeof(samples);
    list.mBuffers[0].mData = samples;
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp timestamp = {0};
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &list) == noErr);
    for (uint32_t callback = 1; callback < 125; ++callback) {
        assert(AMROutputBridgeIOProc(
            output, &flags, &timestamp, 0, 64, &list) == noErr);
    }
    float *inputCopy = (float *)calloc(8000, sizeof(float));
    float *outputCopy = (float *)calloc(8000, sizeof(float));
    assert(inputCopy != NULL && outputCopy != NULL);
    assert(AMRDeviceGraphCopyIncidentCapture(graph, inputCopy, outputCopy, 8000) == 0);
    assert(AMRDeviceGraphFreezeIncidentCapture(graph));
    assert(AMROutputBridgeIOProc(
        output, &flags, &timestamp, 0, 64, &list) == noErr);
    AMRDeviceGraphGetIncidentCaptureDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRIncidentCaptureStateFrozen);
    assert(diagnostics.validFrames == 8000);
    assert(AMRDeviceGraphCopyIncidentCapture(graph, inputCopy, outputCopy, 7999) == 0);
    assert(AMRDeviceGraphCopyIncidentCapture(graph, inputCopy, outputCopy, 8000) == 8000);
    bool capturedOutput = false;
    for (uint32_t frame = 0; frame < 8000; ++frame) {
        assert(inputCopy[frame] == 0.0f);
        if (fabsf(outputCopy[frame]) > 0.0001f) { capturedOutput = true; }
    }
    assert(capturedOutput);
    for (uint32_t frame = 0; frame < 64; ++frame) {
        assert(fabsf(outputCopy[7936 + frame] - samples[frame]) < 0.000001f);
    }
    assert(AMRDeviceGraphStartIncidentCapture(graph, 0, 0));
    AMRDeviceGraphGetIncidentCaptureDiagnostics(graph, &diagnostics);
    assert(diagnostics.state == AMRIncidentCaptureStateRecording);
    assert(diagnostics.validFrames == 0);
    free(inputCopy);
    free(outputCopy);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_loudness_accelerate_fir_and_sos_paths(void) {
    AMRLoudnessDSP *processor = AMRLoudnessCreate(1, 64, 3, 4, 48000.0);
    assert(processor != NULL);
    float input[64];
    float output[64];
    const float *inputs[] = { input };
    float *outputs[] = { output };
    for (uint32_t frame = 0; frame < 64; ++frame) { input[frame] = 0.25f; }
    const float fir[3] = { 2.0f, 0.0f, 0.0f };
    const double sos[5] = { 2.0, 0.0, 0.0, 0.0, 0.0 };
    const uint32_t firBank = AMRLoudnessBeginFIRConfiguration(processor);
    assert(firBank != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, firBank, 0, fir, 3));
    assert(AMRLoudnessCommitFIRConfiguration(processor, firBank));
    const uint32_t sosBank = AMRLoudnessBeginSOSConfiguration(processor);
    assert(sosBank != UINT32_MAX);
    assert(AMRLoudnessSetSOSChannel(processor, sosBank, 0, sos, 1));
    assert(AMRLoudnessCommitSOSConfiguration(processor, sosBank));
    AMRLoudnessSetChannelEnabled(processor, 0, true);
    AMRLoudnessSetBackend(processor, AMRLoudnessBackendFIR);
    for (uint32_t block = 0; block < 120; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }
    assert(fabsf(output[63] - 0.5f) < 0.0001f);
    AMRLoudnessSetBackend(processor, AMRLoudnessBackendSOSBiquad);
    for (uint32_t block = 0; block < 120; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }
    assert(fabsf(output[63] - 0.5f) < 0.0001f);
    AMRLoudnessRuntimeDiagnostics diagnostics = {0};
    AMRLoudnessGetDiagnostics(processor, &diagnostics);
    assert(diagnostics.backend == AMRLoudnessBackendSOSBiquad);
    assert(diagnostics.processedBlockCount == 240);
    assert(diagnostics.nonFiniteSampleCount == 0);
    AMRLoudnessDestroy(processor);
}

static void test_loudness_quick_switch_preserves_configured_banks(void) {
    const AMRLoudnessBackend backends[] = {AMRLoudnessBackendFIR, AMRLoudnessBackendSOSBiquad};
    for (uint32_t backend = 0; backend < 2; ++backend) {
    AMRLoudnessDSP *processor = AMRLoudnessCreate(1, 64, 3, 4, 48000.0);
    assert(processor != NULL);
    float input[64], output[64];
    const float *inputs[] = {input};
    float *outputs[] = {output};
    for (uint32_t f = 0; f < 64; ++f) { input[f] = 0.25f; }
    const float fir[] = {2.0f, 0.0f, 0.0f};
    const double sos[] = {2.0, 0.0, 0.0, 0.0, 0.0};
    // Configure only the backend under test. An unconsumed transaction for
    // the other backend is intentionally discarded while bypassed, not a
    // previously active bank that the real apply path promises to preserve.
    if (backends[backend] == AMRLoudnessBackendFIR) {
        uint32_t bank = AMRLoudnessBeginFIRConfiguration(processor);
        assert(bank != UINT32_MAX);
        assert(AMRLoudnessSetFIRChannel(processor, bank, 0, fir, 3));
        assert(AMRLoudnessCommitFIRConfiguration(processor, bank));
    } else {
        uint32_t bank = AMRLoudnessBeginSOSConfiguration(processor);
        assert(bank != UINT32_MAX);
        assert(AMRLoudnessSetSOSChannel(processor, bank, 0, sos, 1));
        assert(AMRLoudnessCommitSOSConfiguration(processor, bank));
    }
        for (uint32_t toggle = 0; toggle < 5; ++toggle) {
            AMRLoudnessSetChannelEnabled(processor, 0, true);
            AMRLoudnessSetBackend(processor, backends[backend]);
            for (uint32_t block = 0; block < 120; ++block) { AMRLoudnessProcessPlanar(processor, inputs, outputs, 64); }
            assert(fabsf(output[63] - 0.5f) < 0.0001f);
            AMRLoudnessSetChannelEnabled(processor, 0, false);
            AMRLoudnessSetBackend(processor, AMRLoudnessBackendDisabled);
            for (uint32_t block = 0; block < 120; ++block) { AMRLoudnessProcessPlanar(processor, inputs, outputs, 64); }
            assert(fabsf(output[63] - 0.25f) < 0.0001f);
            AMRLoudnessRuntimeDiagnostics diagnostics = {0};
            AMRLoudnessGetDiagnostics(processor, &diagnostics);
            assert(diagnostics.backend == AMRLoudnessBackendDisabled);
            assert(diagnostics.enabledChannelCount == 0);
            assert(diagnostics.nonFiniteSampleCount == 0);
        }
    AMRLoudnessDestroy(processor);
    }
    puts("Loudness FIR/SOS quick bypass/re-enable retains configured banks");
}

static void test_loudness_bank_reconfiguration_after_transition_and_bypass(void) {
    AMRLoudnessDSP *processor = AMRLoudnessCreate(1, 64, 3, 4, 48000.0);
    assert(processor != NULL);
    // Only the atomically published spare bank may be committed. This keeps
    // a stale or incorrectly repeated control request from overwriting an
    // active/target bank while the callback is reading it.
    assert(!AMRLoudnessCommitFIRConfiguration(processor, 2));
    assert(!AMRLoudnessCommitSOSConfiguration(processor, 2));
    float input[64];
    float output[64];
    const float *inputs[] = { input };
    float *outputs[] = { output };
    for (uint32_t frame = 0; frame < 64; ++frame) { input[frame] = 0.25f; }

    const float firstFilter[3] = { 1.0f, 0.0f, 0.0f };
    const float secondFilter[3] = { 0.5f, 0.0f, 0.0f };
    const uint32_t firstBank = AMRLoudnessBeginFIRConfiguration(processor);
    assert(firstBank != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, firstBank, 0, firstFilter, 3));
    assert(AMRLoudnessCommitFIRConfiguration(processor, firstBank));
    assert(AMRLoudnessBeginFIRConfiguration(processor) == UINT32_MAX);

    AMRLoudnessSetChannelEnabled(processor, 0, true);
    AMRLoudnessSetBackend(processor, AMRLoudnessBackendFIR);
    for (uint32_t block = 0; block < 120; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }

    const uint32_t secondBank = AMRLoudnessBeginFIRConfiguration(processor);
    assert(secondBank != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, secondBank, 0, secondFilter, 3));
    assert(AMRLoudnessCommitFIRConfiguration(processor, secondBank));
    for (uint32_t block = 0; block < 120; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }

    // A pending transaction must not become permanently stuck when the
    // backend is bypassed before the callback consumes it.
    const uint32_t bypassBank = AMRLoudnessBeginFIRConfiguration(processor);
    assert(bypassBank != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, bypassBank, 0, firstFilter, 3));
    assert(AMRLoudnessCommitFIRConfiguration(processor, bypassBank));
    AMRLoudnessSetBackend(processor, AMRLoudnessBackendDisabled);
    for (uint32_t block = 0; block < 120; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }
    assert(AMRLoudnessBeginFIRConfiguration(processor) != UINT32_MAX);
    AMRLoudnessDestroy(processor);
}

static void test_bass_crossover_and_lfe_ownership(void) {
    const uint32_t mainOutput[] = {0};
    const uint32_t strides[] = {1, 1, 1};
    for (uint32_t rate = 48000; rate <= 96000; rate *= 2) {
        for (uint32_t order = 2; order <= 4; order += 2) {
            const double points[] = {30, 80, 200};
            for (uint32_t point = 0; point < 3; ++point) {
                const double fc = points[point];
                AMRBassDSP *bass = AMRBassCreate(rate, 3, 1, mainOutput, &fc, 1, order, order, 120, 0, 0, 10, true);
                assert(bass);
                const double mainTrim = pow(10, AMRBassMainTrimDB(bass, 0)/20);
                const double subTrim = pow(10, AMRBassSubTrimDB(bass)/20);
                double highEnergy = 0, lowEnergy = 0, combinedEnergy = 0;
                for (uint32_t frame = 0; frame < 2*rate; ++frame) {
                    float main = 0.1f*(float)sin(6.283185307179586*fc*frame/rate), sub = 0, untouched = 0.0123f;
                    float *channels[] = {&main, &sub, &untouched};
                    AMRBassProcess(bass, channels, strides, 1);
                    assert(untouched == 0.0123f);
                    if (frame >= rate) {
                        highEnergy += main*main; lowEnergy += sub*sub;
                        double sum = main + sub/subTrim; combinedEnergy += sum*sum;
                    }
                }
                const double referenceRMS = 0.1*sqrt(0.5);
                assert(fabs(sqrt(highEnergy/rate)/mainTrim/referenceRMS - 0.5) < 0.0005);
                assert(fabs(sqrt(lowEnergy/rate)/subTrim/mainTrim/referenceRMS - 0.5) < 0.0005);
                // LR2 has opposite HP/LP polarity; only redirected bass is
                // inverted internally, producing the complementary all-pass.
                assert(fabs(sqrt(combinedEnergy/rate)/mainTrim/referenceRMS - 1) < 0.0005);
                AMRBassReset(bass);
                float main = NAN, sub = INFINITY, other = 0;
                float *channels[] = {&main, &sub, &other};
                AMRBassProcess(bass, channels, strides, 1);
                assert(isfinite(main) && isfinite(sub));
                AMRBassDestroy(bass);
            }
        }
    }
    const double fc = 80;
    AMRBassDSP *plain = AMRBassCreate(48000, 2, 1, mainOutput, &fc, 1, 4, 4, 120, 0, 0, 10, true);
    AMRBassDSP *dolby = AMRBassCreate(48000, 2, 1, mainOutput, &fc, 1, 4, 4, 120, 0, 10, 10, true);
    assert(plain && dolby);
    assert(AMRBassSubTrimDB(plain) == AMRBassSubTrimDB(dolby));
    double lfeEnergy[2] = {0}, redirectedEnergy[2] = {0};
    AMRBassDSP *processors[] = {plain, dolby};
    for (uint32_t kind = 0; kind < 2; ++kind) {
        for (uint32_t mode = 0; mode < 2; ++mode) {
            AMRBassReset(processors[kind]);
            for (uint32_t frame = 0; frame < 96000; ++frame) {
                float source = 0.1f*(float)sin(6.283185307179586*40*frame/48000);
                float main = mode ? source : 0, sub = mode ? 0 : source;
                float *channels[] = {&main, &sub};
                AMRBassProcess(processors[kind], channels, strides, 1);
                const double withoutReserve = sub / pow(10, AMRBassSubTrimDB(processors[kind])/20);
                if (frame >= 48000) {
                    if (mode) redirectedEnergy[kind] += withoutReserve*withoutReserve;
                    else lfeEnergy[kind] += withoutReserve*withoutReserve;
                }
            }
        }
    }
    assert(fabs(sqrt(lfeEnergy[1]/lfeEnergy[0]) - sqrt(10)) < 0.00001);
    assert(fabs(redirectedEnergy[1]/redirectedEnergy[0] - 1) < 0.00001);
    AMRBassDestroy(plain); AMRBassDestroy(dolby);
    const uint32_t duplicate[] = {0, 0}; const double frequencies[] = {80, 120};
    assert(!AMRBassCreate(48000, 3, 2, duplicate, frequencies, 2, 4, 4, 120, 0, 0, 10, true));
    assert(!AMRBassCreate(48000, 3, 0, mainOutput, &fc, 1, 4, 4, 120, 0, 0, 10, true));
    assert(!AMRBassCreate(48000, 3, 2, mainOutput, &fc, 1, 3, 4, 120, 0, 0, 10, true));
    puts("Bass DSP crossover, independent LFE gain and polarity fixtures passed");
}

static void test_bass_comparison_level_match(void) {
    const double rates[] = {32000, 48000, 96000, 192000};
    const uint32_t mains[] = {0, 2}; const double hz[] = {73.5, 137.25};
    for (uint32_t r = 0; r < 4; ++r) for (uint32_t order = 2; order <= 4; order += 2)
    for (uint32_t route = 0; route < 2; ++route) for (uint32_t dolby = 0; dolby <= 10; dolby += 10) {
        AMRBassDSP *p = AMRBassCreate(rates[r], 4, 3, mains, hz, 2, order, order,
            120, 3, -2.0 + dolby, 8, route); assert(p);
        double gains[4] = {pow(10, AMRBassMainTrimDB(p, 0)/20), 1,
            pow(10, AMRBassMainTrimDB(p, 1)/20), pow(10, AMRBassSubTrimDB(p)/20)};
        const double subTrim = AMRBassSubTrimDB(p);
        gains[3] *= route ? pow(10, (-2.0 + dolby)/20) : 1;
        AMRBassSetComparisonOnly(p, true); AMRBassReset(p);
        assert(subTrim == AMRBassSubTrimDB(p));
        float samples[4][514], original[4][514];
        float *channels[4] = {samples[0], samples[1], samples[2], samples[3]};
        const uint32_t strides[4] = {2,2,2,2};
        for (uint32_t ch = 0; ch < 4; ++ch) for (uint32_t f = 0; f < 257; ++f) {
            samples[ch][2*f] = (float)(0.2 * sin((f+1)*(ch+1)*0.73));
            samples[ch][2*f+1] = 123; // interleaved neighbour remains untouched
        }
        memcpy(original, samples, sizeof(samples));
        AMRBassProcess(p, channels, strides, 257);
        for (uint32_t ch = 0; ch < 4; ++ch) for (uint32_t f = 0; f < 257; ++f) {
            assert(fabs(samples[ch][2*f] - original[ch][2*f]*gains[ch]) < 2e-8);
            assert(samples[ch][2*f+1] == 123);
        }
        memset(samples[3], 0, sizeof(samples[3]));
        samples[0][0] = NAN; samples[2][0] = INFINITY;
        AMRBassProcess(p, channels, strides, 257);
        assert(samples[0][0] == 0 && samples[2][0] == 0);
        for (uint32_t f = 0; f < 257; ++f) assert(samples[3][2*f] == 0); // no redirect/tail
        channels[0] = NULL; channels[3] = NULL;
        AMRBassProcess(p, channels, strides, 257); // sparse buffers
        AMRBassDestroy(p);
    }
    // Merely selecting comparison while wet must not change wet processing.
    AMRBassDSP *a = AMRBassCreate(96000,4,3,mains,hz,2,4,4,120,0,10,10,true);
    AMRBassDSP *b = AMRBassCreate(96000,4,3,mains,hz,2,4,4,120,0,10,10,true);
    assert(a && b); AMRBassSetComparisonOnly(b, false);
    float x[4] = {0}, y[4] = {0}; float *xp[4] = {x,x+1,x+2,x+3}, *yp[4] = {y,y+1,y+2,y+3};
    const uint32_t strides[4] = {1,1,1,1};
    for (uint32_t i = 0; i < 2048; ++i) {
        for (uint32_t ch = 0; ch < 4; ++ch) x[ch] = y[ch] = 0.1f*sinf((i+1)*(ch+1)*0.017f);
        AMRBassProcess(a,xp,strides,1); AMRBassProcess(b,yp,strides,1);
        assert(memcmp(x,y,sizeof(x)) == 0);
    }
    AMRBassDestroy(a); AMRBassDestroy(b);
    puts("Bass comparison dry: exact reserves, no filter/redirect, Dolby once, sparse/stride and wet invariance passed");
}

static void test_bass_matrix_integration(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate(); assert(matrix);
    assert(AMRMatrixConfigureDimensions(matrix, 3, 3));
    AMRChannelBinding bindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t i = 0; i < AMR_MAX_CHANNEL_COUNT; ++i)
        bindings[i] = (AMRChannelBinding){i < 3 ? 0 : -1, i < 3 ? (int32_t)i : -1};
    AMRMatrixSetBindings(matrix, bindings, bindings);
    const float gains[] = {1,0,0, 0,1,0, 0,0,1};
    AMRMatrixSetAllGains(matrix, gains, 9, 3, 3);
    const uint32_t mains[] = {0}; const double fc[] = {80};
    assert(AMRMatrixConfigureBass(matrix, 48000, 2, mains, fc, 1, 4, 4, 120, 0, 0, 10, true));
    AMRMatrixReset(matrix);
    float input[256*3] = {0}, output[256*3] = {0};
    AudioBufferList in = {.mNumberBuffers=1, .mBuffers={{3,sizeof(input),input}}};
    AudioBufferList out = {.mNumberBuffers=1, .mBuffers={{3,sizeof(output),output}}};
    AudioTimeStamp timestamp = {0};
    double subEnergy = 0;
    for (uint32_t block = 0; block < 100; ++block) {
        for (uint32_t f = 0; f < 256; ++f) { input[f*3] = 0.1f*sinf((block*256+f)*6.28318530718f*40/48000); input[f*3+1] = 0.02f; }
        assert(AMRMatrixIOProc(0,&timestamp,&in,&timestamp,&out,&timestamp,matrix) == noErr);
        for (uint32_t f = 0; f < 256; ++f) {
            assert(output[f*3+1] == 0.02f);
            subEnergy += output[f*3+2]*output[f*3+2];
        }
    }
    assert(subEnergy > 0.1);
    assert(AMRMatrixGetClippedSampleCount(matrix) == 0);
    AMRMatrixSetBassComparisonOnly(matrix, true);
    const double mainTrim = pow(10, AMRMatrixBassTrimDB(matrix, 0)/20);
    const double subTrim = pow(10, AMRMatrixBassTrimDB(matrix, 2)/20);
    for (uint32_t f = 0; f < 256; ++f) { input[f*3] = 0.1f; input[f*3+1] = 0.02f; input[f*3+2] = 0.03f; }
    AMRMatrixIOProc(0,&timestamp,&in,&timestamp,&out,&timestamp,matrix);
    for (uint32_t f = 0; f < 256; ++f) {
        assert(fabs(output[f*3] - 0.1f*mainTrim) < 1e-8);
        assert(output[f*3+1] == 0.02f);
        assert(fabs(output[f*3+2] - 0.03f*subTrim) < 1e-8);
    }
    // Measurement excites only its target and bypasses the crossover routing.
    const float excitation[] = {0.1f,0.2f,0.3f};
    assert(AMRMatrixConfigureMeasurement(matrix, 1024));
    assert(!AMRMatrixStartBassMeasurement(matrix, 0, 2, 1, 1, 0, 2, excitation, 3, 0, 0));
    memset(input, 0, sizeof(input));
    assert(AMRMatrixStartMeasurement(matrix, 0, excitation, 3, 0, 0));
    AMRMatrixIOProc(0,&timestamp,&in,&timestamp,&out,&timestamp,matrix);
    assert(output[0] == 0.1f && output[3] == 0.2f);
    for (uint32_t f = 0; f < 256; ++f) assert(output[f*3+2] == 0);
    AMRMatrixClearBass(matrix); AMRMatrixDestroy(matrix);
}

static double complex bass_lr4_lowpass_oracle(double frequency, double cutoff, double rate) {
    // Independent bilinear-transform oracle for a squared Butterworth pair.
    // This does not use the production filter coefficients or recurrence.
    const double ratio = tan(3.141592653589793 * frequency / rate)
        / tan(3.141592653589793 * cutoff / rate);
    const double complex denominator = 1 - ratio*ratio + I*sqrt(2)*ratio;
    return 1 / (denominator*denominator);
}

static void test_bass_individual_frequencies_in_matrix(void) {
    const uint32_t rates[] = {32000, 44100, 48000, 96000, 192000};
    for (uint32_t r = 0; r < sizeof(rates)/sizeof(rates[0]); ++r) {
        const uint32_t rate = rates[r];
        AMRMatrixDSP *matrix = AMRMatrixCreate(); assert(matrix);
        assert(AMRMatrixConfigureDimensions(matrix, 4, 4));
        AMRChannelBinding bindings[AMR_MAX_CHANNEL_COUNT];
        for (uint32_t i = 0; i < AMR_MAX_CHANNEL_COUNT; ++i)
            bindings[i] = (AMRChannelBinding){i < 4 ? 0 : -1, i < 4 ? (int32_t)i : -1};
        AMRMatrixSetBindings(matrix, bindings, bindings);
        const float gains[] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
        AMRMatrixSetAllGains(matrix, gains, 16, 4, 4);
        // Deliberately reverse the endpoint order and use fractional Hz.
        // OUT1 must get 73.5 Hz, OUT3 140.25 Hz, OUT2 must stay full range.
        const uint32_t mains[] = {2, 0};
        const double cutoffs[] = {140.25, 73.5};
        assert(AMRMatrixConfigureBass(matrix, rate, 3, mains, cutoffs, 2, 4, 4, 120, 0, 0, 10, true));
        AMRMatrixReset(matrix);
        const double main0Trim = pow(10, AMRMatrixBassTrimDB(matrix, 0)/20);
        const double main2Trim = pow(10, AMRMatrixBassTrimDB(matrix, 2)/20);
        const double subTrim = pow(10, AMRMatrixBassTrimDB(matrix, 3)/20);
        const uint32_t frames = 2*rate;
        double energy[4] = {0};
        float input[256*4] = {0}, output[256*4] = {0};
        AudioBufferList in = {.mNumberBuffers=1, .mBuffers={{4,sizeof(input),input}}};
        AudioBufferList out = {.mNumberBuffers=1, .mBuffers={{4,sizeof(output),output}}};
        AudioTimeStamp timestamp = {0};
        for (uint32_t start = 0; start < frames; start += 256) {
            const uint32_t count = frames-start < 256 ? frames-start : 256;
            in.mBuffers[0].mDataByteSize = out.mBuffers[0].mDataByteSize = count*4*sizeof(float);
            for (uint32_t f = 0; f < count; ++f) {
                const float tone = (float)(0.1*sin(6.283185307179586*100*(start+f)/rate));
                input[f*4] = tone; input[f*4+1] = 0.02f;
                input[f*4+2] = tone; input[f*4+3] = 0;
            }
            assert(AMRMatrixIOProc(0,&timestamp,&in,&timestamp,&out,&timestamp,matrix) == noErr);
            for (uint32_t f = 0; f < count; ++f) {
                assert(output[f*4+1] == 0.02f);
                if (start+f >= rate) for (uint32_t channel = 0; channel < 4; ++channel)
                    energy[channel] += (double)output[f*4+channel]*output[f*4+channel];
            }
        }
        const double complex low0 = bass_lr4_lowpass_oracle(100, 73.5, rate);
        const double complex low2 = bass_lr4_lowpass_oracle(100, 140.25, rate);
        const double ratio0 = tan(3.141592653589793*100/rate)/tan(3.141592653589793*73.5/rate);
        const double ratio2 = tan(3.141592653589793*100/rate)/tan(3.141592653589793*140.25/rate);
        const double rms = 0.1*sqrt(0.5);
        const double expectedMain0 = rms*cabs(low0)*pow(ratio0, 4)*main0Trim;
        const double expectedMain2 = rms*cabs(low2)*pow(ratio2, 4)*main2Trim;
        const double expectedSub = rms*cabs(low0*main0Trim + low2*main2Trim)*subTrim;
        assert(fabs(sqrt(energy[0]/rate)/expectedMain0 - 1) < 0.0005);
        assert(fabs(sqrt(energy[2]/rate)/expectedMain2 - 1) < 0.0005);
        assert(fabs(sqrt(energy[3]/rate)/expectedSub - 1) < 0.0005);
        assert(AMRMatrixGetClippedSampleCount(matrix) == 0);
        AMRMatrixDestroy(matrix);
    }
    puts("Bass per-main fractional-frequency matrix and summed-path oracles passed (32–192 kHz)");
}

static void test_bass_full_layout_and_sum_bound(void) {
    const uint32_t layouts[] = {9, AMR_MAX_BASS_MAINS};
    for (uint32_t layout = 0; layout < 2; ++layout) {
        const uint32_t count = layouts[layout];
        uint32_t mains[AMR_MAX_BASS_MAINS];
        double cutoffs[AMR_MAX_BASS_MAINS];
        for (uint32_t i = 0; i < count; ++i) { mains[i] = 2*i; cutoffs[i] = 30 + 5*i; }
        // Sparse logical outputs, including the user's 9-main + LFE size.
        AMRBassDSP *bass = AMRBassCreate(48000, 64, 63, mains, cutoffs, count, 4, 4, 120, 0, 10, 10, true);
        assert(bass);
        double expectedDC = sqrt(10);
        for (uint32_t i = 0; i < count; ++i) expectedDC += pow(10, AMRBassMainTrimDB(bass, i)/20);
        expectedDC *= pow(10, AMRBassSubTrimDB(bass)/20);
        float samples[64] = {0}; float *channels[64]; uint32_t strides[64];
        for (uint32_t i = 0; i < 64; ++i) { channels[i] = &samples[i]; strides[i] = 1; }
        samples[1] = 0.017f;
        for (uint32_t frame = 0; frame < 48000; ++frame) {
            for (uint32_t i = 0; i < count; ++i) samples[mains[i]] = 1;
            samples[63] = 1;
            AMRBassProcess(bass, channels, strides, 1);
            assert(samples[1] == 0.017f);
            assert(isfinite(samples[63]) && fabsf(samples[63]) <= 1.00001f);
            for (uint32_t i = 0; i < count; ++i)
                assert(isfinite(samples[mains[i]]) && fabsf(samples[mains[i]]) <= 1.00001f);
        }
        assert(fabs(samples[63] - expectedDC) < 0.0001);
        for (uint32_t i = 0; i < count; ++i) assert(fabsf(samples[mains[i]]) < 0.0001f);
        AMRBassDestroy(bass);
        assert(!AMRBassCreate(48000, 64, 63, mains, cutoffs, AMR_MAX_BASS_MAINS+1,
            4, 4, 120, 0, 10, 10, true));
    }
    puts("Bass 9-main/32-main correlated sum bounds and sparse-output isolation passed");
}

static void test_bass_measurement_components_and_reference(void) {
    const uint32_t mains[] = {0}; const double fc[] = {80};
    float excitation[1024] = {0};
    for (uint32_t i = 0; i < 16; ++i) excitation[i] = 0.125f;
    for (uint32_t i = 128; i < 640; ++i) excitation[i] = 0.1f*sinf((i-128)*6.28318530718f*60/48000);
    for (uint32_t i = 896; i < 912; ++i) excitation[i] = -0.125f;
    for (uint32_t reference = 0; reference < 2; ++reference) {
        float results[3][1280*3]; memset(results, 0, sizeof(results));
        for (uint32_t component = 1; component <= 3; ++component) {
            AMRMatrixDSP *matrix = AMRMatrixCreate(); assert(matrix);
            assert(AMRMatrixConfigureDimensions(matrix, 3, 3));
            AMRChannelBinding bindings[AMR_MAX_CHANNEL_COUNT];
            for (uint32_t i = 0; i < AMR_MAX_CHANNEL_COUNT; ++i)
                bindings[i] = (AMRChannelBinding){i < 3 ? 0 : -1, i < 3 ? (int32_t)i : -1};
            AMRMatrixSetBindings(matrix, bindings, bindings);
            const float gains[] = {1,0,0, 0,1,0, 0,0,1};
            AMRMatrixSetAllGains(matrix, gains, 9, 3, 3);
            assert(AMRMatrixConfigureBass(matrix, 48000, 2, mains, fc, 1, 4, 4, 120, 0, 10, 10, true));
            assert(AMRMatrixConfigureMeasurement(matrix, 2048));
            AMRMatrixReset(matrix);
            assert(!AMRMatrixStartBassMeasurement(matrix, 1,2,reference,component,128,640,excitation,1024,0,256));
            assert(!AMRMatrixStartBassMeasurement(matrix, 0,1,reference,component,128,640,excitation,1024,0,256));
            assert(!AMRMatrixStartBassMeasurement(matrix, 0,2,2,component,128,640,excitation,1024,0,256));
            assert(!AMRMatrixStartBassMeasurement(matrix, 0,2,reference,4,128,640,excitation,1024,0,256));
            assert(AMRMatrixStartBassMeasurement(matrix, 0,2,reference,component,128,640,excitation,1024,0,256));
            float input[256*3];
            // Microphone monitoring/routed LFE must not leak into the test.
            for (uint32_t i = 0; i < 256*3; ++i) input[i] = 0.75f;
            AudioBufferList in = {.mNumberBuffers=1,.mBuffers={{3,sizeof(input),input}}};
            AudioTimeStamp timestamp = {0};
            for (uint32_t block = 0; block < 5; ++block) {
                AudioBufferList out = {.mNumberBuffers=1,.mBuffers={{3,sizeof(input),results[component-1]+block*256*3}}};
                assert(AMRMatrixIOProc(0,&timestamp,&in,&timestamp,&out,&timestamp,matrix) == noErr);
            }
            assert(AMRMatrixMeasurementIsComplete(matrix));
            for (uint32_t f = 0; f < 128; ++f) {
                for (uint32_t channel = 0; channel < 3; ++channel)
                    assert(results[component-1][f*3+channel] == (channel == reference ? excitation[f] : 0));
            }
            AMRMatrixDestroy(matrix);
        }
        double mainEnergy = 0, subEnergy = 0;
        for (uint32_t f = 0; f < 1280; ++f) {
            assert(fabsf(results[2][f*3] - (results[0][f*3] + results[1][f*3]
                - (reference == 0 && (f < 128 || f >= 640) && f < 1024 ? excitation[f] : 0))) < 1e-7f);
            assert(results[2][f*3+2] == results[1][f*3+2]);
            assert(results[0][f*3+2] == 0);
            if (f >= 128 && f < 640) { mainEnergy += results[2][f*3]*results[2][f*3]; subEnergy += results[2][f*3+2]*results[2][f*3+2]; }
        }
        assert(mainEnergy > 0.001 && subEnergy > 0.001);
    }
}

static void test_integrated_bass_headroom_graph(void) {
    enum { channels = 4, frames = 128 };
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix && AMRMatrixConfigureDimensions(matrix, channels, channels));
    for (uint32_t i = 0; i < channels; ++i) AMRMatrixSetGain(matrix, i, i, 1);
    const uint32_t mains[] = {0, 1}, subLane[] = {2};
    const double cutoffs[] = {80, 120}, rowBounds[] = {1, 1, 1, 1};
    assert(AMRMatrixConfigureBass(matrix, 96000, 2, mains, cutoffs, 2, 4, 4, 200, 0, 10, 10, true));
    assert(AMRMatrixBassTrimDB(matrix, 0) < -9 && AMRMatrixBassTrimDB(matrix, 2) < -10);
    AMRMatrixSetBassIntegratedHeadroom(matrix, true);
    assert(AMRMatrixBassTrimDB(matrix, 0) == 0 && AMRMatrixBassTrimDB(matrix, 2) == 0);
    assert(AMRMatrixBassIntegratedPeakBound(matrix, 2, rowBounds, channels) > 5.1);
    assert(!AMRMatrixUsesIntegratedBassHeadroom(matrix, 3));

    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, channels, channels, frames);
    assert(graph);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 96000);
    AMRInputBridge *input = AMRDeviceGraphAddDeviceInput(graph, channels, 0, channels);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(graph, (AudioUnit)(uintptr_t)1, channels, 0, channels, true);
    assert(input && output);
    const float paired = powf(10, -34.0f / 20);
    const float initialTrim[] = {0.5f, 1.0f, paired, 0.5f};
    assert(AMRDeviceGraphPrimeOutputTrimSnapshot(graph, initialTrim, channels));

    AMRFIRBank *bank = AMRFIRBankCreate(1, 64, 16);
    const float half[] = {0.5f}, oneAndHalf[] = {1.5f};
    assert(bank && AMRFIRBankConfigureChannel(bank, 0, half, 1, 0.8f));
    assert(AMRFIRBankSetCorrectionEnabled(bank, 0, true));
    AMRFIRBankSetInterSamplePeakEstimatorEnabled(bank, true);
    assert(AMRDeviceGraphInstallPlaybackFIRBank(graph, bank, subLane, 1));
    AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1, 0);
    const uint32_t iso = AMRDeviceGraphBeginLoudnessFIRConfiguration(graph);
    assert(iso != UINT32_MAX && AMRDeviceGraphSetLoudnessFIRChannel(graph, iso, 2, oneAndHalf, 1));
    assert(AMRDeviceGraphCommitLoudnessFIRConfiguration(graph, iso));
    assert(AMRDeviceGraphSetLoudnessChannelEnabled(graph, 2, true));
    AMRDeviceGraphSetLoudnessBackend(graph, AMRLoudnessBackendFIR);

    float src[channels][frames], dst[channels][frames] = {{0}};
    struct { UInt32 count; AudioBuffer buffers[channels]; } in = {.count = channels}, out = {.count = channels};
    for (uint32_t ch = 0; ch < channels; ++ch) {
        in.buffers[ch] = (AudioBuffer){1, sizeof(src[ch]), src[ch]};
        out.buffers[ch] = (AudioBuffer){1, sizeof(dst[ch]), dst[ch]};
    }
    for (uint32_t i = 0; i < frames; ++i) {
        src[0][i] = 0.65f + (i % 2 == 0 ? 0.25f : -0.25f);
        src[1][i] = 0.65f;
        src[2][i] = 0.8f;
        src[3][i] = 0.75f;
    }
    AudioTimeStamp time = {0};
    AudioUnitRenderActionFlags flags = 0;
    const float sum = 1.3f + 0.8f * sqrtf(10.0f);
    for (int phase = 0; phase < 6; ++phase) {
        if (phase == 1) AMRDeviceGraphSetPlaybackFIRWetMix(graph, 0, 0);
        if (phase == 2) {
            AMRDeviceGraphSetPlaybackFIRWetMix(graph, 1, 0);
            const float highTrim[] = {0.5f, 1, 1, 0.5f};
            assert(AMRDeviceGraphSetOutputTrimSnapshot(graph, highTrim, channels, frames));
        }
        if (phase == 3) assert(AMRDeviceGraphSetOutputTrimSnapshot(graph, initialTrim, channels, frames));
        if (phase == 4) {
            AMRFIRBank *candidate = make_single_lane_fir_bank(0.25f, 16);
            assert(candidate && AMRDeviceGraphInstallPlaybackFIRCandidate(graph, candidate, subLane, 1, frames));
        }
        if (phase == 5) assert(AMRDeviceGraphRollbackPlaybackFIRBank(graph, frames));
        for (int block = 0; block < 600; ++block) {
            assert(AMRDeviceInputIOProc(0, &time, (AudioBufferList *)&in, &time, (AudioBufferList *)&out, &time, input) == noErr);
            assert(AMROutputBridgeIOProc(output, &flags, &time, 0, frames, (AudioBufferList *)&out) == noErr);
            for (uint32_t i = 0; i < frames; ++i) assert(isfinite(dst[2][i]) && fabsf(dst[2][i]) <= 1);
        }
        const float firGain = phase == 1 ? 1 : phase == 4 ? 0.25f : 0.4f;
        const float expected = phase == 2 ? 0.999f : sum * 1.5f * paired * firGain;
        assert(fabsf(dst[2][frames - 1] - expected) < 1e-4f);
        assert(fabsf(dst[0][frames - 1] + 0.125f) < 1e-4f);
        assert(fabsf(dst[3][frames - 1] - 0.375f) < 1e-6f);
        AMRAudioFlowChannelDiagnostics flow = {0};
        AMRDeviceGraphConsumeAudioFlowDiagnostics(graph, 2, &flow);
        assert(flow.integratedBassHeadroom && flow.correctedMatrixPeak > 3.8f);
        assert(flow.timingOverRangeCount == 0 && flow.hardwareOverRangeCount == 0);
        AMRPlaybackFIRDiagnostics fir = {0};
        AMRDeviceGraphGetPlaybackFIRDiagnostics(graph, &fir);
        assert(fir.currentWetMix == (phase == 1 ? 0 : 1) && fir.automaticDryFallbackCount == 0);
        assert(fir.overloadSampleCount == 0 && fir.estimatedInterSampleOverloadCount == 0);
        if (phase >= 4) {
            AMRPlaybackFIRHotSwapDiagnostics swap = {0};
            AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(graph, &swap);
            assert(swap.activeSlot == (phase == 4 ? 1u : 0u) && swap.failedSwapCount == 0);
        }
        uint64_t limited = 0, gated = 0;
        float reduction = 0;
        AMRDeviceGraphGetLFEProtectionDiagnostics(graph, 2, &limited, &gated, &reduction, NULL);
        assert((limited > 0) == (phase >= 2) && gated == 0);
        assert((reduction > 0.01f) == (phase == 2));
    }
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

static void test_loudness_fir_impulse_and_multichannel_crossfade(void) {
    // Regression: 257-tap FIR (activeTaps == maximumFIRTapCount) must not under-read
    // history - 1, bleed across channels, or introduce an extra 1-sample latency.
    AMRLoudnessDSP *processor = AMRLoudnessCreate(2, 64, 257, 4, 48000.0);
    assert(processor != NULL);
    float bank0Ch0[257] = {0};
    float bank0Ch1[257] = {0};
    bank0Ch0[0] = 1.0f;
    bank0Ch1[0] = 0.5f;
    const uint32_t firBank0 = AMRLoudnessBeginFIRConfiguration(processor);
    assert(firBank0 != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, firBank0, 0, bank0Ch0, 257));
    assert(AMRLoudnessSetFIRChannel(processor, firBank0, 1, bank0Ch1, 257));
    assert(AMRLoudnessCommitFIRConfiguration(processor, firBank0));

    AMRLoudnessSetChannelEnabled(processor, 0, true);
    AMRLoudnessSetChannelEnabled(processor, 1, true);
    AMRLoudnessSetBackend(processor, AMRLoudnessBackendFIR);

    float in0[64] = {0};
    float in1[64] = {0};
    float out0[64] = {0};
    float out1[64] = {0};
    const float *inputs[2] = {in0, in1};
    float *outputs[2] = {out0, out1};

    // Settle initial backend + bank transition with silence first.
    for (uint32_t block = 0; block < 90; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }
    in0[0] = 1.0f;
    in1[0] = 1.0f;
    AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    assert(fabsf(out0[0] - 1.0f) < 1e-5f);
    assert(fabsf(out1[0] - 0.5f) < 1e-5f);
    assert(fabsf(out0[1]) < 1e-5f && fabsf(out1[1]) < 1e-5f);

    // Feed strong signal on ch0 and silence on ch1 to verify zero cross-channel bleed.
    for (uint32_t i = 0; i < 64; ++i) { in0[i] = 0.75f; in1[i] = 0.0f; }
    AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    for (uint32_t i = 0; i < 64; ++i) {
        assert(fabsf(out1[i]) < 1e-6f);
    }

    // Regression: multi-channel FIR bank crossfade must advance both channels synchronously
    // over the full 4800-frame ramp (not 2x early or desynchronized between ch0 and ch1).
    float bank1Ch0[257] = {0};
    float bank1Ch1[257] = {0};
    bank1Ch0[0] = 0.25f;
    bank1Ch1[0] = 0.25f;
    const uint32_t firBank1 = AMRLoudnessBeginFIRConfiguration(processor);
    assert(firBank1 != UINT32_MAX);
    assert(AMRLoudnessSetFIRChannel(processor, firBank1, 0, bank1Ch0, 257));
    assert(AMRLoudnessSetFIRChannel(processor, firBank1, 1, bank1Ch1, 257));
    assert(AMRLoudnessCommitFIRConfiguration(processor, firBank1));
    for (uint32_t i = 0; i < 64; ++i) { in0[i] = 1.0f; in1[i] = 1.0f; }
    AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    AMRLoudnessRuntimeDiagnostics diag = {0};
    AMRLoudnessGetDiagnostics(processor, &diag);
    // Remaining frames must be 4800 - 64 = 4736 (NOT 4800 - 128).
    assert(diag.transitionFramesRemaining == 4736);
    // Verify ch0 and ch1 are mid-ramp (not already at final bank1 value 0.25).
    assert(out0[63] > 0.9f && out0[63] < 1.0f);
    assert(out1[63] > 0.45f && out1[63] < 0.5f);

    // Verify transition still completes cleanly when all channels are disabled (no wedge).
    AMRLoudnessSetChannelEnabled(processor, 0, false);
    AMRLoudnessSetChannelEnabled(processor, 1, false);
    for (uint32_t block = 0; block < 80; ++block) {
        AMRLoudnessProcessPlanar(processor, inputs, outputs, 64);
    }
    AMRLoudnessGetDiagnostics(processor, &diag);
    assert(diag.transitionFramesRemaining == 0);
    assert(diag.currentFIRBank == firBank1);
    AMRLoudnessDestroy(processor);
}

static void test_ordinary_lane_nan_sanitization_and_allpass_recovery(void) {
    // Regression: NaN on an ordinary (!floatLane) channel must not poison All-Pass
    // state or escape AMRRender.
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    assert(AMRMatrixConfigureOutputCorrection(matrix, 48000.0f, 10.0f));
    AMRMatrixSetOutputCorrection(matrix, 0, 0.0f, false, true, 1000.0f, 90.0f);
    AMRChannelBinding inBindings[AMR_MAX_CHANNEL_COUNT];
    AMRChannelBinding outBindings[AMR_MAX_CHANNEL_COUNT];
    for (uint32_t ch = 0; ch < AMR_MAX_CHANNEL_COUNT; ++ch) {
        inBindings[ch] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
        outBindings[ch] = (AMRChannelBinding){ .bufferIndex = -1, .channelIndex = -1 };
    }
    inBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    outBindings[0] = (AMRChannelBinding){ .bufferIndex = 0, .channelIndex = 0 };
    AMRMatrixSetBindings(matrix, inBindings, outBindings);
    AMRMatrixSetGain(matrix, 0, 0, 1.0f);

    float inSamples[16] = {0};
    float outSamples[16] = {0};
    inSamples[0] = NAN;
    for (uint32_t i = 1; i < 16; ++i) { inSamples[i] = 0.5f; }
    AudioBufferList inList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(inSamples), .mData = inSamples }}
    };
    AudioBufferList outList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(outSamples), .mData = outSamples }}
    };
    AudioTimeStamp ts = {0};
    assert(AMRMatrixIOProc(0, &ts, &inList, &ts, &outList, &ts, matrix) == noErr);
    assert(isfinite(outSamples[0]) && outSamples[0] == 0.0f);
    assert(AMRMatrixGetClippedSampleCount(matrix) >= 1);
    for (uint32_t i = 1; i < 16; ++i) {
        assert(isfinite(outSamples[i]));
    }
    assert(fabsf(outSamples[15]) > 0.1f);
    AMRMatrixDestroy(matrix);
}

static void test_device_input_min_frames_across_buffers(void) {
    // Regression: AMRDeviceInputIOProc must clamp frame count to the shortest
    // non-empty buffer in a multi-buffer AudioBufferList.
    AMRMatrixDSP *matrix = AMRMatrixCreate();
    assert(matrix != NULL);
    assert(AMRMatrixConfigureDimensions(matrix, 2, 1));
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 2, 1, 128);
    assert(graph != NULL);
    AMRInputBridge *input = AMRDeviceGraphAddDeviceInput(graph, 2, 0, 2);
    assert(input != NULL);

    float buf0[64];
    float buf1[32];
    for (uint32_t i = 0; i < 64; ++i) { buf0[i] = 0.25f; }
    for (uint32_t i = 0; i < 32; ++i) { buf1[i] = 0.5f; }
    uint8_t listStorage[offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer)];
    AudioBufferList *list = (AudioBufferList *)listStorage;
    list->mNumberBuffers = 2;
    list->mBuffers[0] = (AudioBuffer){ .mNumberChannels = 1, .mDataByteSize = sizeof(buf0), .mData = buf0 };
    list->mBuffers[1] = (AudioBuffer){ .mNumberChannels = 1, .mDataByteSize = sizeof(buf1), .mData = buf1 };
    float dummyOut[1] = {0};
    AudioBufferList outList = {
        .mNumberBuffers = 1,
        .mBuffers = {{ .mNumberChannels = 1, .mDataByteSize = sizeof(dummyOut), .mData = dummyOut }}
    };
    AudioTimeStamp ts = {0};
    assert(AMRDeviceInputIOProc(0, &ts, list, &ts, &outList, &ts, input) == noErr);
    AMRInputBridgeDiagnostics diag = {0};
    AMRInputBridgeGetDiagnostics(input, &diag);
    assert(diag.capturedFrameCount == 32);
    assert(diag.availableFrameCount == 32);
    AMRDeviceGraphDestroy(graph);
    AMRMatrixDestroy(matrix);
}

int main(void) {
    test_loudness_fir_impulse_and_multichannel_crossfade();
    test_ordinary_lane_nan_sanitization_and_allpass_recovery();
    test_device_input_min_frames_across_buffers();
    test_integrated_bass_headroom_graph();
    test_bass_comparison_level_match();
    test_bass_measurement_components_and_reference();
    test_bass_crossover_and_lfe_ownership();
    test_bass_matrix_integration();
    test_bass_individual_frequencies_in_matrix();
    test_bass_full_layout_and_sum_bound();
    test_identity();
    test_crosspoint_sum_and_phase();
    test_atomic_control_surface();
    test_device_graph_allocation();
    test_primary_output_callback_timing();
    test_input_source_and_engine_boundary_diagnostics();
    test_calibration_signal_and_rms();
    test_output_delay_polarity_and_allpass();
    test_realtime_measurement_excitation_and_capture();
    test_104_by_96_dense_layout();
    test_fir_reference_delta_delay_boundaries_reset_and_bypass();
    test_partitioned_fir_matches_reference();
    test_long_partitioned_fir_tail_is_not_truncated();
    test_partitioned_fir_scalar_vdsp_complex_mac_equivalence();
    test_shadow_ioproc_probe_is_bounded_and_does_not_replace_audio();
    test_live_output_trim_unity_attenuation_and_segmented_ramp();
    test_output_trim_snapshot_is_complete_and_fail_closed();
    test_hardware_output_boundary_and_secondary_ring_diagnostics();
    test_lfe_playback_modes_atomic_gain_and_peak_protection();
    test_playback_fir_boundary_dry_engage_and_automatic_fallback();
    test_live_playback_fir_identical_bank_sample_continuity();
    test_live_playback_fir_hot_swap_cancel_and_rollback();
    test_bounded_fir_bank_common_latency_and_headroom();
    test_maximum_legal_fir_bank_allocation();
    test_fir_bank_latency_matched_dry_wet_and_ramp();
    test_fir_bank_optional_inter_sample_peak_estimator();
    test_incident_capture_records_input_and_post_trim_output();
    test_loudness_accelerate_fir_and_sos_paths();
    test_loudness_quick_switch_preserves_configured_banks();
    test_loudness_bank_reconfiguration_after_transition_and_bypass();
    puts("AudioMatrixDSPTests: passed");
    return 0;
}
