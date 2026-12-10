import AudioMatrixCore
import Foundation

var count = 0
func expect(_ result: @autoclosure () -> Bool, _ message: String) {
    count += 1
    if !result() { fputs("LoudnessQuickControlTests: \(message)\n", stderr); exit(1) }
}
for backend in LoudnessRuntimeBackend.allCases {
    for mode in LoudnessLFEMode.allCases {
        let saved = LoudnessRuntimeConfiguration(enabled: true, backend: backend, lfeMode: mode,
            referencePhon: 87, targetPhon: 53, maximumBassBoostDB: 9.5, maximumTrebleBoostDB: 4.5,
            maximumLowFrequencyBoostDB: 11, availableHeadroomDB: 23, firTapCount: 257)
        let off = saved.settingEnabled(false)
        expect(!off.enabled, "off request")
        expect(off.settingEnabled(true) == saved, "quick off/on must preserve ALL settings")
        expect(saved.settingEnabled(true) == saved, "repeated enable must be idempotent")
        for _ in 0..<10 { expect(off.settingEnabled(true).settingEnabled(false) == off, "rapid toggle settings drift") }
    }
}
let enabled = LoudnessRuntimeConfiguration(enabled: true, backend: .fir)
let off = enabled.settingEnabled(false)
let quiet = LoudnessRuntimeDiagnostics()
let activeFIR = LoudnessRuntimeDiagnostics(backendRawValue: 2, enabledChannelCount: 10, processedBlockCount: 20)
let activeSOS = LoudnessRuntimeDiagnostics(backendRawValue: 1, enabledChannelCount: 10, processedBlockCount: 20)
let fading = LoudnessRuntimeDiagnostics(backendRawValue: 2, enabledChannelCount: 10, transitionFramesRemaining: 200, processedBlockCount: 20)
func state(_ configuration: LoudnessRuntimeConfiguration = enabled, running: Bool = true, measuring: Bool = false,
           routed: Int = 10, phase: LoudnessApplyPhase = .idle, diagnostics: LoudnessRuntimeDiagnostics = quiet) -> LoudnessQuickControlState {
    .resolve(configuration: configuration, running: running, measuring: measuring, routedOutputCount: routed,
             phase: phase, diagnostics: diagnostics)
}
expect(state(off) == .off, "confirmed off")
expect(state(off, diagnostics: activeFIR) == .disabling, "do not claim bypass before diagnostic confirmation")
expect(state(off, diagnostics: fading) == .disabling, "transition off")
expect(state(off, phase: .failed, diagnostics: activeFIR) == .disableFailed, "explicit off failure")
expect(state(off, running: false, diagnostics: activeFIR) == .off, "stopped stale DSP snapshot")
expect(state(running: false) == .waitingForRouter, "enabled does not mean active while stopped")
expect(state(measuring: true, diagnostics: activeFIR) == .measurementBypass, "temporary measurement bypass")
expect(state(off, measuring: true) == .off, "measurement must not re-enable saved off intent")
expect(state(routed: 0) == .noRouting, "empty matrix")
expect(state(routed: 0, diagnostics: activeFIR) == .applying, "do not falsely confirm zero-route bypass with old snapshot")
expect(state(phase: .pending) == .applying, "initial design pending")
expect(state(phase: .pending, diagnostics: activeFIR) == .applying, "active old stage still updating")
expect(state(diagnostics: fading) == .applying, "audio bank transition")
expect(state() == .waitingForAudio, "enable intent is not evidence of application")
expect(state(diagnostics: activeFIR) == .active, "confirmed matching backend")
expect(state(diagnostics: activeSOS) == .waitingForAudio, "old backend is not confirmation of new backend")
expect(state(phase: .failed) == .failed, "initial failure is not active")
expect(state(phase: .failed, diagnostics: activeFIR) == .activeWithFailure, "failure preserves old curve but must be visible")
expect(state(diagnostics: .init(backendRawValue: 2, enabledChannelCount: 0, processedBlockCount: 20)) == .waitingForAudio, "no enabled lanes")
expect(state(diagnostics: .init(backendRawValue: 2, enabledChannelCount: 10)) == .waitingForAudio, "no processed callback confirmation")
expect(state(diagnostics: .init(backendRawValue: 99, enabledChannelCount: 10, processedBlockCount: 20)) == .waitingForAudio, "unknown backend")
expect(LoudnessQuickControlState.failed.needsAttention && LoudnessQuickControlState.disableFailed.needsAttention
       && LoudnessQuickControlState.activeWithFailure.needsAttention, "all failure modes offer retry")
expect(!LoudnessQuickControlState.active.needsAttention && !LoudnessQuickControlState.off.needsAttention, "no spurious retry")
expect(LoudnessQuickControlState.resolve(configuration: enabled, running: true, measuring: false, routedOutputCount: 10,
    phase: .idle, diagnostics: activeFIR, afterCommandBlock: 20) == .waitingForAudio, "old callback must not confirm new enable")
expect(LoudnessQuickControlState.resolve(configuration: off, running: true, measuring: false, routedOutputCount: 10,
    phase: .idle, diagnostics: quiet, afterCommandBlock: 0) == .disabling, "bypass needs a callback after the command")
expect(state(diagnostics: .init(backendRawValue: 2, enabledChannelCount: 10, pendingFIRBank: 1, processedBlockCount: 20)) == .applying,
       "pending FIR must not look committed")
print("LoudnessQuickControlTests passed (\(count) checks; synthetic, no audio/defaults access).")
