import Foundation

public extension LoudnessRuntimeConfiguration {
    /// A quick switch must not replace the user's FIR/SOS, ISO or LFE settings
    /// with defaults from whichever view happened to issue the command.
    func settingEnabled(_ enabled: Bool) -> Self {
        var copy = self
        copy.enabled = enabled
        return copy
    }
}

public enum LoudnessApplyPhase: Equatable, Sendable { case idle, pending, failed }

public enum LoudnessQuickControlState: Equatable, Sendable {
    case off, disabling, disableFailed, waitingForRouter, measurementBypass
    case noRouting, applying, waitingForAudio, active, activeWithFailure, failed

    public var label: String {
        switch self {
        case .off: return L("關 · 已旁路", "Off · Bypassed")
        case .disabling: return L("關 · 旁路切換中", "Off · Switching to Bypass")
        case .disableFailed: return L("關 · 旁路失敗，請重試", "Off · Bypass Failed, Please Retry")
        case .waitingForRouter: return L("開 · Router 未運作，尚未作用", "On · Router Stopped, Inactive")
        case .measurementBypass: return L("開 · 量測暫時旁路", "On · Temporarily Bypassed for Measurement")
        case .noRouting: return L("開 · 無路由，暫時旁路", "On · No Routing, Temporarily Bypassed")
        case .applying: return L("開 · 套用／切換中", "On · Applying / Switching")
        case .waitingForAudio: return L("開 · 等待音訊確認", "On · Waiting for Audio Confirmation")
        case .active: return L("開 · 作用中", "On · Active")
        case .activeWithFailure: return L("開 · 更新失敗，舊曲線作用中", "On · Update Failed, Previous Curve Active")
        case .failed: return L("開 · 套用失敗，尚未作用", "On · Apply Failed, Inactive")
        }
    }

    public var needsAttention: Bool {
        self == .failed || self == .activeWithFailure || self == .disableFailed
    }

    /// Display-only policy; never reconciles a bank or submits audio commands.
    public static func resolve(configuration: LoudnessRuntimeConfiguration,
                               running: Bool, measuring: Bool, routedOutputCount: Int,
                               phase: LoudnessApplyPhase, diagnostics: LoudnessRuntimeDiagnostics,
                               afterCommandBlock: UInt64? = nil) -> Self {
        if measuring { return configuration.enabled ? .measurementBypass : .off }
        guard running else { return configuration.enabled ? .waitingForRouter : .off }
        let active = (diagnostics.backendRawValue == 1 || diagnostics.backendRawValue == 2)
            && diagnostics.enabledChannelCount > 0
        if !configuration.enabled {
            if phase == .failed { return .disableFailed }
            if let block = afterCommandBlock, diagnostics.processedBlockCount <= block { return .disabling }
            return active || diagnostics.transitionFramesRemaining > 0 ? .disabling : .off
        }
        if phase == .failed { return active ? .activeWithFailure : .failed }
        if phase == .pending { return .applying }
        if let block = afterCommandBlock, diagnostics.processedBlockCount <= block { return .waitingForAudio }
        if routedOutputCount == 0 { return active ? .applying : .noRouting }
        if diagnostics.transitionFramesRemaining > 0 { return .applying }
        let expectedBackend: UInt32 = configuration.backend == .fir ? 2 : 1
        let pending = configuration.backend == .fir ? diagnostics.pendingFIRBank : diagnostics.pendingSOSBank
        if pending != Int.max && pending != Int(UInt32.max) { return .applying }
        if active && diagnostics.backendRawValue == expectedBackend && diagnostics.processedBlockCount > 0 { return .active }
        return .waitingForAudio
    }
}
