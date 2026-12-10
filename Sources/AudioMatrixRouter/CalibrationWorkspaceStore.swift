import AppKit
import AudioMatrixCore
import Combine
import Foundation
import UniformTypeIdentifiers

extension CalibrationWorkspaceStore {
    func startCommonTiming(router: RouterStore, targets: [LevelCalibrationTarget],
                           referenceID: String, crossoverHz: Double,
                           delaySeconds: Int, levelDBFS: Double, verifyApplied: Bool = false,
                           maximumAttemptsPerChannel: Int = 4, resumeExisting: Bool = false,
                           retakeChannelID: String? = nil,
                           requestedChannelIDs: Set<String>? = nil, isolatedTimingInAutomaticRun: Bool = false) {
        // The temporary graph injects direct sweeps with Bass bypassed. The
        // automatic owner verifies actual main/sub/sum separately afterwards.
        guard !router.bassManagementSettings.requiresPlaybackStage || (automatic.running && isolatedTimingInAutomaticRun) else {
            commonTimingStatus = L("請先停用 Bass Management 並取消比較預留，再量單顆 Timing；此流程尚未驗證實際低頻合流。", "Disable Bass Management and comparison headroom before measuring individual Timing; this flow does not verify actual low-frequency summing."); return
        }
        guard !isAnyCalibrationActive, !isSweepCalibrationBusy, !commonTimingBusy,
              rawESSReanalysisRunning.isEmpty, rawESSRepeatabilityRunning.isEmpty else { return }
        guard let reference = targets.first(where: { $0.channelID == referenceID }),
              !reference.role.isLowFrequency, targets.count >= 2,
              Set(targets.map(\.channelID)).count == targets.count,
              crossoverHz.isFinite, (30...200).contains(crossoverHz), levelDBFS.isFinite,
              targets.allSatisfy({ batchTargetMatchesRouting($0, router: router) }),
              let microphoneUID = activeProfile.measurementInputDeviceUID,
              let positionID = activeProfile.measurementPositionID,
              let assetID = activeMicrophoneCalibrationAsset()?.id,
              activeProfile.playbackDSPEnabled == true,
              router.controller.state.isRunning,
              router.commonTimingPlaybackStable,
              !router.commonTimingBankSignature.contains("transition") else {
            commonTimingStatus = L("請先啟動 Router 並開啟下方『套用此 Profile』，選全頻參考與至少兩個已 routing 輸出，完成麥克風／MLP 設定。", "Start Router and enable \"Apply This Profile\" below, select a full-range reference and at least two routed outputs, and complete microphone / MLP setup.")
            return
        }
        let curve: MicrophoneCalibrationCurve
        do { curve = try activeMicrophoneCalibrationCurve() }
        catch { commonTimingStatus = error.localizedDescription; return }
        let snapshot = activeProfile
        if verifyApplied {
            guard snapshot.commonTimingPlan?.appliedAt != nil, commonTimingPlanIsCurrent(router: router),
                  snapshot.commonTimingPlan?.referenceChannelID == referenceID,
                  Set(snapshot.commonTimingPlan?.adjustments.map(\.id) ?? []) == Set(targets.map(\.channelID)) else {
                commonTimingStatus = L("After 必須使用已套用方案的相同參考／聲道與播放條件。", "After verification must use the same reference, channels, and playback conditions as the applied plan.")
                return
            }
        }
        let bankSignature = router.commonTimingBankSignature
        let masterDB = router.masterAttenuationDB
        let verificationID = router.commonTimingVerificationFilterID
        let outputUIDs = router.configuration.selectedOutputDeviceUIDs
        let sampleRate = router.configuration.sampleRate
        let bufferFrames = router.configuration.bufferFrameSize
        let context = CommonTimingCaptureContext(profileID: snapshot.id, positionID: positionID,
            microphoneUID: microphoneUID, microphoneAssetID: assetID,
            orientation: snapshot.microphoneOrientation, sampleRate: sampleRate,
            bankSignature: bankSignature, referenceChannelID: referenceID,
            channels: snapshot.channels, targets: targets, crossoverHz: crossoverHz,
            levelDBFS: min(-18, max(-50, levelDBFS)),
            verificationPlanID: verifyApplied ? snapshot.commonTimingPlan?.id : nil)
        var initialBatch = CommonTimingCaptureBatch(context: context)
        if resumeExisting {
            guard commonTimingBatchIsCurrent(router: router),
                  let previous = snapshot.commonTimingCaptureBatch, previous.context == context else {
                commonTimingStatus = L("補測條件已改變；保留歷史 Raw，但不能混用。請開始新一輪。", "Retake conditions changed; historical raw captures are preserved but cannot be mixed. Start a new round.")
                return
            }
            initialBatch = previous
        }
        let roundTargets: [LevelCalibrationTarget]
        if let requestedChannelIDs {
            var requested = requestedChannelIDs
            if CommonTimingAlignment.pairProblem(target: reference, pair: initialBatch.pair(for: reference)) != nil {
                requested.insert(referenceID)
            }
            roundTargets = targets.filter { requested.contains($0.channelID) }
            for target in roundTargets { initialBatch.clearPair(channelID: target.channelID) }
        } else if let retakeChannelID {
            guard resumeExisting, let target = targets.first(where: { $0.channelID == retakeChannelID }) else { return }
            initialBatch.clearPair(channelID: retakeChannelID)
            roundTargets = [target]
        } else {
            roundTargets = initialBatch.pendingTargets
        }
        guard !roundTargets.isEmpty else {
            commonTimingStatus = L("本批聲道配對已完整；可查看方案，或按單聲道補測重新取得該顆兩次錄音。", "All channel pairs in this batch are complete; review the plan or retake a single channel to re-capture its two takes.")
            return
        }
        let maximumAttempts = CommonTimingCaptureBatch.normalizedAttemptLimit(maximumAttemptsPerChannel)
        let affectedIDs = Set(roundTargets.map(\.channelID))
        guard runCoordinator.begin(.commonTiming) else { return }
        let runID = runCoordinator.runID
        commonTimingBusy = true
        updateActiveProfile {
            $0.commonTimingCaptureBatch = initialBatch
            if verifyApplied {
                if resumeExisting {
                    $0.commonTimingPlan?.afterResults?.removeAll { affectedIDs.contains($0.id) }
                    $0.commonTimingPlan?.afterTakes?.removeAll { affectedIDs.contains($0.channelID) }
                } else {
                    $0.commonTimingPlan?.afterResults = nil
                    $0.commonTimingPlan?.afterTakes = nil
                }
                $0.commonTimingPlan?.afterMeasuredAt = nil
            } else { $0.commonTimingPlan = nil }
        }
        commonTimingTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                self.commonTimingBusy = false
                self.commonTimingTask = nil
            }
            var batch = initialBatch
            var activeStep = L("共同參考開始前", "Before common-reference start")
            var activeAttemptID: UUID?
            @MainActor func validate() throws {
                guard self.activeProfile.id == snapshot.id,
                      self.activeProfile.channels == snapshot.channels,
                      self.activeProfile.playbackDSPEnabled == true,
                      self.activeProfile.measurementPositionID == positionID,
                      self.activeProfile.measurementInputDeviceUID == microphoneUID,
                      self.activeMicrophoneCalibrationAsset()?.id == assetID,
                      self.activeProfile.microphoneOrientation == snapshot.microphoneOrientation,
                      router.configuration.selectedOutputDeviceUIDs == outputUIDs,
                      router.configuration.sampleRate == sampleRate,
                      router.configuration.bufferFrameSize == bufferFrames,
                      router.masterAttenuationDB == masterDB,
                      targets.allSatisfy({ self.batchTargetMatchesRouting($0, router: router) }) else {
                    throw NSError(domain: "CommonTiming", code: 2,
                        userInfo: [NSLocalizedDescriptionKey: L("聲道／位置／麥克風／播放條件已改變；已停止，不套用。", "Channel, position, microphone, or playback conditions changed; stopped without applying.")])
                }
            }
            do {
                try self.saveNow()
                if delaySeconds > 0 {
                    for remaining in stride(from: min(120, delaySeconds), through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.commonTimingStatus = L("共同參考量測：\(remaining) 秒後開始（發聲）", "Common-reference measurement: starting in \(remaining) s (audible)")
                        try await Self.pause(seconds: 1)
                    }
                }
                try validate()
                guard router.commonTimingBankSignature == bankSignature else {
                    throw NSError(domain: "CommonTiming", code: 3,
                        userInfo: [NSLocalizedDescriptionKey: L("倒數期間 FIR bank／A/B 改變；請重新開始。", "FIR bank / A-B changed during countdown; please restart.")])
                }
                try router.beginCalibrationAudio(measurementInputUID: microphoneUID,
                    verificationFilterID: verificationID, preserveCurrentOutputTrim: true)
                router.setCommonTimingMeasurementCorrections(targets: targets,
                    channels: snapshot.channels, after: verifyApplied)
                try await Self.pause(seconds: 0.5)
                let orderedTargets = roundTargets.filter { $0.channelID == referenceID }
                    + roundTargets.filter { $0.channelID != referenceID && !$0.role.isLowFrequency }
                    + roundTargets.filter { $0.role.isLowFrequency }
                captureOutputs: for target in orderedTargets {
                    if target.role.isLowFrequency,
                       let problem = CommonTimingAlignment.pairProblem(target: reference, pair: batch.pair(for: reference)) {
                        batch.rejectPreflight(channelID: target.channelID, reason: L("主聲道參考尚未合格；低頻保持靜音：\(problem)", "Main-channel reference has not passed yet; low-frequency kept silent: \(problem)"))
                        self.storeCommonTimingBatch(batch); try self.saveNow()
                        break captureOutputs
                    }
                    let band = target.role.measurementSweepBand(sampleRate: sampleRate)
                    let configuration = SweepMeasurementConfiguration(sampleRate: sampleRate,
                        durationSeconds: 4, startFrequencyHz: band.startFrequencyHz,
                        endFrequencyHz: band.endFrequencyHz, levelDBFS: context.levelDBFS,
                        preRollSeconds: 2, tailSeconds: 1.5)
                    let program = try ESSClockSyncPilot.makeProgram(sweep: configuration.excitation(),
                        sampleRate: sampleRate, pilotBand: .fullRange,
                        guardDurationSeconds: 0.5, pilotLevelDBFS: min(-24, context.levelDBFS))
                    if target.role.isLowFrequency {
                        self.commonTimingStatus = L("\(target.displayName)：主聲道 pilot 預檢，低頻 ESS 尚未播放。", "\(target.displayName): main-channel pilot preflight; low-frequency ESS not played yet.")
                        activeStep = L("\(target.displayName) 主聲道預檢", "\(target.displayName) main-channel preflight")
                        do {
                            try await self.preflightAcousticReference(router: router, target: target,
                                reference: reference, configuration: configuration, program: program)
                        } catch let issue as CommonTimingAnalysisFailure where issue.retryable {
                            batch.rejectPreflight(channelID: target.channelID, reason: issue.localizedDescription)
                            self.storeCommonTimingBatch(batch); try self.saveNow()
                            break captureOutputs
                        }
                        try validate()
                    }
                    for roundAttempt in 1...maximumAttempts {
                        if CommonTimingAlignment.pairProblem(target: target, pair: batch.pair(for: target)) == nil { break }
                        try Task.checkCancellation()
                        try validate()
                        let number = (batch.attemptCounts[target.channelID] ?? 0) + 1
                        activeStep = L("\(target.displayName) · 累計第 \(number) 次", "\(target.displayName) · Take #\(number)")
                        self.commonTimingStatus = L("\(verifyApplied ? "After" : "Before") · \(activeStep) · 本輪 \(roundAttempt) / \(maximumAttempts)；參考 \(reference.displayName)", "\(verifyApplied ? "After" : "Before") · \(activeStep) · Round \(roundAttempt) / \(maximumAttempts); ref \(reference.displayName)")
                        var attempt = CommonTimingCaptureAttempt(channelID: target.channelID, number: number,
                            preRollFrames: configuration.preRollFrames, program: program, rawAssetIDs: [])
                        attempt.detail = L("準備錄音；尚未完成 Raw 保存。", "Preparing recording; raw capture not saved yet.")
                        activeAttemptID = attempt.id
                        batch.record(attempt)
                        self.storeCommonTimingBatch(batch)
                        try self.saveNow()
                        try router.startCalibrationSweep(output: target.outputIndex, excitation: program.samples,
                            preRollFrames: configuration.preRollFrames, tailFrames: configuration.tailFrames,
                            referenceOutput: reference.outputIndex, targetRange: program.sweepRange)
                        let deadline = Date().addingTimeInterval(15)
                        while !router.calibrationSweepIsComplete {
                            try Task.checkCancellation()
                            guard router.calibrationAudioActive, Date() < deadline else {
                                throw NSError(domain: "CommonTiming", code: 4,
                                    userInfo: [NSLocalizedDescriptionKey: L("共同參考錄音停止／逾時。", "Common-reference recording stopped or timed out.")])
                            }
                            try await Self.pause(seconds: 0.05)
                        }
                        let capture = router.copyCalibrationSweepCapture()
                        let stem = "CommonTiming-\(UUID().uuidString)"
                        let inputs = try self.persistence.writeCommonTimingInputs(excitation: program.samples,
                            capture: capture, sampleRate: sampleRate, displayStem: stem, endpointID: target.channelID)
                        attempt.rawAssetIDs = inputs.map(\.id)
                        attempt.detail = L("Raw 已保存；等待分析。", "Raw capture saved; waiting for analysis.")
                        batch.record(attempt)
                        self.storeCommonTimingBatch(batch, additionalAssets: inputs)
                        try self.saveNow()
                        do {
                            guard router.commonTimingPlaybackStable else {
                                throw CommonTimingAnalysisFailure(L("FIR fallback／overload／非有限值或未穩定；停止量測。", "FIR fallback, overload, non-finite value, or instability detected; measurement stopped."), retryable: false)
                            }
                            let analyzed = try await Task.detached(priority: .userInitiated) {
                                try CommonTimingAlignment.analyze(target: target, program: program, capture: capture,
                                    configuration: configuration, microphoneCalibration: curve.points)
                            }.value
                            try Task.checkCancellation()
                            try validate()
                            let impulse = try self.persistence.writeCommonTimingImpulse(analyzed.impulse,
                                sampleRate: analyzed.impulseSampleRate, displayStem: stem, endpointID: target.channelID)
                            var take = analyzed.take
                            take.rawAssetIDs = (inputs + impulse).map(\.id)
                            take.analysisSweepStartFrame = program.sweepRange.lowerBound
                            take.analysisSweepFrameCount = program.sweepRange.count
                            take.preRollFrames = configuration.preRollFrames
                            take.leadingPilotFrameCount = program.pilot.count
                            take.trailingPilotStartFrame = program.trailingPilotRange.lowerBound
                            batch.accept(take)
                            attempt.rawAssetIDs = take.rawAssetIDs
                            attempt.singleTakePassed = true
                            attempt.metrics = ["snrDB": take.signalToNoiseDB, "residualDriftPPM": take.driftPPM,
                                               "confidence": take.confidence, "relativeArrivalMS": take.relativeArrivalMS]
                            attempt.detail = String(format: L("單次合格：SNR %.2f / 20 dB；殘差 %+.2f / ±20 ppm；信心 %.1f%%；到達 %+.3f ms。", "Take passed: SNR %.2f / 20 dB; residual %+.2f / ±20 ppm; confidence %.1f%%; arrival %+.3f ms."),
                                take.signalToNoiseDB, take.driftPPM, take.confidence * 100, take.relativeArrivalMS)
                            if let evidence = take.arrivalEvidence {
                                attempt.metrics["peakToNoiseDB"] = evidence.peakToNoiseDB
                                attempt.metrics["arrivalLocatorVersion"] = Double(evidence.version)
                                attempt.detail += String(format: L(" %@ %.0f–%.0f Hz，峰值／噪音 %.1f dB。", " %@ %.0f–%.0f Hz, peak/noise %.1f dB."),
                                    target.role.isLowFrequency
                                        ? L("低頻包絡錨點（非寬頻飛行時間）", "Low-frequency envelope anchor (not broadband time-of-flight)")
                                        : L("頻帶限制＋噪音底起點", "Band-limited + noise-floor onset"),
                                    evidence.bandStartHz, evidence.bandEndHz, evidence.peakToNoiseDB)
                            }
                            if let problem = CommonTimingAlignment.pairProblem(target: target, pair: batch.pair(for: target)) {
                                attempt.detail += " " + problem
                            } else { attempt.detail += L(" 兩次配對一致（不代表 After 已校準）。", " Two-take pair matched (does not imply After calibration passed).") }
                            batch.record(attempt)
                            self.storeCommonTimingBatch(batch, additionalAssets: impulse)
                            try self.saveNow()
                            if target.role.isLowFrequency, batch.pair(for: target).count >= 2,
                               CommonTimingAlignment.pairProblem(target: target, pair: batch.pair(for: target)) != nil {
                                break captureOutputs
                            }
                        } catch {
                            attempt.detail = error is CancellationError ? L("已取消；輸入 Raw 已保留，未採纳。", "Cancelled; input raw capture preserved and not used.") : error.localizedDescription
                            attempt.metrics = (error as? CommonTimingAnalysisFailure)?.metrics ?? [:]
                            batch.record(attempt)
                            self.storeCommonTimingBatch(batch)
                            try self.saveNow()
                            if error is CancellationError { throw error }
                            // A low-frequency quality failure requires explicit user action.
                            // Never replay a noisy LFE automatically, even with retry budget left.
                            guard (error as? CommonTimingAnalysisFailure)?.retryable == true else { throw error }
                            if target.role.isLowFrequency { break captureOutputs }
                            self.commonTimingStatus = L("\(activeStep) 未通過：\(attempt.detail) 保留 Raw；本輪剩 \(maximumAttempts - roundAttempt) 次。", "\(activeStep) failed: \(attempt.detail) Raw capture preserved; \(maximumAttempts - roundAttempt) attempt(s) left this round.")
                        }
                        try await Self.pause(seconds: 1)
                    }
                }
                try validate()
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                try await Self.pause(seconds: 0.3)
                try validate()
                guard router.commonTimingBankSignature == bankSignature else {
                    throw NSError(domain: "CommonTiming", code: 5,
                        userInfo: [NSLocalizedDescriptionKey: L("恢復後 FIR／A/B 路徑不同，未建立可套用方案。", "Restored FIR / A-B path differed; no applicable plan created.")])
                }
                let takes = batch.takes
                if verifyApplied, let plan = snapshot.commonTimingPlan {
                    let report = self.storeCommonTimingAfter(plan: plan, batch: batch)
                    try self.saveNow()
                    let passedCount = report.filter { $0.outcome == .passed }.count
                    let failedCount = report.filter { $0.outcome == .failed }.count
                    let notEvaluatedCount = report.filter { $0.outcome == .notEvaluated }.count
                    let pairedCount = targets.count - batch.pendingTargets.count
                    self.commonTimingStatus = L("After 已出報告：\(passedCount) 通過、\(failedCount) 未通過、\(notEvaluatedCount) 無法判定；配對 \(pairedCount) / \(targets.count)。詳見逐聲道報告；不修改播放補償。", "After report ready: \(passedCount) passed, \(failedCount) failed, \(notEvaluatedCount) indeterminate; paired \(pairedCount) / \(targets.count). See per-channel report; playback compensation unchanged.")
                    return
                }
                guard batch.pendingTargets.isEmpty else {
                    let pairedCount = targets.count - batch.pendingTargets.count
                    let pendingListZH = batch.pendingTargets.map(\.displayName).joined(separator: "、")
                    let pendingListEN = batch.pendingTargets.map(\.displayName).joined(separator: ", ")
                    self.commonTimingStatus = L("本輪完成：\(pairedCount) / \(targets.count) 聲道配對合格；待補 \(pendingListZH)。成功／失敗 Raw 均保留；尚無完整可套用方案。", "Round complete: \(pairedCount) / \(targets.count) channel pairs passed; pending \(pendingListEN). Both passed and failed raw captures are preserved; no complete plan ready yet.")
                    return
                }
                let adjustments = try CommonTimingAlignment.adjustments(targets: targets, takes: takes,
                    referenceChannelID: referenceID, crossoverHz: crossoverHz, sampleRate: sampleRate)
                var plan = CommonTimingPlan(id: UUID(), createdAt: Date(), profileID: snapshot.id,
                    positionID: positionID, microphoneUID: microphoneUID, microphoneAssetID: assetID,
                    orientation: snapshot.microphoneOrientation, sampleRate: sampleRate,
                    bankSignature: bankSignature, referenceChannelID: referenceID,
                    originalChannels: snapshot.channels, takes: takes, adjustments: adjustments, appliedAt: nil)
                plan.sweepTargets = targets
                self.updateActiveProfile { $0.commonTimingPlan = plan }
                try self.saveNow()
                self.commonTimingStatus = L("共同參考方案已產生；尚未套用，也尚未通過 After 聲學驗證。", "Common-reference plan generated; not applied yet and not verified by an After acoustic measurement.")
            } catch is CancellationError {
                if let i = batch.attempts.firstIndex(where: { $0.id == activeAttemptID && !$0.singleTakePassed }) {
                    batch.attempts[i].detail = L("已取消；已寫入的 Raw 保留，未採納此錄音。", "Cancelled; written raw capture preserved and this take was not used.")
                }
                self.storeCommonTimingBatch(batch)
                if verifyApplied, let plan = snapshot.commonTimingPlan {
                    _ = self.storeCommonTimingAfter(plan: plan, batch: batch,
                        invalidationReason: L("本輪已取消；保留錄音與逐聲道報告，不認證未完成量測。", "Round cancelled; recordings and per-channel report preserved, incomplete measurement not certified."))
                }
                try? self.saveNow()
                self.commonTimingStatus = L("已停止共同參考量測；\(verifyApplied ? "After 中止報告已保留；" : "")播放補償保持原值。", "Stopped common-reference measurement; \(verifyApplied ? "aborted After report preserved; " : "")playback compensation unchanged.")
            } catch {
                batch.blockingReason = L("\(activeStep)：\(error.localizedDescription)", "\(activeStep): \(error.localizedDescription)")
                if let i = batch.attempts.firstIndex(where: { $0.id == activeAttemptID && !$0.singleTakePassed }) {
                    let currentDetail = batch.attempts[i].detail
                    if currentDetail.hasPrefix(L("準備錄音", "Preparing recording", language: .zhHant))
                        || currentDetail.hasPrefix(L("準備錄音", "Preparing recording", language: .enUS))
                        || currentDetail.hasPrefix(L("Raw 已保存", "Raw capture saved", language: .zhHant))
                        || currentDetail.hasPrefix(L("Raw 已保存", "Raw capture saved", language: .enUS)) {
                        batch.attempts[i].detail = error.localizedDescription
                    }
                }
                self.storeCommonTimingBatch(batch)
                self.mutateWorkspace { workspace in
                    guard let i = workspace.profiles.firstIndex(where: { $0.id == snapshot.id }) else { return }
                    if !verifyApplied { workspace.profiles[i].commonTimingPlan = nil }
                }
                if verifyApplied, let plan = snapshot.commonTimingPlan {
                    _ = self.storeCommonTimingAfter(plan: plan, batch: batch,
                        invalidationReason: batch.blockingReason)
                }
                try? self.saveNow()
                self.commonTimingStatus = L("Timing 未完成（\(activeStep)）：\(error.localizedDescription)；\(verifyApplied ? "After 中止報告已保留；" : "")已保存的資料保留，不套用 Timing。", "Timing incomplete (\(activeStep)): \(error.localizedDescription); \(verifyApplied ? "aborted After report preserved; " : "")saved data preserved, Timing not applied.")
            }
        }
    }

    private func storeCommonTimingAfter(plan: CommonTimingPlan, batch: CommonTimingCaptureBatch,
                                       invalidationReason: String? = nil) -> [CommonTimingAfterResult] {
        let report = CommonTimingAlignment.reportAfter(plan: plan, batch: batch,
            invalidationReason: invalidationReason)
        mutateWorkspace { workspace in
            guard let i = workspace.profiles.firstIndex(where: { $0.id == plan.profileID }),
                  workspace.profiles[i].commonTimingPlan?.id == plan.id else { return }
            workspace.profiles[i].commonTimingPlan?.afterTakes = batch.takes
            workspace.profiles[i].commonTimingPlan?.afterResults = report
            workspace.profiles[i].commonTimingPlan?.afterMeasuredAt = Date()
        }
        return report
    }

    private func storeCommonTimingBatch(_ batch: CommonTimingCaptureBatch,
                                        additionalAssets: [CalibrationAsset] = []) {
        mutateWorkspace { workspace in
            guard let i = workspace.profiles.firstIndex(where: { $0.id == batch.context.profileID }) else { return }
            workspace.profiles[i].commonTimingCaptureBatch = batch
            workspace.profiles[i].assets.append(contentsOf: additionalAssets)
            workspace.profiles[i].modifiedAt = Date()
        }
    }

    func commonTimingBatchIsCurrent(router: RouterStore) -> Bool {
        guard let batch = activeProfile.commonTimingCaptureBatch, batch.blockingReason == nil else { return false }
        let c = batch.context
        return c.profileID == activeProfile.id && c.positionID == activeProfile.measurementPositionID
            && c.microphoneUID == activeProfile.measurementInputDeviceUID
            && c.microphoneAssetID == activeMicrophoneCalibrationAsset()?.id
            && c.orientation == activeProfile.microphoneOrientation
            && c.sampleRate == router.configuration.sampleRate && c.bankSignature == router.commonTimingBankSignature
            && c.channels == activeProfile.channels && activeProfile.playbackDSPEnabled == true
            && c.targets.allSatisfy({ batchTargetMatchesRouting($0, router: router) })
            && (c.verificationPlanID == nil || (c.verificationPlanID == activeProfile.commonTimingPlan?.id
                && activeProfile.commonTimingPlan?.appliedAt != nil && commonTimingPlanIsCurrent(router: router)))
    }

    func resumeCommonTiming(router: RouterStore, maximumAttempts: Int, delaySeconds: Int,
                            channelID: String? = nil) {
        guard commonTimingBatchIsCurrent(router: router), let batch = activeProfile.commonTimingCaptureBatch else {
            commonTimingStatus = L("量測條件已改變／App 已重啟；不可混用舊批次，請開始新一輪。", "Measurement conditions changed or the app restarted; previous batch cannot be mixed—start a new round.")
            return
        }
        let c = batch.context
        startCommonTiming(router: router, targets: c.targets, referenceID: c.referenceChannelID,
            crossoverHz: c.crossoverHz, delaySeconds: delaySeconds, levelDBFS: c.levelDBFS,
            verifyApplied: c.verificationPlanID != nil, maximumAttemptsPerChannel: maximumAttempts,
            resumeExisting: true, retakeChannelID: channelID)
    }

    func cancelCommonTiming(router: RouterStore) {
        commonTimingTask?.cancel()
        runCoordinator.finish(router: router)
        commonTimingStatus = L("測試音已停止；等待分析結束。", "Test signal stopped; waiting for analysis to finish.")
    }

    func commonTimingPlanIsCurrent(router: RouterStore, requireCurrentAnalysis: Bool = true) -> Bool {
        guard let plan = activeProfile.commonTimingPlan else { return false }
        if requireCurrentAnalysis {
            guard let targets = plan.sweepTargets, plan.takes.count == targets.count * 2,
                  targets.allSatisfy({ target in
                      CommonTimingAlignment.pairProblem(target: target,
                          pair: plan.takes.filter { $0.channelID == target.channelID }) == nil
                  }) else { return false }
        }
        return plan.profileID == activeProfile.id && plan.positionID == activeProfile.measurementPositionID
            && plan.microphoneUID == activeProfile.measurementInputDeviceUID
            && plan.microphoneAssetID == activeMicrophoneCalibrationAsset()?.id
            && plan.orientation == activeProfile.microphoneOrientation
            && plan.sampleRate == router.configuration.sampleRate
            && plan.bankSignature == router.commonTimingBankSignature
            && activeProfile.playbackDSPEnabled == true
            && (plan.appliedChannels ?? plan.originalChannels) == activeProfile.channels
            && plan.sweepTargets?.allSatisfy({ batchTargetMatchesRouting($0, router: router) }) == true
    }

    func applyCommonTiming(router: RouterStore, polarity: Bool, phase: Bool) {
        guard !isAnyCalibrationActive, !commonTimingBusy, !isSweepCalibrationBusy,
              commonTimingPlanIsCurrent(router: router),
              let plan = activeProfile.commonTimingPlan, plan.appliedAt == nil,
              !phase || polarity else {
            commonTimingStatus = L("方案條件已變更／已套用，或 All-pass 未同時包含其 Polarity；請重新檢查。", "Plan conditions changed, plan was already applied, or All-pass was selected without its Polarity; please recheck.")
            return
        }
        updateActiveProfile { profile in
            for adjustment in plan.adjustments {
                guard let index = profile.channels.firstIndex(where: { $0.id == adjustment.id }) else { continue }
                profile.channels[index].delayMilliseconds = adjustment.delayMS
                if polarity, let inverted = adjustment.invertPolarity {
                    profile.channels[index].invertPolarity = inverted
                }
                if phase, let lag = adjustment.phaseLagDegrees {
                    profile.channels[index].phaseReferenceFrequencyHz = adjustment.phaseReferenceHz
                    profile.channels[index].phaseLagDegrees = lag
                    profile.channels[index].phaseAlignmentEnabled = lag >= 0.1
                }
            }
            profile.playbackDSPEnabled = true
            profile.commonTimingPlan?.appliedAt = Date()
            profile.commonTimingPlan?.appliedChannels = profile.channels
        }
        commonTimingStatus = L("已寫入 Delay 與勾選的可信 Polarity／交越 All-pass；Profile 已啟用。尚需實測驗證，不宣稱聲學 PASS。", "Wrote Delay and selected reliable Polarity / crossover All-pass; Profile enabled. Acoustic verification is still required; acoustic PASS is not claimed.")
    }

    func restoreBeforeCommonTiming(router: RouterStore) {
        guard !isAnyCalibrationActive, !isSweepCalibrationBusy, commonTimingPlanIsCurrent(router: router, requireCurrentAnalysis: false),
              let plan = activeProfile.commonTimingPlan, plan.appliedAt != nil else { return }
        updateActiveProfile { profile in
            for adjustment in plan.adjustments {
                guard let previous = plan.originalChannels.first(where: { $0.id == adjustment.id }),
                      let index = profile.channels.firstIndex(where: { $0.id == adjustment.id }) else { continue }
                profile.channels[index].delayMilliseconds = previous.delayMilliseconds
                profile.channels[index].invertPolarity = previous.invertPolarity
                profile.channels[index].phaseAlignmentEnabled = previous.phaseAlignmentEnabled
                profile.channels[index].phaseReferenceFrequencyHz = previous.phaseReferenceFrequencyHz
                profile.channels[index].phaseLagDegrees = previous.phaseLagDegrees
            }
            profile.commonTimingPlan?.appliedAt = nil
            profile.commonTimingPlan?.appliedChannels = nil
            profile.commonTimingPlan?.afterResults = nil
            profile.commonTimingPlan?.afterTakes = nil
            profile.commonTimingPlan?.afterMeasuredAt = nil
        }
        commonTimingStatus = L("已復原本方案套用前的 Timing；FIR、音量與其他聲道不變。", "Restored Timing prior to applying this plan; FIR, levels, and other channels are unchanged.")
    }
}

