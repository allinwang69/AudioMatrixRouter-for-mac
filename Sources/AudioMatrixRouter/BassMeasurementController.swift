import AudioMatrixCore
import Foundation

@MainActor
extension CalibrationWorkspaceStore {
    func bassWorkbenchTargets(router: RouterStore) -> [LevelCalibrationTarget] {
        let endpoints = Set(router.bassManagementSettings.mains.map(\.endpoint))
        let ids = Set(activeProfile.channels.filter { endpoints.contains($0.endpoint) }.map(\.id))
        return workbenchTargets(router: router).filter { ids.contains($0.channelID) && !$0.role.isLowFrequency }
    }

    func bassCrossover(router: RouterStore, channelID: String) -> Double? {
        guard let channel = activeProfile.channels.first(where: { $0.id == channelID }) else { return nil }
        return router.bassManagementSettings.mains.first { $0.endpoint == channel.endpoint }?.crossoverHz
    }

    func bassWorkbenchReport(router: RouterStore, target: LevelCalibrationTarget,
                             options: WorkbenchMeasurementOptions) -> BassAcousticReport? {
        guard let group = workbenchGroup, let position = activeProfile.measurementPositionID,
              let fc = bassCrossover(router: router, channelID: target.channelID) else { return nil }
        return BassAcousticMeasurement.report(group: group, position: position, channelID: target.channelID,
            context: workbenchContext(router: router, target: target, purpose: .bassAfter, options: options),
            crossoverHz: fc, mainsHumExclusion: options.mainsHumExclusion)
    }

