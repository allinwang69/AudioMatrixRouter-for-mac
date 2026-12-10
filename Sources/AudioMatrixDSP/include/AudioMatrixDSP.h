#ifndef AudioMatrixDSP_h
#define AudioMatrixDSP_h

#include <CoreAudio/CoreAudio.h>
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AMR_MAX_CHANNEL_COUNT 1024
#define AMR_MATRIX_CELL_COUNT (AMR_MAX_CHANNEL_COUNT * AMR_MAX_CHANNEL_COUNT)
#define AMR_MAX_FIR_BANK_CHANNELS 32
#define AMR_MAX_DEADLINE_MISS_EVENTS 64

typedef struct AMRMatrixDSP AMRMatrixDSP;
typedef struct AMRDeviceGraph AMRDeviceGraph;
typedef struct AMRInputBridge AMRInputBridge;
typedef struct AMROutputBridge AMROutputBridge;
typedef struct AMRFIRReference AMRFIRReference;
typedef struct AMRPartitionedFIR AMRPartitionedFIR;
typedef struct AMRFIRBank AMRFIRBank;
typedef struct AMRMatrixMixBenchmark AMRMatrixMixBenchmark;
typedef struct AMRLoudnessDSP AMRLoudnessDSP;
typedef struct AMRBassDSP AMRBassDSP;
#define AMR_MAX_BASS_MAINS 32
/// Configure only while the owning matrix has no active render callback.
AMRBassDSP * _Nullable AMRBassCreate(double sampleRate, uint32_t channelCount,
    uint32_t subOutput, const uint32_t * _Nullable mainOutputs,
    const double * _Nullable crossoverHz, uint32_t mainCount,
    uint32_t highPassOrder, uint32_t lowPassOrder, double lfeCutoffHz,
    double subGainDB, double lfeGainDB, double lfeReserveDB, bool routeLFE);
void AMRBassDestroy(AMRBassDSP * _Nullable processor);
void AMRBassSetComparisonOnly(AMRBassDSP * _Nullable processor, bool enabled);
void AMRBassReset(AMRBassDSP * _Nullable processor);
double AMRBassSubTrimDB(const AMRBassDSP * _Nonnull processor);
double AMRBassMainTrimDB(const AMRBassDSP * _Nonnull processor, uint32_t mainIndex);
void AMRBassProcess(AMRBassDSP * _Nonnull processor,
    float * _Nullable const * _Nonnull channels, const uint32_t * _Nonnull strides, uint32_t frames);
void AMRBassProcessIntegrated(AMRBassDSP * _Nonnull processor,
    float * _Nullable const * _Nonnull channels, const uint32_t * _Nonnull strides, uint32_t frames);
double AMRBassIntegratedPeakBound(const AMRBassDSP * _Nonnull processor,
    uint32_t output, const double * _Nonnull matrixRowBounds);
bool AMRMatrixConfigureBass(AMRMatrixDSP * _Nonnull matrix, double sampleRate,
    uint32_t subOutput, const uint32_t * _Nullable mainOutputs,
    const double * _Nullable crossoverHz, uint32_t mainCount,
    uint32_t highPassOrder, uint32_t lowPassOrder, double lfeCutoffHz,
    double subGainDB, double lfeGainDB, double lfeReserveDB, bool routeLFE);
void AMRMatrixClearBass(AMRMatrixDSP * _Nonnull matrix);
// Stopped graph only. Comparison bypass keeps reserves, not crossover/routing.
void AMRMatrixSetBassComparisonOnly(AMRMatrixDSP * _Nonnull matrix, bool enabled);
// Integrated mode only runs through the DeviceGraph's protected output path.
void AMRMatrixSetBassIntegratedHeadroom(AMRMatrixDSP * _Nonnull matrix, bool enabled);
bool AMRMatrixUsesIntegratedBassHeadroom(const AMRMatrixDSP * _Nonnull matrix, uint32_t output);
double AMRMatrixBassIntegratedPeakBound(const AMRMatrixDSP * _Nonnull matrix,
    uint32_t output, const double * _Nonnull matrixRowBounds, uint32_t count);
double AMRMatrixBassTrimDB(const AMRMatrixDSP * _Nonnull matrix, uint32_t output);

typedef enum AMRLoudnessBackend {
    AMRLoudnessBackendDisabled = 0,
    AMRLoudnessBackendSOSBiquad = 1,
    AMRLoudnessBackendFIR = 2
} AMRLoudnessBackend;

typedef struct AMRLoudnessRuntimeDiagnostics {
    uint32_t backend;
    uint32_t enabledChannelCount;
    uint32_t currentFIRBank;
    uint32_t currentSOSBank;
    uint32_t targetFIRBank;
    uint32_t targetSOSBank;
    uint32_t pendingFIRBank;
    uint32_t pendingSOSBank;
    uint32_t freeFIRBank;
    uint32_t freeSOSBank;
    uint32_t firTapCount;
    uint32_t sosSectionCount;
    uint32_t transitionFramesRemaining;
    uint64_t processedBlockCount;
    uint64_t nonFiniteSampleCount;
} AMRLoudnessRuntimeDiagnostics;

typedef enum AMRFIRComplexMACBackend {
    AMRFIRComplexMACBackendScalar = 0,
    AMRFIRComplexMACBackendVDSP = 1
} AMRFIRComplexMACBackend;

typedef enum AMRMatrixMixBenchmarkBackend {
    AMRMatrixMixBenchmarkBackendScalarDense = 0,
    AMRMatrixMixBenchmarkBackendScalarSparse = 1,
    AMRMatrixMixBenchmarkBackendVDSPDense = 2,
    AMRMatrixMixBenchmarkBackendBLASDense = 3
} AMRMatrixMixBenchmarkBackend;

/// Offline-only, fixed-layout matrix kernel comparison. Never call from IOProc setup.
AMRMatrixMixBenchmark * _Nullable AMRMatrixMixBenchmarkCreate(
    uint32_t inputChannelCount,
    uint32_t outputChannelCount,
    uint32_t frameCount,
    const float * _Nonnull gains,
    size_t gainCount);
void AMRMatrixMixBenchmarkDestroy(AMRMatrixMixBenchmark * _Nullable benchmark);
bool AMRMatrixMixBenchmarkProcess(
    AMRMatrixMixBenchmark * _Nonnull benchmark,
    AMRMatrixMixBenchmarkBackend backend,
    const float * _Nonnull planarInput,
    float * _Nonnull planarOutput);
