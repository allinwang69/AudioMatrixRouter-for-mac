import AudioMatrixCore
import CryptoKit
import Foundation

struct WorkbenchMeasurementOptions {
    // Optional target-only attenuation for automated Before and its replayed After.
    var subSweepAttenuationDB: Double?
    var referenceID = ""
    var delaySeconds = 10
    var signalDBFS = -30.0
    var lowFrequencyLevelProbeAttenuationDB = LowFrequencyLevelAlignment.defaultProbeAttenuationDB
    var durationSeconds = 4.0
    var maximumAttempts = 4
    var crossoverHz = 80.0
    var frequencyHz = 1_000.0
    var masterDB = -30.0
    var referencePhon = 80.0
    var absoluteSPL = false
    var bassComponent: BassAcousticComponent?
    var mainsHumExclusion: MainsHumFrequencyExclusion = .none
    var compensateFIRPreTrim = false
    var firAfterMaximumSignalDBFS = BeforeAfterDRCVerifier.maximumCompensatedSweepLevelDBFS
    var splOffsetDB = 0.0
}

@MainActor
extension CalibrationWorkspaceStore {
    var workbenchGroup: MeasurementWorkbenchGroup? {
        workspace.measurementWorkbenchGroups.first { $0.id == workbenchGroupID && $0.profileID == activeProfile.id }
    }

    func openMeasurementWorkbench(_ purpose: MeasurementPurpose, channelID: String? = nil,
                                  channelIDs: Set<String>? = nil, expectedFilterID: FIRFilterID? = nil,
                                  delaySeconds: Int? = nil, signalDBFS: Double? = nil) {
        guard !isAnyCalibrationActive else { return }
        if let delaySeconds { workbenchOptions.delaySeconds = min(120, max(0, delaySeconds)) }
        if let signalDBFS, signalDBFS.isFinite { workbenchOptions.signalDBFS = min(-18, max(-50, signalDBFS)) }
        workbenchPurpose = purpose
        workbenchRequestedChannelID = channelID
        workbenchRequestedChannelIDs = channelIDs
        workbenchExpectedFilterID = expectedFilterID
        workbenchNavigationRequested = true
        workbenchNavigationID = UUID()
    }

    func newWorkbenchGroup() {
        guard !isAnyCalibrationActive else { return }
        let group = MeasurementWorkbenchGroup(name: Date().formatted(date: .abbreviated, time: .shortened),
                                              profileID: activeProfile.id)
        mutateWorkspace { $0.measurementWorkbenchGroups.append(group) }
        workbenchGroupID = group.id
        do { try saveNow() } catch { lastError = error.localizedDescription }
    }

    func workbenchTargets(router: RouterStore, allowBassManagedSub: Bool = false) -> [LevelCalibrationTarget] {
        var result: [LevelCalibrationTarget] = []
        var offset = 0
        for uid in router.configuration.selectedOutputDeviceUIDs {
            guard let device = router.catalog.devices.first(where: { $0.uid == uid }) else { continue }
            for channel in activeProfile.channels where channel.endpoint.deviceUID == uid {
                guard let role = channel.role, role != .unassigned else { continue }
                let target = LevelCalibrationTarget(channelID: channel.id,
                    displayName: "\(role.shortLabel) · Out \(offset + channel.endpoint.channel)",
                    outputIndex: offset + channel.endpoint.channel - 1, role: role)
                if batchTargetMatchesRouting(target, router: router, allowBassManagedSub: allowBassManagedSub) {
                    result.append(target)
                }
            }
            offset += device.outputChannelCount
        }
        return result.sorted { $0.outputIndex < $1.outputIndex }
    }

