#include "AudioMatrixDSP.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <limits.h>
#include <mach/mach_time.h>

#define AMR_PROGRAM_MARK_CAPACITY 65536u
// Fault in every writable page on the control thread, before the graph sees it.
static void AMRProgramTouch(void *memory, size_t bytes) {
    volatile unsigned char *p = memory;
    for (size_t i = 0; i < bytes; i += 4096) p[i] = 0;
    if (bytes) p[bytes - 1] = 0;
}
struct AMRProgramRecorder {
    _Atomic(uint32_t) references;
    _Atomic(bool) stop;
    _Atomic(bool) detached;
    _Atomic(bool) microphoneStopped;
    double outputRate, microphoneRate;
    uint32_t outputCount, outputs[32], maximumOutput;
    uint32_t outputCapacity, microphoneCapacity, microphoneChannel, maximumCallbackFrames;
    float *output, *microphone;
    AudioBufferList *microphoneRender;
    AudioUnit microphoneUnit;
    AMRProgramTimeMark *outputMarks, *microphoneMarks;
    _Atomic(uint32_t) outputFrames, microphoneFrames, outputMarkCount, microphoneMarkCount;
    _Atomic(uint32_t) hardwareMask;
    _Atomic(uint64_t) missingBuffers, renderErrors, oversizeCallbacks, markOverflows;
    _Atomic(uint64_t) outputNonFinite, microphoneNonFinite;
};