uint32_t AMRMatrixMixBenchmarkGetActiveCrosspointCount(
    const AMRMatrixMixBenchmark * _Nullable benchmark);

typedef struct AMRInputBridgeDiagnostics {
    uint64_t callbackCount;
    uint64_t capturedFrameCount;
    uint64_t nonSilentCallbackCount;
    uint64_t droppedFrameCount;
    uint64_t underrunCount;
    uint64_t availableFrameCount;
    uint64_t ringCapacityFrameCount;
    int32_t lastRenderStatus;
    int32_t lastConverterStatus;
    uint64_t capturedOverRangeCount;
    uint64_t capturedNonFiniteCount;
    uint64_t engineOverRangeCount;
    uint64_t engineNonFiniteCount;
    float capturedPeak;
    float capturedHeldPeak;
    float enginePeak;
    float engineHeldPeak;
} AMRInputBridgeDiagnostics;

typedef struct AMROutputRuntimeDiagnostics {
    uint64_t callbackCount;
    uint64_t renderedFrameCount;
    uint64_t deadlineMissCount;
    uint64_t lastCallbackNanoseconds;
    uint64_t peakCallbackNanoseconds;
    uint64_t totalCallbackNanoseconds;
    uint64_t lastDeadlineUtilizationPPM;
    uint64_t peakDeadlineUtilizationPPM;
    uint64_t processorOverloadCount;
    uint64_t lastCallbackIntervalNanoseconds;
    uint64_t lastCallbackIntervalDeviationNanoseconds;
    uint64_t peakCallbackIntervalDeviationNanoseconds;
    uint64_t lastInputStageNanoseconds;
    uint64_t peakInputStageNanoseconds;
    uint64_t lastMatrixStageNanoseconds;
    uint64_t peakMatrixStageNanoseconds;
    uint64_t lastFIRStageNanoseconds;
    uint64_t peakFIRStageNanoseconds;
    uint64_t lastPrimaryCopyStageNanoseconds;
    uint64_t peakPrimaryCopyStageNanoseconds;
    uint64_t lastShadowStageNanoseconds;
    uint64_t peakShadowStageNanoseconds;
    uint64_t lastSecondaryStageNanoseconds;
    uint64_t peakSecondaryStageNanoseconds;
    uint32_t lastFrameCount;
    double sampleRate;
} AMROutputRuntimeDiagnostics;

typedef struct AMRDeadlineMissEvent {
    uint64_t sequence;
    uint64_t callbackIndex;
    uint64_t callbackStartHostTime;
    uint64_t callbackNanoseconds;
    uint64_t deadlineNanoseconds;
    uint64_t utilizationPPM;
    uint64_t inputStageNanoseconds;
    uint64_t matrixStageNanoseconds;
    uint64_t firStageNanoseconds;
    uint64_t primaryCopyStageNanoseconds;
    uint64_t shadowStageNanoseconds;
    uint64_t secondaryStageNanoseconds;
} AMRDeadlineMissEvent;

typedef struct AMRAudioFlowChannelDiagnostics {
    bool integratedBassHeadroom;
    uint64_t callbackIndex;
    uint64_t matrixOverRangeCount;
    uint64_t timingOverRangeCount;
    uint64_t firBypassMismatchCount;
    uint64_t trimViolationCount;
    uint64_t hardwareCopyMismatchCount;
    uint64_t hardwareOverRangeCount;
    uint64_t hardwareNonFiniteCount;
    uint64_t outputUnderrunCount;
    uint64_t outputDroppedFrameCount;
    float rawMatrixPeak;
    float correctedMatrixPeak;
    float postFIRPeak;
    float postTrimPeak;
    float hardwareBufferPeak;
    float rawMatrixHeldPeak;
    float correctedMatrixHeldPeak;
    float postFIRHeldPeak;
    float postTrimHeldPeak;
    float hardwareBufferHeldPeak;
} AMRAudioFlowChannelDiagnostics;

/// Bounded passive recorder. All allocation, ownership and copying are
/// control-thread operations; the two writers only copy into private buffers.
typedef struct AMRProgramRecorder AMRProgramRecorder;
typedef struct AMRProgramTimeMark {
    uint64_t frameIndex;
    uint64_t hostTime;
    double sampleTime;
    uint32_t frameCount;
    uint32_t timestampFlags;
} AMRProgramTimeMark;
typedef struct AMRProgramRecordingDiagnostics {
    double outputSampleRate;
    double microphoneSampleRate;
    uint32_t outputChannelCount;
    uint32_t outputCapacityFrames;
    uint32_t microphoneCapacityFrames;
    uint32_t outputFrames;
    uint32_t microphoneFrames;
    uint32_t outputTimeMarkCount;
    uint32_t microphoneTimeMarkCount;
    uint32_t hardwareOutputMask;
    uint64_t missingBufferCount;
    uint64_t renderErrorCount;
    uint64_t oversizeCallbackCount;
    uint64_t timeMarkOverflowCount;
    uint64_t outputNonFiniteCount;
    uint64_t microphoneNonFiniteCount;
    bool stopRequested;
    bool detached;
    bool microphoneStopped;
} AMRProgramRecordingDiagnostics;
AMRProgramRecorder * _Nullable AMRProgramRecorderCreate(double outputRate, double microphoneRate,
    double seconds, const uint32_t * _Nonnull outputs, uint32_t outputCount,
    uint32_t microphoneChannels, uint32_t microphoneChannel, uint32_t maximumCallbackFrames,
    uint64_t maximumBytes);
void AMRProgramRecorderRetain(AMRProgramRecorder * _Nonnull recorder);
void AMRProgramRecorderRelease(AMRProgramRecorder * _Nullable recorder);
void AMRProgramRecorderRequestStop(AMRProgramRecorder * _Nonnull recorder);
void AMRProgramRecorderSetDetached(AMRProgramRecorder * _Nonnull recorder);
void AMRProgramRecorderSetMicrophoneStopped(AMRProgramRecorder * _Nonnull recorder);
bool AMRProgramRecorderIsDetached(const AMRProgramRecorder * _Nonnull recorder);
uint32_t AMRProgramRecorderMaximumOutput(const AMRProgramRecorder * _Nonnull recorder);
void AMRProgramRecorderSetMicrophoneUnit(AMRProgramRecorder * _Nonnull recorder, AudioUnit _Nonnull unit);
void AMRProgramRecorderGetDiagnostics(const AMRProgramRecorder * _Nonnull recorder,
    AMRProgramRecordingDiagnostics * _Nonnull diagnostics);