struct CalibrationEndpointCandidate: Hashable {
    var endpoint: CalibrationEndpointID
    var deviceName: String
    var channelName: String
    var isRouted: Bool
    var matrixOutputIndex: Int
}

private struct PreparedRawESSReanalysis: Sendable {
    var session: MeasurementProvenance
    var assets: [CalibrationAsset]
    var assetsDirectoryURL: URL
    var microphoneCalibration: [CalibrationFrequencyPoint]
    var lowFrequencyRole: Bool
}

private struct AppliedFIRMeasurementContext: Sendable {
    var filterID: FIRFilterID
    var coefficientChecksum: String
    var wetMix: Double
    var inputTrimDB: Double
    var sourceSessionID: MeasurementSessionID
}

enum LevelCalibrationPhase: Equatable {
    case idle
    case countdown(Int)
    case preparing
    case measuring(name: String, index: Int, total: Int, stage: String)
    case completed(Int)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .countdown, .preparing, .measuring: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return L("尚未開始", "Not started")
        case .countdown(let seconds): return L("\(seconds) 秒後開始，請離開量測區域", "Starting in \(seconds) s—step away from the measurement area")
        case .preparing: return L("正在建立獨立校準音訊路徑…", "Setting up isolated calibration audio path…")
        case .measuring(let name, let index, let total, let stage):
            return "\(index) / \(total) · \(name) · \(stage)"
        case .completed(let count): return L("完成 \(count) 個聲道的相對量測", "Completed relative measurement for \(count) channel(s)")
        case .cancelled: return L("已停止；測試音已關閉", "Stopped; test signal muted")
        case .failed(let message): return L("校準失敗：\(message)", "Calibration failed: \(message)")
        }
    }
}

enum LoudnessMasterMeasurementPhase: Equatable {
    case idle
    case countdown(Int)
    case preparing
    case measuring(index: Int, total: Int, masterDB: Double)
    case restoring
    case completed
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .countdown, .preparing, .measuring, .restoring: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return L("尚未開始", "Not started")
        case .countdown(let seconds): return L("\(seconds) 秒後開始；請離開量測區域", "Starting in \(seconds) s; step away from the measurement area")
        case .preparing: return L("正在建立保留 Router Master 的實測路徑…", "Setting up measurement path preserving Router Master…")
        case .measuring(let index, let total, let masterDB):
            return String(format: L("%d / %d · Router Master %+.1f dB · UMIK-1 取樣", "%d / %d · Router Master %+.1f dB · UMIK-1 sampling"), index, total, masterDB)
        case .restoring: return L("正在恢復原本 Router Master 與播放路徑…", "Restoring original Router Master and playback path…")
        case .completed: return L("量測完成；已恢復原本播放狀態", "Measurement complete; original playback state restored")
        case .cancelled: return L("已停止；測試音已關閉並恢復原本音量", "Stopped; test signal muted and original level restored")
        case .failed(let message): return L("量測失敗：\(message)", "Measurement failed: \(message)")
        }
    }
}

enum SweepCalibrationPhase: Equatable {
    case idle
    case countdown(Int)
    case preparing
    case measuring(name: String, index: Int, total: Int, stage: String)
    case completed(Int)
    case batchCompleted(passed: Int, total: Int)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .countdown, .preparing, .measuring: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return L("尚未開始", "Not started")
        case .countdown(let seconds): return L("\(seconds) 秒後開始，請離開量測區域", "Starting in \(seconds) s—step away from the measurement area")
        case .preparing: return L("正在建立掃頻與 UMIK-1 錄音路徑…", "Setting up sweep and UMIK-1 capture path…")
        case .measuring(let name, let index, let total, let stage):
            return "\(index) / \(total) · \(name) · \(stage)"
        case .completed(let count): return L("完成 \(count) 個聲道的 timing／phase／frequency response", "Completed timing / phase / frequency response for \(count) channel(s)")
        case .batchCompleted(let passed, let total):
            return L("Before 兩次量測完成：幅頻可用 \(passed) / \(total)；不代表跨喇叭 Timing 已對齊", "Before two-take capture complete: magnitude usable \(passed) / \(total); does not imply cross-speaker Timing is aligned")
        case .cancelled: return L("已停止；掃頻與錄音已關閉", "Stopped; sweep and recording stopped")
        case .failed(let message): return L("自動掃頻失敗：\(message)", "Auto sweep failed: \(message)")
        }
    }
}

enum LowFrequencyCalibrationPhase: Equatable {
    case idle
    case countdown(Int)
    case preparing
    case measuring(name: String, index: Int, total: Int, stage: String)
    case completed(count: Int, timingReference: String?)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .countdown, .preparing, .measuring: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return L("尚未開始", "Not started")
        case .countdown(let seconds): return L("\(seconds) 秒後開始，請離開量測區域", "Starting in \(seconds) s—step away from the measurement area")
        case .preparing: return L("正在建立 LFE／SUB 專用量測路徑…", "Setting up dedicated LFE / SUB measurement path…")
        case .measuring(let name, let index, let total, let stage):
            return "\(index) / \(total) · \(name) · \(stage)"
        case .completed(let count, let timingReference):
            if let timingReference {
                return L("完成 \(count) 個低頻輸出；Timing／Phase 已對齊 \(timingReference)", "Completed \(count) low-frequency output(s); Timing / Phase aligned to \(timingReference)")
            }
            return L("完成 \(count) 個低頻輸出的 Level／Response；缺少全頻參考，未套用 Timing／Phase", "Completed Level / Response for \(count) low-frequency output(s); no full-range reference, Timing / Phase not applied")
        case .cancelled: return L("已停止；低頻測試音與錄音已關閉", "Stopped; low-frequency test signal and recording stopped")
        case .failed(let message): return L("LFE／SUB 校準失敗：\(message)", "LFE / SUB calibration failed: \(message)")
        }
    }
}

enum FIRVerificationPhase: Equatable {
    case idle
    case countdown(Int)
    case preparing
    case measuring(String)
    case reanalyzing(MeasurementSessionID)
    case completed(MeasurementSessionID)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .countdown, .preparing, .measuring, .reanalyzing: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return L("尚未開始", "Not started")
        case .countdown(let seconds): return L("\(seconds) 秒後開始，請離開量測區域", "Starting in \(seconds) s—step away from the measurement area")
        case .preparing: return L("驗證 staged FIR、headroom 與 100% wet…", "Verifying staged FIR, headroom, and 100% wet…")
        case .measuring(let stage): return stage
        case .reanalyzing: return L("Raw assets 已保存，正在 deterministic reanalysis…", "Raw assets saved; running deterministic reanalysis…")
        case .completed: return L("After sweep 已完成；可查看 before／after 報告", "After sweep complete; review the before / after report")
        case .cancelled: return L("已停止；測試音與校準引擎已關閉", "Stopped; test signal and calibration engine stopped")
        case .failed(let message): return L("FIR verification 失敗：\(message)", "FIR verification failed: \(message)")
        }
    }
}

@MainActor
final class CalibrationWorkspaceStore: ObservableObject {
    @Published private(set) var workspace: CalibrationWorkspace
    @Published var lastError: String?
    @Published var rewConnectionStatus = L("尚未檢查", "Not checked")
    private(set) var lastLevelCalibrationReadingDBFS: Double?
    @Published private(set) var levelCalibrationPhase: LevelCalibrationPhase = .idle
    @Published private(set) var levelCalibrationProgress = 0.0
    @Published private(set) var sweepCalibrationPhase: SweepCalibrationPhase = .idle
    @Published private(set) var sweepCalibrationProgress = 0.0
    @Published private(set) var sweepBatchResults: [String: SweepBatchOutputResult] = [:]
    @Published private(set) var commonTimingStatus = L("尚未量測共同參考 Timing", "Common-reference Timing not measured yet")
    @Published private(set) var commonTimingBusy = false
    private var commonTimingTask: Task<Void, Never>?
    @Published private(set) var lowFrequencyCalibrationPhase: LowFrequencyCalibrationPhase = .idle
    @Published private(set) var lowFrequencyCalibrationProgress = 0.0
    @Published private(set) var loudnessMeasurementPhase: LoudnessMasterMeasurementPhase = .idle
    @Published private(set) var loudnessMeasurementProgress = 0.0
    @Published private(set) var loudnessMeasurementPoints: [LoudnessMasterMeasurementPoint] = []
    @Published private(set) var loudnessMeasurementReport: LoudnessMasterMeasurementReport?
    @Published private(set) var firVerificationPhase: FIRVerificationPhase = .idle
    @Published private(set) var rawESSReanalysisReports: [MeasurementSessionID: RawESSReanalysisReport] = [:]
    @Published private(set) var rawESSReanalysisErrors: [MeasurementSessionID: String] = [:]
    @Published private(set) var rawESSReanalysisRunning: Set<MeasurementSessionID> = []
    @Published private(set) var rawESSRepeatabilityReports: [ESSRepeatabilityGroupID: ESSRepeatabilityReport] = [:]
    @Published private(set) var rawESSRepeatabilityErrors: [ESSRepeatabilityGroupID: String] = [:]
    @Published private(set) var rawESSRepeatabilityRunning: Set<ESSRepeatabilityGroupID> = []

    private let persistence: CalibrationConfigurationStore
    private let persistenceQueue = DispatchQueue(
        label: "AudioMatrixRouter.CalibrationPersistence",
        qos: .utility
    )
    private let runCoordinator = CalibrationRunCoordinator()
    private var cancellables = Set<AnyCancellable>()
    private var saveTask: DispatchWorkItem?
    private var levelCalibrationTask: Task<Void, Never>?
    private var sweepCalibrationTask: Task<Void, Never>?
    private var lowFrequencyCalibrationTask: Task<Void, Never>?
    private var loudnessMeasurementTask: Task<Void, Never>?
    private var firVerificationTask: Task<Void, Never>?
    @Published var workbenchGroupID: UUID?
    @Published var workbenchPurpose: MeasurementPurpose = .before
    @Published var workbenchRequestedChannelID: String?
    @Published var workbenchRequestedChannelIDs: Set<String>?
    @Published var workbenchExpectedFilterID: FIRFilterID?
    var workbenchOptions = WorkbenchMeasurementOptions()
    @Published var workbenchNavigationID = UUID()
    var workbenchNavigationRequested = false
    @Published var workbenchBusy = false
    @Published var lfeLevelApplyUndo: LFELevelApplicationUndo?
    @Published private(set) var workbenchCapturedAssetIDs: [UUID] = []
    private(set) var workbenchPreflightAssetIDs: [String: [UUID]] = [:]
    @Published var workbenchStatus = L("選擇量測目的，再手動開始一般聲道或 LFE／SUB。", "Choose a measurement purpose, then manually start regular channels or LFE / SUB.")
    let automatic = AutomaticCalibration()
    let mcp: CalibrationMCPController
    var workbenchTask: Task<Void, Never>?
    var workbenchDispatching = false
    var workbenchStopRequested = false
    let workbenchClockEpoch = UUID()