AMRProgramRecorder *AMRProgramRecorderCreate(double outputRate, double microphoneRate,
    double seconds, const uint32_t *outputs, uint32_t outputCount,
    uint32_t microphoneChannels, uint32_t microphoneChannel, uint32_t maximumCallbackFrames,
    uint64_t maximumBytes) {
    if (!outputs || !outputCount || outputCount > 32 || !isfinite(seconds) || seconds < 1 || seconds > 30 ||
        !isfinite(outputRate) || outputRate < 8000 || outputRate > 384000 ||
        !isfinite(microphoneRate) || microphoneRate < 8000 || microphoneRate > 384000 ||
        !microphoneChannels || microphoneChannels > 64 || microphoneChannel >= microphoneChannels ||
        !maximumCallbackFrames || maximumCallbackFrames > 32768) return NULL;
    for (uint32_t i = 0; i < outputCount; ++i) {
        if (outputs[i] >= 64) return NULL;
        for (uint32_t j = 0; j < i; ++j) if (outputs[i] == outputs[j]) return NULL;
    }
    const uint32_t outFrames = (uint32_t)ceil(seconds * outputRate);
    const uint32_t micFrames = (uint32_t)ceil(seconds * microphoneRate);
    const uint64_t bytes = ((uint64_t)outFrames * outputCount + micFrames +
        (uint64_t)microphoneChannels * maximumCallbackFrames) * sizeof(float) +
        2ull * AMR_PROGRAM_MARK_CAPACITY * sizeof(AMRProgramTimeMark) +
        sizeof(AudioBufferList) + microphoneChannels * sizeof(AudioBuffer) + sizeof(AMRProgramRecorder);
    if (bytes > maximumBytes || bytes > 256ull * 1024 * 1024) return NULL;
    AMRProgramRecorder *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    atomic_init(&r->references, 1); atomic_init(&r->stop, false);
    atomic_init(&r->detached, false); atomic_init(&r->microphoneStopped, false);
    atomic_init(&r->outputFrames, 0); atomic_init(&r->microphoneFrames, 0);
    atomic_init(&r->outputMarkCount, 0); atomic_init(&r->microphoneMarkCount, 0);
    atomic_init(&r->hardwareMask, outputCount == 32 ? UINT32_MAX : (1u << outputCount) - 1);
    atomic_init(&r->missingBuffers, 0); atomic_init(&r->renderErrors, 0);
    atomic_init(&r->oversizeCallbacks, 0); atomic_init(&r->markOverflows, 0);
    atomic_init(&r->outputNonFinite, 0); atomic_init(&r->microphoneNonFinite, 0);
    if (!atomic_is_lock_free(&r->stop) || !atomic_is_lock_free(&r->outputFrames) ||
        !atomic_is_lock_free(&r->outputNonFinite)) { free(r); return NULL; }
    r->outputRate = outputRate; r->microphoneRate = microphoneRate;
    r->outputCount = outputCount; r->outputCapacity = outFrames; r->microphoneCapacity = micFrames;
    r->microphoneChannel = microphoneChannel; r->maximumCallbackFrames = maximumCallbackFrames;
    memcpy(r->outputs, outputs, outputCount * sizeof(uint32_t));
    for (uint32_t i = 0; i < outputCount; ++i) if (outputs[i] > r->maximumOutput) r->maximumOutput = outputs[i];
    r->output = calloc((size_t)outFrames * outputCount, sizeof(float));
    r->microphone = calloc(micFrames, sizeof(float));
    r->outputMarks = calloc(AMR_PROGRAM_MARK_CAPACITY, sizeof(AMRProgramTimeMark));
    r->microphoneMarks = calloc(AMR_PROGRAM_MARK_CAPACITY, sizeof(AMRProgramTimeMark));
    r->microphoneRender = calloc(1, sizeof(AudioBufferList) + (microphoneChannels - 1) * sizeof(AudioBuffer));
    if (r->microphoneRender) {
        r->microphoneRender->mNumberBuffers = microphoneChannels;
        for (uint32_t c = 0; c < microphoneChannels; ++c) {
            r->microphoneRender->mBuffers[c].mNumberChannels = 1;
            r->microphoneRender->mBuffers[c].mDataByteSize = maximumCallbackFrames * sizeof(float);
            r->microphoneRender->mBuffers[c].mData = calloc(maximumCallbackFrames, sizeof(float));
            if (!r->microphoneRender->mBuffers[c].mData) { AMRProgramRecorderRelease(r); return NULL; }
        }
    }
    if (!r->output || !r->microphone || !r->outputMarks || !r->microphoneMarks || !r->microphoneRender) {
        AMRProgramRecorderRelease(r); return NULL;
    }
    AMRProgramTouch(r->output, (size_t)outFrames * outputCount * sizeof(float));
    AMRProgramTouch(r->microphone, (size_t)micFrames * sizeof(float));
    AMRProgramTouch(r->outputMarks, AMR_PROGRAM_MARK_CAPACITY * sizeof(AMRProgramTimeMark));
    AMRProgramTouch(r->microphoneMarks, AMR_PROGRAM_MARK_CAPACITY * sizeof(AMRProgramTimeMark));
    for (uint32_t c = 0; c < microphoneChannels; ++c)
        AMRProgramTouch(r->microphoneRender->mBuffers[c].mData, maximumCallbackFrames * sizeof(float));
    return r;
}
void AMRProgramRecorderRetain(AMRProgramRecorder *r) { atomic_fetch_add_explicit(&r->references, 1, memory_order_relaxed); }
void AMRProgramRecorderRelease(AMRProgramRecorder *r) {
    if (!r || atomic_fetch_sub_explicit(&r->references, 1, memory_order_acq_rel) != 1) return;
    if (r->microphoneRender) {
        for (uint32_t c = 0; c < r->microphoneRender->mNumberBuffers; ++c) free(r->microphoneRender->mBuffers[c].mData);
        free(r->microphoneRender);
    }
    free(r->output); free(r->microphone); free(r->outputMarks); free(r->microphoneMarks); free(r);
}
void AMRProgramRecorderRequestStop(AMRProgramRecorder *r) { atomic_store_explicit(&r->stop, true, memory_order_release); }
void AMRProgramRecorderSetDetached(AMRProgramRecorder *r) { atomic_store_explicit(&r->detached, true, memory_order_release); }
void AMRProgramRecorderSetMicrophoneStopped(AMRProgramRecorder *r) { atomic_store_explicit(&r->microphoneStopped, true, memory_order_release); }
bool AMRProgramRecorderIsDetached(const AMRProgramRecorder *r) { return atomic_load_explicit(&r->detached, memory_order_acquire); }
uint32_t AMRProgramRecorderMaximumOutput(const AMRProgramRecorder *r) { return r->maximumOutput; }
void AMRProgramRecorderSetMicrophoneUnit(AMRProgramRecorder *r, AudioUnit unit) { r->microphoneUnit = unit; }

