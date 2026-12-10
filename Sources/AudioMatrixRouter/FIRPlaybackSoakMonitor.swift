import AudioMatrixCore
import Combine
import Foundation

@MainActor
final class FIRPlaybackSoakMonitor: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var progress = 0.0
    @Published private(set) var message = L("100% wet 後可開始真實播放 soak validation。", "Ready to start live playback soak validation once at 100% wet.")
    @Published private(set) var evidence: FIRPlaybackSoakEvidence?
    @Published private(set) var evidenceURL: URL?

    private var cancellationRequested = false
    private var runTask: Task<Void, Never>?
    private var languageCancellable: AnyCancellable?

    init() {
        languageCancellable = NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.refreshLanguageState() }
                } else {
                    Task { @MainActor [weak self] in self?.refreshLanguageState() }
                }
            }
    }

    private func refreshLanguageState() {
        objectWillChange.send()
        guard !isRunning else { return }
        if message == L("100% wet 後可開始真實播放 soak validation。", "Ready to start live playback soak validation once at 100% wet.", language: .zhHant)
            || message == L("100% wet 後可開始真實播放 soak validation。", "Ready to start live playback soak validation once at 100% wet.", language: .enUS)
        {
            message = L("100% wet 後可開始真實播放 soak validation。", "Ready to start live playback soak validation once at 100% wet.")
        }
    }

    func start(
        controller: AudioRouterController,
        requestedSeconds: Int,
        appVersion: String,
        appBuild: String
    ) {
        let startingHotSwap = controller.playbackFIRHotSwapDiagnostics
        guard !isRunning,
              requestedSeconds > 0,
              controller.state.isRunning,
              let deployment = controller.stagedFIRPlaybackDeployment,
              let startingOutput = controller.outputDiagnostics else {
            message = L("無法開始：缺少運行中的 output diagnostics 或 staged deployment。", "Unable to start: missing active output diagnostics or staged deployment.")
            return
        }
        let startingFIR = controller.playbackFIRDiagnostics
        guard startingFIR.installed,
              startingFIR.currentWetMix >= 0.999,
              startingFIR.targetWetMix >= 0.999,
              startingHotSwap.state == .stable else {
            message = L("必須先 Engage 至 100% wet，且 FIR hot-swap 已完成。", "Engage to 100% wet first and wait for FIR hot-swap to complete.")
            return
        }
        let correctionLaneCount = deployment.lanes.filter {
            $0.lane.mode == .correction
        }.count
        guard correctionLaneCount > 0 else {
            message = L("目前是全 delta bank；至少需要一條 correction lane 才能執行 exit-gate soak。", "Current bank is all-delta; at least one correction lane is required for exit-gate soak.")
            return
        }
        let duration = Double(requestedSeconds)
        let startedAt = Date()
        isRunning = true
        cancellationRequested = false
        progress = 0
        evidence = nil
        evidenceURL = nil
        message = L("維持正常播放；soft overrun 會完整記錄、不再提前停止。", "Keep playing normally; soft overruns are fully recorded without stopping early.")

        runTask = Task { [weak self, weak controller] in
            guard let self, let controller else { return }
            var lastOutput = startingOutput
            var lastFIR = startingFIR
            var lastHotSwap = startingHotSwap
            var utilizationSamples: [Double] = []
            var callbackIntervalJitterSamples: [Double] = []
            var stageTimingSamples: [FIRPlaybackStageTimingSample] = []
            var remainedInstalledAndWet = true
            var failureReason: String?
            while Date().timeIntervalSince(startedAt) < duration {
                if cancellationRequested || Task.isCancelled {
                    remainedInstalledAndWet = false
                    failureReason = L("使用者取消 soak validation。", "Soak validation canceled by user.")
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
                guard controller.state.isRunning,
                      let output = controller.outputDiagnostics else {
                    remainedInstalledAndWet = false
                    failureReason = L("Router 或 primary output 在 soak 期間停止。", "Router or primary output stopped during soak.")
                    break
                }
                let fir = controller.playbackFIRDiagnostics
                let hotSwap = controller.playbackFIRHotSwapDiagnostics
                lastOutput = output
                lastFIR = fir
                lastHotSwap = hotSwap
                utilizationSamples.append(output.lastDeadlineUtilizationPercent)
                callbackIntervalJitterSamples.append(
                    Double(output.lastCallbackIntervalDeviationNanoseconds))
                stageTimingSamples.append(.init(
                    inputNanoseconds: Double(output.lastInputStageNanoseconds),
                    matrixNanoseconds: Double(output.lastMatrixStageNanoseconds),
                    firNanoseconds: Double(output.lastFIRStageNanoseconds),
                    primaryCopyNanoseconds: Double(output.lastPrimaryCopyStageNanoseconds),
                    shadowNanoseconds: Double(output.lastShadowStageNanoseconds),
                    secondaryNanoseconds: Double(output.lastSecondaryStageNanoseconds)
                ))
                let countersMonotonic = output.callbackCount >= startingOutput.callbackCount
                    && output.renderedFrameCount >= startingOutput.renderedFrameCount
                let wet = fir.installed
                    && fir.currentWetMix >= 0.999
                    && fir.targetWetMix >= 0.999
                let bankStable = hotSwap.state == .stable
                    && hotSwap.generation == startingHotSwap.generation
                if !countersMonotonic || !wet || !bankStable {
                    remainedInstalledAndWet = false
                    if !countersMonotonic {
                        failureReason = L("IOProc counters 在期間重置，表示 audio graph 已被替換。", "IOProc counters reset during soak, indicating the audio graph was replaced.")
                    } else if !bankStable {
                        failureReason = L("Soak 期間 FIR bank 發生 hot-swap／rollback／取消。", "FIR bank experienced a hot-swap, rollback, or cancellation during soak.")
                    } else {
                        failureReason = L("FIR boundary 被移除、ramp 尚未維持 100%，或已退回 dry。", "FIR boundary was removed, ramp did not stay at 100%, or playback fell back to dry.")
                    }
                    break
                }
                if fir.automaticDryFallbackCount > startingFIR.automaticDryFallbackCount
                    || fir.overloadSampleCount > startingFIR.overloadSampleCount
                    || fir.nonFiniteSampleCount > startingFIR.nonFiniteSampleCount {
                    remainedInstalledAndWet = false
                    failureReason = L("偵測到 auto-dry、sample overload 或 non-finite output。", "Detected auto-dry fallback, sample overload, or non-finite output.")
                    break
                }
                let softMisses = output.deadlineMissCount >= startingOutput.deadlineMissCount
                    ? output.deadlineMissCount - startingOutput.deadlineMissCount : 0
                let hardOverloads = output.processorOverloadCount
                    >= startingOutput.processorOverloadCount
                    ? output.processorOverloadCount - startingOutput.processorOverloadCount : 0
                if softMisses > 0 || hardOverloads > 0 {
                    message = L("監看中：soft \(softMisses) · Core Audio hard \(hardOverloads)；繼續收集完整時段。", "Monitoring: soft \(softMisses) · Core Audio hard \(hardOverloads); continuing full-window collection.")
                }
                progress = min(1, Date().timeIntervalSince(startedAt) / duration)
            }
            let elapsed = Date().timeIntervalSince(startedAt)
            let missEvents = controller.outputDeadlineMissEvents
                .filter {
                    $0.callbackIndex > startingOutput.callbackCount
                        && $0.callbackIndex <= lastOutput.callbackCount
                }
                .map {
                    FIRPlaybackDeadlineMissEvent(
                        sequence: $0.sequence,
                        callbackIndex: $0.callbackIndex,
                        callbackOffsetFromSoakStart:
                            $0.callbackIndex - startingOutput.callbackCount,
                        callbackStartHostTime: $0.callbackStartHostTime,
                        callbackNanoseconds: $0.callbackNanoseconds,
                        deadlineNanoseconds: $0.deadlineNanoseconds,
                        utilizationPercent: $0.utilizationPercent,
                        inputStageNanoseconds: $0.inputStageNanoseconds,
                        matrixStageNanoseconds: $0.matrixStageNanoseconds,
                        firStageNanoseconds: $0.firStageNanoseconds,
                        primaryCopyStageNanoseconds: $0.primaryCopyStageNanoseconds,
                        shadowStageNanoseconds: $0.shadowStageNanoseconds,
                        secondaryStageNanoseconds: $0.secondaryStageNanoseconds
                    )
                }
            let input = FIRPlaybackSoakEvaluationInput(
                deploymentID: deployment.id,
                admissionEvidenceChecksum: deployment.evidenceChecksum,
                sampleRate: deployment.sampleRate,
                bufferFrames: deployment.bufferFrames,
                outputDeviceUIDs: deployment.outputDeviceUIDs,
                laneCount: deployment.lanes.count,
                correctionLaneCount: correctionLaneCount,
                requestedDurationSeconds: duration,
                observedDurationSeconds: elapsed,
                startingOutput: startingOutput,
                endingOutput: lastOutput,
                startingFIR: startingFIR,
                endingFIR: lastFIR,
                polledDeadlineUtilizationPercent: utilizationSamples,
                remainedInstalledAndWet: remainedInstalledAndWet,
                polledCallbackIntervalDeviationNanoseconds:
                    callbackIntervalJitterSamples,
                deadlineMissEvents: missEvents,
                polledStageTimingSamples: stageTimingSamples,
                startingHotSwap: startingHotSwap,
                endingHotSwap: lastHotSwap,
                failureReason: failureReason
            )
            do {
                let saved = try FIRPlaybackSoakEvidenceStore().makeAndSave(
                    input: input,
                    appVersion: appVersion,
                    appBuild: appBuild
                )
                evidence = saved.evidence
                evidenceURL = saved.fileURL
                message = saved.evidence.admitted
                    ? L("真實播放 soak PASS；已保存 checksummed evidence。", "Live playback soak PASS; checksummed evidence saved.")
                    : L("真實播放 soak FAIL；證據仍已保存供追查。", "Live playback soak FAIL; evidence saved for investigation.")
            } catch {
                message = L("Soak 結束，但 evidence 寫入失敗：\(error.localizedDescription)", "Soak finished, but failed to write evidence: \(error.localizedDescription)")
            }
            progress = min(1, elapsed / duration)
            isRunning = false
            cancellationRequested = false
            runTask = nil
        }
    }

    func cancel() {
        guard isRunning else { return }
        cancellationRequested = true
    }
}
