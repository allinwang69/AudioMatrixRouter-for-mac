#include "AudioMatrixDSP.h"
#include <assert.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void test_bounded_tracks(void) {
    const uint32_t channels[] = {2, 0};
    assert(!AMRProgramRecorderCreate(48000, 44100, 31, channels, 2, 1, 0, 256, 1ull << 28));
    assert(!AMRProgramRecorderCreate(48000, 44100, 1, channels, 2, 1, 0, 256, 100));
    const uint32_t duplicate[] = {0, 0};
    assert(!AMRProgramRecorderCreate(48000, 44100, 1, duplicate, 2, 1, 0, 256, 1ull << 28));
    AMRProgramRecorder *r = AMRProgramRecorderCreate(8000, 16000, 1, channels, 2, 1, 0, 256, 1ull << 28);
    assert(r);
    float logical[3][256], hardware[256], mic[256], copied[8000];
    for (int i = 0; i < 256; ++i) {
        logical[0][i] = .1f; logical[1][i] = .2f; logical[2][i] = .3f;
        hardware[i] = .4f; mic[i] = -.5f;
    }
    logical[2][1] = NAN; mic[2] = INFINITY;
    AudioBufferList *list = calloc(1, sizeof(AudioBufferList) + 2 * sizeof(AudioBuffer));
    list->mNumberBuffers = 3;
    for (int i = 0; i < 3; ++i) list->mBuffers[i] = (AudioBuffer){1, sizeof(logical[i]), logical[i]};
    AudioBufferList primary = {.mNumberBuffers = 1, .mBuffers = {{1, sizeof(hardware), hardware}}};
    AudioTimeStamp ts = {.mHostTime = 100, .mSampleTime = 0,
        .mFlags = kAudioTimeStampHostTimeValid | kAudioTimeStampSampleTimeValid};
    for (int i = 0; i < 64; ++i) {
        ts.mHostTime += 100; ts.mSampleTime += 256;
        AMRProgramRecorderRecordOutput(r, list, &primary, 0, 1, &ts, 256);
        AMRProgramRecorderRecordMicrophone(r, mic, &ts, 256);
    }
    AMRProgramRecordingDiagnostics d;
    AMRProgramRecorderGetDiagnostics(r, &d);
    assert(d.outputFrames == 8000 && d.microphoneFrames == 16000);
    assert(d.hardwareOutputMask == 2 && d.outputNonFiniteCount == 32 && d.microphoneNonFiniteCount == 63);
    assert(AMRProgramRecorderCopyOutput(r, 0, copied, 8000) == 0);
    AMRProgramRecorderRequestStop(r); AMRProgramRecorderSetMicrophoneStopped(r); AMRProgramRecorderSetDetached(r);
    assert(AMRProgramRecorderCopyOutput(r, 0, copied, 8000) == 8000);
    assert(copied[0] == .3f && isnan(copied[1]) && copied[7999] == .3f);
    assert(AMRProgramRecorderCopyOutput(r, 1, copied, 8000) == 8000 && copied[0] == .4f);
    assert(AMRProgramRecorderCopyMicrophone(r, copied, 8000) == 8000 && isinf(copied[2]));
    AMRProgramTimeMark marks[64];
    assert(AMRProgramRecorderCopyTimeMarks(r, false, marks, 64) == 32);
    assert(marks[31].frameIndex == 7936 && marks[31].frameCount == 64 && marks[0].hostTime == 200);
    AMRProgramRecorderRelease(r); free(list);
}

typedef struct { AMROutputBridge *output; _Atomic(bool) stop; _Atomic(uint32_t) callbacks; } RenderThread;
static void *render(void *raw) {
    RenderThread *t = raw; float samples[64] = {0};
    AudioBufferList data = {.mNumberBuffers = 1, .mBuffers = {{1, sizeof(samples), samples}}};
    AudioUnitRenderActionFlags flags = 0; AudioTimeStamp ts = {0};
    while (!atomic_load(&t->stop)) {
        AMROutputBridgeIOProc(t->output, &flags, &ts, 0, 64, &data);
        atomic_fetch_add(&t->callbacks, 1);
    }
    return NULL;
}
static void test_graph_lifetime(void) {
    AMRMatrixDSP *matrix = AMRMatrixCreate(); assert(AMRMatrixConfigureDimensions(matrix, 1, 1));
    AMRDeviceGraph *graph = AMRDeviceGraphCreate(matrix, 1, 1, 256); assert(graph);
    AMRDeviceGraphConfigureOutputDiagnostics(graph, 48000);
    AMROutputBridge *output = AMRDeviceGraphAddOutput(graph, (AudioUnit)(uintptr_t)1, 1, 0, 1, true); assert(output);
    RenderThread t = {.output = output}; atomic_init(&t.stop, false); atomic_init(&t.callbacks, 0);
    pthread_t thread; assert(!pthread_create(&thread, NULL, render, &t));
    uint32_t channel = 0;
    for (int i = 0; i < 80; ++i) {
        AMRProgramRecorder *r = AMRProgramRecorderCreate(8000, 8000, 1, &channel, 1, 1, 0, 256, 1ull << 28);
        assert(r && AMRDeviceGraphAttachProgramRecorder(graph, r));
        uint32_t current = atomic_load(&t.callbacks);
        while (atomic_load(&t.callbacks) == current) {}
        AMRProgramRecorderRequestStop(r); AMRProgramRecorderSetMicrophoneStopped(r);
        while (!AMRDeviceGraphDetachProgramRecorder(graph, r)) {}
        assert(AMRProgramRecorderIsDetached(r)); AMRProgramRecorderRelease(r);
    }
    atomic_store(&t.stop, true); pthread_join(thread, NULL);
    AMRProgramRecorder *r = AMRProgramRecorderCreate(8000, 8000, 1, &channel, 1, 1, 0, 256, 1ull << 28);
    assert(AMRDeviceGraphAttachProgramRecorder(graph, r));
    AMRDeviceGraphDestroy(graph); assert(AMRProgramRecorderIsDetached(r));
    AMRProgramRecorderRelease(r); AMRMatrixDestroy(matrix);
}
int main(void) { test_bounded_tracks(); test_graph_lifetime(); puts("Program recording realtime buffer/lifetime tests passed."); }