static void AMRProgramMark(AMRProgramRecorder *r, bool mic, uint32_t frame, uint32_t count, const AudioTimeStamp *ts) {
    _Atomic(uint32_t) *counter = mic ? &r->microphoneMarkCount : &r->outputMarkCount;
    uint32_t index = atomic_load_explicit(counter, memory_order_relaxed);
    if (index >= AMR_PROGRAM_MARK_CAPACITY) { atomic_fetch_add_explicit(&r->markOverflows, 1, memory_order_relaxed); return; }
    AMRProgramTimeMark *marks = mic ? r->microphoneMarks : r->outputMarks;
    marks[index] = (AMRProgramTimeMark){ .frameIndex = frame,
        .hostTime = ts && (ts->mFlags & kAudioTimeStampHostTimeValid) ? ts->mHostTime : mach_absolute_time(),
        .sampleTime = ts && (ts->mFlags & kAudioTimeStampSampleTimeValid) ? ts->mSampleTime : 0,
        .frameCount = count, .timestampFlags = ts ? ts->mFlags : 0 };
    atomic_store_explicit(counter, index + 1, memory_order_release);
}
static const float *AMRProgramBuffer(const AudioBufferList *data, uint32_t channel, uint32_t frames) {
    if (!data || channel >= data->mNumberBuffers) return NULL;
    const AudioBuffer *b = &data->mBuffers[channel];
    return b->mData && b->mNumberChannels == 1 && b->mDataByteSize >= frames * sizeof(float) ? b->mData : NULL;
}
void AMRProgramRecorderRecordOutput(AMRProgramRecorder *r, const AudioBufferList *logical,
    const AudioBufferList *hardware, uint32_t primaryStart, uint32_t primaryChannels,
    const AudioTimeStamp *ts, uint32_t frames) {
    if (!frames || atomic_load_explicit(&r->stop, memory_order_acquire)) return;
    uint32_t offset = atomic_load_explicit(&r->outputFrames, memory_order_relaxed);
    if (offset >= r->outputCapacity) return;
    const uint32_t count = frames < r->outputCapacity - offset ? frames : r->outputCapacity - offset;
    uint32_t mask = 0; uint64_t nonFinite = 0;
    for (uint32_t c = 0; c < r->outputCount; ++c) {
        uint32_t channel = r->outputs[c]; const float *source = NULL;
        if (channel >= primaryStart && channel - primaryStart < primaryChannels) {
            source = AMRProgramBuffer(hardware, channel - primaryStart, frames);
            if (source) mask |= 1u << c;
        }
        if (!source) source = AMRProgramBuffer(logical, channel, frames);
        float *destination = r->output + (size_t)c * r->outputCapacity + offset;
        if (source) {
            memcpy(destination, source, count * sizeof(float));
            for (uint32_t i = 0; i < count; ++i) if (!isfinite(source[i])) ++nonFinite;
        } else { memset(destination, 0, count * sizeof(float)); atomic_fetch_add_explicit(&r->missingBuffers, 1, memory_order_relaxed); }
    }
    AMRProgramMark(r, false, offset, count, ts);
    atomic_fetch_and_explicit(&r->hardwareMask, mask, memory_order_relaxed);
    atomic_fetch_add_explicit(&r->outputNonFinite, nonFinite, memory_order_relaxed);
    atomic_store_explicit(&r->outputFrames, offset + count, memory_order_release);
}
void AMRProgramRecorderRecordMicrophone(AMRProgramRecorder *r, const float *samples,
    const AudioTimeStamp *ts, uint32_t frames) {
    if (!frames || atomic_load_explicit(&r->stop, memory_order_acquire)) return;
    uint32_t offset = atomic_load_explicit(&r->microphoneFrames, memory_order_relaxed);
    if (offset >= r->microphoneCapacity) return;
    uint32_t count = frames < r->microphoneCapacity - offset ? frames : r->microphoneCapacity - offset;
    memcpy(r->microphone + offset, samples, count * sizeof(float));
    uint64_t nonFinite = 0;
    for (uint32_t i = 0; i < count; ++i) if (!isfinite(samples[i])) ++nonFinite;
    AMRProgramMark(r, true, offset, count, ts);
    atomic_fetch_add_explicit(&r->microphoneNonFinite, nonFinite, memory_order_relaxed);
    atomic_store_explicit(&r->microphoneFrames, offset + count, memory_order_release);
}
OSStatus AMRProgramRecorderMicrophoneIOProc(void *refCon, AudioUnitRenderActionFlags *flags,
    const AudioTimeStamp *ts, UInt32 bus, UInt32 frames, AudioBufferList *data) {
    (void)bus; (void)data; AMRProgramRecorder *r = refCon;
    if (atomic_load_explicit(&r->stop, memory_order_acquire)) return noErr;
    if (frames > r->maximumCallbackFrames) { atomic_fetch_add_explicit(&r->oversizeCallbacks, 1, memory_order_relaxed); return noErr; }
    for (uint32_t c = 0; c < r->microphoneRender->mNumberBuffers; ++c) r->microphoneRender->mBuffers[c].mDataByteSize = frames * sizeof(float);
    OSStatus status = AudioUnitRender(r->microphoneUnit, flags, ts, 1, frames, r->microphoneRender);
    if (status != noErr) { atomic_fetch_add_explicit(&r->renderErrors, 1, memory_order_relaxed); return noErr; }
    AMRProgramRecorderRecordMicrophone(r, r->microphoneRender->mBuffers[r->microphoneChannel].mData, ts, frames);
    return noErr;
}
void AMRProgramRecorderGetDiagnostics(const AMRProgramRecorder *r, AMRProgramRecordingDiagnostics *d) {
    memset(d, 0, sizeof(*d));
    d->outputSampleRate = r->outputRate; d->microphoneSampleRate = r->microphoneRate;
    d->outputChannelCount = r->outputCount; d->outputCapacityFrames = r->outputCapacity; d->microphoneCapacityFrames = r->microphoneCapacity;
    d->outputFrames = atomic_load_explicit(&r->outputFrames, memory_order_acquire);
    d->microphoneFrames = atomic_load_explicit(&r->microphoneFrames, memory_order_acquire);
    d->outputTimeMarkCount = atomic_load_explicit(&r->outputMarkCount, memory_order_acquire);
    d->microphoneTimeMarkCount = atomic_load_explicit(&r->microphoneMarkCount, memory_order_acquire);
    d->hardwareOutputMask = d->outputFrames ? atomic_load_explicit(&r->hardwareMask, memory_order_relaxed) : 0;
    d->missingBufferCount = atomic_load_explicit(&r->missingBuffers, memory_order_relaxed);
    d->renderErrorCount = atomic_load_explicit(&r->renderErrors, memory_order_relaxed);
    d->oversizeCallbackCount = atomic_load_explicit(&r->oversizeCallbacks, memory_order_relaxed);
    d->timeMarkOverflowCount = atomic_load_explicit(&r->markOverflows, memory_order_relaxed);
    d->outputNonFiniteCount = atomic_load_explicit(&r->outputNonFinite, memory_order_relaxed);
    d->microphoneNonFiniteCount = atomic_load_explicit(&r->microphoneNonFinite, memory_order_relaxed);
    d->stopRequested = atomic_load_explicit(&r->stop, memory_order_acquire);
    d->detached = atomic_load_explicit(&r->detached, memory_order_acquire);
    d->microphoneStopped = atomic_load_explicit(&r->microphoneStopped, memory_order_acquire);
}
static bool AMRProgramReady(const AMRProgramRecorder *r) {
    return atomic_load_explicit(&r->detached, memory_order_acquire) && atomic_load_explicit(&r->microphoneStopped, memory_order_acquire);
}
uint32_t AMRProgramRecorderCopyOutput(const AMRProgramRecorder *r, uint32_t channel, float *dest, uint32_t capacity) {
    if (!AMRProgramReady(r) || channel >= r->outputCount) return 0;
    uint32_t count = atomic_load_explicit(&r->outputFrames, memory_order_acquire); if (count > capacity) count = capacity;
    memcpy(dest, r->output + (size_t)channel * r->outputCapacity, count * sizeof(float)); return count;
}
uint32_t AMRProgramRecorderCopyMicrophone(const AMRProgramRecorder *r, float *dest, uint32_t capacity) {
    if (!AMRProgramReady(r)) return 0;
    uint32_t count = atomic_load_explicit(&r->microphoneFrames, memory_order_acquire); if (count > capacity) count = capacity;
    memcpy(dest, r->microphone, count * sizeof(float)); return count;
}
uint32_t AMRProgramRecorderCopyTimeMarks(const AMRProgramRecorder *r, bool mic, AMRProgramTimeMark *dest, uint32_t capacity) {
    if (!AMRProgramReady(r)) return 0;
    uint32_t count = atomic_load_explicit(mic ? &r->microphoneMarkCount : &r->outputMarkCount, memory_order_acquire);
    if (count > capacity) count = capacity;
    memcpy(dest, mic ? r->microphoneMarks : r->outputMarks, count * sizeof(*dest)); return count;
}