void AMRProgramRecorderRecordOutput(AMRProgramRecorder * _Nonnull recorder,
    const AudioBufferList * _Nonnull logicalOutput, const AudioBufferList * _Nullable hardwareOutput,
    uint32_t primaryStart, uint32_t primaryChannels, const AudioTimeStamp * _Nullable timestamp,
    uint32_t frames);
void AMRProgramRecorderRecordMicrophone(AMRProgramRecorder * _Nonnull recorder,
    const float * _Nonnull samples, const AudioTimeStamp * _Nullable timestamp, uint32_t frames);
OSStatus AMRProgramRecorderMicrophoneIOProc(void * _Nonnull refCon,
    AudioUnitRenderActionFlags * _Nonnull flags, const AudioTimeStamp * _Nonnull timestamp,
    UInt32 bus, UInt32 frames, AudioBufferList * _Nullable data);
uint32_t AMRProgramRecorderCopyOutput(const AMRProgramRecorder * _Nonnull recorder,
    uint32_t channel, float * _Nonnull destination, uint32_t capacity);
uint32_t AMRProgramRecorderCopyMicrophone(const AMRProgramRecorder * _Nonnull recorder,
    float * _Nonnull destination, uint32_t capacity);
uint32_t AMRProgramRecorderCopyTimeMarks(const AMRProgramRecorder * _Nonnull recorder,
    bool microphone, AMRProgramTimeMark * _Nonnull destination, uint32_t capacity);
bool AMRDeviceGraphAttachProgramRecorder(AMRDeviceGraph * _Nonnull graph,
    AMRProgramRecorder * _Nonnull recorder);
/// Poll on the control thread until true. Never waits or reclaims on IOProc.
bool AMRDeviceGraphDetachProgramRecorder(AMRDeviceGraph * _Nullable graph,
    AMRProgramRecorder * _Nonnull recorder);

typedef enum AMRIncidentCaptureState {
    AMRIncidentCaptureStateUnavailable = 0,
    AMRIncidentCaptureStateIdle = 1,
    AMRIncidentCaptureStateRecording = 2,
    AMRIncidentCaptureStateFreezeRequested = 3,
    AMRIncidentCaptureStateFrozen = 4
} AMRIncidentCaptureState;

typedef struct AMRIncidentCaptureDiagnostics {
    uint32_t state;
    uint32_t inputChannel;
    uint32_t outputChannel;
    uint32_t capacityFrames;
    uint32_t validFrames;
    bool outputCapturedFromHardwareBuffer;
    double sampleRate;
} AMRIncidentCaptureDiagnostics;

typedef enum AMRShadowProbeState {
    AMRShadowProbeStateUnavailable = 0,
    AMRShadowProbeStateIdle = 1,
    AMRShadowProbeStateRunning = 2,
    AMRShadowProbeStateComplete = 3
} AMRShadowProbeState;

typedef struct AMRShadowProbeDiagnostics {
    uint32_t state;
    uint32_t backend;
    uint32_t targetCallbackCount;
    uint32_t completedCallbackCount;
    uint64_t deadlineMissCount;
    uint64_t nonFiniteSampleCount;
    uint64_t frameCapacityExceededCount;
    uint32_t firstFrameCount;
    uint32_t lastFrameCount;
    double sampleRate;
} AMRShadowProbeDiagnostics;

typedef struct AMRPlaybackFIRDiagnostics {
    bool installed;
    uint32_t laneCount;
    uint32_t latencySamples;
    float currentWetMix;
    float targetWetMix;
    uint64_t automaticDryFallbackCount;
    uint64_t overloadSampleCount;
    uint64_t nonFiniteSampleCount;
    uint64_t estimatedInterSampleOverloadCount;
    uint64_t protectionFallbackCount;
} AMRPlaybackFIRDiagnostics;

typedef enum AMRPlaybackFIRHotSwapState {
    AMRPlaybackFIRHotSwapStateUnavailable = 0,
    AMRPlaybackFIRHotSwapStateStable = 1,
    AMRPlaybackFIRHotSwapStatePreparing = 2,
    AMRPlaybackFIRHotSwapStateWarming = 3,
    AMRPlaybackFIRHotSwapStateCrossfading = 4,
    AMRPlaybackFIRHotSwapStateCanceling = 5
} AMRPlaybackFIRHotSwapState;

typedef struct AMRPlaybackFIRHotSwapDiagnostics {
    uint32_t state;
    uint32_t activeSlot;
    bool candidateInstalled;
    bool rollbackBankAvailable;
    bool rollbackTransaction;
    uint32_t warmupFramesRemaining;
    uint32_t crossfadeFramesRemaining;
    float bankBMix;
    uint64_t generation;
    uint64_t completedSwapCount;
    uint64_t canceledSwapCount;
    uint64_t failedSwapCount;
} AMRPlaybackFIRHotSwapDiagnostics;

typedef struct AMRChannelBinding {
    int32_t bufferIndex;
    int32_t channelIndex;
} AMRChannelBinding;

/// Allocates the DSP state. Call only from the control thread.
AMRMatrixDSP * _Nullable AMRMatrixCreate(void);

/// Releases the DSP state after the HAL IOProc has stopped.
void AMRMatrixDestroy(AMRMatrixDSP * _Nullable matrix);

/// Sets the active matrix dimensions. Call only while all audio callbacks are stopped.
bool AMRMatrixConfigureDimensions(AMRMatrixDSP * _Nonnull matrix,
                                  uint32_t inputChannelCount,
                                  uint32_t outputChannelCount);
uint32_t AMRMatrixGetInputChannelCount(const AMRMatrixDSP * _Nonnull matrix);
uint32_t AMRMatrixGetOutputChannelCount(const AMRMatrixDSP * _Nonnull matrix);

/// Updates one crosspoint. Gains are linear amplitude, indexed [output][input].
void AMRMatrixSetGain(AMRMatrixDSP * _Nonnull matrix,
                      uint32_t outputChannel,
                      uint32_t inputChannel,
                      float linearGain);

