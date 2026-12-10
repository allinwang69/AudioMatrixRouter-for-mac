import AudioMatrixCore
import Foundation

struct LFEInBandHistoricalReview: Identifiable {
    let id: UUID
    let createdAt: Date
    let report: LFEInBandCalibration.Report
}
struct LFELevelApplicationUndo {
    let profileID: UUID
    let channel: CalibrationChannel
    let applied: LFEInBandCalibration.Report
}

@MainActor
extension CalibrationWorkspaceStore {
    /// Read-only assessment: choose the strongest complete recording from
    /// the same saved context, not a later low-SNR trial or another FIR path.
    func inBandHistoricalReview(reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
                                bands: [Double]) -> LFEInBandHistoricalReview? {
        guard LFEInBandCalibration.validAlignmentBands(bands),
              let latest = inBandAttempt(for: low) else { return nil }
        return workbenchGroup?.attempts.compactMap { attempt -> LFEInBandHistoricalReview? in
            guard attempt.purpose == .lfeInBand, attempt.positionID == latest.positionID,
                  attempt.channelID == low.channelID, attempt.contextSignature == latest.contextSignature,
                  let saved = attempt.lfeInBandReport, saved.referenceChannelID == reference.channelID else { return nil }
            var assessment = saved
            assessment.alignmentBandCenters = bands
            guard assessment.alignmentQualityPassed else { return nil }
            return .init(id: attempt.id, createdAt: attempt.createdAt, report: assessment)
        }.max { left, right in
            let a = left.report.alignmentBands.map(\.minimumSNRDB).min() ?? -.infinity
            let b = right.report.alignmentBands.map(\.minimumSNRDB).min() ?? -.infinity
            return a == b ? left.createdAt < right.createdAt : a < b
        }
    }

    func inBandAttempt(for low: LevelCalibrationTarget) -> MeasurementWorkbenchAttempt? {
        guard let position = activeProfile.measurementPositionID else { return nil }
        return workbenchGroup?.latest(purpose: .lfeInBand, position: position, channel: low.channelID)
    }

    private func inBandContext(router: RouterStore, reference: LevelCalibrationTarget,
                               low: LevelCalibrationTarget) -> String {
        let options = WorkbenchMeasurementOptions()
        return [
            workbenchContext(router: router, target: reference, purpose: .lfeInBand, options: options),
            workbenchContext(router: router, target: low, purpose: .lfeInBand, options: options)
        ].joined(separator: "/")
    }