    init(persistence: CalibrationConfigurationStore = CalibrationConfigurationStore(), mcp: CalibrationMCPController? = nil) {
        self.persistence = persistence
        self.mcp = mcp ?? CalibrationMCPController()
        workspace = persistence.load()
        for i in workspace.measurementWorkbenchGroups.indices {
            workspace.measurementWorkbenchGroups[i].recoverInterruptedRuns()
        }
        let interrupted = workspace.profiles.indices.filter { workspace.profiles[$0].automaticTrialUndo != nil }
        for i in interrupted { workspace.profiles[i].restoreAutomaticTrial() }
        if !interrupted.isEmpty {
            do { try saveNow() } catch { lastError = error.localizedDescription }
            automatic.message = L("上次自動校準中斷，已復原尚待驗證的輸出設定。", "The previous automatic calibration was interrupted; unverified output settings have been restored.")
        }

        NotificationCenter.default.publisher(for: .appLanguageDidChange)
            .sink { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.refreshForLanguageChange()
                    }
                } else {
                    Task { @MainActor in
                        self?.refreshForLanguageChange()
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func localizedStaticStatusUpdate(
        current: String,
        candidates: [(AppLanguage) -> String]
    ) -> String? {
        for candidate in candidates {
            if current == candidate(.zhHant) || current == candidate(.enUS) {
                let localized = candidate(AppLocalization.current)
                return localized == current ? nil : localized
            }
        }
        return nil
    }

    private func refreshForLanguageChange() {
        objectWillChange.send()
        automatic.objectWillChange.send()

        if let updated = localizedStaticStatusUpdate(current: rewConnectionStatus, candidates: [
            { L("尚未檢查", "Not checked", language: $0) },
            { L("URL 無效", "Invalid URL", language: $0) },
            { L("檢查中…", "Checking…", language: $0) },
            { L("REW API 可用", "REW API available", language: $0) },
            { L("未連線（請先在 REW 啟用 API）", "Not connected (enable the API in REW first)", language: $0) }
        ]) {
            rewConnectionStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: commonTimingStatus, candidates: [
            { L("尚未量測共同參考 Timing", "Common-reference Timing not measured yet", language: $0) },
            { L("請先停用 Bass Management 並取消比較預留，再量單顆 Timing；此流程尚未驗證實際低頻合流。", "Disable Bass Management and comparison headroom before measuring individual Timing; this flow does not verify actual low-frequency summing.", language: $0) },
            { L("共同參考方案已產生；尚未套用，也尚未通過 After 聲學驗證。", "Common-reference plan generated; not applied yet and not verified by an After acoustic measurement.", language: $0) },
            { L("已寫入 Delay 與勾選的可信 Polarity／交越 All-pass；Profile 已啟用。尚需實測驗證，不宣稱聲學 PASS。", "Wrote Delay and selected reliable Polarity / crossover All-pass; Profile enabled. Acoustic verification is still required; acoustic PASS is not claimed.", language: $0) },
            { L("已復原本方案套用前的 Timing；FIR、音量與其他聲道不變。", "Restored Timing prior to applying this plan; FIR, levels, and other channels are unchanged.", language: $0) },
            { L("測試音已停止；等待分析結束。", "Test signal stopped; waiting for analysis to finish.", language: $0) }
        ]) {
            commonTimingStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: workbenchStatus, candidates: [
            { L("選擇量測目的，再手動開始一般聲道或 LFE／SUB。", "Choose a measurement purpose, then manually start regular channels or LFE / SUB.", language: $0) }
        ]) {
            workbenchStatus = updated
        }
        if let updated = localizedStaticStatusUpdate(current: automatic.message, candidates: [
            { L("上次自動校準中斷，已復原尚待驗證的輸出設定。", "The previous automatic calibration was interrupted; unverified output settings have been restored.", language: $0) }
        ]) {
            automatic.message = updated
        }
    }

    var activeProfile: CalibrationProfile {
        workspace.profiles.first(where: { $0.id == workspace.activeProfileID })
            ?? workspace.profiles[0]
    }

    /// One authoritative gate calculation shared by the DRC solver and the
    /// output-correction measurement picker. Keeping the gate here prevents
    /// those screens from disagreeing about which raw sessions are usable.
    var rawESSExitGateReports: [RawESSExitGateReport] {
        let grouped = Dictionary(grouping: workspace.measurementSessions) {
            ESSRepeatabilityAnalyzer.groupID(for: $0)
        }
        return grouped.compactMap { groupID, sessions in
            guard let groupID, sessions.count >= 2 else { return nil }
            let latestPair = ESSRepeatabilityAnalyzer.latestPair(in: sessions)
            return RawESSExitGateAnalyzer.evaluate(
                groupID: groupID,
                sessions: latestPair,
                reanalysisReports: latestPair.compactMap {
                    rawESSReanalysisReports[$0.id]
                },
                repeatabilityReport: rawESSRepeatabilityReports[groupID]
            )
        }
    }

    var drcMagnitudeEligibleMeasurementSessionIDs: Set<MeasurementSessionID> {
        Set(rawESSExitGateReports.filter(\.magnitudePassed).flatMap(\.sessionIDs))
    }

    var timingPhaseEligibleMeasurementSessionIDs: Set<MeasurementSessionID> {
        Set(rawESSExitGateReports.filter(\.timingPassed).flatMap(\.sessionIDs))
    }

    var isLevelCalibrationActive: Bool { levelCalibrationPhase.isActive }
    var isSweepCalibrationActive: Bool { sweepCalibrationPhase.isActive }
    var isSweepCalibrationBusy: Bool { sweepCalibrationTask != nil || isSweepCalibrationActive }
    var isLowFrequencyCalibrationActive: Bool { lowFrequencyCalibrationPhase.isActive }
    var isFIRVerificationActive: Bool { firVerificationPhase.isActive }
    // Cancellation stops excitation immediately, but the run keeps ownership
    // until its async restoration/persistence has finished.
    var measurementEngineBusy: Bool {
        runCoordinator.isActive || commonTimingBusy || levelCalibrationTask != nil
            || sweepCalibrationTask != nil || lowFrequencyCalibrationTask != nil
            || loudnessMeasurementTask != nil || firVerificationTask != nil
    }
    var isAnyCalibrationActive: Bool {
        measurementEngineBusy || (workbenchBusy && !workbenchDispatching)
            || (automatic.running && !automatic.dispatching && !workbenchDispatching)
    }
    var isBackupRestoreBlocked: Bool {
        isAnyCalibrationActive
            || commonTimingBusy
            || isSweepCalibrationBusy
            || !rawESSReanalysisRunning.isEmpty
            || !rawESSRepeatabilityRunning.isEmpty
    }

    func selectProfile(_ id: UUID) {
        mutateWorkspace { $0.activeProfileID = id }
    }

    func addProfile() {
        let profile = CalibrationProfile(name: L("校準 \(workspace.profiles.count + 1)", "Calibration \(workspace.profiles.count + 1)"))
        mutateWorkspace {
            $0.profiles.append(profile)
            $0.activeProfileID = profile.id
        }
    }

    func duplicateActiveProfile() {
        var copy = activeProfile
        copy.id = UUID()
        copy.name += L(" 複本", " Copy")
        copy.createdAt = Date()
        copy.modifiedAt = Date()
        mutateWorkspace {
            $0.profiles.append(copy)
            $0.activeProfileID = copy.id
        }
    }

    func deleteActiveProfile() {
        guard workspace.profiles.count > 1 else { return }
        let id = workspace.activeProfileID
        mutateWorkspace {
            $0.profiles.removeAll { $0.id == id }
            $0.activeProfileID = $0.profiles[0].id
        }
    }

    func updateActiveProfile(_ body: (inout CalibrationProfile) -> Void) {
        mutateWorkspace { workspace in
            guard let index = workspace.profiles.firstIndex(where: { $0.id == workspace.activeProfileID }) else {
                return
            }
            body(&workspace.profiles[index])
            workspace.profiles[index].modifiedAt = Date()
        }
    }

    func updateChannel(id: String, _ body: (inout CalibrationChannel) -> Void) {
        mutateWorkspace { workspace in
            guard let profileIndex = workspace.profiles.firstIndex(where: {
                $0.id == workspace.activeProfileID
            }),
            let channelIndex = workspace.profiles[profileIndex].channels.firstIndex(where: { $0.id == id })
            else { return }
            body(&workspace.profiles[profileIndex].channels[channelIndex])
            workspace.profiles[profileIndex].channels[channelIndex].normalize()
            let channel = workspace.profiles[profileIndex].channels[channelIndex]
            if let speakerID = channel.physicalSpeakerID,
               let speakerIndex = workspace.physicalSpeakers.firstIndex(where: { $0.id == speakerID }) {
                workspace.physicalSpeakers[speakerIndex].role = channel.role
            }
        }
    }

    func updatePhysicalSpeaker(
        id: PhysicalSpeakerID,
        _ body: (inout PhysicalSpeaker) -> Void
    ) {
        mutateWorkspace { workspace in
            guard let index = workspace.physicalSpeakers.firstIndex(where: { $0.id == id }) else { return }
            body(&workspace.physicalSpeakers[index])
            let role = workspace.physicalSpeakers[index].role
            for profileIndex in workspace.profiles.indices {
                for channelIndex in workspace.profiles[profileIndex].channels.indices
                    where workspace.profiles[profileIndex].channels[channelIndex].physicalSpeakerID == id {
                    workspace.profiles[profileIndex].channels[channelIndex].role = role
                }
            }
        }
    }

    func updateMeasurementPosition(
        id: MeasurementPositionID,
        _ body: (inout MeasurementPosition) -> Void
    ) {
        mutateWorkspace { workspace in
            guard let index = workspace.measurementPositions.firstIndex(where: { $0.id == id }) else { return }
            body(&workspace.measurementPositions[index])
        }
    }

    func addMeasurementPosition() {
        mutateWorkspace { workspace in
            workspace.measurementPositions.append(.init(
                name: L("量測位置 \(workspace.measurementPositions.count + 1)", "Listening Position \(workspace.measurementPositions.count + 1)"),
                kind: .secondary
            ))
        }
    }

    @discardableResult
    func addMultiPositionCaptureCampaign(
        preset: MultiPositionCapturePreset,
        physicalSpeakerIDs: [PhysicalSpeakerID],
        sampleRate: Double
    ) -> UUID {
        let profile = activeProfile
        let orientation = profile.microphoneOrientation ?? .ninetyDegrees
        let calibrationID = orientation == .onAxis
            ? profile.regularCalibrationAssetID : profile.ninetyDegreeCalibrationAssetID
        let positionIDs = MultiPositionCapturePlanner.suggestedPositionIDs(
            preset: preset,
            positions: workspace.measurementPositions
        )
        let mainID = workspace.measurementPositions.first {
            $0.kind == .mainListeningPosition
        }?.id
        let campaign = MultiPositionCaptureCampaign(
            profileID: profile.id,
            name: "\(preset.title) Campaign \(workspace.multiPositionCaptureCampaigns.count + 1)",
            preset: preset,
            physicalSpeakerIDs: physicalSpeakerIDs,
            measurementPositionIDs: positionIDs,
            mainListeningPositionID: mainID,
            sampleRate: sampleRate,
            microphoneInputDeviceUID: profile.measurementInputDeviceUID ?? "",
            microphoneCalibrationAssetID: calibrationID,
            microphoneOrientation: orientation
        )
        mutateWorkspace { $0.multiPositionCaptureCampaigns.append(campaign) }
        return campaign.id
    }

    func updateMultiPositionCaptureCampaign(
        id: UUID,
        _ body: (inout MultiPositionCaptureCampaign) -> Void
    ) {
        mutateWorkspace { workspace in
            guard let index = workspace.multiPositionCaptureCampaigns.firstIndex(where: {
                $0.id == id
            }) else { return }
            body(&workspace.multiPositionCaptureCampaigns[index])
            workspace.multiPositionCaptureCampaigns[index].modifiedAt = Date()
        }
    }

    func applyMultiPositionPreset(id: UUID, preset: MultiPositionCapturePreset) {
        let positionIDs = MultiPositionCapturePlanner.suggestedPositionIDs(
            preset: preset,
            positions: workspace.measurementPositions
        )
        let mainID = workspace.measurementPositions.first {
            $0.kind == .mainListeningPosition
        }?.id
        updateMultiPositionCaptureCampaign(id: id) {
            $0.preset = preset
            $0.measurementPositionIDs = positionIDs
            $0.mainListeningPositionID = mainID
        }
    }

    func deleteMultiPositionCaptureCampaign(id: UUID) {
        mutateWorkspace {
            $0.multiPositionCaptureCampaigns.removeAll { $0.id == id }
        }
    }

    func selectMeasurementPosition(_ id: MeasurementPositionID) {
        guard let position = workspace.measurementPositions.first(where: { $0.id == id }) else {
            return
        }
        updateActiveProfile {
            $0.measurementPositionID = id
            $0.listeningPosition = position.name
        }
    }

    func availableRawMeasurementAssetIDs() -> Set<UUID> {
        let root = persistence.assetsDirectoryURL.standardizedFileURL
        return Set(activeProfile.assets.compactMap { asset in
            guard asset.kind == .rawSweepExcitation
                    || asset.kind == .rawMicrophoneCapture
                    || asset.kind == .rawImpulseResponse else { return nil }
            let url = root.appendingPathComponent(asset.storedFilename).standardizedFileURL
            guard url.deletingLastPathComponent() == root,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return asset.id
        })
    }

    func startLevelCalibration(
        router: RouterStore,
        targets: [LevelCalibrationTarget],
        delaySeconds: Int,
        signalLevelDBFS: Float,
        applyLevelMatching: Bool = false,
        lowFrequencyProbeAttenuationDB: Double = 0,
        saveLevelSummary: Bool = true
    ) {
        guard !isAnyCalibrationActive,
              LowFrequencyLevelAlignment.baseRange.contains(lowFrequencyProbeAttenuationDB) else { return }
        lastLevelCalibrationReadingDBFS = nil
        guard let microphoneUID = activeProfile.measurementInputDeviceUID else {
            levelCalibrationPhase = .failed(L("請先指定 UMIK-1 Core Audio input。", "Select a UMIK-1 Core Audio input first."))
            return
        }
        let microphoneCurve: MicrophoneCalibrationCurve
        do {
            microphoneCurve = try activeMicrophoneCalibrationCurve()
        } catch {
            levelCalibrationPhase = .failed(error.localizedDescription)
            return
        }
        guard !targets.isEmpty else {
            levelCalibrationPhase = .failed(L("沒有同時符合 routing、納入校準與已指定角色的 output。", "No outputs are routed, included in calibration, and assigned a role."))
            return
        }

        guard runCoordinator.begin(.level) else { return }
        let runID = runCoordinator.runID
        levelCalibrationProgress = 0
        levelCalibrationTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                router.stopCalibrationSweep()
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                self.levelCalibrationTask = nil
            }
            do {
                if delaySeconds > 0 {
                    for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.levelCalibrationPhase = .countdown(remaining)
                        try await Self.pause(seconds: 1)
                    }
                }

                self.levelCalibrationPhase = .preparing
                let sampleRate = router.configuration.sampleRate
                let preRollFrames = Int((BandLimitedLevelCalibration.preRollSeconds * sampleRate).rounded())
                let tailFrames = Int((BandLimitedLevelCalibration.tailSeconds * sampleRate).rounded())
                let requiredFrames = BandLimitedLevelCalibration.requiredFrameCount(sampleRate: sampleRate)
                try router.beginCalibrationAudio(
                    measurementInputUID: microphoneUID,
                    measurementFrameCapacity: requiredFrames
                )
                try await Self.pause(seconds: 0.30)

                var completed = 0
                let nominalDBFS = Double(min(-20, max(-60, signalLevelDBFS)))
                for (offset, target) in targets.enumerated() {
                    try Task.checkCancellation()
                    let position = offset + 1
                    let bandHz = BandLimitedLevelCalibration.bandHz(for: target.role)
                    let bandLabel = BandLimitedLevelCalibration.bandLabel(for: target.role)
                    let driveDBFS = nominalDBFS
                        + (target.role.isLowFrequency ? lowFrequencyProbeAttenuationDB : 0)

                    self.levelCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: targets.count,
                        stage: L("產生 \(bandLabel)", "Generating \(bandLabel)")
                    )
                    let excitation = try await Task.detached(priority: .userInitiated) {
                        try BandLimitedLevelCalibration.pinkNoise(
                            sampleRate: sampleRate,
                            bandHz: bandHz,
                            rmsDBFS: driveDBFS
                        )
                    }.value
                    try Task.checkCancellation()

                    self.levelCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: targets.count,
                        stage: L("量測底噪與播放 \(bandLabel)", "Measuring noise floor & playing \(bandLabel)")
                    )
                    try router.startCalibrationSweep(
                        output: target.outputIndex,
                        excitation: excitation,
                        preRollFrames: preRollFrames,
                        tailFrames: tailFrames
                    )
                    let deadline = Date().addingTimeInterval(Double(requiredFrames) / sampleRate + 4.0)
                    while !router.calibrationSweepIsComplete {
                        try Task.checkCancellation()
                        guard Date() < deadline, router.calibrationAudioActive else {
                            throw NSError(
                                domain: "AudioMatrixRouter.Calibration",
                                code: 32,
                                userInfo: [NSLocalizedDescriptionKey: L("\(target.displayName) 的粉紅噪音錄音逾時或音訊已停止。", "Pink noise recording timed out or audio stopped for \(target.displayName).")]
                            )
                        }
                        try await Self.pause(seconds: 0.15)
                    }
                    let capture = router.copyCalibrationSweepCapture()
                    router.stopCalibrationSweep()
                    try await Self.pause(seconds: 0.20)

                    self.levelCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: targets.count,
                        stage: L("頻帶 RMS 計算（\(bandLabel)）", "Computing in-band RMS (\(bandLabel))")
                    )
                    let analysis = try await Task.detached(priority: .userInitiated) {
                        try BandLimitedLevelCalibration.analyze(
                            capture: capture,
                            sampleRate: sampleRate,
                            bandHz: bandHz,
                            microphone: microphoneCurve
                        )
                    }.value
                    try Task.checkCancellation()