/// Atomically updates each available cell. Missing cells are set to silence.
void AMRMatrixSetAllGains(AMRMatrixDSP * _Nonnull matrix,
                          const float * _Nullable gains,
                          size_t count,
                          uint32_t inputChannelCount,
                          uint32_t outputChannelCount);

float AMRMatrixGetGain(const AMRMatrixDSP * _Nonnull matrix,
                       uint32_t outputChannel,
                       uint32_t inputChannel);

/// Bind active logical input/output lanes to AudioBufferList buffer/channel pairs.
/// Call only while the IOProc is stopped. Use {-1, -1} for an unbound lane.
void AMRMatrixSetBindings(AMRMatrixDSP * _Nonnull matrix,
                          const AMRChannelBinding * _Nonnull inputBindings,
                          const AMRChannelBinding * _Nonnull outputBindings);

/// Peak meter in linear full-scale amplitude. Direction true=input, false=output.
float AMRMatrixGetPeak(const AMRMatrixDSP * _Nonnull matrix,
                       bool inputDirection,
                       uint32_t channel);
float AMRMatrixGetRawOutputPeak(const AMRMatrixDSP * _Nonnull matrix,
                                uint32_t channel);
float AMRMatrixGetCorrectedPreClipOutputPeak(
    const AMRMatrixDSP * _Nonnull matrix,
    uint32_t channel);

/// Buffer RMS in linear full-scale amplitude. Direction true=input, false=output.
float AMRMatrixGetRMS(const AMRMatrixDSP * _Nonnull matrix,
                      bool inputDirection,
                      uint32_t channel);

/// Injects a sine calibration signal after the Matrix mix into one logical
/// output. Pass enabled=false to ramp all calibration outputs to silence.
void AMRMatrixSetCalibrationSignal(AMRMatrixDSP * _Nonnull matrix,
                                   bool enabled,
                                   uint32_t outputChannel,
                                   float amplitude,
                                   float frequencyHz,
                                   float sampleRate);

/// Preallocates the per-output delay lines. Call only while callbacks are
/// stopped, after configuring the active Matrix dimensions.
bool AMRMatrixConfigureOutputCorrection(AMRMatrixDSP * _Nonnull matrix,
                                        float sampleRate,
                                        float maximumDelayMilliseconds);

/// Updates one post-Matrix output correction without allocating. Phase is a
/// first-order all-pass lag at the reference frequency, not a frequency-
/// independent rotation. Parameters are smoothed in the render callback.
void AMRMatrixSetOutputCorrection(AMRMatrixDSP * _Nonnull matrix,
                                  uint32_t outputChannel,
                                  float delayMilliseconds,
                                  bool invertPolarity,
                                  bool phaseEnabled,
                                  float phaseReferenceFrequencyHz,
                                  float phaseLagDegrees);

/// Bypasses every post-Matrix output correction without releasing buffers.
void AMRMatrixClearOutputCorrections(AMRMatrixDSP * _Nonnull matrix);

/// Preallocates excitation and microphone-capture storage. Call only while
/// callbacks are stopped. No allocation occurs when a sweep is started.
bool AMRMatrixConfigureMeasurement(AMRMatrixDSP * _Nonnull matrix,
                                   uint32_t maximumFrameCount);

/// Starts one post-Matrix excitation and captures logical input channel zero.
/// Capture length is pre-roll + excitation + tail and must fit the configured
/// capacity. The excitation is copied before the realtime flag is published.
bool AMRMatrixStartMeasurement(AMRMatrixDSP * _Nonnull matrix,
                               uint32_t outputChannel,
                               const float * _Nonnull excitation,
                               uint32_t excitationFrameCount,
                               uint32_t preRollFrameCount,
                               uint32_t tailFrameCount);
/// Same continuous capture, but only [targetStartFrame, targetEndFrame)
/// excitation frames play on the target. All other excitation frames play on
/// one fixed reference speaker. Routes are published before the RT flag.
bool AMRMatrixStartReferencedMeasurement(AMRMatrixDSP * _Nonnull matrix,
                               uint32_t outputChannel,
                               uint32_t referenceOutputChannel,
                               uint32_t targetStartFrame,
                               uint32_t targetEndFrame,
                               const float * _Nonnull excitation,
                               uint32_t excitationFrameCount,
                               uint32_t preRollFrameCount,
                               uint32_t tailFrameCount);
void AMRMatrixStopMeasurement(AMRMatrixDSP * _Nonnull matrix);
/// Bass verification only: target ESS enters the selected main BEFORE its
/// crossover; reference pilots enter AFTER Bass. component 1=main HP,
/// 2=redirected SUB, 3=both. All other target paths are silenced. Existing
/// measurement APIs continue to bypass Bass. Publish only while measurement
/// is stopped, using the same buffer/lifetime contract as referenced capture.
bool AMRMatrixStartBassMeasurement(AMRMatrixDSP * _Nonnull matrix,
    uint32_t mainOutput, uint32_t subOutput, uint32_t referenceOutput,
    uint32_t component, uint32_t targetStartFrame, uint32_t targetEndFrame,
    const float * _Nonnull excitation, uint32_t excitationFrameCount,
    uint32_t preRollFrameCount, uint32_t tailFrameCount);
bool AMRMatrixMeasurementIsComplete(const AMRMatrixDSP * _Nonnull matrix);
uint32_t AMRMatrixGetMeasurementCaptureFrameCount(const AMRMatrixDSP * _Nonnull matrix);
uint32_t AMRMatrixCopyMeasurementCapture(const AMRMatrixDSP * _Nonnull matrix,
                                         float * _Nonnull destination,
                                         uint32_t capacity);

uint64_t AMRMatrixGetRenderCount(const AMRMatrixDSP * _Nonnull matrix);
uint64_t AMRMatrixGetClippedSampleCount(const AMRMatrixDSP * _Nonnull matrix);

/// Clears smoothed gain state and meters. Call only while stopped.
void AMRMatrixReset(AMRMatrixDSP * _Nonnull matrix);

/// Realtime loudness processor. It contains two Apple Accelerate paths:
/// vDSP_biquad SOS IIR and vDSP_conv FIR. The processor is allocated while
/// the graph is stopped; configuration publishes a prebuilt bank and the
/// callback only processes fixed buffers and performs a bounded crossfade.
AMRLoudnessDSP * _Nullable AMRLoudnessCreate(
    uint32_t channelCount,
    uint32_t maximumFrameCount,
    uint32_t maximumFIRTapCount,
    uint32_t maximumSOSSectionCount,
    double sampleRate);