    func startLFEInBand(router: RouterStore, reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
                        signalDBFS: Double, trialTrimDB: Double, referenceProbeBoostDB: Double = 0,
                        automatic: Bool = false, maximumRounds: Int = 4,
                        alignmentBandCenters: [Double] = LFEInBandCalibration.defaultAlignmentBandCenters,
                        delaySeconds: Int) {
        guard workbenchPurpose == .lfeInBand, !isBackupRestoreBlocked, !isAnyCalibrationActive,
              (1...6).contains(maximumRounds),
              LFEInBandCalibration.validAlignmentBands(alignmentBandCenters),
              reference.role == .center, low.role == .lfe,
              batchTargetMatchesRouting(reference, router: router),
              batchTargetMatchesRouting(low, router: router),
              LFEInBandCalibration.signalRange.contains(signalDBFS),
              LFEInBandCalibration.trialTrimRange.contains(trialTrimDB),
              let position = activeProfile.measurementPositionID,
              let microphone = activeProfile.measurementInputDeviceUID,
              let microphoneAsset = activeMicrophoneCalibrationAsset(),
              let referenceChannel = activeProfile.channels.first(where: { $0.id == reference.channelID }) else {
            workbenchStatus = L(
                "請確認已設定中置 C、獨立 LFE、麥克風校正檔與聆聽位置。",
                "Ensure Center (C), dedicated LFE, microphone calibration file, and listening position are configured."
            )
            return
        }
        let curve: MicrophoneCalibrationCurve
        do {
            curve = try activeMicrophoneCalibrationCurve()
        } catch {
            workbenchStatus = error.localizedDescription
            return
        }
        if workbenchGroup == nil { newWorkbenchGroup() }
        guard let group = workbenchGroup else { return }

        let referenceTrim = activeProfile.playbackDSPEnabled == true ? referenceChannel.levelTrimDB : 0
        guard (0...LFEInBandCalibration.maximumReferenceBoostDB(trimDB: referenceTrim))
            .contains(referenceProbeBoostDB) else {
            workbenchStatus = L(
                "中置量測增益超出目前可用範圍，請調低增量。",
                "Center measurement boost exceeds the available range; lower the boost."
            )
            return
        }
        let sampleRate = router.configuration.sampleRate
        let context = inBandContext(router: router, reference: reference, low: low)
        let expectedFIR = router.controller.playbackFIRDiagnostics
        let wetFIR = expectedFIR.installed && expectedFIR.targetWetMix >= 0.999
        workbenchBusy = true
        workbenchStopRequested = false
        workbenchTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            var startedAudio = false
            defer {
                if startedAudio {
                    router.stopCalibrationSweep()
                    router.endCalibrationAudio()
                }
                self.workbenchBusy = false
                self.workbenchTask = nil
            }
            var pending: MeasurementWorkbenchAttempt?
            let checkConditions = {
                try Task.checkCancellation()
                guard !self.workbenchStopRequested,
                      self.workbenchGroup?.id == group.id, self.activeProfile.id == group.profileID,
                      self.activeProfile.measurementPositionID == position,
                      self.activeProfile.measurementInputDeviceUID == microphone,
                      self.activeMicrophoneCalibrationAsset()?.id == microphoneAsset.id,
                      self.batchTargetMatchesRouting(reference, router: router),
                      self.batchTargetMatchesRouting(low, router: router),
                      self.inBandContext(router: router, reference: reference, low: low) == context else {
                    throw LFEInBandCalibration.Failure(L(
                        "位置、輸出、麥克風或播放條件已改變。請重新量測。",
                        "Position, output, microphone, or playback conditions changed. Please measure again."
                    ))
                }
            }
            do {
                let pink = try await Task.detached(priority: .userInitiated) {
                    try LFEInBandCalibration.pinkNoise(sampleRate: sampleRate, rmsDBFS: signalDBFS)
                }.value
                for remaining in stride(from: min(120, max(0, delaySeconds)), to: 0, by: -1) {
                    try checkConditions()
                    self.workbenchStatus = L(
                        "LFE 帶內校準 · \(remaining) 秒後發聲",
                        "LFE In-Band Calibration · Playing in \(remaining) s"
                    )
                    try await Task.sleep(for: .seconds(1))
                }
                try checkConditions()
                let preRoll = Int(LFEInBandCalibration.noiseSeconds * sampleRate)
                let tail = Int(LFEInBandCalibration.tailSeconds * sampleRate)
                let total = preRoll + pink.count + tail
                try router.beginCalibrationAudio(measurementInputUID: microphone, preserveInstalledFIR: true,
                    measurementFrameCapacity: total)
                startedAudio = true
                // Both measurements use the current direct output EQ and a
                // known relative drive. Directed injection bypasses Bass routing.
                try await Task.sleep(for: .milliseconds(350))
                try checkConditions()
                let fir = router.controller.playbackFIRDiagnostics
                guard fir.installed == expectedFIR.installed, router.commonTimingPlaybackStable,
                      abs(fir.currentWetMix - expectedFIR.targetWetMix) < 0.001 else {
                    throw LFEInBandCalibration.Failure(L(
                        "目前 FIR 路徑未能穩定重建，已停止。",
                        "Current FIR path could not be rebuilt stably; stopped."
                    ))
                }

                var currentBoost = referenceProbeBoostDB
                var currentTrial = trialTrimDB
                var history: [String] = []
                let rounds = automatic ? maximumRounds : 1
                for round in 1...rounds {
                    var attempt = MeasurementWorkbenchAttempt(purpose: .lfeInBand, positionID: position,
                        channelID: low.channelID, channelName: low.displayName, contextSignature: context)
                    attempt.detail = L(
                        "第 \(round)／\(rounds) 輪 · 中置測試 +\(currentBoost) dB · LFE 試測 \(currentTrial) dB。",
                        "Round \(round)/\(rounds) · Center test +\(currentBoost) dB · LFE trial \(currentTrial) dB."
                    )
                    pending = attempt
                    try self.recordWorkbench(attempt, groupID: group.id)
                    let referenceNoise = try LFEInBandCalibration.referenceExcitation(pink,
                        trimDB: referenceTrim, boostDB: currentBoost)
                    let lowGain = Float(pow(10, currentTrial / 20))
                    let lowNoise = pink.map { $0 * lowGain }
                    var referenceReadings: [[LFEInBandCalibration.Reading]] = []
                    var lowReadings: [[LFEInBandCalibration.Reading]] = []
                    for take in 1...2 {
                        for (target, excitation) in [(reference, referenceNoise), (low, lowNoise)] {
                            try checkConditions()
                            self.workbenchStatus = L(
                                "第 \(round)／\(rounds) 輪 · \(target.displayName) · \(take)/2 · 中置 +\(currentBoost) dB · LFE \(currentTrial) dB",
                                "Round \(round)/\(rounds) · \(target.displayName) · \(take)/2 · Center +\(currentBoost) dB · LFE \(currentTrial) dB"
                            )
                            try router.startCalibrationSweep(output: target.outputIndex, excitation: excitation,
                                preRollFrames: preRoll, tailFrames: tail)
                            let deadline = Date().addingTimeInterval(Double(total) / sampleRate + 5)
                            while !router.calibrationSweepIsComplete {
                                try checkConditions()
                                guard Date() < deadline, router.calibrationAudioActive else {
                                    throw LFEInBandCalibration.Failure(L(
                                        "帶內錄音逾時或音訊已停止。",
                                        "In-band capture timed out or audio stopped."
                                    ))
                                }
                                try await Task.sleep(for: .milliseconds(160))
                            }
                            try checkConditions()
                            guard router.commonTimingPlaybackStable else {
                                throw LFEInBandCalibration.Failure(L(
                                    "量測中 FIR 觸發保護，請檢查後重測。",
                                    "FIR protection triggered during measurement; inspect and retake."
                                ))
                            }
                            let capture = router.copyCalibrationSweepCapture()
                            let assets = try self.persistInBandInputs(target: target, excitation: excitation,
                                capture: capture, sampleRate: sampleRate, attemptID: attempt.id, take: take,
                                measurementNote: "C boost \(currentBoost) dB · C playback trim \(referenceTrim) dB · LFE trial \(currentTrial) dB · SUB ceiling \(trialTrimDB) dB · pink \(signalDBFS) dBFS RMS · fixed bands \(alignmentBandCenters) Hz · mic \(microphoneAsset.id)")
                            attempt.rawAssetIDs = (attempt.rawAssetIDs ?? []) + assets.map(\.id)
                            pending = attempt
                            try self.recordWorkbench(attempt, groupID: group.id)
                            let readings = try await Task.detached(priority: .userInitiated) {
                                try LFEInBandCalibration.analyze(capture: capture, sampleRate: sampleRate, microphone: curve)
                            }.value
                            try checkConditions()
                            if target.channelID == reference.channelID { referenceReadings.append(readings) }
                            else { lowReadings.append(readings) }
                        }
                    }
                    var report = try LFEInBandCalibration.report(reference: referenceReadings, low: lowReadings,
                        referenceChannelID: reference.channelID, lowChannelID: low.channelID,
                        probeRMSDBFS: signalDBFS, referenceTrimDB: referenceTrim, trialTrimDB: currentTrial,
                        installedFIR: expectedFIR.installed, wetFIR: wetFIR, referenceProbeBoostDB: currentBoost,
                        alignmentBandCenters: alignmentBandCenters)
                    report.subLevelCeilingDB = automatic ? trialTrimDB : nil
                    history.append(String(format: L(
                        "第 %d 輪 · C 增量 %+.1f dB · LFE %.2f dB · C %d／7 · LFE %d／7 · 共用 %d／7",
                        "Round %d · C boost %+.1f dB · LFE %.2f dB · C %d/7 · LFE %d/7 · Shared %d/7"
                    ), round, currentBoost, currentTrial, report.referenceUsableBandCount,
                        report.lowUsableBandCount, report.usableBands.count))
                    history.append(L(
                        "固定配平頻帶：\(report.alignmentBandLabel) · 合格 \(report.alignmentBands.filter(\.usable).count)／\(alignmentBandCenters.count)",
                        "Fixed alignment bands: \(report.alignmentBandLabel) · Passing \(report.alignmentBands.filter(\.usable).count)/\(alignmentBandCenters.count)"
                    ))
                    let next: LFEInBandCalibration.AutomaticAdjustment?
                    let detail: String
                    if !automatic || report.canApply {
                        next = nil
                        detail = report.guidance
                    } else if round >= rounds {
                        next = nil
                        detail = L("已達 \(rounds) 輪上限。\(report.guidance)", "Reached the \(rounds)-round limit. \(report.guidance)")
                    } else {
                        next = LFEInBandCalibration.automaticAdjustment(report: report, subCeilingDB: trialTrimDB)
                        if let next {
                            detail = next.reason
                        } else {
                            detail = L(
                                "本輪已停止，SUB 上限 \(trialTrimDB) dB。\(report.guidance)",
                                "Session stopped; SUB limit \(trialTrimDB) dB. \(report.guidance)"
                            )
                        }
                    }
                    history.append(detail)
                    report.adaptationNotes = history
                    attempt.lfeInBandReport = report
                    attempt.outcome = report.alignmentQualityPassed ? .usable : .failed
                    attempt.detail = detail
                    pending = attempt
                    try self.recordWorkbench(attempt, groupID: group.id)
                    pending = nil
                    self.workbenchStatus = detail
                    guard let next else { break }
                    currentBoost = next.referenceBoostDB
                    currentTrial = next.trialTrimDB
                    try await Task.sleep(for: .seconds(1))
                }
            } catch {
                if var attempt = pending {
                    attempt.outcome = self.workbenchStopRequested || error is CancellationError ? .cancelled : .failed
                    attempt.detail = attempt.outcome == .cancelled
                        ? L("已停止帶內校準。", "In-band calibration stopped.")
                        : error.localizedDescription
                    do { try self.recordWorkbench(attempt, groupID: group.id) }
                    catch { self.lastError = L("保存帶內校準失敗：\(error.localizedDescription)", "Failed to save in-band calibration: \(error.localizedDescription)") }
                }
                self.workbenchStatus = self.workbenchStopRequested || error is CancellationError
                    ? L("已停止帶內校準，已錄資料保留。", "In-band calibration stopped; captured data preserved.")
                    : error.localizedDescription
            }
        }
    }

    /// Reanalysis supplies diagnostic columns without changing the old levels.
    func inBandSeparateQuality(attempt: MeasurementWorkbenchAttempt) async throws -> LFEInBandCalibration.Report {
        guard let report = attempt.lfeInBandReport else {
            throw LFEInBandCalibration.Failure(L("這筆紀錄沒有帶內結果。", "This record has no in-band result."))
        }
        if report.hasSeparateQuality { return report }
        guard report.bands.map(\.frequencyHz) == LFEInBandCalibration.bandCenters else {
            throw LFEInBandCalibration.Failure(L("舊結果的頻帶不完整，請重新量測。", "Prior result has incomplete frequency bands; please measure again."))
        }
        let curve = try activeMicrophoneCalibrationCurve()
        let ids = Set(attempt.rawAssetIDs ?? [])
        let assets = activeProfile.assets.filter { ids.contains($0.id) && $0.kind == .rawMicrophoneCapture }
        let root = rawMeasurementAssetsDirectoryURL
        return try await Task.detached(priority: .utility) {
            func readings(channelID: String) throws -> [[LFEInBandCalibration.Reading]] {
                let captures = assets.filter { $0.endpointID == channelID }
                guard captures.count == 2 else {
                    throw LFEInBandCalibration.Failure(L(
                        "舊錄音不完整，下一次量測會保存兩路獨立品質。",
                        "Prior capture is incomplete; the next measurement will save separate per-channel quality."
                    ))
                }
                return try captures.map { asset in
                    guard asset.storedFilename == URL(fileURLWithPath: asset.storedFilename).lastPathComponent else {
                        throw LFEInBandCalibration.Failure(L("錄音檔名無效。", "Invalid recording filename."))
                    }
                    let raw = try RawMeasurementAssetCodec.read(from: root.appendingPathComponent(asset.storedFilename))
                    return try LFEInBandCalibration.analyze(capture: raw.samples, sampleRate: raw.sampleRate, microphone: curve)
                }
            }
            let reference = try readings(channelID: report.referenceChannelID)
            let low = try readings(channelID: report.lowChannelID)
            var enriched = report
            for index in enriched.bands.indices {
                enriched.bands[index].referenceMinimumSNRDB = min(reference[0][index].snrDB, reference[1][index].snrDB)
                enriched.bands[index].lowMinimumSNRDB = min(low[0][index].snrDB, low[1][index].snrDB)
                enriched.bands[index].referenceRepeatSpreadDB = abs(reference[0][index].micDBFS - reference[1][index].micDBFS)
                enriched.bands[index].lowRepeatSpreadDB = abs(low[0][index].micDBFS - low[1][index].micDBFS)
            }
            return enriched
        }.value
    }

    func inBandCanApply(router: RouterStore, reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
                        attempt: MeasurementWorkbenchAttempt) -> Bool {
        guard !isBackupRestoreBlocked, !isAnyCalibrationActive, activeProfile.playbackDSPEnabled == true,
              attempt.outcome == .usable, inBandAttempt(for: low)?.id == attempt.id,
              let report = inBandApplicationReport(low: low, attempt: attempt), report.canApply,
              report.referenceChannelID == reference.channelID, report.lowChannelID == low.channelID,
              reference.role == .center, low.role == .lfe,
              batchTargetMatchesRouting(reference, router: router),
              batchTargetMatchesRouting(low, router: router), router.commonTimingPlaybackStable else { return false }
        return attempt.contextSignature == inBandContext(router: router, reference: reference, low: low)
    }

    func inBandApplicationReport(low: LevelCalibrationTarget, attempt: MeasurementWorkbenchAttempt) -> LFEInBandCalibration.Report? {
        guard var report = attempt.lfeInBandReport else { return nil }
        if report.alignmentBandCenters != nil, report.alignmentQualityPassed,
           let channel = activeProfile.channels.first(where: { $0.id == low.channelID }),
           abs(channel.levelTrimDB) < 0.000_001, let current = channel.effectiveLowFrequencyAlignmentDB {
            report.applicationReferenceTrimDB = current
        }
        return report
    }

    func applyLFEInBand(router: RouterStore, reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
                        attempt: MeasurementWorkbenchAttempt) {
        guard inBandCanApply(router: router, reference: reference, low: low, attempt: attempt),
              let report = inBandApplicationReport(low: low, attempt: attempt), let trim = report.recommendedTrimDB,
              let channelBefore = activeProfile.channels.first(where: { $0.id == low.channelID }) else { return }
        let previous = workspace
        updateChannel(id: low.channelID) {
            $0.levelTrimDB = 0
            $0.lowFrequencyLevelAlignment = nil
            $0.lfeInBandAlignment = report
        }
        do {
            try saveNow()
            lfeLevelApplyUndo = .init(profileID: activeProfile.id, channel: channelBefore, applied: report)
            workbenchStatus = String(format: L("%@ 已套用帶內基準 %+.2f dB。", "%@ applied in-band baseline %+.2f dB."), low.displayName, trim)
        } catch {
            installRestoredWorkspace(previous)
            workbenchStatus = L("無法保存帶內校準：\(error.localizedDescription)", "Unable to save in-band calibration: \(error.localizedDescription)")
        }
    }

    func restoreLFELevelApplication() {
        guard !isBackupRestoreBlocked, !isAnyCalibrationActive, let undo = lfeLevelApplyUndo,
              activeProfile.id == undo.profileID,
              activeProfile.channels.first(where: { $0.id == undo.channel.id })?.lfeInBandAlignment == undo.applied else { return }
        let previous = workspace
        updateChannel(id: undo.channel.id) {
            // Undo only the three fields this transaction changed. Preserve
            // any subsequent Delay, Polarity, Phase or source adjustments.
            $0.levelTrimDB = undo.channel.levelTrimDB
            $0.lowFrequencyLevelAlignment = undo.channel.lowFrequencyLevelAlignment
            $0.lfeInBandAlignment = undo.channel.lfeInBandAlignment
        }
        do {
            try saveNow(); lfeLevelApplyUndo = nil
            workbenchStatus = L("已復原本次 LFE 電平套用。", "Restored previous LFE level setting.")
        } catch { installRestoredWorkspace(previous); workbenchStatus = L("無法復原：\(error.localizedDescription)", "Unable to restore: \(error.localizedDescription)") }
    }
}
