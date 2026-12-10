import AudioMatrixCore
import Foundation

@MainActor
enum CalibrationFIRAdmission {
    static func prepare(
        _ c: CalibrationWorkspaceStore, _ r: RouterStore, plan: FIRBankPlan,
        verified: [FIRFilterID: ValidatedFIRCoefficientAsset],
        check: () throws -> Void
    ) async throws -> FIRPlaybackDeployment {
        let config = r.configuration
        let devices = r.catalog.devices
        guard plan.canLoad, plan.lanes.contains(where: { $0.filterID != nil }),
            let frames = r.controller.outputDiagnostics?.lastFrameCount, frames > 0
        else {
            throw CalibrationFailure(L("請確認硬體處於播放狀態，並檢查 Bank 輸出指派。", "Ensure hardware playback is running and verify Bank output assignments."))
        }
        let store = FIRAdmissionEvidenceStore()
        let evidence: FIRAdmissionEvidence
        let callback = Int(frames)
        if let cached = store.latestCompatible(
            sampleRate: config.sampleRate, callbackFrames: config.bufferFrameSize,
            outputDeviceUIDs: config.selectedOutputDeviceUIDs, laneCount: plan.lanes.count,
            tapCount: plan.maximumTapCount, partitionSize: plan.partitionSize,
            observedCallbackFrames: callback)
        {
            evidence = cached.evidence
        } else {
            guard !r.controller.playbackFIRDiagnostics.installed else {
                throw CalibrationFailure(
                    L(
                        "現用 Bank 缺少此負載的 IOProc 證據。請選與現用 Bank 相容的 taps，或在播放／Soak 完成此負載的 admission。",
                        "The active Bank lacks IOProc admission evidence for this load. Choose a tap count compatible with the active Bank, or complete admission for this load during playback/soak."
                    ))
            }
            let frozen = plan
            let (cost, ab) = await Task.detached(priority: .userInitiated) {
                let cost = FIRBankRealtimeCostBenchmark.run(
                    sampleRate: config.sampleRate, callbackFrames: callback,
                    laneCount: frozen.lanes.count, simulatedDurationSeconds: 2,
                    tapCount: frozen.maximumTapCount,
                    partitionSize: frozen.partitionSize)
                let ab = FIRComplexMACABBenchmark.run(
                    sampleRate: config.sampleRate, callbackFrames: callback,
                    simulatedDurationSeconds: 2, tapCount: frozen.maximumTapCount,
                    partitionSize: frozen.partitionSize)
                return (cost, ab)
            }.value
            try check()
            guard let cost, let ab,
                r.controller.startShadowIOProcProbe(
                    backend: .scalar,
                    targetCallbackCount: min(8192, max(32, Int(config.sampleRate * 2 / Double(callback)))))
            else {
                throw CalibrationFailure(L("無法啟動硬體回呼驗證。", "Unable to start hardware callback verification."))
            }
            var completed: FIRShadowIOProcProbeSnapshot?
            for _ in 0..<300 {
                try await Task.sleep(for: .milliseconds(100))
                try check()
                if let snapshot = r.controller.shadowIOProcProbeSnapshot, snapshot.state == .complete {
                    completed = snapshot
                    break
                }
            }
            guard let completed else { throw CalibrationFailure(L("等待 IOProc 驗證逾時。", "Timed out waiting for IOProc verification.")) }
            let saved = try store.makeAndSave(
                snapshot: completed,
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                appBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
                outputDeviceUIDs: config.selectedOutputDeviceUIDs, offlineAB: ab, offlineBankCost: cost,
                requestedBufferFrames: config.bufferFrameSize)
            guard saved.evidence.admitted else {
                throw CalibrationFailure(
                    FIRAdmissionEvidenceStore.admissionFailures(
                        snapshot: completed,
                        offlineAB: ab, offlineBankCost: cost
                    ).joined(separator: L("。", ". ")))
            }
            evidence = saved.evidence
        }
        let qualified = plan
        return try await Task.detached(priority: .userInitiated) {
            try FIRPlaybackDeploymentBuilder.build(
                plan: qualified, validatedAssets: verified, evidence: evidence,
                configuration: config, devices: devices)
        }.value
    }
}