void AMRLoudnessDestroy(AMRLoudnessDSP * _Nullable processor);
void AMRLoudnessSetBackend(
    AMRLoudnessDSP * _Nonnull processor,
    AMRLoudnessBackend backend);
AMRLoudnessBackend AMRLoudnessGetBackend(
    const AMRLoudnessDSP * _Nullable processor);
void AMRLoudnessSetChannelEnabled(
    AMRLoudnessDSP * _Nonnull processor,
    uint32_t channel,
    bool enabled);

/// Begin/configure/commit is a control-thread transaction. The returned bank
/// is not read by the realtime callback until commit succeeds. All channels
/// should be configured before commit so a target profile is atomically
/// swapped as one set.
uint32_t AMRLoudnessBeginFIRConfiguration(
    AMRLoudnessDSP * _Nonnull processor);
bool AMRLoudnessSetFIRChannel(
    AMRLoudnessDSP * _Nonnull processor,
    uint32_t bank,
    uint32_t channel,
    const float * _Nonnull coefficients,
    uint32_t tapCount);
bool AMRLoudnessCommitFIRConfiguration(
    AMRLoudnessDSP * _Nonnull processor,
    uint32_t bank);

uint32_t AMRLoudnessBeginSOSConfiguration(
    AMRLoudnessDSP * _Nonnull processor);
bool AMRLoudnessSetSOSChannel(
    AMRLoudnessDSP * _Nonnull processor,
    uint32_t bank,
    uint32_t channel,
    const double * _Nonnull coefficients,
    uint32_t sectionCount);
bool AMRLoudnessCommitSOSConfiguration(
    AMRLoudnessDSP * _Nonnull processor,
    uint32_t bank);

void AMRLoudnessProcessPlanar(
    AMRLoudnessDSP * _Nonnull processor,
    const float * _Nonnull const * _Nonnull inputChannels,
    float * _Nonnull const * _Nonnull outputChannels,
    uint32_t frameCount);
void AMRLoudnessGetDiagnostics(
    const AMRLoudnessDSP * _Nullable processor,
    AMRLoudnessRuntimeDiagnostics * _Nonnull diagnostics);

/// Core Audio HAL callback. Pass AMRMatrixDSP as inClientData.
OSStatus AMRMatrixIOProc(AudioObjectID inDevice,
                         const AudioTimeStamp * _Nonnull inNow,
                         const AudioBufferList * _Nonnull inInputData,
                         const AudioTimeStamp * _Nonnull inInputTime,
                         AudioBufferList * _Nonnull outOutputData,
                         const AudioTimeStamp * _Nonnull inOutputTime,
                         void * _Nullable inClientData);

/// Multi-device graph. Input AUHAL endpoints capture at their native device
/// rate; an attached AUConverter performs SRC in the primary output clock.
AMRDeviceGraph * _Nullable AMRDeviceGraphCreate(AMRMatrixDSP * _Nonnull matrix,
                                                 uint32_t inputChannelCount,
                                                 uint32_t outputChannelCount,
                                                 uint32_t maximumFrames);
void AMRDeviceGraphDestroy(AMRDeviceGraph * _Nullable graph);
/// Configures the independent ISO 226 loudness stage. This stage is after
/// Matrix/DRC FIR and before the final output trim. It is bypassed by default
/// and must be disabled during calibration/ESS capture.
void AMRDeviceGraphSetLoudnessBackend(
    AMRDeviceGraph * _Nonnull graph,
    AMRLoudnessBackend backend);
bool AMRDeviceGraphSetLoudnessChannelEnabled(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t channel,
    bool enabled);
uint32_t AMRDeviceGraphBeginLoudnessFIRConfiguration(
    AMRDeviceGraph * _Nonnull graph);
bool AMRDeviceGraphSetLoudnessFIRChannel(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t bank,
    uint32_t channel,
    const float * _Nonnull coefficients,
    uint32_t tapCount);
bool AMRDeviceGraphCommitLoudnessFIRConfiguration(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t bank);
uint32_t AMRDeviceGraphBeginLoudnessSOSConfiguration(
    AMRDeviceGraph * _Nonnull graph);
bool AMRDeviceGraphSetLoudnessSOSChannel(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t bank,
    uint32_t channel,
    const double * _Nonnull coefficients,
    uint32_t sectionCount);
bool AMRDeviceGraphCommitLoudnessSOSConfiguration(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t bank);
void AMRDeviceGraphGetLoudnessDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMRLoudnessRuntimeDiagnostics * _Nonnull diagnostics);
/// Configures and clears primary-output timing counters. Call while stopped.
void AMRDeviceGraphConfigureOutputDiagnostics(AMRDeviceGraph * _Nonnull graph,
                                               double sampleRate);
void AMRDeviceGraphGetOutputDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMROutputRuntimeDiagnostics * _Nonnull diagnostics);

/// Allocates a two-lane circular incident recorder while the graph is stopped.
/// Lane 0 is one logical input after ring/ASRC. Lane 1 is copied from the
/// primary AUHAL client buffer after the final hardware-buffer copy whenever
/// the selected output belongs to that endpoint; otherwise it falls back to
/// the post-FIR/final-trim logical output. The realtime callback only copies
/// samples while explicitly armed and never allocates or locks.
bool AMRDeviceGraphConfigureIncidentCapture(
    AMRDeviceGraph * _Nonnull graph,
    double sampleRate,
    double durationSeconds);
bool AMRDeviceGraphStartIncidentCapture(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t logicalInputChannel,
    uint32_t logicalOutputChannel);
bool AMRDeviceGraphFreezeIncidentCapture(AMRDeviceGraph * _Nonnull graph);
void AMRDeviceGraphGetIncidentCaptureDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMRIncidentCaptureDiagnostics * _Nonnull diagnostics);
/// Copies a frozen ring in chronological order. Returns zero unless frozen.
/// Both destinations must have capacityFrames samples.
uint32_t AMRDeviceGraphCopyIncidentCapture(
    const AMRDeviceGraph * _Nullable graph,
    float * _Nullable inputDestination,
    float * _Nullable outputDestination,
    uint32_t capacityFrames);