    func startBassWorkbench(router: RouterStore, requested: [LevelCalibrationTarget],
        options: WorkbenchMeasurementOptions, group: MeasurementWorkbenchGroup, position: MeasurementPositionID) {
        let available = bassWorkbenchTargets(router: router)
        let all = workbenchTargets(router: router)
        guard !isAnyCalibrationActive, router.bassManagementSettings.enabled,
              let sub = router.bassManagedSubOutputIndex,
              requested.allSatisfy({ t in available.contains { $0.channelID == t.channelID } }),
              let reference = all.first(where: { $0.channelID == options.referenceID && !$0.role.isLowFrequency }),
              let microphone = activeProfile.measurementInputDeviceUID,
              router.controller.state.isRunning, router.commonTimingPlaybackStable else {
            workbenchStatus = L("請先啟動並套用 Bass Management，選固定全頻參考及已分頻的主聲道；等待 A/B 穩定。",
                                "Start and apply Bass Management first, select a fixed full-range reference and crossover-managed main channel(s), and wait for A/B stability."); return
        }
        let curve: MicrophoneCalibrationCurve
        do { curve = try activeMicrophoneCalibrationCurve() }
        catch { workbenchStatus = error.localizedDescription; return }
        let rate = router.configuration.sampleRate
        let bank = router.controller.stagedFIRPlaybackDeployment
        // Include maximum FIR tail + output delay + room decay. Long-tap
        // captures request a larger preallocated buffer, never allocate in RT.
        let quiet = max(1.2, Double(bank?.maximumTapCount ?? 0)/rate
            + Double(bank?.partitionSize ?? 0)/rate + 1.2)
        let configuration = SweepMeasurementConfiguration(sampleRate: rate, durationSeconds: 4,
            startFrequencyHz: 20, endFrequencyHz: 400, levelDBFS: min(-18,max(-50,options.signalDBFS)),
            preRollSeconds: 0.5, tailSeconds: 1)
        workbenchBusy = true; workbenchStopRequested = false
        workbenchTask = Task { @MainActor [weak self, weak router] in
            guard let self, let router else { return }
            defer {
                router.stopCalibrationSweep(); router.endCalibrationAudio()
                self.workbenchBusy = false; self.workbenchTask = nil
            }
            var pending: MeasurementWorkbenchAttempt?
            do {
                let program = try BassAcousticMeasurement.program(sweep: configuration.excitation(), sampleRate: rate,
                    guardSeconds: quiet, levelDBFS: configuration.levelDBFS)
                let required = configuration.preRollFrames + program.samples.count + configuration.tailFrames
                // Bass context already includes every physical output and
                // the complete plan. Hash it once per poll, not once per
                // managed main (large layouts must not stall the UI).
                let signature = self.workbenchContext(router: router, target: requested[0], purpose: .bassAfter, options: options)
                let checkConditions = {
                    guard self.activeProfile.id == group.profileID,
                          self.activeProfile.measurementPositionID == position,
                          self.workbenchGroupID == group.id,
                          router.controller.state.isRunning,
                          router.commonTimingPlaybackStable,
                          signature == self.workbenchContext(router: router, target: requested[0], purpose: .bassAfter, options: options) else {
                        throw CommonTimingAnalysisFailure(
                            L("Bass／FIR／音量／麥克風／參考等條件已變；停止並保留 Raw。",
                              "Bass, FIR, volume, microphone, or reference conditions changed; stopped and preserved Raw Capture."),
                            retryable: false
                        )
                    }
                }
                self.resetWorkbenchCaptureEvidence()
                let components = options.bassComponent.map { [$0] } ?? BassAcousticComponent.allCases
                var first = MeasurementWorkbenchAttempt(purpose: .bassAfter, positionID: position,
                    channelID: requested[0].channelID, channelName: requested[0].displayName,
                    contextSignature: signature)
                first.bassComponent = components[0]; first.bassTakes = []
                first.bassPlaybackReceipt = router.bassAcousticPlaybackReceipt
                first.detail = L("準備／倒數／參考預檢中；未完成不沿用舊 PASS。",
                                 "Preparing / countdown / reference preflight; prior PASS is not carried over.")
                pending = first
                try self.recordWorkbench(first, groupID: group.id)
                for remaining in stride(from: min(120,max(0,options.delaySeconds)), to: 0, by: -1) {
                    try Task.checkCancellation()
                    self.workbenchStatus = L("Bass 合流 · \(remaining) 秒後先檢查主聲道 pilot；請保持安靜。",
                                             "Bass Summed · Checking main reference pilot in \(remaining) s; please stay quiet.")
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                try checkConditions()
                try router.beginCalibrationAudio(measurementInputUID: microphone, preserveBassPlayback: true,
                    measurementFrameCapacity: required)
                try await Task.sleep(nanoseconds: 300_000_000)
                try checkConditions()
                self.workbenchStatus = L("主聲道 pilot 預檢；低頻 ESS 靜音。",
                                         "Main channel pilot preflight; low-frequency ESS muted.")
                let peakProtectionFailure = CommonTimingAnalysisFailure(
                    L("輸出峰值保護已介入。請降低測試電平並用新電平重測此組。",
                      "Output peak protection engaged. Lower the test level and retake this set."),
                    retryable: true)
                let pilotOutputs = [reference.outputIndex]
                let pilotProtection = router.controller.outputPeakProtectionActivity(outputs: pilotOutputs)
                try await self.preflightAcousticReference(router: router, target: requested[0], reference: reference,
                    configuration: configuration, program: program)
                guard router.controller.outputPeakProtectionActivity(outputs: pilotOutputs) == pilotProtection else {
                    throw peakProtectionFailure
                }
                for target in requested {
                    for component in components {
                        try Task.checkCancellation(); try checkConditions()
                        if target.channelID != first.channelID || component != first.bassComponent { self.resetWorkbenchCaptureEvidence() }
                        var attempt = target.channelID == first.channelID && component == first.bassComponent ? first : MeasurementWorkbenchAttempt(purpose: .bassAfter, positionID: position,
                            channelID: target.channelID, channelName: target.displayName,
                            contextSignature: signature)
                        attempt.bassComponent = component; attempt.bassTakes = []
                        attempt.bassPlaybackReceipt = router.bassAcousticPlaybackReceipt
                        attempt.rawAssetIDs = self.workbenchCapturedAssetIDs
                        attempt.detail = L("\(component.title) · 準備兩次獨立 ESS；保留當前 FIR／Timing／音量，旁路動態 Loudness。",
                                           "\(component.title) · Preparing two independent ESS takes; keeping current FIR / Timing / volume with dynamic loudness bypassed.")
                        try self.recordWorkbench(attempt, groupID: group.id)
                        pending = attempt
                        for takeIndex in 1...2 {
                            try Task.checkCancellation(); try checkConditions()
                            self.workbenchStatus = "\(target.displayName) → SUB OUT \(sub+1) · \(component.title) · \(takeIndex)/2"
                            let testedOutputs = Array(Set([target.outputIndex, sub, reference.outputIndex]))
                            let peakProtection = router.controller.outputPeakProtectionActivity(outputs: testedOutputs)
                            try router.startCalibrationSweep(output: target.outputIndex, excitation: program.samples,
                                preRollFrames: configuration.preRollFrames, tailFrames: configuration.tailFrames,
                                referenceOutput: reference.outputIndex, targetRange: program.sweepRange,
                                bassComponent: component, bassSubOutput: sub)
                            let deadline = Date().addingTimeInterval(Double(required)/rate + 3)
                            while !router.calibrationSweepIsComplete {
                                try Task.checkCancellation(); try checkConditions()
                                guard Date() < deadline else {
                                    throw CommonTimingAnalysisFailure(L("Bass 錄音逾時。", "Bass capture timed out."), retryable: false)
                                }
                                try await Task.sleep(nanoseconds: 200_000_000)
                            }
                            let capture = router.copyCalibrationSweepCapture()
                            let assets = try self.persistCapturedInputs(target: target, configuration: configuration,
                                program: program, capture: capture, reference: reference,
                                purposeNote: "\(BassAcousticMeasurement.protocolVersion) · \(component.rawValue) · \(attempt.contextSignature)")
                            attempt.rawAssetIDs = self.workbenchCapturedAssetIDs
                            pending = attempt
                            guard router.controller.outputPeakProtectionActivity(outputs: testedOutputs) == peakProtection else {
                                throw peakProtectionFailure
                            }
                            let crossoverHz = self.bassCrossover(router: router, channelID: target.channelID)
                            let masterDB = router.masterAttenuationDB
                            let take: BassAcousticTake
                            do {
                                take = try await Task.detached(priority: .userInitiated) {
                                    try BassAcousticMeasurement.analyze(program: program, capture: capture, configuration: configuration,
                                        microphoneCalibration: curve.points, rawAssetIDs: assets.map(\.id),
                                        component: component, crossoverHz: crossoverHz)
                                }.value
                            } catch {
                                if masterDB < -6, error.localizedDescription.contains("SNR") {
                                    let masterText = String(format: "%.1f", masterDB)
                                    throw CommonTimingAnalysisFailure(
                                        L("\(error.localizedDescription)（目前 Router Master 衰減為 \(masterText) dB，會直接降低 Bass After 實播電平；建議量測時暫調近 0 dB。）",
                                          "\(error.localizedDescription) (Router Master attenuation is currently \(masterText) dB, which directly lowers Bass After playback level; consider raising it closer to 0 dB during measurement.)"),
                                        retryable: true
                                    )
                                }
                                throw error
                            }
                            try Task.checkCancellation(); try checkConditions()
                            attempt.bassTakes?.append(take)
                            pending = attempt
                            try self.recordWorkbench(attempt, groupID: group.id)
                            // Keep a quiet break between independent captures.
                            try await Task.sleep(nanoseconds: 500_000_000)
                        }
                        if let reason = BassAcousticMeasurement.componentRejection(takes: attempt.bassTakes ?? [],
                            crossoverHz: self.bassCrossover(router: router, channelID: target.channelID) ?? .nan,
                            mainsHumExclusion: options.mainsHumExclusion) {
                            throw CommonTimingAnalysisFailure(reason, retryable: true)
                        }
                        attempt.outcome = .usable
                        let zhHumNote = options.mainsHumExclusion.shortNote.map { "（\($0)）" } ?? ""
                        let enHumNote = options.mainsHumExclusion.shortNote.map { " (\($0))" } ?? ""
                        attempt.detail = L("\(component.title) · 2/2 錄音品質通過\(zhHumNote)；合流結論請看三項綜合報告，不代表自動校正。",
                                           "\(component.title) · 2/2 capture quality passed\(enHumNote); see the combined three-component report for summed results (not auto-calibrated).")
                        try self.recordWorkbench(attempt, groupID: group.id)
                        pending = nil
                    }
                }
                self.workbenchStatus = L("Bass 本批完成並保存。檢查合流報告後，在輸出校正調整 SUB Delay／Polarity／All-pass，再只補受影響聲道；沒有自動改寫補償。",
                                         "Bass batch completed and saved. Review the summed report, adjust SUB Delay/Polarity/All-Pass in Output Correction, and retake only affected channels; no corrections were modified automatically.")
            } catch {
                if var attempt = pending {
                    attempt.outcome = self.workbenchStopRequested || error is CancellationError ? .cancelled : .failed
                    attempt.rawAssetIDs = self.workbenchCapturedAssetIDs
                    let componentTitle = attempt.bassComponent?.title ?? "Bass"
                    attempt.detail = L("\(componentTitle)：\(error.localizedDescription)；本批已停，不自動加音量／重試。",
                                       "\(componentTitle): \(error.localizedDescription); batch stopped without raising volume or auto-retrying.")
                    do { try self.recordWorkbench(attempt, groupID: group.id) }
                    catch { self.lastError = L("保存失敗：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)") }
                }
                self.workbenchStatus = L("Bass 已停止：\(error.localizedDescription)；已保存項目保留，可單項補量。",
                                         "Bass stopped: \(error.localizedDescription); saved items are kept and can be retaken individually.")
            }
        }
    }

    func bassManagedSubChannel(router: RouterStore) -> CalibrationChannel? {
        guard let subEndpoint = router.bassManagementSettings.subEndpoint else { return nil }
        return activeProfile.channels.first { $0.endpoint == subEndpoint }
    }

    /// Pure offline complex crossover phase/delay/polarity advisor using
    /// saved current-context `Bass After` takes (direct `main`+`sub`, or
    /// `main`+`sum` deriving `Z_sub = Z_sum - Z_main`). Never mutates state.
    /// When `matchCurrentPlaybackReceipt` is true (e.g. MCP call without explicit
    /// `signalDBFS`/`referenceID`), falls back to the latest usable `main` attempt
    /// whose `bassPlaybackReceipt` matches the live playback state, while still
    /// strictly requiring `main` and `sub`/`sum` to share the exact same `contextSignature`.
    func crossoverPhaseOptimization(
        router: RouterStore,
        channelIDs: [String],
        options: WorkbenchMeasurementOptions = WorkbenchMeasurementOptions(),
        searchSpanMS: Double = CrossoverPhaseOptimizer.defaultSearchSpanMS,
        matchCurrentPlaybackReceipt: Bool = false
    ) throws -> CrossoverPhaseOptimizer.Result {
        guard router.bassManagementSettings.enabled,
              let subChannel = bassManagedSubChannel(router: router) else {
            throw CrossoverPhaseOptimizer.Failure(L("請先啟用 Bass Management 並指定 SUB 輸出。",
                                                    "Enable Bass Management and assign a SUB output first."))
        }
        guard let group = workbenchGroup,
              let position = activeProfile.measurementPositionID else {
            throw CrossoverPhaseOptimizer.Failure(L("請先選擇包含 Bass After 量測的量測組與聆聽位置。",
                                                    "Select a measurement group and listening position containing Bass After measurements first."))
        }
        let targets = bassWorkbenchTargets(router: router)
        let requested = channelIDs.isEmpty ? targets.map(\.channelID) : channelIDs
        let specs: [CrossoverPhaseOptimizer.TargetChannelSpec] = requested.compactMap { id in
            guard let target = targets.first(where: { $0.channelID == id }),
                  let fc = bassCrossover(router: router, channelID: id) else {
                return nil
            }
            return .init(
                channelID: target.channelID,
                channelName: target.displayName,
                crossoverHz: fc,
                expectedContextSignature: workbenchContext(router: router, target: target, purpose: .bassAfter, options: options)
            )
        }
        let inputs = try CrossoverPhaseOptimizer.selectMatchingInputs(
            group: group,
            position: position,
            targets: specs,
            livePlaybackReceipt: router.bassAcousticPlaybackReceipt,
            matchCurrentPlaybackReceipt: matchCurrentPlaybackReceipt,
            mainsHumExclusion: options.mainsHumExclusion
        )

        guard !inputs.isEmpty else {
            throw CrossoverPhaseOptimizer.Failure(L("目前組內尚無同條件可用的 Bass After（主聲道＋SUB 或主聲道＋合流）錄音。",
                                                    "No matching-condition Bass After captures (Main + SUB or Main + Summed) are available in the current group."))
        }
        return try CrossoverPhaseOptimizer.optimize(
            inputs: inputs,
            currentSubDelayMS: subChannel.delayMilliseconds,
            currentSubInvertPolarity: subChannel.invertPolarity,
            searchSpanMS: searchSpanMS,
            mainsHumExclusion: options.mainsHumExclusion
        )
    }

    func applyCrossoverPhaseRecommendation(
        router: RouterStore,
        candidate: CrossoverPhaseOptimizer.Candidate
    ) throws {
        guard !isBackupRestoreBlocked, !isAnyCalibrationActive else {
            throw CrossoverPhaseOptimizer.Failure(L("目前量測進行中或備份還原鎖定中，無法套用 SUB 建議。",
                                                    "Cannot apply SUB recommendation while a measurement is active or backup restore is locked."))
        }
        guard let subChannel = bassManagedSubChannel(router: router) else {
            throw CrossoverPhaseOptimizer.Failure(L("找不到目前 Bass Management 指定的 SUB 輸出聲道。",
                                                    "Could not find the SUB output channel assigned to Bass Management."))
        }
        guard candidate.delayMS.isFinite,
              (CrossoverPhaseOptimizer.minimumDelayMS...CrossoverPhaseOptimizer.maximumDelayMS).contains(candidate.delayMS) else {
            throw CrossoverPhaseOptimizer.Failure(L("建議 Delay 超出 0–100 ms 範圍。",
                                                    "Recommended delay is outside the 0–100 ms range."))
        }
        let previous = workspace
        updateChannel(id: subChannel.id) {
            $0.delayMilliseconds = candidate.delayMS
            $0.invertPolarity = candidate.invertPolarity
        }
        do {
            try saveNow()
            workbenchStatus = String(
                format: L("已套用離線建議至 %@：Delay %.2f ms、極性%@。請重測 Bass After 驗證實際聲學 PASS。",
                          "Applied offline recommendation to %@: Delay %.2f ms, Polarity %@. Retake Bass After to verify acoustic PASS."),
                subChannel.channelName,
                candidate.delayMS,
                candidate.invertPolarity ? L("反相", "Inverted") : L("正相", "Normal")
            )
        } catch {
            installRestoredWorkspace(previous)
            throw error
        }
    }

    /// Offline 500–2,000 Hz broadband match-trim calculation from saved qualified
    /// wideband Raw ESS sessions and optional currently staged FIR filters.
    func estimateBroadbandESSTrims(
        router: RouterStore,
        channelIDs: [String]? = nil,
        includeActiveFIR: Bool = true
    ) throws -> BandLimitedLevelCalibration.BroadbandESSReport {
        let curve = try? activeMicrophoneCalibrationCurve()
        let root = rawMeasurementAssetsDirectoryURL
        let assetByID = Dictionary(uniqueKeysWithValues: activeProfile.assets.map { ($0.id, $0) })
        let eligible = drcMagnitudeEligibleMeasurementSessionIDs
        let bankLanes = router.controller.stagedFIRPlaybackDeployment?.lanes ?? []
        let filterByID = Dictionary(uniqueKeysWithValues: workspace.firFilters.map { ($0.id, $0) })

        let fullRangeChannels = activeProfile.channels.filter { channel in
            guard channel.isIncluded, let role = channel.role, !role.isLowFrequency else { return false }
            if let requested = channelIDs, !requested.isEmpty {
                return requested.contains(channel.id)
            }
            return true
        }
        guard !fullRangeChannels.isEmpty else {
            throw BandLimitedLevelCalibration.Failure(L("找不到可供估算的全頻輸出聲道。",
                                                        "No full-range output channels found for trim estimation."))
        }

        var inputs: [BandLimitedLevelCalibration.BroadbandESSInput] = []
        for channel in fullRangeChannels {
            guard let speakerID = channel.physicalSpeakerID, let role = channel.role else { continue }
            let stagedLane = bankLanes.first {
                $0.lane.speakerID == speakerID && $0.lane.mode == .correction
            }

            // Prefer the exact Before ESS session backing the staged FIR when available,
            // otherwise the latest qualified wideband Before ESS for this speaker.
            var chosenSession: MeasurementProvenance?
            if let laneFilterID = stagedLane?.lane.filterID,
               let filter = filterByID[laneFilterID],
               let source = workspace.measurementSessions.first(where: {
                   $0.id == filter.measurementSessionID && $0.appliedFIRFilterID == nil
               }),
               (source.sweepStartFrequencyHz ?? 20) <= BandLimitedLevelCalibration.fullRangeBandHz.lowerBound,
               (source.sweepEndFrequencyHz ?? 20_000) >= BandLimitedLevelCalibration.fullRangeBandHz.upperBound {
                chosenSession = source
            }
            if chosenSession == nil {
                chosenSession = workspace.measurementSessions
                    .filter {
                        $0.physicalSpeakerID == speakerID && $0.appliedFIRFilterID == nil
                            && eligible.contains($0.id)
                            && ($0.sweepStartFrequencyHz ?? 20) <= BandLimitedLevelCalibration.fullRangeBandHz.lowerBound
                            && ($0.sweepEndFrequencyHz ?? 20_000) >= BandLimitedLevelCalibration.fullRangeBandHz.upperBound
                    }
                    .max { $0.createdAt < $1.createdAt }
            }
            guard let session = chosenSession else { continue }
            var excitationAsset: CalibrationAsset?
            var captureAsset: CalibrationAsset?
            for rawID in session.rawAssetIDs {
                guard let asset = assetByID[rawID] else { continue }
                if asset.kind == .rawSweepExcitation { excitationAsset = asset }
                else if asset.kind == .rawMicrophoneCapture { captureAsset = asset }
            }
            guard let excAsset = excitationAsset, let capAsset = captureAsset,
                  excAsset.storedFilename == URL(fileURLWithPath: excAsset.storedFilename).lastPathComponent,
                  capAsset.storedFilename == URL(fileURLWithPath: capAsset.storedFilename).lastPathComponent else {
                continue
            }
            let excRaw = try RawMeasurementAssetCodec.read(from: root.appendingPathComponent(excAsset.storedFilename))
            let capRaw = try RawMeasurementAssetCodec.read(from: root.appendingPathComponent(capAsset.storedFilename))
            let preRoll = session.preRollFrames ?? 0
            let sweepStart = session.analysisSweepStartFrame ?? 0
            let sweepCount = session.analysisSweepFrameCount ?? excRaw.samples.count
            let tail = session.tailFrames ?? Int((0.5 * session.sampleRate).rounded())
            let endLimit = session.clockSyncTrailingPilotStartFrame.map { preRoll + $0 }

            inputs.append(.init(
                channelID: channel.id,
                channelName: channel.channelName,
                role: role,
                sessionID: session.id.rawValue,
                currentTrimDB: channel.levelTrimDB,
                sampleRate: session.sampleRate,
                excitation: excRaw.samples,
                capture: capRaw.samples,
                preRollFrames: preRoll,
                sweepStartFrame: sweepStart,
                sweepFrameCount: sweepCount,
                tailFrames: tail,
                captureEndLimitFrame: endLimit,
                firCoefficients: includeActiveFIR ? stagedLane?.coefficients : nil,
                firFilterID: includeActiveFIR ? stagedLane?.lane.filterID?.rawValue : nil
            ))
        }

        return try BandLimitedLevelCalibration.estimateBroadbandMatchTrims(
            inputs: inputs,
            includeActiveFIR: includeActiveFIR,
            microphone: curve
        )
    }
}