                    self.lastLevelCalibrationReadingDBFS = analysis.levelDBFS
                    if saveLevelSummary {
                        self.updateChannel(id: target.channelID) {
                            // Pairing compares summaries normalized to the nominal test drive.
                            $0.automaticRelativeLevelDBFS = analysis.levelDBFS
                                - (target.role.isLowFrequency ? lowFrequencyProbeAttenuationDB : 0)
                            $0.automaticMeasurementAt = Date()
                        }
                    }
                    completed += 1
                    self.levelCalibrationProgress = Double(completed) / Double(targets.count)
                }

                if applyLevelMatching && targets.count > 1 {
                    self.matchAutomaticLevels(targets: targets)
                }
                self.levelCalibrationPhase = .completed(completed)
            } catch is CancellationError {
                self.levelCalibrationPhase = .cancelled
            } catch {
                self.levelCalibrationPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelLevelCalibration(router: RouterStore) {
        levelCalibrationTask?.cancel()
        runCoordinator.finish(router: router)
        levelCalibrationPhase = .cancelled
    }

    func resetLevelCalibrationStatus() {
        guard !isLevelCalibrationActive else { return }
        levelCalibrationPhase = .idle
        levelCalibrationProgress = 0
    }

    /// Measures the acoustic output of one routed physical output while the
    /// Router Master is stepped through a bounded range. This is intentionally
    /// a separate workflow from level matching: it does not write channel
    /// trims, and it restores the user's original Master value at the end.
    func startLoudnessMasterMeasurement(
        router: RouterStore,
        output: Int,
        frequencyHz: Double,
        delaySeconds: Int,
        signalLevelDBFS: Double,
        masterStartDB: Double,
        masterEndDB: Double,
        masterStepDB: Double,
        referencePhon: Double,
        useAbsoluteSPL: Bool,
        splOffsetDB: Double,
        singleMasterDB: Double? = nil,
        retainingPoints: [LoudnessMasterMeasurementPoint] = []
    ) {
        guard !isAnyCalibrationActive else {
            loudnessMeasurementPhase = .failed(L("目前已有其他校準或驗證工作正在執行。", "Another calibration or verification job is currently running."))
            return
        }
        guard let microphoneUID = activeProfile.measurementInputDeviceUID else {
            loudnessMeasurementPhase = .failed(L("請先在 Calibration Profile 指定 UMIK-1 Core Audio input。", "Select a UMIK-1 Core Audio input in Calibration Profile first."))
            return
        }
        let microphoneCurve: MicrophoneCalibrationCurve
        do {
            microphoneCurve = try activeMicrophoneCalibrationCurve()
        } catch {
            loudnessMeasurementPhase = .failed(error.localizedDescription)
            return
        }
        guard router.routedOutputIndices.contains(output) else {
            loudnessMeasurementPhase = .failed(L("請選擇目前 Matrix 有 routing 的 physical output。", "Select a physical output that is currently routed in Matrix."))
            return
        }
        guard (ISO2262023.minimumFrequencyHz...ISO2262023.maximumFrequencyHz)
            .contains(frequencyHz) else {
            loudnessMeasurementPhase = .failed(L("量測頻率必須落在 ISO 226:2023 的 20 Hz–12.5 kHz 範圍內。", "Measurement frequency must be within the ISO 226:2023 range (20 Hz–12.5 kHz)."))
            return
        }
        let safeStart = min(0, max(-48, masterStartDB))
        let safeEnd = min(0, max(-48, masterEndDB))
        let lowerMaster = min(safeStart, safeEnd)
        let upperMaster = max(safeStart, safeEnd)
        let safeStep = min(12, max(1, masterStepDB))
        let masterValues = singleMasterDB.map { [min(0, max(-48, $0))] } ?? Self.makeMasterMeasurementValues(
            lower: lowerMaster,
            upper: upperMaster,
            step: safeStep
        )
        guard masterValues.count >= (singleMasterDB == nil ? 2 : 1), masterValues.allSatisfy(\.isFinite) else {
            loudnessMeasurementPhase = .failed(L("Router Master 至少需要兩個不同的測量階段。", "At least two distinct Router Master levels are required."))
            return
        }
        guard runCoordinator.begin(.loudnessMeasurement) else { return }
        let runID = runCoordinator.runID

        loudnessMeasurementProgress = 0
        loudnessMeasurementPoints = retainingPoints.filter { point in
            !masterValues.contains { abs($0 - point.routerMasterDB) < 0.0001 }
        }
        loudnessMeasurementReport = nil
        let originalMasterDB = router.masterAttenuationDB
        let outputName = router.outputLabels.indices.contains(output)
            ? router.outputLabels[output]
            : "OUT \(output + 1)"
        let safeSignalLevelDBFS = min(-12, max(-50, signalLevelDBFS))
        let safeReferencePhon = min(100, max(20, referencePhon))
        let safeSPLOffsetDB = splOffsetDB.isFinite ? min(60, max(-60, splOffsetDB)) : 0
        let firHeadroomTrimDB = router.firHeadroomAttenuationDB(forOutput: output)

        loudnessMeasurementTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            var terminalPhase: LoudnessMasterMeasurementPhase = .cancelled
            do {
                if delaySeconds > 0 {
                    for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.loudnessMeasurementPhase = .countdown(remaining)
                        try await Self.pause(seconds: 1)
                    }
                }

                self.loudnessMeasurementPhase = .preparing
                try router.beginCalibrationAudio(
                    measurementInputUID: microphoneUID,
                    preserveCurrentOutputTrim: true,
                    preserveActiveFIRHeadroom: true
                )
                router.stopCalibrationSignal()
                try await Self.pause(seconds: 0.45)
                let noiseRMS = try await self.averageInputRMS(router: router, seconds: 0.65)
                let noiseDBFS = LoudnessMasterMeasurementMath.RMSDecibels(noiseRMS)
                var points = self.loudnessMeasurementPoints

                for (index, masterDB) in masterValues.enumerated() {
                    try Task.checkCancellation()
                    self.loudnessMeasurementPhase = .measuring(
                        index: index + 1,
                        total: masterValues.count,
                        masterDB: masterDB
                    )
                    router.stopCalibrationSignal()
                    router.setMasterAttenuationDB(masterDB)
                    guard abs(router.masterAttenuationDB - masterDB) < 0.001 else {
                        throw CommonTimingAnalysisFailure(L("Master 被目前 headroom 上限限制；不會把截斷後電平標成要求的測量點。", "Master is clamped by the current headroom ceiling; refusing to label the clamped level as the requested measurement point."), retryable: false)
                    }
                    // Allow the output-trim ramp to settle before starting the
                    // tone. The signal itself is intentionally kept at one
                    // digital level so the measured change is the Router
                    // Master's acoustic gain relationship.
                    try await Self.pause(seconds: 0.25)
                    router.setCalibrationSignal(
                        output: output,
                        frequencyHz: Float(frequencyHz),
                        levelDBFS: Float(safeSignalLevelDBFS)
                    )
                    try await Self.pause(seconds: 0.85)
                    let signalRMS = try await self.averageInputRMS(router: router, seconds: 1.0)
                    router.stopCalibrationSignal()
                    try await Self.pause(seconds: 0.15)

                    let acousticRMS = LoudnessMasterMeasurementMath.acousticRMS(
                        signalRMS: Double(signalRMS),
                        noiseRMS: Double(noiseRMS)
                    )
                    let microphoneLevelDBFS = LoudnessMasterMeasurementMath.RMSDecibels(
                        Double(acousticRMS)
                    ) - microphoneCurve.correctionDB(at: frequencyHz)
                    let targetPhon = EqualLoudnessPreviewModel.targetPhon(
                        referencePhon: safeReferencePhon,
                        masterAttenuationDB: masterDB + firHeadroomTrimDB
                    )
                    let isoCorrectionDB = ISO2262023.relativeContourDifference(
                        frequencyHz: frequencyHz,
                        referencePhon: safeReferencePhon,
                        targetPhon: targetPhon
                    ) ?? 0
                    let isoAdjustedLevelDBFS = microphoneLevelDBFS + isoCorrectionDB
                    let estimatedSPL = useAbsoluteSPL
                        ? microphoneLevelDBFS + safeSPLOffsetDB : nil
                    let estimatedPhon = estimatedSPL.flatMap {
                        LoudnessMasterMeasurementMath.estimatedPhon(
                            frequencyHz: frequencyHz,
                            soundPressureLevelDB: $0
                        )
                    }
                    let snrDB = noiseRMS > 0
                        ? 20 * log10(max(0.000_000_001, Double(signalRMS) / Double(noiseRMS)))
                        : 120
                    guard signalRMS < 0.7, signalRMS > max(0.000_001, noiseRMS * 2) else {
                        throw CommonTimingAnalysisFailure(L("響度點訊號過低或接近 clipping；請檢查電平。", "Loudness point signal is too low or near clipping; check the level."), retryable: false)
                    }
                    points.append(.init(
                        id: Int((masterDB * 100).rounded()),
                        routerMasterDB: masterDB,
                        microphoneLevelDBFS: microphoneLevelDBFS,
                        isoAdjustedLevelDBFS: isoAdjustedLevelDBFS,
                        estimatedSPL: estimatedSPL,
                        estimatedPhon: estimatedPhon,
                        targetPhon: targetPhon,
                        isoCorrectionDB: isoCorrectionDB,
                        signalToNoiseDB: snrDB
                    ))
                    points.sort { $0.routerMasterDB < $1.routerMasterDB }
                    self.loudnessMeasurementPoints = points
                    self.loudnessMeasurementProgress = Double(index + 1)
                        / Double(masterValues.count)
                }

                let regression = LoudnessMasterMeasurementMath.linearRegression(points: points)
                self.loudnessMeasurementReport = .init(
                    outputIndex: output,
                    outputName: outputName,
                    frequencyHz: frequencyHz,
                    signalLevelDBFS: safeSignalLevelDBFS,
                    noiseLevelDBFS: noiseDBFS,
                    referencePhon: safeReferencePhon,
                    absoluteSPL: useAbsoluteSPL,
                    splOffsetDB: safeSPLOffsetDB,
                    firHeadroomTrimDB: firHeadroomTrimDB,
                    points: points,
                    slopeDBPerMasterDB: regression?.slope,
                    interceptDB: regression?.intercept,
                    rSquared: regression?.rSquared
                )
                terminalPhase = .completed
            } catch is CancellationError {
                terminalPhase = .cancelled
            } catch {
                terminalPhase = .failed(error.localizedDescription)
            }

            self.loudnessMeasurementPhase = .restoring
            router.stopCalibrationSignal()
            router.setMasterAttenuationDB(originalMasterDB)
            self.runCoordinator.finish(router: router, expectedRunID: runID)
            self.loudnessMeasurementTask = nil
            self.loudnessMeasurementPhase = terminalPhase
        }
    }

    func cancelLoudnessMasterMeasurement(router: RouterStore) {
        loudnessMeasurementTask?.cancel()
        router.stopCalibrationSignal()
        // Restore Master while still isolated, then restore music. Otherwise
        // cancellation can briefly resume playback at the measurement volume.
        if loudnessMeasurementTask != nil { loudnessMeasurementPhase = .restoring }
    }

    func resetLoudnessMasterMeasurementStatus() {
        guard !loudnessMeasurementPhase.isActive else { return }
        loudnessMeasurementPhase = .idle
        loudnessMeasurementProgress = 0
        loudnessMeasurementPoints = []
        loudnessMeasurementReport = nil
    }

    func startSweepCalibration(
        router: RouterStore,
        targets: [LevelCalibrationTarget],
        referenceChannelID: String?,
        delaySeconds: Int,
        signalLevelDBFS: Double,
        durationSeconds: Double,
        applyTimingRecommendations: Bool,
        reanalyzeAfterCapture: Bool = false,
        capturePairAndCheck: Bool = false,
        acousticReference: LevelCalibrationTarget? = nil,
        conditionSignature: String? = nil,
        subSweepAttenuationDB: Double? = nil
    ) {
        guard !isAnyCalibrationActive, !commonTimingBusy, sweepCalibrationTask == nil,
              subSweepAttenuationDB.map({ (-66...0).contains($0) && acousticReference != nil }) ?? true else { return }
        // The batch mode is Before evidence collection, never a timing apply.
        guard !capturePairAndCheck || (!applyTimingRecommendations
            && rawESSReanalysisRunning.isEmpty && rawESSRepeatabilityRunning.isEmpty) else { return }
        // A new request that fails preflight must not display a previous run's
        // green rows as if they belonged to this attempt.
        for target in targets { sweepBatchResults[target.channelID] = nil }
        sweepCalibrationProgress = 0
        guard let microphoneUID = activeProfile.measurementInputDeviceUID else {
            sweepCalibrationPhase = .failed(L("請先指定 UMIK-1 Core Audio input。", "Select a UMIK-1 Core Audio input first."))
            return
        }
        let microphoneCurve: MicrophoneCalibrationCurve
        do {
            microphoneCurve = try activeMicrophoneCalibrationCurve()
        } catch {
            sweepCalibrationPhase = .failed(error.localizedDescription)
            return
        }
        guard !targets.isEmpty else {
            sweepCalibrationPhase = .failed(L("沒有已 routing、已勾選且已指定角色的 output。", "No routed, included outputs with assigned roles."))
            return
        }
        if let reference = acousticReference {
            guard !reference.role.isLowFrequency, batchTargetMatchesRouting(reference, router: router) else {
                sweepCalibrationPhase = .failed(L("共同參考必須是有效 routing 的一般聲道。", "The common reference must be a valid routed full-range channel."))
                return
            }
        }
        if capturePairAndCheck {
            let mappingValid = targets.allSatisfy { target in
                guard let channel = activeProfile.channels.first(where: { $0.id == target.channelID }),
                      let speakerID = channel.physicalSpeakerID else { return false }
                return channel.isIncluded && channel.role == target.role && target.role != .unassigned
                    && workspace.physicalSpeakers.contains {
                        $0.id == speakerID && $0.endpointBinding?.deviceUID == channel.endpoint.deviceUID
                            && $0.endpointBinding?.channel == channel.endpoint.channel
                    }
            }
            guard mappingValid, Set(targets.map(\.channelID)).count == targets.count,
                  targets.allSatisfy({ self.batchTargetMatchesRouting($0, router: router) }),
                  activeProfile.measurementPositionID != nil else {
                sweepCalibrationPhase = .failed(L("請先確認每個輸出的唯一實體喇叭／endpoint／角色指派。", "Verify unique physical speaker, endpoint, and role assignments for every output first."))
                return
            }
        }

        guard runCoordinator.begin(.sweep) else { return }
        let runID = runCoordinator.runID
        let profileID = activeProfile.id
        let positionID = activeProfile.measurementPositionID
        let calibrationAssetID = activeMicrophoneCalibrationAsset()?.id
        let orientation = activeProfile.microphoneOrientation
        let outputUIDs = router.configuration.selectedOutputDeviceUIDs
        let requestSampleRate = router.configuration.sampleRate
        let originalChannels = activeProfile.channels
        sweepCalibrationProgress = 0
        if capturePairAndCheck {
            for target in targets { sweepBatchResults[target.channelID] = SweepBatchOutputResult(name: target.displayName) }
        }
        sweepCalibrationTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                self.sweepCalibrationTask = nil
            }
            do {
                if delaySeconds > 0 {
                    for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.sweepCalibrationPhase = .countdown(remaining)
                        try await Self.pause(seconds: 1)
                    }
                }
                guard self.activeProfile.id == profileID,
                      self.activeProfile.measurementPositionID == positionID,
                      self.activeMicrophoneCalibrationAsset()?.id == calibrationAssetID,
                      self.activeProfile.microphoneOrientation == orientation,
                      self.activeProfile.measurementInputDeviceUID == microphoneUID,
                      router.configuration.selectedOutputDeviceUIDs == outputUIDs,
                      abs(router.configuration.sampleRate - requestSampleRate) < 0.5 else {
                    throw NSError(domain: "AudioMatrixRouter.Calibration", code: 53,
                        userInfo: [NSLocalizedDescriptionKey: L("倒數期間量測設定已改變；未啟動測試音，請重新開始。", "Measurement settings changed during countdown; test signal not started—please restart.")])
                }
                self.sweepCalibrationPhase = .preparing
                try router.beginCalibrationAudio(measurementInputUID: microphoneUID)
                let sampleRate = router.configuration.sampleRate
                let micCalibration = microphoneCurve.points
                var results: [String: SweepAnalysisResult] = [:]
                let steps = capturePairAndCheck ? ESSBatchEvidence.pairedSteps(targets: targets)
                    : targets.map { (target: $0, take: 1) }
                for (offset, step) in steps.enumerated() {
                    try Task.checkCancellation()
                    let target = step.target
                    let position = offset + 1
                    if capturePairAndCheck {
                        self.sweepBatchResults[target.channelID]?.status = L("量測 \(step.take) / 2", "Take \(step.take) / 2")
                    }
                    do {
                    guard let originalChannel = originalChannels.first(where: { $0.id == target.channelID }),
                          let currentChannel = self.activeProfile.channels.first(where: { $0.id == target.channelID }),
                          currentChannel.endpoint == originalChannel.endpoint,
                          currentChannel.physicalSpeakerID == originalChannel.physicalSpeakerID,
                          currentChannel.role == originalChannel.role,
                          self.activeProfile.id == profileID,
                          self.activeProfile.measurementPositionID == positionID,
                          self.activeMicrophoneCalibrationAsset()?.id == calibrationAssetID,
                          self.activeProfile.microphoneOrientation == orientation,
                          router.configuration.selectedOutputDeviceUIDs == outputUIDs,
                          abs(router.configuration.sampleRate - requestSampleRate) < 0.5,
                          !capturePairAndCheck || self.batchTargetMatchesRouting(target, router: router) else {
                        throw NSError(domain: "AudioMatrixRouter.Calibration", code: 53,
                            userInfo: [NSLocalizedDescriptionKey: L("聲道指派／routing／量測條件已改變；停止以免量錯輸出。", "Channel assignment, routing, or measurement conditions changed; stopped to avoid measuring the wrong output.")])
                    }
                    let lowFrequency = target.role.isLowFrequency
                    let measurementBand = target.role.measurementSweepBand(
                        sampleRate: sampleRate
                    )
                    // A low-frequency guided/raw capture needs a longer quiet
                    // window and tail, but must not call the level/timing
                    // calibration workflow: all microphone positions must see
                    // the exact same playback state.
                    let configuration = SweepMeasurementConfiguration(
                        sampleRate: sampleRate,
                        durationSeconds: lowFrequency
                            ? LowFrequencyCalibrationPolicy.sweepDurationSeconds
                            : min(4, max(1, durationSeconds)),
                        startFrequencyHz: measurementBand.startFrequencyHz,
                        endFrequencyHz: measurementBand.endFrequencyHz,
                        levelDBFS: min(-18, max(-50, signalLevelDBFS)) + (lowFrequency ? subSweepAttenuationDB ?? 0 : 0),
                        preRollSeconds: lowFrequency
                            ? LowFrequencyCalibrationPolicy.sweepPreRollSeconds : 0.5,
                        tailSeconds: lowFrequency
                            ? LowFrequencyCalibrationPolicy.sweepTailSeconds : 1.0
                    )
                    let excitation = configuration.excitation()
                    let synchronizedProgram = try ESSClockSyncPilot.makeProgram(
                        sweep: excitation,
                        sampleRate: sampleRate,
                        pilotBand: acousticReference != nil ? .fullRange : (lowFrequency ? .lowFrequency : .fullRange),
                        guardDurationSeconds: acousticReference == nil ? 0.05 : 0.5,
                        pilotLevelDBFS: min(-24, max(-50, signalLevelDBFS))
                    )
                    if lowFrequency && step.take == 1, let reference = acousticReference {
                        self.sweepCalibrationPhase = .measuring(name: target.displayName, index: position,
                            total: steps.count, stage: L("主聲道 pilot 預檢；低頻 ESS 保持靜音", "Main-channel pilot preflight; low-frequency ESS muted"))
                        try await self.preflightAcousticReference(router: router, target: target,
                            reference: reference, configuration: configuration, program: synchronizedProgram)
                    }
                    self.sweepCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: steps.count,
                        stage: L("\(measurementBand.displayLabel) sweep · 第 \(step.take) 次", "\(measurementBand.displayLabel) sweep · Take \(step.take)")
                    )
                    try router.startCalibrationSweep(
                        output: target.outputIndex,
                        excitation: synchronizedProgram.samples,
                        preRollFrames: configuration.preRollFrames,
                        tailFrames: configuration.tailFrames,
                        referenceOutput: acousticReference?.outputIndex,
                        targetRange: acousticReference == nil ? nil : synchronizedProgram.sweepRange
                    )
                    let timeout = configuration.preRollSeconds
                        + Double(synchronizedProgram.samples.count) / sampleRate
                        + configuration.tailSeconds
                        + 3
                    let deadline = Date().addingTimeInterval(timeout)
                    while !router.calibrationSweepIsComplete {
                        try Task.checkCancellation()
                        guard Date() < deadline else {
                            throw NSError(
                                domain: "AudioMatrixRouter.Calibration",
                                code: 50,
                                userInfo: [NSLocalizedDescriptionKey: L("\(target.displayName) 掃頻錄音逾時。", "Sweep recording timed out for \(target.displayName).")]
                            )
                        }
                        try await Self.pause(seconds: 0.05)
                    }
                    let capture = router.copyCalibrationSweepCapture()
                    let capturedInputs = try self.persistCapturedInputs(target: target,
                        configuration: configuration, program: synchronizedProgram, capture: capture,
                        reference: acousticReference)
                    guard capture.allSatisfy(\.isFinite), capture.reduce(Float.zero, { max($0, abs($1)) }) < 0.98 else {
                        throw NSError(
                            domain: "AudioMatrixRouter.Calibration",
                            code: 52,
                            userInfo: [NSLocalizedDescriptionKey:
                                L("\(target.displayName) 的 UMIK-1 錄音 clipping；請降低 sweep level 或麥克風 input gain。", "UMIK-1 recording clipped for \(target.displayName); lower sweep level or microphone input gain.")]
                        )
                    }
                    self.sweepCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: steps.count,
                        stage: L("FFT deconvolution／分析", "FFT deconvolution / analysis")
                    )
                    let result = try await Task.detached(priority: .userInitiated) {
                        try SweepMeasurementAnalyzer.analyze(
                            excitation: excitation,
                            capture: capture,
                            preRollFrames: configuration.preRollFrames
                                + synchronizedProgram.sweepRange.lowerBound,
                            sampleRate: sampleRate,
                            lowFrequencyRole: lowFrequency,
                            analysisFrequencyRange: measurementBand.startFrequencyHz
                                ... measurementBand.endFrequencyHz,
                            microphoneCalibration: micCalibration,
                            qualityPreRollFrames: configuration.preRollFrames,
                            qualitySignalStartFrames: configuration.preRollFrames
                                + synchronizedProgram.sweepRange.lowerBound
                        )
                    }.value
                    self.sweepCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: steps.count,
                        stage: L("Clock drift pilot／衍生重取樣", "Clock drift pilot / derived resampling")
                    )
                    let effectiveResult = capturePairAndCheck ? result : try await Task.detached(priority: .userInitiated) {
                        try Self.clockCorrectedAnalysis(
                            synchronizedProgram: synchronizedProgram,
                            rawCapture: capture,
                            rawAnalysis: result,
                            analysisPreRollFrames: configuration.preRollFrames
                                + synchronizedProgram.sweepRange.lowerBound,
                            qualityPreRollFrames: configuration.preRollFrames,
                            sampleRate: sampleRate,
                            lowFrequencyRole: lowFrequency,
                            analysisFrequencyRange: measurementBand.startFrequencyHz
                                ... measurementBand.endFrequencyHz,
                            microphoneCalibration: micCalibration,
                            requireTimingGrade: applyTimingRecommendations
                        )
                    }.value
                    guard capturePairAndCheck || effectiveResult.timingConfidence >= 0.20 else {
                        throw NSError(
                            domain: "AudioMatrixRouter.Calibration",
                            code: 51,
                            userInfo: [NSLocalizedDescriptionKey:
                                L("\(target.displayName) impulse confidence 太低；請提高 sweep level、降低背景噪音或檢查 routing。", "Impulse confidence too low for \(target.displayName); raise sweep level, reduce background noise, or check routing.")]
                        )
                    }
                    try Task.checkCancellation()
                    guard self.activeProfile.id == profileID,
                          self.activeProfile.measurementPositionID == positionID,
                          self.activeMicrophoneCalibrationAsset()?.id == calibrationAssetID,
                          self.activeProfile.microphoneOrientation == orientation,
                          self.activeProfile.measurementInputDeviceUID == microphoneUID,
                          router.configuration.selectedOutputDeviceUIDs == outputUIDs,
                          self.activeProfile.channels.first(where: { $0.id == target.channelID })?.physicalSpeakerID
                            == originalChannel.physicalSpeakerID,
                          self.activeProfile.channels.first(where: { $0.id == target.channelID })?.endpoint
                            == originalChannel.endpoint,
                          self.activeProfile.channels.first(where: { $0.id == target.channelID })?.role
                            == originalChannel.role,
                          !capturePairAndCheck || self.batchTargetMatchesRouting(target, router: router),
                          abs(router.configuration.sampleRate - sampleRate) < 0.5 else {
                        throw NSError(domain: "AudioMatrixRouter.Calibration", code: 53,
                            userInfo: [NSLocalizedDescriptionKey: L("量測期間 Profile／位置／麥克風／取樣率已改變；停止以免混入不同條件資料。", "Profile, position, microphone, or sample rate changed during measurement; stopped to avoid mixing incompatible data.")])
                    }
                    let provenance = try self.persistRawSweepSession(
                        target: target,
                        configuration: configuration,
                        synchronizedProgram: synchronizedProgram,
                        capture: capture,
                        result: result,
                        microphoneUID: microphoneUID,
                        acousticReference: acousticReference,
                        pilotLevelDBFS: min(-24, max(-50, signalLevelDBFS)),
                        conditionSignature: conditionSignature,
                        existingInputs: capturedInputs
                    )
                    if capturePairAndCheck {
                        self.sweepBatchResults[target.channelID]?.sessionIDs.append(provenance.id)
                    } else if reanalyzeAfterCapture {
                        self.reanalyzeRawESSSession(provenance.id)
                    }
                    if capturePairAndCheck && lowFrequency {
                        self.reanalyzeRawESSSession(provenance.id)
                        while self.rawESSReanalysisRunning.contains(provenance.id) {
                            try Task.checkCancellation()
                            try await Self.pause(seconds: 0.05)
                        }
                        guard let report = self.rawESSReanalysisReports[provenance.id], report.passed,
                              report.quality.passed, report.pilotClockDriftEstimate?.reliable == true,
                              report.timingPhaseEligible else {
                            throw CommonTimingAnalysisFailure(L("低頻單次品質／同步未過；Raw 已保存，停止本批，不自動重播。", "Low-frequency single-take quality / sync check failed; raw capture saved and batch stopped without auto-replaying."), retryable: false)
                        }
                    }
                    results[target.channelID] = effectiveResult
                    if !capturePairAndCheck { self.updateChannel(id: target.channelID) {
                        $0.automaticESSMeasurementSessionID = nil
                        $0.automaticArrivalMilliseconds = effectiveResult.arrivalMilliseconds
                        $0.automaticImpulsePositive = effectiveResult.impulsePositive
                        $0.automaticTimingConfidence = effectiveResult.timingConfidence
                        $0.automaticTimingAt = Date()
                        $0.frequencyResponse = effectiveResult.frequencyResponse
                    } }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        guard capturePairAndCheck else { throw error }
                        router.stopCalibrationSweep()
                        self.sweepBatchResults[target.channelID]?.errors.append(error.localizedDescription)
                        self.sweepBatchResults[target.channelID]?.status = L("量測失敗", "Measurement failed")
                        // A changed measurement identity is a run-level failure.
                        if (error as NSError).code == 53 || target.role.isLowFrequency { throw error }
                    }
                    if capturePairAndCheck && step.take == 2 {
                        try Task.checkCancellation()
                        await self.checkSweepBatchPair(channelID: target.channelID)
                        try Task.checkCancellation()
                        if target.role.isLowFrequency && self.sweepBatchResults[target.channelID]?.magnitudePassed != true {
                            throw CommonTimingAnalysisFailure(L("低頻品質未通過；已停止，請檢查後手動補量。", "Low-frequency quality check failed; stopped—inspect and retake manually."), retryable: false)
                        }
                    }
                    self.sweepCalibrationProgress = Double(position) / Double(steps.count)
                    try await Self.pause(seconds: 0.2)
                }

                if applyTimingRecommendations {
                    self.applyAutomaticTiming(
                        targets: targets,
                        results: results,
                        preferredReferenceID: referenceChannelID
                    )
                }
                self.sweepCalibrationPhase = capturePairAndCheck
                    ? .batchCompleted(passed: targets.filter { self.sweepBatchResults[$0.channelID]?.magnitudePassed == true }.count,
                                      total: targets.count)
                    : .completed(results.count)
            } catch is CancellationError {
                self.markUnfinishedSweepBatchResults(L("已停止；本次證據未完成", "Stopped; session evidence incomplete"))
                self.sweepCalibrationPhase = .cancelled
            } catch {
                self.markUnfinishedSweepBatchResults(L("未完成：\(error.localizedDescription)", "Incomplete: \(error.localizedDescription)"))
                self.sweepCalibrationPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelSweepCalibration(router: RouterStore) {
        sweepCalibrationTask?.cancel()
        runCoordinator.finish(router: router)
        sweepCalibrationPhase = .cancelled
    }

    func resetSweepCalibrationStatus() {
        guard !isSweepCalibrationBusy else { return }
        sweepCalibrationPhase = .idle
        sweepCalibrationProgress = 0
        sweepBatchResults = [:]
    }

    private func markUnfinishedSweepBatchResults(_ reason: String) {
        for id in Array(sweepBatchResults.keys) where sweepBatchResults[id]?.finished == false {
            sweepBatchResults[id]?.status = reason
            sweepBatchResults[id]?.finished = true
        }
    }

    func batchTargetMatchesRouting(_ target: LevelCalibrationTarget, router: RouterStore,
                                   allowBassManagedSub: Bool = false) -> Bool {
        guard let channel = activeProfile.channels.first(where: { $0.id == target.channelID }),
              channel.isIncluded, channel.role == target.role,
              abs(channel.endpoint.sampleRate - router.configuration.sampleRate) < 0.5,
              let speakerID = channel.physicalSpeakerID else { return false }
        let speakers = workspace.physicalSpeakers.filter {
            $0.endpointBinding?.deviceUID == channel.endpoint.deviceUID
                && $0.endpointBinding?.channel == channel.endpoint.channel
        }
        guard speakers.count == 1, speakers[0].id == speakerID else { return false }
        var outputOffset = 0
        var resolvedOutput: Int?
        for uid in router.configuration.selectedOutputDeviceUIDs {
            guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else { return false }
            if uid == channel.endpoint.deviceUID {
                guard channel.endpoint.channel > 0, channel.endpoint.channel <= device.outputChannelCount else { return false }
                resolvedOutput = outputOffset + channel.endpoint.channel - 1
                break
            }
            outputOffset += device.outputChannelCount
        }
        guard resolvedOutput == target.outputIndex, target.outputIndex >= 0 else { return false }
        if allowBassManagedSub && target.role.isLowFrequency,
           router.bassManagedSubOutputIndex == target.outputIndex,
           !router.bassManagementSettings.mains.isEmpty {
            return true
        }
        let inputs = router.configuration.matrixInputCount
        let start = target.outputIndex * inputs
        let end = start + inputs
        return inputs > 0 && start >= 0 && end <= router.configuration.matrixGains.count
            && router.configuration.matrixGains[start..<end].contains { abs($0) > 0.000_001 }
    }

    private func checkSweepBatchPair(channelID: String) async {
        guard let result = sweepBatchResults[channelID] else { return }
        guard result.sessionIDs.count == 2, result.errors.isEmpty,
              let anchorID = result.sessionIDs.last else {
            sweepBatchResults[channelID]?.status = L("未完成兩次新量測", "Two new takes not completed")
            sweepBatchResults[channelID]?.finished = true
            return
        }
        sweepBatchResults[channelID]?.status = L("離線重分析／重複性檢查", "Offline reanalysis / repeatability check")
        _ = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            evaluateRawESSRepeatability(containing: anchorID) { passed in
                continuation.resume(returning: passed)
            }
        }
        guard !Task.isCancelled else { return }
        let gate = rawESSExitGateReports.first {
            ESSBatchEvidence.matchesCurrentPair(captured: result.sessionIDs, checked: $0.sessionIDs)
        }
        let magnitudePassed = gate?.magnitudePassed == true
        sweepBatchResults[channelID]?.magnitudePassed = magnitudePassed
        sweepBatchResults[channelID]?.timingRepeatabilityPassed = gate?.timingPassed == true
        sweepBatchResults[channelID]?.finished = true
        sweepBatchResults[channelID]?.status = magnitudePassed
            ? L("幅頻可用 · 可設計 FIR", "Magnitude usable · Ready for FIR design")
            : L("幅頻品質未通過", "Magnitude quality failed")
        if let gate {
            sweepBatchResults[channelID]?.errors = gate.failureReasons
        } else {
            let groupID = workspace.measurementSessions.first(where: { $0.id == anchorID })
                .flatMap { ESSRepeatabilityAnalyzer.groupID(for: $0) }
            sweepBatchResults[channelID]?.errors = [groupID.flatMap { rawESSRepeatabilityErrors[$0] }
                ?? L("未取得本次兩個 session 的完整檢查結果；不採用歷史 PASS。", "Complete check results for both sessions in this run are unavailable; historical PASS is not reused.")]
        }
    }

    func startLowFrequencyCalibration(
        router: RouterStore,
        targets: [LevelCalibrationTarget],
        preferredReferenceChannelID: String?,
        eligibleReferenceChannelIDs: [String],
        delaySeconds: Int,
        levelSignalDBFS: Double,
        sweepSignalDBFS: Double,
        subSweepAttenuationDB: Double? = nil,
        applyCorrections: Bool = false
    ) {
        guard !isAnyCalibrationActive else { return }
        guard let microphoneUID = activeProfile.measurementInputDeviceUID else {
            lowFrequencyCalibrationPhase = .failed(L("請先指定 UMIK-1 Core Audio input。", "Select a UMIK-1 Core Audio input first."))
            return
        }
        let microphoneCurve: MicrophoneCalibrationCurve
        do {
            microphoneCurve = try activeMicrophoneCalibrationCurve()
        } catch {
            lowFrequencyCalibrationPhase = .failed(error.localizedDescription)
            return
        }
        let lowTargets = targets.filter {
            $0.role.automaticMeasurementPath == .dedicatedLowFrequency
        }
        guard !lowTargets.isEmpty, lowTargets.count == targets.count else {
            lowFrequencyCalibrationPhase = .failed(L("沒有已 routing、已勾選且標記為 LFE／SUB 的 output。", "No routed, included outputs assigned as LFE / SUB."))
            return
        }
        guard runCoordinator.begin(.lowFrequency) else { return }
        let runID = runCoordinator.runID

        let probeAttenuation = activeProfile.effectiveLowFrequencyLevelProbeAttenuationDB
        lowFrequencyCalibrationProgress = 0
        lowFrequencyCalibrationTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                self.lowFrequencyCalibrationTask = nil
            }
            do {
                if delaySeconds > 0 {
                    for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.lowFrequencyCalibrationPhase = .countdown(remaining)
                        try await Self.pause(seconds: 1)
                    }
                }

                self.lowFrequencyCalibrationPhase = .preparing
                try router.beginCalibrationAudio(measurementInputUID: microphoneUID)
                let sampleRate = router.configuration.sampleRate
                let microphonePoints = microphoneCurve.points
                let toneLevel = Float(min(-20, max(-60, levelSignalDBFS)) + probeAttenuation)
                let sweepLevel = min(-18, max(-50, sweepSignalDBFS)) + (subSweepAttenuationDB ?? 0)
                var results: [String: SweepAnalysisResult] = [:]

                for (offset, target) in lowTargets.enumerated() {
                    try Task.checkCancellation()
                    let position = offset + 1
                    let measurementBand = target.role.measurementSweepBand(sampleRate: sampleRate)

                    self.lowFrequencyCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: lowTargets.count,
                        stage: L("63 Hz 喚醒／預熱", "63 Hz wake-up / warm-up")
                    )
                    router.setCalibrationSignal(
                        output: target.outputIndex,
                        frequencyHz: Float(LowFrequencyCalibrationPolicy.levelToneFrequencyHz),
                        levelDBFS: toneLevel
                    )
                    try await Self.pause(seconds: LowFrequencyCalibrationPolicy.wakeDurationSeconds)
                    router.stopCalibrationSignal()
                    self.lowFrequencyCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: lowTargets.count,
                        stage: L("安靜等待／量測背景", "Quiet pause / measuring noise floor")
                    )
                    try await Self.pause(seconds: LowFrequencyCalibrationPolicy.postWakeQuietSeconds)
                    let noiseRMS = try await self.averageInputRMS(
                        router: router,
                        seconds: LowFrequencyCalibrationPolicy.backgroundMeasurementSeconds
                    )

                    router.setCalibrationSignal(
                        output: target.outputIndex,
                        frequencyHz: Float(LowFrequencyCalibrationPolicy.levelToneFrequencyHz),
                        levelDBFS: toneLevel
                    )
                    self.lowFrequencyCalibrationPhase = .measuring(
                        name: target.displayName,
                        index: position,
                        total: lowTargets.count,
                        stage: L("63 Hz Level／等待穩定", "63 Hz level / settling")
                    )
                    try await Self.pause(seconds: LowFrequencyCalibrationPolicy.signalSettleSeconds)
                    let signalRMS = try await self.averageInputRMS(
                        router: router,
                        seconds: LowFrequencyCalibrationPolicy.signalMeasurementSeconds
                    )
                    router.stopCalibrationSignal()
                    guard signalRMS > max(0.000_001, noiseRMS * 2) else {
                        throw NSError(
                            domain: "AudioMatrixRouter.LowFrequencyCalibration",
                            code: 60,
                            userInfo: [NSLocalizedDescriptionKey:
                                L("\(target.displayName) 的 63 Hz 測試音未高於背景噪音 6 dB；請提高 LFE Level 或檢查 routing。", "63 Hz test tone for \(target.displayName) is less than 6 dB above the noise floor; raise LFE level or check routing.")]
                        )
                    }
                    guard signalRMS < 0.7 else {
                        throw NSError(
                            domain: "AudioMatrixRouter.LowFrequencyCalibration",
                            code: 61,
                            userInfo: [NSLocalizedDescriptionKey:
                                L("\(target.displayName) 的 UMIK-1 input 太接近 clipping；請降低 LFE Level 或硬體增益。", "UMIK-1 input is too close to clipping for \(target.displayName); lower LFE level or hardware gain.")]
                        )
                    }
                    let acousticRMS = sqrt(max(
                        0.000_000_000_001,
                        signalRMS * signalRMS - noiseRMS * noiseRMS
                    ))
                    let rawLevelDBFS = 20 * log10(acousticRMS)
                    let microphoneCorrection = microphoneCurve.correctionDB(
                        at: LowFrequencyCalibrationPolicy.levelToneFrequencyHz
                    )
                    self.updateChannel(id: target.channelID) {
                        $0.automaticRelativeLevelDBFS = rawLevelDBFS - microphoneCorrection - probeAttenuation
                        $0.automaticMeasurementAt = Date()
                    }

                    let configuration = SweepMeasurementConfiguration(
                        sampleRate: sampleRate,
                        durationSeconds: LowFrequencyCalibrationPolicy.sweepDurationSeconds,
                        startFrequencyHz: measurementBand.startFrequencyHz,
                        endFrequencyHz: measurementBand.endFrequencyHz,
                        levelDBFS: sweepLevel,
                        preRollSeconds: LowFrequencyCalibrationPolicy.sweepPreRollSeconds,
                        tailSeconds: LowFrequencyCalibrationPolicy.sweepTailSeconds
                    )
                    let excitation = configuration.excitation()
                    let synchronizedProgram = try ESSClockSyncPilot.makeProgram(
                        sweep: excitation,
                        sampleRate: sampleRate,
                        pilotBand: .lowFrequency,
                        pilotLevelDBFS: subSweepAttenuationDB.map { min(LowFrequencyCalibrationPolicy.pilotLevelDBFS, sweepSignalDBFS) + $0 } ?? LowFrequencyCalibrationPolicy.pilotLevelDBFS
                    )
                    var successfulMeasurement: (
                        capture: [Float],
                        raw: SweepAnalysisResult,
                        effective: SweepAnalysisResult
                    )?
                    var firstAttemptError: String?

                    for attempt in 0...LowFrequencyCalibrationPolicy.retryCount {
                        do {
                            self.lowFrequencyCalibrationPhase = .measuring(
                                name: target.displayName,
                                index: position,
                                total: lowTargets.count,
                                stage: attempt == 0
                                    ? L("2 秒安靜段／4 秒低頻 ESS", "2 s quiet lead-in / 4 s low-frequency ESS")
                                    : L("自動重試 · 2 秒安靜段／4 秒低頻 ESS", "Auto retry · 2 s quiet lead-in / 4 s low-frequency ESS")
                            )
                            try router.startCalibrationSweep(
                                output: target.outputIndex,
                                excitation: synchronizedProgram.samples,
                                preRollFrames: configuration.preRollFrames,
                                tailFrames: configuration.tailFrames
                            )
                            let timeout = configuration.preRollSeconds
                                + Double(synchronizedProgram.samples.count) / sampleRate
                                + configuration.tailSeconds
                                + 3
                            let deadline = Date().addingTimeInterval(timeout)
                            while !router.calibrationSweepIsComplete {
                                try Task.checkCancellation()
                                guard Date() < deadline else {
                                    throw NSError(
                                        domain: "AudioMatrixRouter.LowFrequencyCalibration",
                                        code: 62,
                                        userInfo: [NSLocalizedDescriptionKey:
                                            L("\(target.displayName) 低頻掃頻錄音逾時。", "Low-frequency sweep recording timed out for \(target.displayName).")]
                                    )
                                }
                                try await Self.pause(seconds: 0.05)
                            }
                            let capture = router.copyCalibrationSweepCapture()
                            guard capture.reduce(Float.zero, { max($0, abs($1)) }) < 0.98 else {
                                throw NSError(
                                    domain: "AudioMatrixRouter.LowFrequencyCalibration",
                                    code: 63,
                                    userInfo: [NSLocalizedDescriptionKey:
                                        L("\(target.displayName) 的 UMIK-1 錄音 clipping；請降低 LFE sweep level 或麥克風 input gain。", "UMIK-1 recording clipped for \(target.displayName); lower LFE sweep level or microphone input gain.")]
                                )
                            }
                            self.lowFrequencyCalibrationPhase = .measuring(
                                name: target.displayName,
                                index: position,
                                total: lowTargets.count,
                                stage: L("FFT／pilot 同步分析", "FFT / pilot sync analysis")
                            )
                            let rawResult = try await Task.detached(priority: .userInitiated) {
                                try SweepMeasurementAnalyzer.analyze(
                                    excitation: excitation,
                                    capture: capture,
                                    preRollFrames: configuration.preRollFrames
                                        + synchronizedProgram.sweepRange.lowerBound,
                                    sampleRate: sampleRate,
                                    lowFrequencyRole: true,
                                    analysisFrequencyRange: measurementBand.startFrequencyHz
                                        ... measurementBand.endFrequencyHz,
                                    microphoneCalibration: microphonePoints,
                                    qualityPreRollFrames: configuration.preRollFrames,
                                    qualitySignalStartFrames: configuration.preRollFrames
                                        + synchronizedProgram.sweepRange.lowerBound
                                )
                            }.value
                            let effectiveResult = try await Task.detached(priority: .userInitiated) {
                                try Self.clockCorrectedAnalysis(
                                    synchronizedProgram: synchronizedProgram,
                                    rawCapture: capture,
                                    rawAnalysis: rawResult,
                                    analysisPreRollFrames: configuration.preRollFrames
                                        + synchronizedProgram.sweepRange.lowerBound,
                                    qualityPreRollFrames: configuration.preRollFrames,
                                    sampleRate: sampleRate,
                                    lowFrequencyRole: true,
                                    analysisFrequencyRange: measurementBand.startFrequencyHz
                                        ... measurementBand.endFrequencyHz,
                                    microphoneCalibration: microphonePoints,
                                    requireTimingGrade: true
                                )
                            }.value
                            guard effectiveResult.timingConfidence >= 0.20 else {
                                throw NSError(
                                    domain: "AudioMatrixRouter.LowFrequencyCalibration",
                                    code: 64,
                                    userInfo: [NSLocalizedDescriptionKey:
                                        L("\(target.displayName) impulse confidence 太低；請提高 LFE sweep level 或降低背景噪音。", "Impulse confidence too low for \(target.displayName); raise LFE sweep level or reduce background noise.")]
                                )
                            }
                            successfulMeasurement = (capture, rawResult, effectiveResult)
                            break
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            router.stopCalibrationSweep()
                            let nsError = error as NSError
                            let fixedConfigurationFailure = nsError.domain
                                == "AudioMatrixRouter.Calibration"
                                && (42...45).contains(nsError.code)
                            let shouldRetry = LowFrequencyCalibrationPolicy.shouldRetry(
                                failedAttemptIndex: attempt,
                                permanentFailure: fixedConfigurationFailure
                                    || (nsError.domain
                                        == "AudioMatrixRouter.LowFrequencyCalibration"
                                        && nsError.code == 63)
                            )
                            if !shouldRetry {
                                let prefix = firstAttemptError.map {
                                    L("第一次：\($0)；重試：", "First attempt: \($0); retry: ")
                                } ?? ""
                                throw NSError(
                                    domain: "AudioMatrixRouter.LowFrequencyCalibration",
                                    code: 65,
                                    userInfo: [NSLocalizedDescriptionKey:
                                        "\(prefix)\(error.localizedDescription)"]
                                )
                            }
                            firstAttemptError = error.localizedDescription
                            self.lowFrequencyCalibrationPhase = .measuring(
                                name: target.displayName,
                                index: position,
                                total: lowTargets.count,
                                stage: L("第一次未通過，安靜 2 秒後自動重試", "First attempt failed; pausing 2 s before auto retry")
                            )
                            try await Self.pause(seconds: 2)
                        }
                    }

                    guard let measurement = successfulMeasurement else {
                        throw NSError(
                            domain: "AudioMatrixRouter.LowFrequencyCalibration",
                            code: 66,
                            userInfo: [NSLocalizedDescriptionKey: L("低頻量測沒有產生可用結果。", "Low-frequency measurement produced no usable result.")]
                        )
                    }
                    try self.persistRawSweepSession(
                        target: target,
                        configuration: configuration,
                        synchronizedProgram: synchronizedProgram,
                        capture: measurement.capture,
                        result: measurement.raw,
                        microphoneUID: microphoneUID
                    )
                    results[target.channelID] = measurement.effective
                    self.updateChannel(id: target.channelID) {
                        $0.automaticESSMeasurementSessionID = nil
                        $0.automaticArrivalMilliseconds = measurement.effective.arrivalMilliseconds
                        $0.automaticImpulsePositive = measurement.effective.impulsePositive
                        $0.automaticTimingConfidence = measurement.effective.timingConfidence
                        $0.automaticTimingAt = Date()
                        $0.frequencyResponse = measurement.effective.frequencyResponse
                    }
                    self.lowFrequencyCalibrationProgress = Double(position) / Double(lowTargets.count)
                }

                if applyCorrections && lowTargets.count > 1 { self.matchAutomaticLevels(targets: lowTargets) }
                let referenceName = applyCorrections ? self.applyDedicatedLowFrequencyTiming(
                    targets: lowTargets,
                    results: results,
                    preferredReferenceID: preferredReferenceChannelID,
                    eligibleReferenceIDs: Set(eligibleReferenceChannelIDs)
                ) : nil
                self.lowFrequencyCalibrationPhase = .completed(
                    count: results.count,
                    timingReference: referenceName
                )
            } catch is CancellationError {
                self.lowFrequencyCalibrationPhase = .cancelled
            } catch {
                self.lowFrequencyCalibrationPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelLowFrequencyCalibration(router: RouterStore) {
        lowFrequencyCalibrationTask?.cancel()
        runCoordinator.finish(router: router)
        lowFrequencyCalibrationPhase = .cancelled
    }

    func resetLowFrequencyCalibrationStatus() {
        guard !isLowFrequencyCalibrationActive else { return }
        lowFrequencyCalibrationPhase = .idle
        lowFrequencyCalibrationProgress = 0
    }

    func startFIRVerification(
        router: RouterStore,
        filterID: FIRFilterID,
        delaySeconds: Int,
        compensatePreTrim: Bool = false,
        maximumSignalDBFS: Double = BeforeAfterDRCVerifier.maximumCompensatedSweepLevelDBFS
    ) {
        guard !isAnyCalibrationActive else { return }
        guard let filter = workspace.firFilters.first(where: { $0.id == filterID }),
              filter.minimumPhaseDesign != nil,
              let source = workspace.measurementSessions.first(where: {
                  $0.id == filter.measurementSessionID
              }),
              let sourceDuration = source.sweepDurationSeconds,
              let sourceStart = source.sweepStartFrequencyHz,
              let sourceEnd = source.sweepEndFrequencyHz,
              let sourceLevel = source.sweepLevelDBFS,
              let sourcePreRoll = source.preRollFrames,
              let sourceTail = source.tailFrames,
              let microphoneUID = activeProfile.measurementInputDeviceUID else {
            firVerificationPhase = .failed(
                L("缺少 filter design、來源 sweep provenance 或目前量測麥克風。", "Missing filter design, source sweep provenance, or current measurement microphone.")
            )
            return
        }
        guard activeProfile.microphoneOrientation == source.microphoneOrientation,
              microphoneUID == source.microphoneInputDeviceUID,
              activeMicrophoneCalibrationAsset()?.id
                == source.microphoneCalibrationAssetID,
              activeProfile.measurementPositionID == source.measurementPositionID else {
            firVerificationPhase = .failed(
                L("目前 UMIK-1、方向、calibration file 或量測位置與 before session 不同。", "Current UMIK-1, orientation, calibration file, or listening position differs from the before session.")
            )
            return
        }
        guard let deployment = router.controller.stagedFIRPlaybackDeployment else {
            firVerificationPhase = .failed(
                L("請先在 FIR／Playback 頁以這個 filter 建立並 Stage bank；不必先啟動 Router。", "Build and stage a bank with this filter on the FIR / Playback page first; Router does not need to be running.")
            )
            return
        }
        let staging: FIRVerificationStagingContext
        do {
            staging = try FIRVerificationStagingValidator.validate(
                filter: filter,
                sourceSession: source,
                deployment: deployment
            )
        } catch {
            firVerificationPhase = .failed(error.localizedDescription)
            return
        }
        guard let channel = activeProfile.channels.first(where: {
            $0.physicalSpeakerID == filter.physicalSpeakerID
                && $0.endpoint.deviceUID == filter.endpointBinding.deviceUID
                && $0.endpoint.channel == filter.endpointBinding.channel
        }) else {
            firVerificationPhase = .failed(L("Active profile 找不到 filter 對應的輸出聲道。", "Output channel for this filter was not found in the active profile."))
            return
        }
        let target = LevelCalibrationTarget(
            channelID: channel.id,
            displayName: "\(channel.role?.shortLabel ?? "OUT") · \(channel.deviceName) · \(channel.channelName)",
            outputIndex: staging.logicalOutputIndex,
            role: channel.role ?? .fullRangeOther
        )
        let acousticReference: LevelCalibrationTarget?
        if let endpoint = source.acousticReferenceEndpoint {
            acousticReference = workbenchTargets(router: router).first { candidate in
                activeProfile.channels.contains { $0.id == candidate.channelID
                    && $0.endpoint.deviceUID == endpoint.deviceUID && $0.endpoint.channel == endpoint.channel }
            }
            guard let acousticReference, !acousticReference.role.isLowFrequency else {
                firVerificationPhase = .failed(L("Before 使用的全頻 pilot 參考已失效；請恢復相同 routing，不會改由 LFE 播放 pilot。", "The full-range pilot reference used in Before is no longer valid; restore the same routing rather than playing the pilot through LFE."))
                return
            }
        } else { acousticReference = nil }
        let effectiveAfterSweepLevel = BeforeAfterDRCVerifier.effectiveAfterSweepLevelDBFS(
            sourceLevelDBFS: sourceLevel,
            appliedInputTrimDB: staging.inputTrimDB,
            isLowFrequency: target.role.isLowFrequency,
            compensatePreTrim: compensatePreTrim,
            maximumAllowedDBFS: maximumSignalDBFS
        )
        let configuration = SweepMeasurementConfiguration(
            sampleRate: source.sampleRate,
            durationSeconds: sourceDuration,
            startFrequencyHz: sourceStart,
            endFrequencyHz: sourceEnd,
            levelDBFS: effectiveAfterSweepLevel,
            preRollSeconds: Double(sourcePreRoll) / source.sampleRate,
            tailSeconds: Double(sourceTail) / source.sampleRate
        )
        let microphoneCurve: MicrophoneCalibrationCurve
        do {
            microphoneCurve = try activeMicrophoneCalibrationCurve()
        } catch {
            firVerificationPhase = .failed(error.localizedDescription)
            return
        }
        guard runCoordinator.begin(.firVerification) else { return }
        let runID = runCoordinator.runID
        firVerificationTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                self.runCoordinator.finish(router: router, expectedRunID: runID)
                self.firVerificationTask = nil
            }
            do {
                if delaySeconds > 0 {
                    for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                        try Task.checkCancellation()
                        self.firVerificationPhase = .countdown(remaining)
                        try await Self.pause(seconds: 1)
                    }
                }
                self.firVerificationPhase = .preparing
                let excitation = configuration.excitation()
                let program = try ESSClockSyncPilot.makeProgram(
                    sweep: excitation,
                    sampleRate: configuration.sampleRate,
                    pilotBand: source.acousticReferenceEndpoint == nil
                        && RawESSAnalyzerVersion.usesRoleBandPilot(source.analyzerVersion)
                        && target.role.isLowFrequency ? .lowFrequency : .fullRange,
                    guardDurationSeconds: Double((source.analysisSweepStartFrame ?? 0)
                        - (source.clockSyncPilotFrameCount ?? 0)) / source.sampleRate,
                    pilotLevelDBFS: source.acousticPilotLevelDBFS ?? (target.role.isLowFrequency ? -30 : -24)
                )
                guard program.sweepRange.lowerBound == source.analysisSweepStartFrame,
                      program.sweepRange.count == source.analysisSweepFrameCount,
                      program.pilot.count == source.clockSyncPilotFrameCount,
                      program.leadingPilotRange.lowerBound
                        == source.clockSyncLeadingPilotStartFrame,
                      program.trailingPilotRange.lowerBound
                        == source.clockSyncTrailingPilotStartFrame else {
                    throw NSError(
                        domain: "AudioMatrixRouter.FIRVerification",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey:
                            L("目前 ESS/pilot generator 無法逐項重建 before session；已拒絕不等條件比較。", "Current ESS/pilot generator cannot reproduce the before session identically; unequal comparison rejected.")]
                    )
                }
                try router.beginCalibrationAudio(
                    measurementInputUID: microphoneUID,
                    verificationFilterID: filter.id
                )
                try await Self.pause(seconds: 0.2)
                let readiness = router.controller.playbackFIRDiagnostics
                guard readiness.installed,
                      readiness.currentWetMix >= 0.999,
                      readiness.targetWetMix >= 0.999,
                      readiness.automaticDryFallbackCount == 0,
                      readiness.overloadSampleCount == 0,
                      readiness.nonFiniteSampleCount == 0 else {
                    throw NSError(
                        domain: "AudioMatrixRouter.FIRVerification",
                        code: 5,
                        userInfo: [NSLocalizedDescriptionKey: String(
                            format: L("After sweep 前 FIR 未穩定：installed=%@ current=%.3f target=%.3f fallback=%llu overload=%llu nonFinite=%llu。尚未播放 sweep。", "FIR was not settled before After sweep: installed=%@ current=%.3f target=%.3f fallback=%llu overload=%llu nonFinite=%llu. Sweep not played."),
                            readiness.installed ? "true" : "false",
                            readiness.currentWetMix,
                            readiness.targetWetMix,
                            readiness.automaticDryFallbackCount,
                            readiness.overloadSampleCount,
                            readiness.nonFiniteSampleCount
                        )]
                    )
                }
                if target.role.isLowFrequency, let reference = acousticReference {
                    self.firVerificationPhase = .measuring(L("主聲道 pilot 預檢；低頻 After ESS 保持靜音", "Main-channel pilot preflight; low-frequency After ESS muted"))
                    try await self.preflightAcousticReference(router: router, target: target,
                        reference: reference, configuration: configuration, program: program)
                }
                self.firVerificationPhase = .measuring(
                    "\(target.displayName) · 100% wet after sweep"
                )
                try router.startCalibrationSweep(
                    output: target.outputIndex,
                    excitation: program.samples,
                    preRollFrames: configuration.preRollFrames,
                    tailFrames: configuration.tailFrames,
                    referenceOutput: acousticReference?.outputIndex,
                    targetRange: acousticReference == nil ? nil : program.sweepRange
                )
                let timeout = configuration.preRollSeconds
                    + Double(program.samples.count) / configuration.sampleRate
                    + configuration.tailSeconds + 3
                let deadline = Date().addingTimeInterval(timeout)
                while !router.calibrationSweepIsComplete {
                    try Task.checkCancellation()
                    guard Date() < deadline else {
                        throw NSError(
                            domain: "AudioMatrixRouter.FIRVerification",
                            code: 2,
                            userInfo: [NSLocalizedDescriptionKey: L("After sweep 錄音逾時。", "After sweep recording timed out.")]
                        )
                    }
                    try await Self.pause(seconds: 0.05)
                }
                let capture = router.copyCalibrationSweepCapture()
                let capturedInputs = try self.persistCapturedInputs(target: target,
                    configuration: configuration, program: program, capture: capture, reference: acousticReference)
                self.firVerificationPhase = .measuring(L("FFT deconvolution／品質檢查", "FFT deconvolution / quality check"))
                let rawResult = try await Task.detached(priority: .userInitiated) {
                    try SweepMeasurementAnalyzer.analyze(
                        excitation: excitation,
                        capture: capture,
                        preRollFrames: configuration.preRollFrames
                            + program.sweepRange.lowerBound,
                        sampleRate: configuration.sampleRate,
                        lowFrequencyRole: target.role.isLowFrequency,
                        analysisFrequencyRange: configuration.startFrequencyHz
                            ... configuration.endFrequencyHz,
                        microphoneCalibration: microphoneCurve.points,
                        qualityPreRollFrames: configuration.preRollFrames,
                        qualitySignalStartFrames: configuration.preRollFrames
                            + program.sweepRange.lowerBound
                    )
                }.value
                guard rawResult.quality.passed else {
                    throw NSError(
                        domain: "AudioMatrixRouter.FIRVerification",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: String(
                            format: L("After capture 品質未通過：peak %.2f dBFS · clipped %d · SNR %.1f dB。", "After capture failed quality check: peak %.2f dBFS · clipped %d · SNR %.1f dB."),
                            rawResult.quality.capturePeakDBFS,
                            rawResult.quality.clippedSampleCount,
                            rawResult.quality.signalToNoiseDB
                        )]
                    )
                }
                _ = try await Task.detached(priority: .userInitiated) {
                    try Self.clockCorrectedAnalysis(
                        synchronizedProgram: program,
                        rawCapture: capture,
                        rawAnalysis: rawResult,
                        analysisPreRollFrames: configuration.preRollFrames
                            + program.sweepRange.lowerBound,
                        qualityPreRollFrames: configuration.preRollFrames,
                        sampleRate: configuration.sampleRate,
                        lowFrequencyRole: target.role.isLowFrequency,
                        analysisFrequencyRange: configuration.startFrequencyHz
                            ... configuration.endFrequencyHz,
                        microphoneCalibration: microphoneCurve.points,
                        requireTimingGrade: true,
                        fixedReference: source.acousticReferenceEndpoint != nil
                    )
                }.value
                let realtime = router.controller.playbackFIRDiagnostics
                guard realtime.installed,
                      realtime.currentWetMix >= 0.999,
                      realtime.targetWetMix >= 0.999,
                      realtime.automaticDryFallbackCount == 0,
                      realtime.overloadSampleCount == 0,
                      realtime.nonFiniteSampleCount == 0 else {
                    throw NSError(
                        domain: "AudioMatrixRouter.FIRVerification",
                        code: 4,
                        userInfo: [NSLocalizedDescriptionKey:
                            L("量測期間 FIR 未維持 100% wet，或觸發 overload／non-finite fallback。", "FIR did not remain at 100% wet during measurement, or triggered an overload / non-finite fallback.")]
                    )
                }
                let provenance = try self.persistRawSweepSession(
                    target: target,
                    configuration: configuration,
                    synchronizedProgram: program,
                    capture: capture,
                    result: rawResult,
                    microphoneUID: microphoneUID,
                    appliedFIR: .init(
                        filterID: filter.id,
                        coefficientChecksum: filter.coefficientChecksum,
                        wetMix: realtime.currentWetMix,
                        inputTrimDB: staging.inputTrimDB,
                        sourceSessionID: source.id
                    ),
                    acousticReference: acousticReference,
                    pilotLevelDBFS: source.acousticPilotLevelDBFS,
                    conditionSignature: source.measurementConditionSignature,
                    existingInputs: capturedInputs,
                    analyzerVersion: source.analyzerVersion
                )
                self.firVerificationPhase = .reanalyzing(provenance.id)
                self.reanalyzeRawESSSession(provenance.id)
                self.firVerificationPhase = .completed(provenance.id)
            } catch is CancellationError {
                self.firVerificationPhase = .cancelled
            } catch {
                self.firVerificationPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelFIRVerification(router: RouterStore) {
        firVerificationTask?.cancel()
        runCoordinator.finish(router: router)
        firVerificationPhase = .cancelled
    }

    func resetFIRVerificationStatus() {
        guard !isFIRVerificationActive else { return }
        firVerificationPhase = .idle
    }

    func reanalyzeRawESSSession(_ id: MeasurementSessionID) {
        guard !rawESSReanalysisRunning.contains(id),
              let session = workspace.measurementSessions.first(where: { $0.id == id }) else {
            return
        }
        let prepared: PreparedRawESSReanalysis
        do {
            prepared = try prepareRawESSReanalysis(session)
        } catch {
            rawESSReanalysisErrors[id] = error.localizedDescription
            return
        }
        rawESSReanalysisRunning.insert(id)
        rawESSReanalysisErrors[id] = nil
        Task { @MainActor [weak self] in
            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    try RawESSSessionReanalyzer.reanalyze(
                        session: prepared.session,
                        assets: prepared.assets,
                        assetsDirectoryURL: prepared.assetsDirectoryURL,
                        microphoneCalibration: prepared.microphoneCalibration,
                        lowFrequencyRole: prepared.lowFrequencyRole
                    )
                }.value
                self?.rawESSReanalysisReports[id] = report
            } catch {
                self?.rawESSReanalysisErrors[id] = error.localizedDescription
            }
            self?.rawESSReanalysisRunning.remove(id)
        }
    }

    func evaluateRawESSRepeatability(
        containing sessionID: MeasurementSessionID,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let anchor = workspace.measurementSessions.first(where: { $0.id == sessionID }),
              let groupID = ESSRepeatabilityAnalyzer.groupID(for: anchor),
              !rawESSRepeatabilityRunning.contains(groupID) else { completion?(false); return }
        let sessions = ESSRepeatabilityAnalyzer.latestPair(in: workspace.measurementSessions.filter {
            ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID
        })
        guard sessions.count >= 2 else {
            rawESSRepeatabilityErrors[groupID] = L("同一條件至少需要兩次 raw ESS measurement。", "At least two raw ESS measurements under the same conditions are required.")
            completion?(false)
            return
        }
        let prepared: [PreparedRawESSReanalysis]
        do {
            prepared = try sessions.map(prepareRawESSReanalysis)
        } catch {
            rawESSRepeatabilityErrors[groupID] = error.localizedDescription
            completion?(false)
            return
        }
        rawESSRepeatabilityRunning.insert(groupID)
        rawESSRepeatabilityErrors[groupID] = nil
        Task { @MainActor [weak self] in
            var completedCheck = false
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    var reports: [RawESSReanalysisReport] = []
                    reports.reserveCapacity(prepared.count)
                    for item in prepared {
                        reports.append(try RawESSSessionReanalyzer.reanalyze(
                            session: item.session,
                            assets: item.assets,
                            assetsDirectoryURL: item.assetsDirectoryURL,
                            microphoneCalibration: item.microphoneCalibration,
                            lowFrequencyRole: item.lowFrequencyRole
                        ))
                    }
                    let repeatability = try ESSRepeatabilityAnalyzer.evaluate(
                        groupID: groupID,
                        reports: reports
                    )
                    return (reports, repeatability)
                }.value
                for report in result.0 {
                    self?.rawESSReanalysisReports[report.sessionID] = report
                }
                self?.rawESSRepeatabilityReports[groupID] = result.1
                completedCheck = true
            } catch {
                self?.rawESSRepeatabilityErrors[groupID] = error.localizedDescription
            }
            self?.rawESSRepeatabilityRunning.remove(groupID)
            completion?(completedCheck && self?.drcMagnitudeEligibleMeasurementSessionIDs.contains(sessionID) == true)
        }
    }

    private func prepareRawESSReanalysis(
        _ session: MeasurementProvenance
    ) throws -> PreparedRawESSReanalysis {
        guard let microphoneAssetID = session.microphoneCalibrationAssetID,
              let microphoneAsset = workspace.profiles
                .flatMap(\.assets)
                .first(where: { $0.id == microphoneAssetID && $0.kind == .microphoneCalibration })
        else {
            throw NSError(
                domain: "AudioMatrixRouter.RawESSReanalysis",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L("找不到 session 綁定的 UMIK calibration asset。", "UMIK calibration asset bound to this session was not found.")]
            )
        }
        let curve = try MicrophoneCalibrationCurve(
            contentsOf: persistence.assetsDirectoryURL
                .appendingPathComponent(microphoneAsset.storedFilename)
        )
        var seenAssetIDs = Set<UUID>()
        let assets = workspace.profiles.flatMap(\.assets).filter {
            seenAssetIDs.insert($0.id).inserted
        }
        return .init(
            session: session,
            assets: assets,
            assetsDirectoryURL: persistence.assetsDirectoryURL,
            microphoneCalibration: curve.points,
            lowFrequencyRole: workspace.physicalSpeakers
                .first(where: { $0.id == session.physicalSpeakerID })?
                .role?.isLowFrequency == true
        )
    }

    func syncEndpoints(_ candidates: [CalibrationEndpointCandidate]) {
        updateActiveProfile { profile in
            for candidate in candidates {
                if let index = profile.channels.firstIndex(where: { $0.id == candidate.endpoint.id }) {
                    profile.channels[index].deviceName = candidate.deviceName
                    profile.channels[index].channelName = candidate.channelName
                    if profile.channels[index].inclusionIsManual != true {
                        profile.channels[index].isIncluded = candidate.isRouted
                        profile.channels[index].inclusionIsManual = false
                    }
                } else {
                    profile.channels.append(CalibrationChannel(
                        endpoint: candidate.endpoint,
                        deviceName: candidate.deviceName,
                        channelName: candidate.channelName,
                        isIncluded: candidate.isRouted,
                        inclusionIsManual: false
                    ))
                }
            }
        }
    }

    func addFilter(channelID: String) {
        updateChannel(id: channelID) { $0.filters.append(CalibrationFilter()) }
    }

    func updateFilter(channelID: String, filterID: UUID, _ body: (inout CalibrationFilter) -> Void) {
        updateChannel(id: channelID) { channel in
            guard let index = channel.filters.firstIndex(where: { $0.id == filterID }) else { return }
            body(&channel.filters[index])
        }
    }

    func removeFilter(channelID: String, filterID: UUID) {
        updateChannel(id: channelID) { $0.filters.removeAll { $0.id == filterID } }
    }

    func importAsset(kind: CalibrationAssetKind, endpointID: String?) {
        let panel = NSOpenPanel()
        panel.title = L("匯入 \(kind.title)", "Import \(kind.title)")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = allowedExtensions(for: kind).compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }

        do {
            let assets = try panel.urls.map {
                try persistence.copyAsset(from: $0, kind: kind, endpointID: endpointID)
            }
            updateActiveProfile { $0.assets.append(contentsOf: assets) }
        } catch {
            lastError = L("匯入失敗：\(error.localizedDescription)", "Import failed: \(error.localizedDescription)")
        }
    }

    func importMicrophoneCalibration(_ orientation: CalibrationMicrophoneOrientation) {
        let panel = NSOpenPanel()
        panel.title = L("選擇 UMIK-1 \(orientation.shortTitle) calibration file", "Select UMIK-1 \(orientation.shortTitle) calibration file")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["txt", "cal"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let validation = try validateMicrophoneCalibrationFile(url, orientation: orientation)
            let oldID = orientation == .onAxis
                ? activeProfile.regularCalibrationAssetID
                : activeProfile.ninetyDegreeCalibrationAssetID
            var asset = try persistence.copyAsset(
                from: url,
                kind: .microphoneCalibration,
                endpointID: "microphone:\(orientation.rawValue)"
            )
            asset.notes = validation
            updateActiveProfile { profile in
                profile.assets.append(asset)
                if orientation == .onAxis {
                    profile.regularCalibrationAssetID = asset.id
                } else {
                    profile.ninetyDegreeCalibrationAssetID = asset.id
                }
                profile.microphoneCalibrationFilename = asset.displayName
            }
            if let oldID,
               let oldAsset = activeProfile.assets.first(where: { $0.id == oldID }),
               oldAsset.id != asset.id {
                removeAsset(oldAsset)
            }
        } catch {
            lastError = L("Mic calibration file 匯入失敗：\(error.localizedDescription)", "Failed to import microphone calibration file: \(error.localizedDescription)")
        }
    }

    func removeAsset(_ asset: CalibrationAsset) {
        do {
            updateActiveProfile { $0.assets.removeAll { $0.id == asset.id } }
            let stillReferenced = workspace.profiles
                .flatMap(\.assets)
                .contains { $0.storedFilename == asset.storedFilename }
            if !stillReferenced { try persistence.removeAssetFile(asset) }
        } catch {
            lastError = L("移除失敗：\(error.localizedDescription)", "Failed to remove: \(error.localizedDescription)")
        }
    }

    func installFIRValidationFixtures(
        allowedOutputDeviceUIDs: Set<String>,
        sampleRate: Double
    ) throws -> Int {
        guard sampleRate >= 8_000, sampleRate <= 384_000 else {
            throw NSError(
                domain: "AudioMatrixRouter.FIRValidationFixture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L("Engine sample rate 無效。", "Invalid engine sample rate.")]
            )
        }
        let allEligible = workspace.physicalSpeakers.filter { speaker in
            guard let endpoint = speaker.endpointBinding else { return false }
            return (speaker.role ?? .unassigned) != .unassigned
                && allowedOutputDeviceUIDs.contains(endpoint.deviceUID)
        }
        var seenEndpoints = Set<String>()
        for speaker in allEligible {
            guard let endpoint = speaker.endpointBinding else { continue }
            let key = "\(endpoint.deviceUID)#\(endpoint.channel)"
            guard seenEndpoints.insert(key).inserted else {
                throw NSError(
                    domain: "AudioMatrixRouter.FIRValidationFixture",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: L("重複指派的輸出 endpoint：\(key)。", "Duplicate output endpoint assignment: \(key).")]
                )
            }
        }
        let eligible = Array(allEligible.prefix(FIRValidationFixture.maximumLaneCount))
        guard !eligible.isEmpty else {
            throw NSError(
                domain: "AudioMatrixRouter.FIRValidationFixture",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: L("沒有已指派到目前 Matrix 輸出裝置的實體喇叭。", "No physical speakers are assigned to the current Matrix output devices.")]
            )
        }
        let availableAssetIDs = Set(workspace.profiles.flatMap(\.assets).map(\.id))
        let targets = eligible.filter { speaker in
            guard let endpoint = speaker.endpointBinding else { return false }
            return !workspace.firFilters.contains { filter in
                !filter.isValidationFixture
                    && filter.physicalSpeakerID == speaker.id
                    && filter.endpointBinding == endpoint
                    && abs(filter.sampleRate - sampleRate) < 0.5
                    && availableAssetIDs.contains(filter.coefficientAssetID)
            }
        }
        guard !targets.isEmpty else { return 0 }

        let targetSpeakerIDs = Set(targets.map(\.id))
        let replacedFixtures = workspace.firFilters.filter {
            $0.isValidationFixture
                && targetSpeakerIDs.contains($0.physicalSpeakerID)
                && abs($0.sampleRate - sampleRate) < 0.5
        }
        let replacedAssetIDs = Set(replacedFixtures.map(\.coefficientAssetID))
        let replacedAssets = workspace.profiles.flatMap(\.assets).filter {
            replacedAssetIDs.contains($0.id)
        }
        var createdAssets: [CalibrationAsset] = []
        var createdFilters: [FIRFilterProvenance] = []
        let coefficients = FIRValidationFixture.coefficients()
        do {
            for speaker in targets {
                guard let endpoint = speaker.endpointBinding else { continue }
                var stored = try persistence.writeFIRCoefficientAsset(
                    coefficients: coefficients,
                    sampleRate: sampleRate,
                    displayName: "Validation Unity FIR · \(speaker.name)",
                    endpointID: "\(endpoint.deviceUID)#\(endpoint.channel)"
                )
                stored.metadata.notes = "VALIDATION ONLY · unity impulse · 32,768 taps · SHA-256 \(stored.asset.checksum)"
                createdAssets.append(stored.metadata)
                createdFilters.append(FIRFilterProvenance(
                    physicalSpeakerID: speaker.id,
                    endpointBinding: endpoint,
                    sampleRate: sampleRate,
                    measurementSessionID: FIRValidationFixture.syntheticMeasurementSessionID,
                    microphoneCalibrationAssetID: nil,
                    solverVersion: FIRValidationFixture.solverVersion,
                    coefficientAssetID: stored.metadata.id,
                    coefficientChecksum: stored.asset.checksum,
                    tapCount: stored.asset.tapCount
                ))
            }
            var copy = workspace
            copy.firFilters.removeAll { filter in
                replacedFixtures.contains(where: { $0.id == filter.id })
            }
            for index in copy.profiles.indices {
                copy.profiles[index].assets.removeAll { replacedAssetIDs.contains($0.id) }
            }
            guard let activeIndex = copy.profiles.firstIndex(where: { $0.id == copy.activeProfileID }) else {
                throw NSError(
                    domain: "AudioMatrixRouter.FIRValidationFixture",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: L("找不到 active calibration profile。", "Active calibration profile not found.")]
                )
            }
            copy.profiles[activeIndex].assets.append(contentsOf: createdAssets)
            copy.firFilters.append(contentsOf: createdFilters)
            copy.normalize()
            saveTask?.cancel()
            saveTask = nil
            try persistenceQueue.sync { try persistence.save(copy) }
            workspace = copy
            for asset in replacedAssets { try? persistence.removeAssetFile(asset) }
            return createdFilters.count
        } catch {
            for asset in createdAssets { try? persistence.removeAssetFile(asset) }
            throw error
        }
    }

    /// Persists an admitted offline solver result without staging or engaging
    /// it. Existing filters remain available for rollback; the bank planner
    /// deterministically selects the newest compatible non-fixture filter.
    func saveMinimumPhaseFIR(
        sessionID: MeasurementSessionID,
        configuration: MinimumPhaseDRCConfiguration,
        result: MinimumPhaseDRCResult,
        headroomDesignReceipt: OutputGainLedger? = nil, trialRunID: UUID? = nil
    ) throws -> FIRFilterProvenance {
        guard let session = workspace.measurementSessions.first(where: { $0.id == sessionID }),
              let speaker = workspace.physicalSpeakers.first(where: {
                  $0.id == session.physicalSpeakerID
              }),
              let reanalysis = rawESSReanalysisReports[sessionID],
              let groupID = ESSRepeatabilityAnalyzer.groupID(for: session) else {
            throw NSError(
                domain: "AudioMatrixRouter.MinimumPhaseFIR",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    L("找不到目前 session、實體喇叭或 reanalysis 資料。", "Current session, physical speaker, or reanalysis data not found.")]
            )
        }
        let groupSessions = ESSRepeatabilityAnalyzer.latestPair(in: workspace.measurementSessions.filter {
            ESSRepeatabilityAnalyzer.groupID(for: $0) == groupID
        })
        let gate = RawESSExitGateAnalyzer.evaluate(
            groupID: groupID,
            sessions: groupSessions,
            reanalysisReports: groupSessions.compactMap { rawESSReanalysisReports[$0.id] },
            repeatabilityReport: rawESSRepeatabilityReports[groupID]
        )
        var plan = try MinimumPhaseFIRAdmission.validate(
            session: session,
            speaker: speaker,
            exitGateReport: gate,
            reanalysisReport: reanalysis,
            configuration: configuration,
            result: result
        )
        if let receipt = headroomDesignReceipt, !receipt.isValid {
            throw NSError(domain: "AudioMatrixRouter.MinimumPhaseFIR", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: L("Headroom 設計帳目無效；不保存預覽。", "Headroom design ledger is invalid; preview not saved.")])
        }
        plan.designProvenance.headroomDesignReceipt = headroomDesignReceipt

        let endpointID = "\(plan.endpointBinding.deviceUID)#\(plan.endpointBinding.channel)"
        var stored = try persistence.writeFIRCoefficientAsset(
            coefficients: plan.coefficients,
            sampleRate: plan.sampleRate,
            displayName: "Minimum-phase DRC · \(speaker.name)",
            endpointID: endpointID
        )
        do {
            let fileURL = persistence.assetsDirectoryURL
                .appendingPathComponent(stored.metadata.storedFilename)
            let verified = try FIRCoefficientAssetCodec.load(
                from: fileURL,
                expectedChecksum: stored.asset.checksum,
                expectedSampleRate: plan.sampleRate,
                expectedTapCount: plan.coefficients.count
            )
            guard verified.coefficients == plan.coefficients else {
                throw NSError(
                    domain: "AudioMatrixRouter.MinimumPhaseFIR",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey:
                        L("FIR 寫入後重新解碼的 coefficient 不一致。", "Re-decoded FIR coefficients do not match after writing.")]
                )
            }
            stored.metadata.notes = String(
                format: "0.11 admitted · %@ · designed +%.2f dB · realized +%.2f dB · trim %.2f dB · prediction %.3f RMS / %.3f max dB · SHA-256 %@",
                MinimumPhaseFIRAdmission.solverVersion,
                plan.designProvenance.maximumDesignedBoostDB,
                plan.designProvenance.maximumRealizedBoostDB,
                plan.designProvenance.requiredInputTrimDB,
                plan.designProvenance.rmsPredictionErrorDB,
                plan.designProvenance.maximumPredictionErrorDB,
                verified.checksum
            )
            var filter = FIRFilterProvenance(
                physicalSpeakerID: plan.physicalSpeakerID,
                endpointBinding: plan.endpointBinding,
                sampleRate: plan.sampleRate,
                measurementSessionID: plan.measurementSessionID,
                microphoneCalibrationAssetID: plan.microphoneCalibrationAssetID,
                solverVersion: MinimumPhaseFIRAdmission.solverVersion,
                coefficientAssetID: stored.metadata.id,
                coefficientChecksum: verified.checksum,
                tapCount: verified.tapCount,
                minimumPhaseDesign: plan.designProvenance
            )
            filter.trialRunID = trialRunID
            var copy = workspace
            guard let profileIndex = copy.profiles.firstIndex(where: {
                $0.id == copy.activeProfileID
            }) else {
                throw NSError(
                    domain: "AudioMatrixRouter.MinimumPhaseFIR",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: L("找不到 active calibration profile。", "Active calibration profile not found.")]
                )
            }
            copy.profiles[profileIndex].assets.append(stored.metadata)
            copy.firFilters.append(filter)
            copy.normalize()
            saveTask?.cancel()
            saveTask = nil
            try persistenceQueue.sync { try persistence.save(copy) }
            workspace = copy
            return filter
        } catch {
            try? persistence.removeAssetFile(stored.metadata)
            throw error
        }
    }


    func removeFIRValidationFixtures() throws -> Int {
        let fixtures = workspace.firFilters.filter(\.isValidationFixture)
        guard !fixtures.isEmpty else { return 0 }
        let assetIDs = Set(fixtures.map(\.coefficientAssetID))
        let assets = workspace.profiles.flatMap(\.assets).filter { assetIDs.contains($0.id) }
        var copy = workspace
        copy.firFilters.removeAll { $0.isValidationFixture }
        for index in copy.profiles.indices {
            copy.profiles[index].assets.removeAll { assetIDs.contains($0.id) }
        }
        copy.normalize()
        saveTask?.cancel()
        saveTask = nil
        try persistenceQueue.sync { try persistence.save(copy) }
        workspace = copy
        for asset in assets { try? persistence.removeAssetFile(asset) }
        return fixtures.count
    }

    func exportActiveProfile() {
        let panel = NSSavePanel()
        panel.title = L("匯出校準 Profile JSON（附件另存於本機）", "Export Calibration Profile JSON (attachments remain stored locally)")
        panel.nameFieldStringValue = safeFilename(activeProfile.name) + ".amcalibration.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CalibrationConfigurationStore.encoder.encode(activeProfile).write(to: url, options: .atomic)
        } catch {
            lastError = L("匯出失敗：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
        }
    }

    func importProfile() {
        let panel = NSOpenPanel()
        panel.title = L("匯入校準 Profile", "Import Calibration Profile")
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            var profile = try CalibrationConfigurationStore.decoder.decode(CalibrationProfile.self, from: data)
            profile.id = UUID()
            profile.name += L("（匯入）", " (Imported)")
            profile.normalize()
            mutateWorkspace {
                $0.profiles.append(profile)
                $0.activeProfileID = profile.id
            }
        } catch {
            lastError = L("Profile 格式無法讀取：\(error.localizedDescription)", "Unable to read profile format: \(error.localizedDescription)")
        }
    }

    func checkREWAPI() {
        let base = activeProfile.rewAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base)?.appendingPathComponent("doc.json") else {
            rewConnectionStatus = L("URL 無效", "Invalid URL")
            return
        }
        rewConnectionStatus = L("檢查中…", "Checking…")
        Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 2
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                rewConnectionStatus = (200..<300).contains(code)
                    ? L("REW API 可用", "REW API available")
                    : L("REW 回應 HTTP \(code)", "REW responded with HTTP \(code)")
            } catch {
                rewConnectionStatus = L("未連線（請先在 REW 啟用 API）", "Not connected (enable the API in REW first)")
            }
        }
    }

    func mutateWorkspace(_ body: (inout CalibrationWorkspace) -> Void) {
        var copy = workspace
        body(&copy)
        copy.normalize()
        workspace = copy
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = workspace
        let persistence = persistence
        let task = DispatchWorkItem { try? persistence.save(snapshot) }
        saveTask = task
        persistenceQueue.asyncAfter(deadline: .now() + 0.25, execute: task)
    }

    func saveNow() throws {
        saveTask?.cancel()
        saveTask = nil
        let snapshot = workspace
        try persistenceQueue.sync { try persistence.save(snapshot) }
    }

    func installRestoredWorkspace(_ value: CalibrationWorkspace) {
        saveTask?.cancel()
        saveTask = nil
        var restored = value
        restored.normalize()
        workspace = restored
    }

    private func allowedExtensions(for kind: CalibrationAssetKind) -> [String] {
        switch kind {
        case .microphoneCalibration: return ["txt", "cal"]
        case .rewMeasurementText: return ["txt", "csv", "frd"]
        case .impulseResponse: return ["wav", "aiff", "aif", "txt"]
        case .rewFilterSettings: return ["txt", "req"]
        case .rewProject: return ["mdat"]
        case .firCoefficients: return ["amfir"]
        case .rawSweepExcitation, .rawMicrophoneCapture, .rawImpulseResponse:
            return ["amrraw"]
        }
    }

    private func safeFilename(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:")
        return value.components(separatedBy: invalid).joined(separator: "-")
    }

    func activeMicrophoneCalibrationAsset() -> CalibrationAsset? {
        let profile = activeProfile
        let orientation = profile.microphoneOrientation ?? .ninetyDegrees
        let id = orientation == .onAxis
            ? profile.regularCalibrationAssetID
            : profile.ninetyDegreeCalibrationAssetID
        return profile.assets.first { $0.id == id }
    }

    var rawMeasurementAssetsDirectoryURL: URL { persistence.assetsDirectoryURL }

    func activeMicrophoneCalibrationCurve() throws -> MicrophoneCalibrationCurve {
        guard let asset = activeMicrophoneCalibrationAsset() else {
            throw NSError(
                domain: "AudioMatrixRouter.Calibration",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey:
                    L("請先匯入目前 0°／90° 方向對應的 UMIK-1 calibration file。", "Import the UMIK-1 calibration file for the selected 0° / 90° orientation first.")]
            )
        }
        let url = persistence.assetsDirectoryURL.appendingPathComponent(asset.storedFilename)
        return try MicrophoneCalibrationCurve(contentsOf: url)
    }

    func makeSpectrumReportSnapshot(
        stagedBank: FIRPlaybackDeployment?,
        bassSettings: BassManagementPlaybackSettings
    ) -> CalibrationSpectrumReportBuilder.Snapshot {
        CalibrationSpectrumReportBuilder.Snapshot(
            workspace: workspace,
            activeProfile: activeProfile,
            stagedBank: stagedBank,
            bassSettings: bassSettings,
            assetsDirectoryURL: persistence.assetsDirectoryURL,
            microphoneCurve: try? activeMicrophoneCalibrationCurve(),
            generatedAt: Date()
        )
    }

    func resetWorkbenchCaptureEvidence() { workbenchCapturedAssetIDs = []; workbenchPreflightAssetIDs = [:] }

    func preflightAcousticReference(router: RouterStore, target: LevelCalibrationTarget,
        reference: LevelCalibrationTarget, configuration: SweepMeasurementConfiguration,
        program: ESSClockSynchronizedProgram) async throws {
        let snapshot = activeProfile
        let calibrationID = activeMicrophoneCalibrationAsset()?.id
        let bankSignature = router.commonTimingBankSignature
        let gains = router.configuration.matrixGains
        let check = try program.referencePreflightProgram()
        try router.startCalibrationSweep(output: target.outputIndex, excitation: check.samples,
            preRollFrames: configuration.preRollFrames, tailFrames: configuration.tailFrames,
            referenceOutput: reference.outputIndex, targetRange: check.sweepRange)
        let deadline = Date().addingTimeInterval(configuration.preRollSeconds
            + Double(check.samples.count) / configuration.sampleRate + configuration.tailSeconds + 3)
        while !router.calibrationSweepIsComplete {
            try Task.checkCancellation()
            guard Date() < deadline else { throw CommonTimingAnalysisFailure(L("主聲道預檢錄音逾時；未播放低頻 ESS。", "Main-channel preflight recording timed out; low-frequency ESS not played."), retryable: false) }
            try await Self.pause(seconds: 0.05)
        }
        let capture = router.copyCalibrationSweepCapture()
        let assets = try persistCapturedInputs(target: target, configuration: configuration, program: check,
            capture: capture, reference: reference, purposeNote: "REFERENCE PREFLIGHT · target ESS silent")
        workbenchPreflightAssetIDs[target.channelID, default: []].append(contentsOf: assets.map(\.id))
        guard capture.allSatisfy(\.isFinite), capture.reduce(Float.zero, { max($0, abs($1)) }) < 0.98 else {
            throw CommonTimingAnalysisFailure(L("主聲道預檢錄音 clipping／非有限值；未播放低頻 ESS。", "Main-channel preflight recording clipped or contained non-finite values; low-frequency ESS not played."), retryable: false)
        }
        let estimate: ESSPilotClockDriftEstimate
        do {
            estimate = try await Task.detached(priority: .userInitiated) {
                try ESSClockSyncPilot.estimateFixedReference(program: check, capture: capture,
                    preRollFrames: configuration.preRollFrames)
            }.value
        } catch {
            throw CommonTimingAnalysisFailure(L("主聲道預檢無法定位 pilot；未播放低頻 ESS：\(error.localizedDescription)", "Main-channel preflight could not locate pilot; low-frequency ESS not played: \(error.localizedDescription)"), retryable: true)
        }
        try Task.checkCancellation()
        guard estimate.reliable else {
            throw CommonTimingAnalysisFailure(String(format: L("主聲道預檢未通過（pilot %.2f / %.2f · %+.1f ppm）；未播放低頻 ESS。", "Main-channel preflight failed (pilot %.2f / %.2f · %+.1f ppm); low-frequency ESS not played."), estimate.leadingAbsoluteCorrelation,
                estimate.trailingAbsoluteCorrelation, estimate.estimatedPartsPerMillion), retryable: true)
        }
        guard activeProfile.id == snapshot.id, activeProfile.channels == snapshot.channels,
              activeProfile.measurementPositionID == snapshot.measurementPositionID,
              activeProfile.measurementInputDeviceUID == snapshot.measurementInputDeviceUID,
              activeProfile.microphoneOrientation == snapshot.microphoneOrientation,
              activeMicrophoneCalibrationAsset()?.id == calibrationID,
              router.configuration.sampleRate == configuration.sampleRate,
              router.commonTimingBankSignature == bankSignature,
              router.configuration.matrixGains == gains else {
            throw CommonTimingAnalysisFailure(L("預檢期間播放／量測條件改變；未播放低頻 ESS。", "Playback or measurement conditions changed during preflight; low-frequency ESS not played."), retryable: false)
        }
    }

    /// Keep the emitted noise and raw microphone samples for the RTA report.
    func persistInBandInputs(
        target: LevelCalibrationTarget, excitation: [Float], capture: [Float],
        sampleRate: Double, attemptID: UUID, take: Int, measurementNote: String = ""
    ) throws -> [CalibrationAsset] {
        var assets = try persistence.writeCommonTimingInputs(excitation: excitation, capture: capture,
            sampleRate: sampleRate, displayStem: "LFE-RTA-\(UUID().uuidString)", endpointID: target.channelID)
        for index in assets.indices {
            assets[index].notes += " · LFE in-band pink noise · pair \(attemptID) · take \(take) · pre-roll \(LFEInBandCalibration.noiseSeconds)s"
            if !measurementNote.isEmpty { assets[index].notes += " · \(measurementNote)" }
        }
        updateActiveProfile { $0.assets.append(contentsOf: assets) }
        return assets
    }

    /// Save inputs before analysis so clipping, low SNR and rejected pilots
    /// leave inspectable evidence. Reuse them when an IR/session is produced.
    func persistCapturedInputs(target: LevelCalibrationTarget,
        configuration: SweepMeasurementConfiguration, program: ESSClockSynchronizedProgram,
        capture: [Float], reference: LevelCalibrationTarget?, purposeNote: String = "ESS capture") throws -> [CalibrationAsset] {
        var assets = try persistence.writeCommonTimingInputs(excitation: program.samples, capture: capture,
            sampleRate: configuration.sampleRate, displayStem: "Capture-\(UUID().uuidString)", endpointID: target.channelID)
        for i in assets.indices {
            assets[i].notes += " · \(purposeNote) · group \(workbenchGroupID?.uuidString ?? "legacy") · target \(target.channelID) · reference \(reference?.channelID ?? "self") · preRoll \(configuration.preRollFrames) · sweep \(program.sweepRange.lowerBound)+\(program.sweepRange.count) · pilot \(program.pilot.count) · trailing \(program.trailingPilotRange.lowerBound)"
        }
        updateActiveProfile { $0.assets.append(contentsOf: assets) }
        workbenchCapturedAssetIDs.append(contentsOf: assets.map(\.id))
        try saveNow()
        return assets
    }

    @discardableResult
    private func persistRawSweepSession(
        target: LevelCalibrationTarget,
        configuration: SweepMeasurementConfiguration,
        synchronizedProgram: ESSClockSynchronizedProgram,
        capture: [Float],
        result: SweepAnalysisResult,
        microphoneUID: String,
        appliedFIR: AppliedFIRMeasurementContext? = nil,
        acousticReference: LevelCalibrationTarget? = nil,
        pilotLevelDBFS: Double? = nil,
        conditionSignature: String? = nil,
        existingInputs: [CalibrationAsset] = [],
        analyzerVersion: String? = nil
    ) throws -> MeasurementProvenance {
        guard let channel = activeProfile.channels.first(where: { $0.id == target.channelID }),
              let speakerID = channel.physicalSpeakerID,
              let positionID = activeProfile.measurementPositionID else {
            throw NSError(
                domain: "AudioMatrixRouter.RawMeasurement",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    L("\(target.displayName) 缺少 Physical Speaker 或 Measurement Position，無法保存可追溯 raw session。", "\(target.displayName) is missing a Physical Speaker or Measurement Position; cannot save a traceable raw session.")]
            )
        }
        let orientation = activeProfile.microphoneOrientation ?? .ninetyDegrees
        let microphoneAssetID = orientation == .onAxis
            ? activeProfile.regularCalibrationAssetID
            : activeProfile.ninetyDegreeCalibrationAssetID
        let endpointBinding = PhysicalSpeakerEndpointBinding(
            deviceUID: channel.endpoint.deviceUID,
            channel: channel.endpoint.channel
        )
        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let assets: [CalibrationAsset]
        if existingInputs.count == 2 {
            assets = existingInputs + (try persistence.writeCommonTimingImpulse(result.rawImpulseResponse,
                sampleRate: result.rawImpulseSampleRate, displayStem: "IR-\(timestamp)", endpointID: target.channelID))
        } else { assets = try persistence.writeRawMeasurementAssets(
            excitation: synchronizedProgram.samples,
            capture: capture,
            impulse: result.rawImpulseResponse,
            sampleRate: configuration.sampleRate,
            impulseSampleRate: result.rawImpulseSampleRate,
            displayStem: "\(safeFilename(target.displayName))-\(timestamp)",
            endpointID: target.channelID
        ) }
        var provenance = MeasurementProvenance(
            physicalSpeakerID: speakerID,
            endpointBinding: endpointBinding,
            measurementPositionID: positionID,
            sampleRate: configuration.sampleRate,
            microphoneInputDeviceUID: microphoneUID,
            microphoneCalibrationAssetID: microphoneAssetID,
            microphoneOrientation: orientation,
            analyzerVersion: analyzerVersion ?? RawESSAnalyzerVersion.capturedTemplatePilot,
            rawAssetIDs: assets.map(\.id),
            sweepDurationSeconds: configuration.durationSeconds,
            sweepStartFrequencyHz: configuration.startFrequencyHz,
            sweepEndFrequencyHz: configuration.endFrequencyHz,
            sweepLevelDBFS: configuration.levelDBFS,
            preRollFrames: configuration.preRollFrames,
            tailFrames: configuration.tailFrames,
            capturePeakDBFS: result.quality.capturePeakDBFS,
            clippedSampleCount: result.quality.clippedSampleCount,
            backgroundNoiseDBFS: result.quality.backgroundNoiseDBFS,
            sweepRegionRMSDBFS: result.quality.sweepRegionRMSDBFS,
            signalToNoiseDB: result.quality.signalToNoiseDB,
            analysisSweepStartFrame: synchronizedProgram.sweepRange.lowerBound,
            analysisSweepFrameCount: synchronizedProgram.sweepRange.count,
            clockSyncPilotFrameCount: synchronizedProgram.pilot.count,
            clockSyncLeadingPilotStartFrame: synchronizedProgram.leadingPilotRange.lowerBound,
            clockSyncTrailingPilotStartFrame: synchronizedProgram.trailingPilotRange.lowerBound,
            appliedFIRFilterID: appliedFIR?.filterID,
            appliedFIRCoefficientChecksum: appliedFIR?.coefficientChecksum,
            appliedFIRWetMix: appliedFIR?.wetMix,
            appliedFIRInputTrimDB: appliedFIR?.inputTrimDB,
            verificationSourceSessionID: appliedFIR?.sourceSessionID
        )
        if let reference = acousticReference,
           let referenceChannel = activeProfile.channels.first(where: { $0.id == reference.channelID }) {
            provenance.analyzerVersion = RawESSAnalyzerVersion.externalReferencePilot
            provenance.acousticReferenceEndpoint = .init(deviceUID: referenceChannel.endpoint.deviceUID,
                                                         channel: referenceChannel.endpoint.channel)
        }
        provenance.acousticPilotLevelDBFS = pilotLevelDBFS
        provenance.measurementConditionSignature = conditionSignature
        mutateWorkspace { workspace in
            guard let profileIndex = workspace.profiles.firstIndex(where: {
                $0.id == workspace.activeProfileID
            }) else { return }
            let known = Set(workspace.profiles[profileIndex].assets.map(\.id))
            workspace.profiles[profileIndex].assets.append(contentsOf: assets.filter { !known.contains($0.id) })
            workspace.measurementSessions.append(provenance)
        }
        return provenance
    }

    nonisolated private static func clockCorrectedAnalysis(
        synchronizedProgram: ESSClockSynchronizedProgram,
        rawCapture: [Float],
        rawAnalysis: SweepAnalysisResult,
        analysisPreRollFrames: Int,
        qualityPreRollFrames: Int,
        sampleRate: Double,
        lowFrequencyRole: Bool,
        analysisFrequencyRange: ClosedRange<Double>? = nil,
        microphoneCalibration: [CalibrationFrequencyPoint],
        requireTimingGrade: Bool,
        fixedReference: Bool = false
    ) throws -> SweepAnalysisResult {
        let pilot: ESSPilotClockDriftEstimate
        do {
            pilot = try fixedReference ? ESSClockSyncPilot.estimateFixedReference(
                program: synchronizedProgram, capture: rawCapture, preRollFrames: qualityPreRollFrames
            ) : ESSClockSyncPilot.estimate(
                program: synchronizedProgram,
                capture: rawCapture,
                preRollFrames: qualityPreRollFrames,
                approximateArrivalMilliseconds: rawAnalysis.arrivalMilliseconds
            )
        } catch {
            if requireTimingGrade { throw error }
            return rawAnalysis
        }
        guard pilot.reliable else {
            if requireTimingGrade {
                let observationSeconds = Double(pilot.referenceSeparationFrames) / sampleRate
                let roleHint: String
                if fixedReference {
                    roleHint = L("同步 pilot 由固定全頻參考播放；請檢查參考喇叭與麥克風，不提高 LFE 電平追導頻。", "Sync pilot is played by the fixed full-range reference; check the reference speaker and microphone rather than raising LFE level to chase the pilot.")
                } else if lowFrequencyRole {
                    let cycleSlipHint = abs(pilot.estimatedPartsPerMillion)
                        > ESSClockSyncPilot.maximumReliablePartsPerMillion
                        ? L(" 此估計超出 ±2500 ppm，已當作相鄰低頻週期誤鎖並拒絕。", " This estimate exceeds ±2500 ppm and was rejected as an adjacent low-frequency cycle slip.")
                        : ""
                    roleHint = L("低頻同步 pilot 已限制在 30–110 Hz；LFE／SUB 請使用 4 秒 sweep，並確認 30–110 Hz 沒有被額外 high-pass。\(cycleSlipHint)", "Low-frequency sync pilot is band-limited to 30–110 Hz; use a 4 s sweep for LFE / SUB and ensure 30–110 Hz is not high-passed.\(cycleSlipHint)")
                } else {
                    roleHint = L("請降低背景噪音並確認輸出／UMIK routing。", "Lower background noise and verify output / UMIK routing.")
                }
                let templateHint: String
                if let templateSNR = pilot.capturedTemplateSignalToNoiseDB {
                    templateHint = pilot.usedCapturedTemplate
                        ? String(
                            format: L(" 已改用首段實際錄音作模板（SNR %.1f dB）。", " Switched to captured leading segment as template (SNR %.1f dB)."),
                            templateSNR
                        )
                        : String(
                            format: L(" 首段錄音模板候選未通過（SNR %.1f dB）。", " Captured leading-segment template candidate failed (SNR %.1f dB)."),
                            templateSNR
                        )
                } else {
                    templateHint = ""
                }
                throw NSError(
                    domain: "AudioMatrixRouter.Calibration",
                    code: 53,
                    userInfo: [NSLocalizedDescriptionKey:
                        String(
                            format: L("同步 pilot 未通過：leading %.2f／trailing %.2f，觀察 %.2f 秒，估計 %+.1f ppm。%@%@", "Sync pilot failed: leading %.2f / trailing %.2f, observed %.2f s, estimated %+.1f ppm.%@ %@"),
                            pilot.leadingAbsoluteCorrelation,
                            pilot.trailingAbsoluteCorrelation,
                            observationSeconds,
                            pilot.estimatedPartsPerMillion,
                            templateHint,
                            roleHint
                        )]
                )
            }
            return rawAnalysis
        }
        guard abs(pilot.estimatedPartsPerMillion) > 5 else { return rawAnalysis }
        do {
            let correctedCapture = try ESSClockDriftCorrector.correctedCapture(
                rawCapture,
                anchorFrame: pilot.leadingPilotPositionFrames,
                partsPerMillion: pilot.estimatedPartsPerMillion,
                reliable: pilot.reliable
            )
            let corrected = try SweepMeasurementAnalyzer.analyze(
                excitation: Array(synchronizedProgram.samples[synchronizedProgram.sweepRange]),
                capture: correctedCapture,
                preRollFrames: analysisPreRollFrames,
                sampleRate: sampleRate,
                lowFrequencyRole: lowFrequencyRole,
                analysisFrequencyRange: analysisFrequencyRange,
                microphoneCalibration: microphoneCalibration,
                qualityPreRollFrames: qualityPreRollFrames,
                qualitySignalStartFrames: analysisPreRollFrames
            )
            let residual = try fixedReference ? ESSClockSyncPilot.estimateFixedReference(
                program: synchronizedProgram, capture: correctedCapture, preRollFrames: qualityPreRollFrames
            ) : ESSClockSyncPilot.estimate(
                program: synchronizedProgram,
                capture: correctedCapture,
                preRollFrames: qualityPreRollFrames,
                approximateArrivalMilliseconds: corrected.arrivalMilliseconds
            )
            guard residual.reliable,
                  abs(residual.estimatedPartsPerMillion) <= 5,
                  abs(residual.estimatedPartsPerMillion)
                    < abs(pilot.estimatedPartsPerMillion) else {
                if requireTimingGrade {
                    throw NSError(
                        domain: "AudioMatrixRouter.Calibration",
                        code: 54,
                        userInfo: [NSLocalizedDescriptionKey:
                            String(format:
                                L("Clock drift 校正未通過 residual gate（%+.1f → %+.1f ppm）；已拒絕 Timing／phase。", "Clock drift correction failed residual gate (%+.1f → %+.1f ppm); Timing / phase rejected."),
                                pilot.estimatedPartsPerMillion,
                                residual.estimatedPartsPerMillion)]
                    )
                }
                return rawAnalysis
            }
            return corrected
        } catch {
            if requireTimingGrade { throw error }
            return rawAnalysis
        }
    }

    private func averageInputRMS(router: RouterStore, seconds: Double) async throws -> Double {
        let interval = 0.05
        let sampleCount = max(1, Int((seconds / interval).rounded()))
        var sumSquares = 0.0
        for _ in 0..<sampleCount {
            try Task.checkCancellation()
            let value = Double(router.calibrationInputRMS())
            sumSquares += value * value
            try await Self.pause(seconds: interval)
        }
        return sqrt(sumSquares / Double(sampleCount))
    }

    private func matchAutomaticLevels(targets: [LevelCalibrationTarget]) {
        let targetIDs = Set(targets.map(\.channelID))
        let measured = activeProfile.channels.filter {
            targetIDs.contains($0.id) && $0.automaticRelativeLevelDBFS != nil
                && $0.effectiveLowFrequencyAlignmentDB == nil
        }
        let measuredIDs = Set(measured.map(\.id))
        let fullReference = measured
            .filter { !($0.role ?? .unassigned).isLowFrequency }
            .compactMap(\.automaticRelativeLevelDBFS)
            .min()
        let lowReference = measured
            .filter { ($0.role ?? .unassigned).isLowFrequency }
            .compactMap(\.automaticRelativeLevelDBFS)
            .min()
        updateActiveProfile { profile in
            for index in profile.channels.indices where measuredIDs.contains(profile.channels[index].id) {
                let role = profile.channels[index].role ?? .unassigned
                guard let value = profile.channels[index].automaticRelativeLevelDBFS,
                      let reference = role.isLowFrequency ? lowReference : fullReference else { continue }
                profile.channels[index].levelTrimDB = min(0, reference - value)
            }
        }
    }

    /// Aligns a dedicated low-frequency run to a previously measured full-range
    /// reference in the same profile. If no such reference exists, the caller
    /// keeps the valid level/response records but deliberately leaves live
    /// timing, polarity and phase controls untouched.
    @discardableResult
    private func applyDedicatedLowFrequencyTiming(
        targets: [LevelCalibrationTarget],
        results: [String: SweepAnalysisResult],
        preferredReferenceID: String?,
        eligibleReferenceIDs: Set<String>
    ) -> String? {
        let measurements = targets.compactMap { target -> DedicatedLowFrequencyTimingMeasurement? in
            guard let result = results[target.channelID] else { return nil }
            return .init(
                channelID: target.channelID,
                role: target.role,
                arrivalMilliseconds: result.arrivalMilliseconds,
                frequencyResponse: result.frequencyResponse
            )
        }
        guard measurements.count == targets.count,
              let plan = DedicatedLowFrequencyTimingPlanner.makePlan(
                  profileChannels: activeProfile.channels,
                  eligibleFullRangeChannelIDs: eligibleReferenceIDs,
                  lowFrequencyMeasurements: measurements,
                  preferredReferenceChannelID: preferredReferenceID
              ),
              let reference = activeProfile.channels.first(where: {
                  $0.id == plan.referenceChannelID
              }) else { return nil }

        updateActiveProfile { profile in
            // If a low-frequency output is physically later than the existing
            // full-range group, shift the whole measured group together rather
            // than breaking the full-range channels' previous alignment.
            for index in profile.channels.indices {
                if let delay = plan.fullRangeDelayMilliseconds[profile.channels[index].id] {
                    profile.channels[index].delayMilliseconds = delay
                }
            }
            for adjustment in plan.lowFrequencyAdjustments {
                guard let channelIndex = profile.channels.firstIndex(where: {
                    $0.id == adjustment.channelID
                }) else { continue }
                profile.channels[channelIndex].delayMilliseconds = adjustment.delayMilliseconds
                profile.channels[channelIndex].invertPolarity = adjustment.invertPolarity
                profile.channels[channelIndex].phaseReferenceFrequencyHz
                    = adjustment.phaseReferenceFrequencyHz
                profile.channels[channelIndex].phaseLagDegrees = adjustment.phaseLagDegrees
                profile.channels[channelIndex].phaseAlignmentEnabled
                    = adjustment.phaseLagDegrees >= 0.1
            }
        }
        return "\(reference.role?.shortLabel ?? "REF") · \(reference.deviceName) · \(reference.channelName)"
    }

    private func applyAutomaticTiming(
        targets: [LevelCalibrationTarget],
        results: [String: SweepAnalysisResult],
        preferredReferenceID: String?
    ) {
        let available = targets.filter { results[$0.channelID] != nil }
        guard !available.isEmpty,
              let latestArrival = available.compactMap({ results[$0.channelID]?.arrivalMilliseconds }).max()
        else { return }
        let reference = available.first(where: { $0.channelID == preferredReferenceID })
            ?? available.first(where: { $0.role == .frontLeft })
            ?? available.first(where: { $0.role == .frontRight })
            ?? available.first(where: { !$0.role.isLowFrequency })
            ?? available[0]
        guard let referenceResult = results[reference.channelID] else { return }
        let referenceDelay = min(100, max(0, latestArrival - referenceResult.arrivalMilliseconds))
        let channelsByID = Dictionary(uniqueKeysWithValues: activeProfile.channels.map { ($0.id, $0) })

        updateActiveProfile { profile in
            for target in available {
                guard let result = results[target.channelID],
                      let channelIndex = profile.channels.firstIndex(where: { $0.id == target.channelID })
                else { continue }
                let existing = channelsByID[target.channelID]
                let frequency = existing?.phaseReferenceFrequencyHz
                    ?? (target.role.isLowFrequency ? 80 : 1_000)
                guard let targetPhase = result.phaseDegrees(at: frequency),
                      let referencePhase = referenceResult.phaseDegrees(at: frequency)
                else { continue }
                let delay = min(100, max(0, latestArrival - result.arrivalMilliseconds))
                let targetAfterDelay = targetPhase - 360 * frequency * delay / 1_000
                let referenceAfterDelay = referencePhase - 360 * frequency * referenceDelay / 1_000
                let desiredCorrection = SweepMeasurementAnalyzer.wrappedDegrees(
                    referenceAfterDelay - targetAfterDelay
                )
                let inverted: Bool
                let lag: Double
                if desiredCorrection <= 0 {
                    inverted = false
                    lag = min(179, -desiredCorrection)
                } else {
                    inverted = true
                    lag = min(179, max(0, 180 - desiredCorrection))
                }
                profile.channels[channelIndex].delayMilliseconds = delay
                profile.channels[channelIndex].invertPolarity = inverted
                profile.channels[channelIndex].phaseReferenceFrequencyHz = frequency
                profile.channels[channelIndex].phaseLagDegrees = lag
                profile.channels[channelIndex].phaseAlignmentEnabled = lag >= 0.1
            }
        }
    }

    private static func pause(seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    private static func makeMasterMeasurementValues(
        lower: Double,
        upper: Double,
        step: Double
    ) -> [Double] {
        var values: [Double] = []
        var current = lower
        while current < upper - 0.000_1 {
            values.append(current)
            current += step
        }
        if values.isEmpty || abs(values.last! - upper) > 0.000_1 {
            values.append(upper)
        }
        return values
    }

    private func validateMicrophoneCalibrationFile(
        _ url: URL,
        orientation: CalibrationMicrophoneOrientation
    ) throws -> String {
        let curve = try MicrophoneCalibrationCurve(contentsOf: url)
        let filenameSuggestsNinety = url.deletingPathExtension().lastPathComponent.lowercased().contains("90")
        let orientationWarning: String
        if orientation == .ninetyDegrees, !filenameSuggestsNinety {
            orientationWarning = L("；注意：檔名未包含 90，請人工確認方向", "; note: filename does not include \"90\"—confirm orientation manually")
        } else if orientation == .onAxis, filenameSuggestsNinety {
            orientationWarning = L("；注意：檔名看似 90-degree，請人工確認", "; note: filename looks like a 90-degree file—confirm orientation manually")
        } else {
            orientationWarning = ""
        }
        return L("\(curve.points.count) points；\(curve.hasSensitivityMetadata ? "含 sensitivity" : "未找到 sensitivity")\(orientationWarning)", "\(curve.points.count) points; \(curve.hasSensitivityMetadata ? "sensitivity metadata found" : "no sensitivity metadata")\(orientationWarning)")
    }
}