/// Called by a Core Audio kAudioDeviceProcessorOverload listener. Realtime-safe.
void AMRDeviceGraphRecordProcessorOverload(AMRDeviceGraph * _Nullable graph);

/// Copies the newest fixed-capacity miss events in chronological order.
uint32_t AMRDeviceGraphCopyDeadlineMissEvents(
    const AMRDeviceGraph * _Nullable graph,
    AMRDeadlineMissEvent * _Nullable events,
    uint32_t capacity);
/// Opt-in, bounded shadow workload on the real primary-output IOProc. It writes
/// only private scratch and never changes playback samples. The probe stops on
/// the first full-callback deadline miss. Configuration happens off the IOProc.
bool AMRDeviceGraphStartShadowProbe(
    AMRDeviceGraph * _Nonnull graph,
    AMRFIRComplexMACBackend backend,
    uint32_t targetCallbackCount);
void AMRDeviceGraphGetShadowProbeDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMRShadowProbeDiagnostics * _Nonnull diagnostics);
uint32_t AMRDeviceGraphCopyShadowProbeDurations(
    const AMRDeviceGraph * _Nullable graph,
    uint64_t * _Nullable probeNanoseconds,
    uint64_t * _Nullable fullCallbackNanoseconds,
    uint32_t capacity);
/// Transfers ownership of a stopped, fully configured bank to the graph and
/// begins it at the latency-matched dry boundary. Call before output starts.
bool AMRDeviceGraphInstallPlaybackFIRBank(
    AMRDeviceGraph * _Nonnull graph,
    AMRFIRBank * _Nonnull bank,
    const uint32_t * _Nonnull logicalOutputIndices,
    uint32_t laneCount);
/// Publishes a fully configured candidate while playback is running. The graph
/// warms it for its maximum tap count plus common latency before applying a
/// complementary sample ramp. Ownership transfers only on success.
bool AMRDeviceGraphInstallPlaybackFIRCandidate(
    AMRDeviceGraph * _Nonnull graph,
    AMRFIRBank * _Nonnull bank,
    const uint32_t * _Nonnull logicalOutputIndices,
    uint32_t laneCount,
    uint32_t crossfadeFrames);
bool AMRDeviceGraphCancelPlaybackFIRHotSwap(AMRDeviceGraph * _Nonnull graph);
bool AMRDeviceGraphRollbackPlaybackFIRBank(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t crossfadeFrames);
/// Transfers an inactive retained bank back to the control thread. The active
/// bank is never returned. Call before publishing another candidate.
AMRFIRBank * _Nullable AMRDeviceGraphCollectRetiredPlaybackFIRBank(
    AMRDeviceGraph * _Nonnull graph);
void AMRDeviceGraphGetPlaybackFIRHotSwapDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMRPlaybackFIRHotSwapDiagnostics * _Nonnull diagnostics);
// Set during graph setup, before callbacks start.
void AMRDeviceGraphSetFIRQualifiedCallbackFrames(AMRDeviceGraph * _Nonnull graph,
                                                 uint32_t frames);
void AMRDeviceGraphSetPlaybackFIRWetMix(
    AMRDeviceGraph * _Nonnull graph,
    float targetWetMix,
    uint32_t rampFrames);
/// Publishes an immediate-dry command to every installed FIR bank, including
/// a warming/crossfading candidate. Safe to call from the control thread.
void AMRDeviceGraphEmergencyDryPlaybackFIR(
    AMRDeviceGraph * _Nonnull graph);
void AMRDeviceGraphGetPlaybackFIRDiagnostics(
    const AMRDeviceGraph * _Nullable graph,
    AMRPlaybackFIRDiagnostics * _Nonnull diagnostics);

/// Sets one final per-output attenuation after FIR wet/delta processing and
/// before physical-output fan-out. The command is lock-free and the realtime
/// callback ramps over at least rampFrames. Positive gain, silence, non-finite
/// values and zero-length ramps are rejected rather than clamped.
bool AMRDeviceGraphSetOutputTrim(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t logicalOutputChannel,
    float linearGain,
    uint32_t rampFrames);
/// Atomically publishes one complete output-trim target set. The realtime
/// callback either accepts every channel from the same generation or retains
/// the previous complete target set. channelCount must exactly match the graph.
/* mode 0: ordinary trim, 1: full LFE alignment with overload gate,
 * 2: LFE sample-peak limiter (not oversampled true-peak). Atomic gain+mode. */
bool AMRDeviceGraphSetLFEPlaybackSnapshot(AMRDeviceGraph * _Nullable graph,
                                        const float * _Nullable linearGains,
                                        const uint32_t * _Nullable modes,
                                        uint32_t channelCount,
                                        uint32_t rampFrames,
                                        bool prime);
void AMRDeviceGraphGetLFEProtectionDiagnostics(const AMRDeviceGraph * _Nullable graph,
                                              uint32_t channel,
                                              uint64_t * _Nullable limitedSamples,
                                              uint64_t * _Nullable gatedBlocks,
                                              float * _Nullable reductionDB,
                                              uint32_t * _Nullable mode);
bool AMRDeviceGraphSetOutputTrimSnapshot(
    AMRDeviceGraph * _Nonnull graph,
    const float * _Nonnull linearGains,
    uint32_t channelCount,
    uint32_t rampFrames);
/// Installs the first complete target before any hardware callback starts.
/// This is intentionally instantaneous so a new graph cannot emit unity for
/// one callback before its saved attenuation arrives.
bool AMRDeviceGraphPrimeOutputTrimSnapshot(
    AMRDeviceGraph * _Nonnull graph,
    const float * _Nonnull linearGains,
    uint32_t channelCount);
void AMRDeviceGraphClearOutputTrims(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t rampFrames);
float AMRDeviceGraphGetOutputTrim(
    const AMRDeviceGraph * _Nullable graph,
    uint32_t logicalOutputChannel,
    bool target);
/// Returns and resets the greatest absolute sample observed after the final
/// output trim since the previous read. This is lock-free debug telemetry.
float AMRDeviceGraphConsumeOutputPostTrimPeak(
    AMRDeviceGraph * _Nullable graph,
    uint32_t logicalOutputChannel);
float AMRDeviceGraphGetOutputPostTrimHeldPeak(
    const AMRDeviceGraph * _Nullable graph,
    uint32_t logicalOutputChannel);