    /// Only signal-affecting settings participate. Saving measured summaries
    /// must not invalidate the sibling output just measured in the same group.
    func workbenchContext(router: RouterStore, target: LevelCalibrationTarget,
                          purpose: MeasurementPurpose, options: WorkbenchMeasurementOptions) -> String {
        var values: [String: String] = [
            "profile": activeProfile.id.uuidString,
            "position": activeProfile.measurementPositionID?.rawValue ?? "none",
            "mic": activeProfile.measurementInputDeviceUID ?? "none",
            "curve": activeMicrophoneCalibrationAsset()?.id.uuidString ?? "none",
            "orientation": activeProfile.microphoneOrientation?.rawValue ?? "none",
            "rate": String(router.configuration.sampleRate),
            "frames": String(router.configuration.bufferFrameSize),
            "devices": router.configuration.selectedOutputDeviceUIDs.joined(separator: "|"),
            "purpose": purpose.rawValue, "signal": String(options.signalDBFS),
            "profileEnabled": String(activeProfile.playbackDSPEnabled == true)
        ]
        if purpose == .firAfter {
            values["compensateFIRPreTrim"] = String(options.compensateFIRPreTrim)
        }
        if purpose == .before, target.role.isLowFrequency, let limit = options.subSweepAttenuationDB {
            values["subSweepAttenuationDB"] = String(limit)
        }
        if purpose == .level && target.role.isLowFrequency {
            values["lowFrequencyProbeAttenuation"] = String(options.lowFrequencyLevelProbeAttenuationDB)
        }
        let timing = purpose == .timing || purpose == .timingAfter
        if purpose == .bassAfter {
            values["protocol"] = BassAcousticMeasurement.protocolVersion
            values["reference"] = options.referenceID
            values["clockEpoch"] = workbenchClockEpoch.uuidString
            values["actualPlayback"] = router.bassAcousticPlaybackReceipt
        }
        if timing { values["clockEpoch"] = workbenchClockEpoch.uuidString }
        if purpose != .level {
            values["bank"] = timing ? router.commonTimingBankSignature : router.workbenchBankSignature
            values["night"] = String(router.nightAttenuationDB)
            values["subSafety"] = String(router.effectiveLowFrequencySafetyAttenuationDB)
            values["dolby"] = String(describing: router.dolbyLFEBoostRequested)
        }
        if purpose != .loudness { values["master"] = String(router.masterAttenuationDB) }
        else {
            values["frequency"] = String(target.role.isLowFrequency ? 63 : options.frequencyHz)
            values["spl"] = "\(options.absoluteSPL)/\(options.splOffsetDB)"
            values["phon"] = String(options.referencePhon)
        }
        if timing { values["crossover"] = String(options.crossoverHz) }
        if purpose == .before { values["duration"] = String(target.role.isLowFrequency ? LowFrequencyCalibrationPolicy.sweepDurationSeconds : options.durationSeconds) }
        if purpose == .before || timing { values["reference"] = options.referenceID }
        let ids = timing || purpose == .bassAfter ? Set(activeProfile.channels.map(\.id))
            : Set([target.channelID, purpose == .before ? options.referenceID : target.channelID])
        for channel in activeProfile.channels where ids.contains(channel.id) {
            let key = channel.id
            if purpose != .level, let alignment = channel.effectiveLowFrequencyAlignmentDB {
                values[key + "/lowFrequencyLevel"] = String(alignment)
            }
            values[key] = "\(channel.physicalSpeakerID?.rawValue ?? "none")/\(channel.role?.rawValue ?? "none")/\(channel.levelTrimDB)/\(channel.delayMilliseconds)/\(channel.invertPolarity)/\(channel.phaseAlignmentEnabled == true)/\(channel.phaseReferenceFrequencyHz ?? 0)/\(channel.phaseLagDegrees ?? 0)"
        }
        // Routing is a dependency, not permission to sum simultaneous sweeps.
        values["routing"] = router.configuration.matrixGains.map(String.init(describing:)).joined(separator: ",")
        let text = values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func recordWorkbench(_ attempt: MeasurementWorkbenchAttempt, groupID: UUID) throws {
        mutateWorkspace { workspace in
            guard let i = workspace.measurementWorkbenchGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if let j = workspace.measurementWorkbenchGroups[i].attempts.firstIndex(where: { $0.id == attempt.id }) {
                workspace.measurementWorkbenchGroups[i].attempts[j] = attempt
            } else { workspace.measurementWorkbenchGroups[i].attempts.append(attempt) }
        }
        try saveNow()
    }

    func stopWorkbench(router: RouterStore) {
        workbenchStopRequested = true
        switch workbenchPurpose {
        case .before: cancelSweepCalibration(router: router)
        case .timing, .timingAfter: cancelCommonTiming(router: router)
        case .firAfter: cancelFIRVerification(router: router)
        case .level: cancelLevelCalibration(router: router)
        case .loudness: cancelLoudnessMasterMeasurement(router: router)
        case .bassAfter, .lfeInBand:
            router.stopCalibrationSweep()
            workbenchTask?.cancel()
        }
        workbenchStatus = L(
            "測試音已停止；等待分析／恢復完成，期間不會啟動下一顆。",
            "Test tone stopped; waiting for analysis/restoration to complete. No next speaker will start during this time."
        )
    }

    private func waitForWorkbenchEngine() async {
        // Do not cancel this owner while the child is restoring Master/engine.
        while measurementEngineBusy || !rawESSReanalysisRunning.isEmpty || !rawESSRepeatabilityRunning.isEmpty {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func startWorkbench(router: RouterStore, requested: [LevelCalibrationTarget],
                        options: WorkbenchMeasurementOptions, masterPoints: [Double]? = nil,
                        lowFrequencyLevelPair: LowFrequencyLevelPair? = nil) {
        let purpose = workbenchPurpose
        guard purpose != .lfeInBand, !isBackupRestoreBlocked, !requested.isEmpty,
              requested.allSatisfy({
                  batchTargetMatchesRouting($0, router: router, allowBassManagedSub: purpose == .level)
              }),
              let position = activeProfile.measurementPositionID,
              activeMicrophoneCalibrationAsset() != nil,
              options.signalDBFS.isFinite, options.frequencyHz.isFinite,
              LowFrequencyLevelAlignment.baseRange.contains(options.lowFrequencyLevelProbeAttenuationDB),
              options.durationSeconds.isFinite, (1...4).contains(options.durationSeconds),
              options.masterDB.isFinite, options.crossoverHz.isFinite,
              options.splOffsetDB.isFinite, options.referencePhon.isFinite else {
            workbenchStatus = L(
                "請先完成位置、麥克風／校正檔、聲道角色與 routing；等待現有工作結束。",
                "Complete position, microphone/calibration file, channel roles, and routing first, and wait for active tasks to finish."
            ); return
        }
        if workbenchGroup == nil { newWorkbenchGroup() }
        guard let group = workbenchGroup else { return }
        if let pair = lowFrequencyLevelPair {
            guard purpose == .level, requested.count == 2,
                  requested[0].channelID == pair.referenceChannelID, !requested[0].role.isLowFrequency,
                  requested[1].channelID == pair.lowChannelID, requested[1].role.isLowFrequency,
                  (-60 ... -20).contains(pair.nominalSignalDBFS),
                  pair.nominalSignalDBFS == options.signalDBFS,
                  pair.baseAttenuationDB == options.lowFrequencyLevelProbeAttenuationDB else { return }
        }
        if purpose == .bassAfter {
            startBassWorkbench(router: router, requested: requested, options: options, group: group, position: position)
            return
        }
        if purpose == .loudness && router.bassManagementSettings.requiresPlaybackStage {
            workbenchStatus = L(
                "請先停用 Bass Management 並取消比較預留，再量原始單顆響度基準；目前量測不含低頻合流。播放中的 ISO 已計入各路 Bass 固定預留量。",
                "Disable Bass Management and clear comparison headroom before measuring a raw single-speaker loudness baseline; current measurement excludes bass summation. Active ISO playback already accounts for each channel's fixed Bass headroom."
            ); return
        }
        let allTargets = workbenchTargets(router: router)
        if purpose == .firAfter, let expected = workbenchExpectedFilterID,
           requested.count != 1 || router.controller.stagedFIRPlaybackDeployment?.lanes.first(where: {
               $0.logicalOutputIndex == requested[0].outputIndex
           })?.lane.filterID != expected {
            workbenchStatus = L(
                "目前 bank 並非原頁面選取的 FIR；請回接入播放頁確認，不會自動換 bank。",
                "The active bank does not match the FIR selected on the source page; return to the playback integration page to verify. The bank will not be switched automatically."
            ); return
        }
        let reference = allTargets.first { $0.channelID == options.referenceID && !$0.role.isLowFrequency }
        if (purpose == .before || purpose == .timing), reference == nil {
            workbenchStatus = L(
                "請指定固定全頻參考，LFE／SUB 不負責播放同步 pilot。",
                "Select a fixed full-range reference; LFE/SUB does not play the sync pilot."
            ); return
        }
        let points = Array(Set(masterPoints ?? [options.masterDB])).sorted()
        if purpose == .loudness && (points.isEmpty || points.count > 49 || points.contains { !$0.isFinite || $0 < -48 || $0 > router.masterUpperLimitDB }) {
            workbenchStatus = L(
                "此 Master 點高於目前可用上限；請降低測量點，不會默默截斷並標成原值。",
                "This Master point exceeds the current upper limit; lower the target point. It will not be silently clamped and labeled as the original value."
            ); return
        }
        workbenchBusy = true
        workbenchStopRequested = false
        workbenchTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer { self.workbenchBusy = false; self.workbenchTask = nil; self.workbenchDispatching = false }
            do {
                if purpose == .timing || purpose == .timingAfter {
                    try await self.runWorkbenchTiming(router: router, requested: requested, allTargets: allTargets,
                        group: group, position: position, options: options, after: purpose == .timingAfter)
                    return
                }
                let jobs = requested.flatMap { target in
                    (purpose == .loudness ? points : [options.masterDB]).map { (target, $0) }
                }
                for (target, master) in jobs {
                    var options = options
                    options.masterDB = master
                    if self.workbenchStopRequested { break }
                    guard self.activeProfile.id == group.profileID,
                          self.activeProfile.measurementPositionID == position,
                          self.batchTargetMatchesRouting(target, router: router, allowBassManagedSub: purpose == .level) else {
                        throw CommonTimingAnalysisFailure(L(
                            "Profile／位置／routing 已改變；本輪停止。",
                            "Profile, position, or routing changed; session stopped."
                        ), retryable: false)
                    }
                    var attempt = MeasurementWorkbenchAttempt(purpose: purpose, positionID: position,
                        channelID: target.channelID, channelName: target.displayName,
                        masterDB: purpose == .loudness ? options.masterDB : nil,
                        contextSignature: self.workbenchContext(router: router, target: target, purpose: purpose, options: options))
                    if purpose == .level {
                        attempt.lowFrequencyLevelPair = lowFrequencyLevelPair
                        attempt.levelStimulusDBFS = min(-20, max(-60, options.signalDBFS))
                            + (target.role.isLowFrequency ? options.lowFrequencyLevelProbeAttenuationDB : 0)
                    }
                    try self.recordWorkbench(attempt, groupID: group.id)
                    self.resetWorkbenchCaptureEvidence()
                    self.workbenchStatus = L(
                        "\(purpose.title) · \(target.displayName)；完成後保存至本組。",
                        "\(purpose.title) · \(target.displayName); results will be saved to this group on completion."
                    )
                    self.workbenchDispatching = true
                    switch purpose {
                    case .before:
                        self.startSweepCalibration(router: router, targets: [target], referenceChannelID: nil,
                            delaySeconds: options.delaySeconds, signalLevelDBFS: options.signalDBFS,
                            durationSeconds: options.durationSeconds, applyTimingRecommendations: false, capturePairAndCheck: true,
                            acousticReference: reference, conditionSignature: attempt.contextSignature,
                            subSweepAttenuationDB: options.subSweepAttenuationDB)
                    case .level:
                        self.startLevelCalibration(router: router, targets: [target],
                            delaySeconds: options.delaySeconds, signalLevelDBFS: Float(options.signalDBFS),
                            lowFrequencyProbeAttenuationDB: options.lowFrequencyLevelProbeAttenuationDB,
                            saveLevelSummary: lowFrequencyLevelPair == nil)
                    case .loudness:
                        let retained = self.workbenchGroup.map { MeasurementWorkbenchEvidence.loudnessPoints(
                            group: $0, position: position, channel: target.channelID, context: attempt.contextSignature) } ?? []
                        self.startLoudnessMasterMeasurement(router: router, output: target.outputIndex,
                            frequencyHz: target.role.isLowFrequency ? 63 : options.frequencyHz,
                            delaySeconds: options.delaySeconds, signalLevelDBFS: options.signalDBFS,
                            masterStartDB: options.masterDB, masterEndDB: options.masterDB, masterStepDB: 6,
                            referencePhon: options.referencePhon, useAbsoluteSPL: options.absoluteSPL,
                            splOffsetDB: options.splOffsetDB, singleMasterDB: options.masterDB, retainingPoints: retained)
                    case .firAfter: break
                    case .timing, .timingAfter, .bassAfter, .lfeInBand: break
                    }
                    self.workbenchDispatching = false
                    if purpose == .firAfter {
                        do { try await self.runWorkbenchFIRAfter(router: router, target: target, options: options, attempt: &attempt) }
                        catch { attempt.outcome = .failed; attempt.detail = error.localizedDescription }
                    } else {
                        await self.waitForWorkbenchEngine()
                        switch purpose {
                        case .before:
                            let row = self.sweepBatchResults[target.channelID]
                            attempt.sessionIDs = row?.sessionIDs ?? []
                            attempt.outcome = row?.magnitudePassed == true ? .usable : .failed
                            attempt.detail = ([row?.status ?? self.sweepCalibrationPhase.label] + (row?.errors ?? [])).joined(separator: " · ")
                        case .level:
                            if case .completed = self.levelCalibrationPhase,
                               let reading = self.lastLevelCalibrationReadingDBFS {
                                attempt.outcome = .usable
                                attempt.levelDBFS = reading
                            } else { attempt.outcome = .failed }
                            attempt.detail = self.levelCalibrationPhase.label + L(
                                "；未套用 Trim，亦非絕對 SPL 校準。",
                                "; Trim not applied, and not an absolute SPL calibration."
                            )
                        case .loudness:
                            if case .completed = self.loudnessMeasurementPhase,
                               let point = self.loudnessMeasurementPoints.first(where: { abs($0.routerMasterDB - options.masterDB) < 0.001 }) {
                                attempt.outcome = .usable; attempt.loudnessPoint = point
                            } else { attempt.outcome = .failed }
                            attempt.detail = self.loudnessMeasurementPhase.label + L(
                                "；這是單一 Master 點，不等於完整響度基準已驗收。",
                                "; this is a single Master point and does not verify a complete loudness baseline."
                            )
                        default: break
                        }
                    }
                    // A restored normal graph ramps from dry. Wait for the restored FIR bank
                    // ramp to settle before comparing playback identity in both manual/MCP and
                    // automatic workbench runs.
                    for _ in 0..<40 where !self.workbenchStopRequested && !router.commonTimingPlaybackStable {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    attempt.rawAssetIDs = self.workbenchCapturedAssetIDs
                    if self.workbenchStopRequested {
                        attempt.outcome = .cancelled
                        attempt.detail = L(
                            "本輪已停止；保留已保存資料，不沿用舊 PASS。",
                            "Session stopped; saved data preserved, prior PASS not carried over."
                        )
                    } else if self.workbenchContext(router: router, target: target, purpose: purpose, options: options) != attempt.contextSignature {
                        attempt.outcome = .failed
                        attempt.detail = L(
                            "量測期間條件改變；資料保留，不視為同條件可用結果。",
                            "Conditions changed during measurement; data preserved but not treated as a matching-condition usable result."
                        )
                        self.workbenchStopRequested = true
                    }
                    try self.recordWorkbench(attempt, groupID: group.id)
                    if lowFrequencyLevelPair != nil && attempt.outcome != .usable {
                        self.workbenchStatus = L(
                            "配對量測未通過。請查看讀值與噪音，確認音量後再手動重測。",
                            "Paired measurement did not pass. Check readings and noise floor, verify volume, then retake manually."
                        )
                        return
                    }
                    if target.role.isLowFrequency && attempt.outcome != .usable {
                        self.workbenchStatus = L(
                            "低頻未通過，已停止本批；檢查結果後再手動補量。",
                            "Low-frequency measurement did not pass; batch stopped. Review results before retaking manually."
                        ); return
                    }
                }
                self.workbenchStatus = self.workbenchStopRequested
                    ? L("本輪已停止，結果已保留。", "Session stopped; results preserved.")
                    : L("本批完成；其他批次不會自動開始。結果已保存，尚未自動套用任何修正。",
                        "Batch complete; other batches will not start automatically. Results saved with no corrections applied automatically.")
            } catch {
                self.workbenchStatus = L("本輪停止：\(error.localizedDescription)", "Session stopped: \(error.localizedDescription)")
                // Persist an explicit terminal status rather than leaving a
                // green prior attempt or a forever-running cell after an error.
                self.mutateWorkspace { workspace in
                    guard let i = workspace.measurementWorkbenchGroups.firstIndex(where: { $0.id == group.id }) else { return }
                    for j in workspace.measurementWorkbenchGroups[i].attempts.indices where workspace.measurementWorkbenchGroups[i].attempts[j].outcome == .running {
                        workspace.measurementWorkbenchGroups[i].attempts[j].outcome = .failed
                        workspace.measurementWorkbenchGroups[i].attempts[j].detail = error.localizedDescription
                    }
                }
                do { try self.saveNow() } catch { self.lastError = L("保存量測結果失敗：\(error.localizedDescription)", "Failed to save measurement results: \(error.localizedDescription)") }
            }
        }
    }

    func lowFrequencyLevelMatch(
        router: RouterStore, reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
        options: WorkbenchMeasurementOptions
    ) -> LowFrequencyLevelAlignment? {
        guard !reference.role.isLowFrequency, low.role.isLowFrequency,
              batchTargetMatchesRouting(reference, router: router),
              batchTargetMatchesRouting(low, router: router, allowBassManagedSub: true),
              let position = activeProfile.measurementPositionID, let group = workbenchGroup else { return nil }
        let attempts = group.attempts.filter {
            $0.purpose == .level && $0.positionID == position
                && $0.lowFrequencyLevelPair?.referenceChannelID == reference.channelID
                && $0.lowFrequencyLevelPair?.lowChannelID == low.channelID
        }
        guard let pair = attempts.last?.lowFrequencyLevelPair,
              pair.nominalSignalDBFS == options.signalDBFS,
              pair.baseAttenuationDB == options.lowFrequencyLevelProbeAttenuationDB,
              let mainAttempt = attempts.last(where: { $0.lowFrequencyLevelPair == pair && $0.channelID == reference.channelID }),
              let lowAttempt = attempts.last(where: { $0.lowFrequencyLevelPair == pair && $0.channelID == low.channelID }),
              mainAttempt.outcome == .usable, lowAttempt.outcome == .usable,
              mainAttempt.levelStimulusDBFS == pair.nominalSignalDBFS,
              lowAttempt.levelStimulusDBFS == pair.nominalSignalDBFS + pair.baseAttenuationDB,
              mainAttempt.contextSignature == workbenchContext(router: router, target: reference, purpose: .level, options: options),
              lowAttempt.contextSignature == workbenchContext(router: router, target: low, purpose: .level, options: options),
              let referenceLevel = mainAttempt.levelDBFS, let lowLevel = lowAttempt.levelDBFS,
              let referenceChannel = activeProfile.channels.first(where: { $0.id == reference.channelID }),
              activeProfile.channels.first(where: { $0.id == low.channelID })?.isIncluded == true,
              referenceChannel.isIncluded else { return nil }
        return .estimate(pair: pair, referenceMicDBFS: referenceLevel, lowMicDBFS: lowLevel,
                         referenceTrimDB: activeProfile.playbackDSPEnabled == true ? referenceChannel.levelTrimDB : 0)
    }

    func applyLowFrequencyLevelMatch(
        router: RouterStore, reference: LevelCalibrationTarget, low: LevelCalibrationTarget,
        options: WorkbenchMeasurementOptions
    ) {
        guard !isBackupRestoreBlocked,
              activeProfile.playbackDSPEnabled == true,
              let estimate = lowFrequencyLevelMatch(router: router, reference: reference, low: low, options: options),
              estimate.canApply else { return }
        let previous = workspace
        updateChannel(id: low.channelID) {
            $0.levelTrimDB = 0
            $0.lowFrequencyLevelAlignment = estimate
            $0.lfeInBandAlignment = nil
        }
        do {
            try saveNow()
            workbenchStatus = String(format: L(
                "%@ 已套用配對 %+.2f dB。可在輸出校正查看。",
                "%@ applied level match %+.2f dB. View in Output Correction."
            ), low.displayName, estimate.attenuationDB)
        } catch {
            installRestoredWorkspace(previous)
            workbenchStatus = L("無法保存低頻配對：\(error.localizedDescription)", "Unable to save low-frequency level match: \(error.localizedDescription)")
        }
    }

    private func runWorkbenchTiming(router: RouterStore, requested: [LevelCalibrationTarget],
        allTargets: [LevelCalibrationTarget], group: MeasurementWorkbenchGroup, position: MeasurementPositionID,
        options: WorkbenchMeasurementOptions, after: Bool) async throws {
        resetWorkbenchCaptureEvidence()
        let targets = after ? (activeProfile.commonTimingPlan?.sweepTargets ?? []) : allTargets
        let referenceID = after ? (activeProfile.commonTimingPlan?.referenceChannelID ?? "") : options.referenceID
        let resume = group.timingBatchID != nil && group.timingBatchID == activeProfile.commonTimingCaptureBatch?.id
            && commonTimingBatchIsCurrent(router: router)
            && (activeProfile.commonTimingCaptureBatch?.context.verificationPlanID != nil) == after
        let purpose: MeasurementPurpose = after ? .timingAfter : .timing
        let previousAttempts = group.attempts.filter { $0.purpose == purpose && $0.positionID == position }
        if group.timingBatchID != nil && !previousAttempts.isEmpty && !resume {
            throw CommonTimingAnalysisFailure(L(
                "本組 Timing 基準／播放條件已失效或被其他批次取代；請建立新組。舊 Raw 與結果保留為歷史，不會默默清空再混用。",
                "This group's Timing baseline or playback conditions are stale or superseded by another batch; create a new group. Prior Raw captures and results are kept as history and never silently cleared or mixed."
            ), retryable: false)
        }
        var selected = requested.filter { t in targets.contains { $0.channelID == t.channelID } }
        if resume, let reference = targets.first(where: { $0.channelID == referenceID }),
           let batch = activeProfile.commonTimingCaptureBatch,
           CommonTimingAlignment.pairProblem(target: reference, pair: batch.pair(for: reference)) == nil {
            if selected.count > 1 { selected.removeAll { $0.channelID == referenceID } }
            else if selected.first?.channelID == referenceID, batch.takes.contains(where: { $0.channelID != referenceID }) {
                throw CommonTimingAnalysisFailure(L(
                    "重測共同參考會影響其他聲道：請建立新量測組，不沿用舊相對證據。",
                    "Retaking the common reference affects other channels: create a new measurement group instead of reusing prior relative evidence."
                ), retryable: false)
            }
        }
        if let reference = targets.first(where: { $0.channelID == referenceID }),
           !selected.contains(where: { $0.channelID == referenceID }),
           !resume || activeProfile.commonTimingCaptureBatch?.pendingTargets.contains(where: { $0.channelID == referenceID }) == true {
            selected.insert(reference, at: 0)
        }
        guard !selected.isEmpty else { throw CommonTimingAnalysisFailure(L("沒有相符的已套用 Timing 方案／聲道。", "No matching applied Timing plan or channel."), retryable: false) }
        var attempts = selected.map { target in MeasurementWorkbenchAttempt(purpose: after ? .timingAfter : .timing,
            positionID: position, channelID: target.channelID, channelName: target.displayName,
            contextSignature: workbenchContext(router: router, target: target, purpose: after ? .timingAfter : .timing, options: options)) }
        for attempt in attempts { try recordWorkbench(attempt, groupID: group.id) }
        workbenchDispatching = true
        startCommonTiming(router: router, targets: targets, referenceID: referenceID,
            crossoverHz: options.crossoverHz, delaySeconds: options.delaySeconds, levelDBFS: options.signalDBFS,
            verifyApplied: after, maximumAttemptsPerChannel: options.maximumAttempts,
            resumeExisting: resume, requestedChannelIDs: Set(selected.map(\.channelID)),
            isolatedTimingInAutomaticRun: automatic.running)
        workbenchDispatching = false
        let started = commonTimingBusy
        if started {
            let batchID = activeProfile.commonTimingCaptureBatch?.id
            mutateWorkspace { workspace in
                if let i = workspace.measurementWorkbenchGroups.firstIndex(where: { $0.id == group.id }) {
                    workspace.measurementWorkbenchGroups[i].timingBatchID = batchID
                }
            }
        }
        await waitForWorkbenchEngine()
        for i in attempts.indices {
            let target = selected[i]
            let pair = activeProfile.commonTimingCaptureBatch?.pair(for: target) ?? []
            let problem = CommonTimingAlignment.pairProblem(target: target, pair: pair)
            let verified = activeProfile.commonTimingPlan?.afterResults?.first { $0.id == target.channelID }
            attempts[i].rawAssetIDs = activeProfile.commonTimingCaptureBatch?.attempts.filter { $0.channelID == target.channelID }.flatMap(\.rawAssetIDs)
            attempts[i].rawAssetIDs = (attempts[i].rawAssetIDs ?? []) + (workbenchPreflightAssetIDs[target.channelID] ?? [])
            attempts[i].outcome = started && !workbenchStopRequested && commonTimingBatchIsCurrent(router: router)
                && problem == nil && (!after || verified?.passed == true) ? .usable : .failed
            attempts[i].detail = activeProfile.commonTimingCaptureBatch?.preflightProblems?[target.channelID]
                ?? (started ? (problem ?? (after
                    ? L("After 結果請見下方逐聲道報告。", "See per-channel After report below.")
                    : L("兩次配對可用；整組完整後才產生方案，尚未套用。", "Paired takes usable; plan will be generated once the full group is complete, not yet applied."))) : commonTimingStatus)
            if workbenchStopRequested { attempts[i].outcome = .cancelled }
            try recordWorkbench(attempts[i], groupID: group.id)
        }
        workbenchStatus = commonTimingStatus
    }

    private func runWorkbenchFIRAfter(router: RouterStore, target: LevelCalibrationTarget,
        options: WorkbenchMeasurementOptions, attempt: inout MeasurementWorkbenchAttempt) async throws {
        guard let lane = router.controller.stagedFIRPlaybackDeployment?.lanes.first(where: { $0.logicalOutputIndex == target.outputIndex }),
              let filter = workspace.firFilters.first(where: { $0.id == lane.lane.filterID }),
              let source = workspace.measurementSessions.first(where: { $0.id == filter.measurementSessionID }) else {
            attempt.outcome = .failed
            attempt.detail = L(
                "此輸出沒有相符的 staged DRC filter；請先在接入播放頁準備 bank。工作台不會重載或覆蓋目前 bank。",
                "No matching staged DRC filter for this output; prepare a bank on the playback integration page first. Workbench will not reload or overwrite the active bank."
            ); return
        }
        if let expected = workbenchExpectedFilterID, filter.id != expected {
            throw CommonTimingAnalysisFailure(L(
                "受測 bank 已改變；不是原頁面指定的 FIR，未播放測試音。",
                "Target bank changed and no longer matches the FIR selected on the source page; test tone was not played."
            ), retryable: false)
        }
        await withCheckedContinuation { continuation in
            evaluateRawESSRepeatability(containing: source.id) { _ in continuation.resume() }
        }
        var reports: [BeforeAfterDRCVerificationReport] = []
        for _ in 0..<2 {
            if workbenchStopRequested { break }
            workbenchDispatching = true
            startFIRVerification(
                router: router,
                filterID: filter.id,
                delaySeconds: options.delaySeconds,
                compensatePreTrim: options.compensateFIRPreTrim,
                maximumSignalDBFS: options.firAfterMaximumSignalDBFS
            )
            workbenchDispatching = false
            await waitForWorkbenchEngine()
            guard case .completed(let id) = firVerificationPhase else {
                attempt.outcome = .failed; attempt.detail = firVerificationPhase.label; return
            }
            attempt.sessionIDs.append(id)
            guard let after = workspace.measurementSessions.first(where: { $0.id == id }),
                  let beforeReport = rawESSReanalysisReports[source.id], let afterReport = rawESSReanalysisReports[id],
                  let gate = rawESSExitGateReports.first(where: { $0.magnitudePassed && $0.sessionIDs.contains(source.id) }) else {
                attempt.outcome = .failed
                attempt.detail = L(
                    "Raw 已保存，但缺少同條件 Before／After 分析；不可標示通過。",
                    "Raw capture saved, but matching-condition Before/After analysis is missing; cannot mark as passed."
                ); return
            }
            let report = try BeforeAfterDRCVerifier.evaluate(filter: filter, sourceSession: source,
                sourceReanalysis: beforeReport, sourceExitGate: gate, afterSession: after, afterReanalysis: afterReport)
            reports.append(report)
            if target.role.isLowFrequency && !report.passed { break }
        }
        attempt.outcome = reports.count == 2 && reports.allSatisfy(\.passed) ? .usable : .failed
        let compNote = (options.compensateFIRPreTrim && !target.role.isLowFrequency)
            ? L("（已補償 Bank Pre-Trim 測試電平）", " (Bank Pre-Trim test level compensated)")
            : ""
        let passedCount = reports.filter(\.passed).count
        let failureSummary = reports.flatMap(\.failureReasons).joined(separator: " · ")
        attempt.detail = L(
            "After \(passedCount) / 2 通過\(compNote)。\(failureSummary)",
            failureSummary.isEmpty
                ? "After \(passedCount) / 2 passed\(compNote)."
                : "After \(passedCount) / 2 passed\(compNote). \(failureSummary)"
        )
    }
}