@MainActor
extension CalibrationWorkspaceStore {
    /// Non-modal entry shared with local model control. Copies only a validated
    /// asset and retains previous microphone files for provenance/rollback.
    func importLocalAsset(from url: URL, kind: CalibrationAssetKind, endpointID: String?,
                          orientation: CalibrationMicrophoneOrientation?) throws -> CalibrationAsset {
        guard allowedExtensions(for:kind).contains(url.pathExtension.lowercased()) else {
            throw CalibrationFailure(L("檔案格式與資產種類不符。", "File format does not match the asset kind."))
        }
        var notes: String?
        if kind == .microphoneCalibration {
            guard let orientation else { throw CalibrationFailure(L("麥克風校正檔需指定 orientation。", "Microphone calibration file requires an orientation.")) }
            notes = try validateMicrophoneCalibrationFile(url,orientation:orientation)
        }
        let previous = workspace
        var asset = try persistence.copyAsset(from:url,kind:kind,endpointID:endpointID)
        if let notes { asset.notes = notes }
        updateActiveProfile { profile in
            profile.assets.append(asset)
            if let orientation, kind == .microphoneCalibration {
                if orientation == .onAxis { profile.regularCalibrationAssetID = asset.id }
                else { profile.ninetyDegreeCalibrationAssetID = asset.id }
                profile.microphoneCalibrationFilename = asset.displayName
            }
        }
        do { try saveNow() }
        catch { installRestoredWorkspace(previous); throw error }
        return asset
    }
}