void AMRDeviceGraphResetOutputPostTrimHeldPeaks(
    AMRDeviceGraph * _Nullable graph);
uint64_t AMRDeviceGraphGetOutputTrimSnapshotGeneration(
    const AMRDeviceGraph * _Nullable graph);
void AMRDeviceGraphConsumeAudioFlowDiagnostics(
    AMRDeviceGraph * _Nullable graph,
    uint32_t logicalOutputChannel,
    AMRAudioFlowChannelDiagnostics * _Nonnull diagnostics);

AMRInputBridge * _Nullable AMRDeviceGraphAddInput(
    AMRDeviceGraph * _Nonnull graph,
    AudioUnit _Nonnull unit,
    uint32_t physicalChannels,
    uint32_t logicalStart,
    uint32_t logicalChannels);

AMRInputBridge * _Nullable AMRDeviceGraphAddDeviceInput(
    AMRDeviceGraph * _Nonnull graph,
    uint32_t physicalChannels,
    uint32_t logicalStart,
    uint32_t logicalChannels);

void AMRInputBridgeGetDiagnostics(
    AMRInputBridge * _Nullable bridge,
    AMRInputBridgeDiagnostics * _Nonnull diagnostics);

void AMRInputBridgeResetFlowDiagnostics(AMRInputBridge * _Nullable bridge);

bool AMRInputBridgeSetConverter(
    AMRInputBridge * _Nonnull bridge,
    AudioUnit _Nonnull converter);

OSStatus AMRInputConverterPullIOProc(void * _Nonnull inRefCon,
                                     AudioUnitRenderActionFlags * _Nonnull ioActionFlags,
                                     const AudioTimeStamp * _Nonnull inTimeStamp,
                                     UInt32 inBusNumber,
                                     UInt32 inNumberFrames,
                                     AudioBufferList * _Nullable ioData);

AMROutputBridge * _Nullable AMRDeviceGraphAddOutput(
    AMRDeviceGraph * _Nonnull graph,
    AudioUnit _Nonnull unit,
    uint32_t physicalChannels,
    uint32_t logicalStart,
    uint32_t logicalChannels,
    bool primary);

OSStatus AMRInputBridgeIOProc(void * _Nonnull inRefCon,
                              AudioUnitRenderActionFlags * _Nonnull ioActionFlags,
                              const AudioTimeStamp * _Nonnull inTimeStamp,
                              UInt32 inBusNumber,
                              UInt32 inNumberFrames,
                              AudioBufferList * _Nullable ioData);

OSStatus AMRDeviceInputIOProc(AudioObjectID inDevice,
                              const AudioTimeStamp * _Nonnull inNow,
                              const AudioBufferList * _Nonnull inInputData,
                              const AudioTimeStamp * _Nonnull inInputTime,
                              AudioBufferList * _Nonnull outOutputData,
                              const AudioTimeStamp * _Nonnull inOutputTime,
                              void * _Nullable inClientData);

OSStatus AMROutputBridgeIOProc(void * _Nonnull inRefCon,
                               AudioUnitRenderActionFlags * _Nonnull ioActionFlags,
                               const AudioTimeStamp * _Nonnull inTimeStamp,
                               UInt32 inBusNumber,
                               UInt32 inNumberFrames,
                               AudioBufferList * _Nullable ioData);

/// Scalar one-output reference convolver used as the numerical oracle for the
/// future partitioned realtime engine. Allocation/configuration/reset are
/// control-thread operations; process performs no allocation or locking.
AMRFIRReference * _Nullable AMRFIRReferenceCreate(uint32_t maximumTapCount);
void AMRFIRReferenceDestroy(AMRFIRReference * _Nullable convolver);
bool AMRFIRReferenceConfigure(AMRFIRReference * _Nonnull convolver,
                              const float * _Nonnull coefficients,
                              uint32_t tapCount);
void AMRFIRReferenceReset(AMRFIRReference * _Nonnull convolver);
void AMRFIRReferenceSetBypass(AMRFIRReference * _Nonnull convolver, bool bypass);
void AMRFIRReferenceProcess(AMRFIRReference * _Nonnull convolver,
                            const float * _Nonnull input,
                            float * _Nonnull output,
                            uint32_t frameCount);
uint32_t AMRFIRReferenceGetTapCount(const AMRFIRReference * _Nonnull convolver);

/// Uniform partitioned overlap-save FIR. Creation/configuration/reset are
/// control-thread operations. Process accepts arbitrary callback sizes and
/// performs no allocation, locking, logging, or Core Audio property access.
AMRPartitionedFIR * _Nullable AMRPartitionedFIRCreate(uint32_t maximumTapCount,
                                                       uint32_t partitionSize);
void AMRPartitionedFIRDestroy(AMRPartitionedFIR * _Nullable convolver);
bool AMRPartitionedFIRConfigure(AMRPartitionedFIR * _Nonnull convolver,
                                const float * _Nonnull coefficients,
                                uint32_t tapCount);
/// Marks the convolver as active. Filter configuration is rejected until
/// AMRPartitionedFIREndProcessing is called; begin/end are control-thread APIs.
bool AMRPartitionedFIRBeginProcessing(AMRPartitionedFIR * _Nonnull convolver);
void AMRPartitionedFIREndProcessing(AMRPartitionedFIR * _Nonnull convolver);
bool AMRPartitionedFIRIsProcessing(const AMRPartitionedFIR * _Nonnull convolver);
/// Stopped-only experimental frequency-domain MAC selector. Scalar remains
/// the production default until numerical and performance A/B validation passes.
bool AMRPartitionedFIRSetComplexMACBackend(
    AMRPartitionedFIR * _Nonnull convolver,
    AMRFIRComplexMACBackend backend);
AMRFIRComplexMACBackend AMRPartitionedFIRGetComplexMACBackend(
    const AMRPartitionedFIR * _Nonnull convolver);
void AMRPartitionedFIRReset(AMRPartitionedFIR * _Nonnull convolver);
void AMRPartitionedFIRSetBypass(AMRPartitionedFIR * _Nonnull convolver, bool bypass);
void AMRPartitionedFIRProcess(AMRPartitionedFIR * _Nonnull convolver,
                              const float * _Nonnull input,
                              float * _Nonnull output,
                              uint32_t frameCount);
uint32_t AMRPartitionedFIRGetLatency(const AMRPartitionedFIR * _Nonnull convolver);
uint32_t AMRPartitionedFIRGetTapCount(const AMRPartitionedFIR * _Nonnull convolver);
uint64_t AMRPartitionedFIRGetProcessedBlockCount(const AMRPartitionedFIR * _Nonnull convolver);

/// Bounded planar per-output FIR bank. Every lane owns a latency-matched dry FIR;
/// correction lanes additionally render their configured FIR and crossfade against
/// dry with one bank-wide sample ramp. Creation/configuration/begin/end/reset are
/// control-thread operations. Wet commands and diagnostic reads are realtime-safe.
AMRFIRBank * _Nullable AMRFIRBankCreate(uint32_t channelCount,
                                        uint32_t maximumTapCount,
                                        uint32_t partitionSize);
void AMRFIRBankDestroy(AMRFIRBank * _Nullable bank);
/// Configures one lane and folds a linear input-trim/headroom gain into its
/// correction FIR. The latency-matched dry path starts at unity gain. A caller
/// may install a bounded A/B reference gain below before beginning processing.
/// Gain must be finite, greater than zero, and no greater than unity.
bool AMRFIRBankConfigureChannel(AMRFIRBank * _Nonnull bank,
                                uint32_t channel,
                                const float * _Nonnull coefficients,
                                uint32_t tapCount,
                                float linearHeadroomGain);
/// Sets the latency-matched dry reference gain used by the A/B comparison.
/// This is a stopped-only operation. It is deliberately attenuation-only so
/// the no-FIR side cannot create a new overload. The correction FIR is not
/// changed by this call.
bool AMRFIRBankSetDryReferenceGain(AMRFIRBank * _Nonnull bank,
                                   uint32_t channel,
                                   float linearGain);
float AMRFIRBankGetDryReferenceGain(const AMRFIRBank * _Nonnull bank,
                                    uint32_t channel);
/// Marks whether a lane needs the correction render. Disabled lanes execute only
/// the latency-matched dry FIR. This is a stopped-only control operation.
bool AMRFIRBankSetCorrectionEnabled(AMRFIRBank * _Nonnull bank,
                                    uint32_t channel,
                                    bool enabled);
bool AMRFIRBankGetCorrectionEnabled(const AMRFIRBank * _Nonnull bank,
                                    uint32_t channel);
bool AMRFIRBankBeginProcessing(AMRFIRBank * _Nonnull bank);
void AMRFIRBankEndProcessing(AMRFIRBank * _Nonnull bank);
bool AMRFIRBankIsProcessing(const AMRFIRBank * _Nonnull bank);
void AMRFIRBankReset(AMRFIRBank * _Nonnull bank);
void AMRFIRBankProcessPlanar(AMRFIRBank * _Nonnull bank,
                             const float * _Nonnull const * _Nonnull inputChannels,
                             float * _Nonnull const * _Nonnull outputChannels,
                             uint32_t frameCount);
// Optional per-lane finite magnitude ceilings for a protected float graph.
// Zero entries and a NULL array preserve the standalone bank's unity guard.
void AMRFIRBankProcessPlanarWithLimits(AMRFIRBank * _Nonnull bank,
    const float * _Nonnull const * _Nonnull inputChannels,
    float * _Nonnull const * _Nonnull outputChannels,
    uint32_t frameCount, const float * _Nullable laneLimits);
uint32_t AMRFIRBankGetChannelCount(const AMRFIRBank * _Nonnull bank);
uint32_t AMRFIRBankGetLatency(const AMRFIRBank * _Nonnull bank);
uint32_t AMRFIRBankGetTapCount(const AMRFIRBank * _Nonnull bank, uint32_t channel);
float AMRFIRBankGetLinearHeadroomGain(const AMRFIRBank * _Nonnull bank, uint32_t channel);
uint64_t AMRFIRBankGetProcessedBlockCount(const AMRFIRBank * _Nonnull bank, uint32_t channel);
/// Sets the bank-wide correction mix. The ramp advances once per rendered frame
/// and is shared by all correction lanes. rampFrames == 0 changes immediately.
void AMRFIRBankSetWetMix(AMRFIRBank * _Nonnull bank,
                         float targetWetMix,
                         uint32_t rampFrames);
float AMRFIRBankGetCurrentWetMix(const AMRFIRBank * _Nonnull bank);
float AMRFIRBankGetTargetWetMix(const AMRFIRBank * _Nonnull bank);
/// Enables an optional 4x, 16-tap windowed-sinc inter-sample peak estimator.
/// This is a safety estimate, not a standards-certified true-peak meter.
void AMRFIRBankSetInterSamplePeakEstimatorEnabled(AMRFIRBank * _Nonnull bank,
                                                  bool enabled);
bool AMRFIRBankGetInterSamplePeakEstimatorEnabled(const AMRFIRBank * _Nonnull bank);
/// Realtime-safe sample-overload and peak sentinels.
uint64_t AMRFIRBankGetOverloadSampleCount(const AMRFIRBank * _Nonnull bank);
uint64_t AMRFIRBankGetNonFiniteSampleCount(const AMRFIRBank * _Nonnull bank);
float AMRFIRBankGetPeak(const AMRFIRBank * _Nonnull bank);
uint64_t AMRFIRBankGetEstimatedInterSampleOverloadCount(const AMRFIRBank * _Nonnull bank);
float AMRFIRBankGetEstimatedInterSamplePeak(const AMRFIRBank * _Nonnull bank);
/// Counts bank-wide, same-callback substitutions of attempted wet output with
/// the latency-matched dry path after sample, non-finite, or inter-sample fault.
uint64_t AMRFIRBankGetProtectionFallbackCount(const AMRFIRBank * _Nonnull bank);
void AMRFIRBankResetDiagnostics(AMRFIRBank * _Nonnull bank);

/// Deterministic interleaved helper used by unit tests and offline validation.
/// Gains are a dense [outputChannelCount][inputChannelCount] array.
void AMRMatrixProcessInterleaved(const float * _Nonnull input,
                                 float * _Nonnull output,
                                 uint32_t frameCount,
                                 uint32_t inputChannelCount,
                                 uint32_t outputChannelCount,
                                 const float * _Nonnull gains);

#ifdef __cplusplus
}
#endif

#endif /* AudioMatrixDSP_h */
