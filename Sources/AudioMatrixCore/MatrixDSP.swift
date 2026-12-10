import AudioMatrixDSP
import Foundation

public final class MatrixDSP: @unchecked Sendable {
    private let handle: OpaquePointer
    public private(set) var measurementCapacityFrameCount = 0

    public init() throws {
        guard let handle = AMRMatrixCreate() else {
            throw AudioRouterError.dspAllocationFailed
        }
        self.handle = handle
    }

    deinit {
        AMRMatrixDestroy(handle)
    }

    var context: UnsafeMutableRawPointer {
        UnsafeMutableRawPointer(handle)
    }

    var graphHandle: OpaquePointer { handle }

    public var inputChannelCount: Int { Int(AMRMatrixGetInputChannelCount(handle)) }
    public var outputChannelCount: Int { Int(AMRMatrixGetOutputChannelCount(handle)) }

    /// Called only by AudioRouterController after stopping the old graph and
    /// before creating the new AUHAL callbacks.
    public func configureBass(_ plan: BassManagementPlaybackPlan?) throws {
        guard let plan else { AMRMatrixClearBass(handle); return }
        let outputs = plan.mainOutputs.map(UInt32.init)
        let accepted = outputs.withUnsafeBufferPointer { outputBuffer in
            plan.crossoverHz.withUnsafeBufferPointer { frequencies in
                AMRMatrixConfigureBass(handle, plan.sampleRate, UInt32(plan.subOutput),
                    outputBuffer.baseAddress, frequencies.baseAddress, UInt32(outputs.count),
                    UInt32(plan.settings.highPassOrder.rawValue), UInt32(plan.settings.lowPassOrder.rawValue),
                    plan.settings.lfeCutoffHz, plan.settings.redirectedGainDB,
                    plan.settings.lfeGainDB + plan.dolbyLFEGainDB,
                    plan.settings.lfeGainDB + 10, plan.settings.routeLFE)
            }
        }
        guard accepted else {
            throw AudioRouterError.invalidConfiguration(
                L("Bass Management filter 設定失敗。", "Failed to configure Bass Management filter.")
            )
        }
        AMRMatrixSetBassComparisonOnly(handle, !plan.settings.enabled)
        AMRMatrixSetBassIntegratedHeadroom(handle, plan.settings.integratedHeadroom)
    }

    public func bassTrimDB(output: Int) -> Double {
        guard (0..<outputChannelCount).contains(output) else { return 0 }
        return AMRMatrixBassTrimDB(handle, UInt32(output))
    }

    public func usesIntegratedBassHeadroom(output: Int) -> Bool {
        guard (0..<outputChannelCount).contains(output) else { return false }
        return AMRMatrixUsesIntegratedBassHeadroom(handle, UInt32(output))
    }

    public func integratedBassPeakBound(output: Int, matrixRowBounds: [Double]) -> Double? {
        guard usesIntegratedBassHeadroom(output: output),
              matrixRowBounds.count == outputChannelCount else { return nil }
        return matrixRowBounds.withUnsafeBufferPointer {
            AMRMatrixBassIntegratedPeakBound(handle, UInt32(output), $0.baseAddress!, UInt32($0.count))
        }
    }

    public func configure(inputCount: Int, outputCount: Int) throws {
        guard AMRMatrixConfigureDimensions(handle, UInt32(inputCount), UInt32(outputCount)) else {
            throw AudioRouterError.invalidConfiguration(
                L(
                    "Matrix 尺寸 \(outputCount)×\(inputCount) 超過上限 \(routerMaximumChannelCount)×\(routerMaximumChannelCount)。",
                    "Matrix dimensions \(outputCount)×\(inputCount) exceed the limit of \(routerMaximumChannelCount)×\(routerMaximumChannelCount)."
                )
            )
        }
    }

    public func setGain(output: Int, input: Int, linearGain: Float) {
        guard (0..<outputChannelCount).contains(output), (0..<inputChannelCount).contains(input) else {
            return
        }
        AMRMatrixSetGain(handle, UInt32(output), UInt32(input), linearGain)
    }

    public func setAllGains(
        _ gains: [Float],
        inputCount: Int,
        outputCount: Int,
        maximumLinearGain: Float = 2.0
    ) {
        let limit = maximumLinearGain.isFinite && maximumLinearGain > 0
            ? min(16.0, maximumLinearGain)
            : 2.0
        let normalized: [Float]
        if limit == 2.0 {
            normalized = RouterConfiguration.normalizedMatrix(
                gains,
                inputCount: inputCount,
                outputCount: outputCount
            )
        } else {
            let total = max(0, inputCount) * max(0, outputCount)
            normalized = (0..<total).map { index -> Float in
                guard index < gains.count else { return 0 }
                let value = gains[index]
                guard value.isFinite else { return 0 }
                return min(limit, max(-limit, value))
            }
        }
        normalized.withUnsafeBufferPointer { buffer in
            AMRMatrixSetAllGains(
                handle,
                buffer.baseAddress,
                buffer.count,
                UInt32(inputCount),
                UInt32(outputCount)
            )
        }
    }

    public func gain(output: Int, input: Int) -> Float {
        guard (0..<outputChannelCount).contains(output), (0..<inputChannelCount).contains(input) else {
            return 0
        }
        return AMRMatrixGetGain(handle, UInt32(output), UInt32(input))
    }

    public func inputPeak(channel: Int) -> Float {
        guard (0..<inputChannelCount).contains(channel) else { return 0 }
        return AMRMatrixGetPeak(handle, true, UInt32(channel))
    }

    public func outputPeak(channel: Int) -> Float {
        guard (0..<outputChannelCount).contains(channel) else { return 0 }
        return AMRMatrixGetPeak(handle, false, UInt32(channel))
    }

    public func inputRMS(channel: Int) -> Float {
        guard (0..<inputChannelCount).contains(channel) else { return 0 }
        return AMRMatrixGetRMS(handle, true, UInt32(channel))
    }

    public func outputRMS(channel: Int) -> Float {
        guard (0..<outputChannelCount).contains(channel) else { return 0 }
        return AMRMatrixGetRMS(handle, false, UInt32(channel))
    }

    public func setCalibrationSignal(
        output: Int,
        frequencyHz: Float,
        levelDBFS: Float,
        sampleRate: Float
    ) {
        guard (0..<outputChannelCount).contains(output) else { return }
        let amplitude = powf(10, levelDBFS / 20)
        AMRMatrixSetCalibrationSignal(
            handle,
            true,
            UInt32(output),
            amplitude,
            frequencyHz,
            sampleRate
        )
    }

    public func stopCalibrationSignal() {
        AMRMatrixSetCalibrationSignal(handle, false, 0, 0, 1000, 48000)
    }

    public func configureOutputCorrection(
        sampleRate: Float,
        maximumDelayMilliseconds: Float = 100
    ) throws {
        guard AMRMatrixConfigureOutputCorrection(handle, sampleRate, maximumDelayMilliseconds) else {
            throw AudioRouterError.dspAllocationFailed
        }
    }

    public func setOutputCorrection(
        output: Int,
        delayMilliseconds: Float,
        invertPolarity: Bool,
        phaseEnabled: Bool,
        phaseReferenceFrequencyHz: Float,
        phaseLagDegrees: Float
    ) {
        guard (0..<outputChannelCount).contains(output) else { return }
        AMRMatrixSetOutputCorrection(
            handle,
            UInt32(output),
            delayMilliseconds,
            invertPolarity,
            phaseEnabled,
            phaseReferenceFrequencyHz,
            phaseLagDegrees
        )
    }

    public func clearOutputCorrections() {
        AMRMatrixClearOutputCorrections(handle)
    }

    public func configureMeasurement(maximumFrameCount: Int) throws {
        guard maximumFrameCount > 0,
              AMRMatrixConfigureMeasurement(handle, UInt32(maximumFrameCount)) else {
            throw AudioRouterError.dspAllocationFailed
        }
        measurementCapacityFrameCount = maximumFrameCount
    }

    public func startMeasurement(
        output: Int,
        excitation: [Float],
        preRollFrames: Int,
        tailFrames: Int,
        referenceOutput: Int? = nil,
        targetRange: Range<Int>? = nil,
        bassComponent: BassAcousticComponent? = nil,
        bassSubOutput: Int? = nil
    ) -> Bool {
        guard (0..<outputChannelCount).contains(output),
              !excitation.isEmpty,
              preRollFrames >= 0,
              tailFrames >= 0,
              excitation.count <= Int(UInt32.max),
              preRollFrames <= Int(UInt32.max), tailFrames <= Int(UInt32.max) else { return false }
        if referenceOutput != nil || targetRange != nil {
            guard let referenceOutput, let targetRange,
                  (0..<outputChannelCount).contains(referenceOutput),
                  targetRange.lowerBound >= 0, !targetRange.isEmpty,
                  targetRange.upperBound <= excitation.count else { return false }
            return excitation.withUnsafeBufferPointer { buffer in
                if let bassComponent {
                    guard let bassSubOutput, (0..<outputChannelCount).contains(bassSubOutput) else { return false }
                    return AMRMatrixStartBassMeasurement(handle, UInt32(output), UInt32(bassSubOutput),
                        UInt32(referenceOutput), bassComponent.dspValue,
                        UInt32(targetRange.lowerBound), UInt32(targetRange.upperBound), buffer.baseAddress!,
                        UInt32(buffer.count), UInt32(preRollFrames), UInt32(tailFrames))
                }
                guard bassSubOutput == nil else { return false }
                return AMRMatrixStartReferencedMeasurement(handle, UInt32(output), UInt32(referenceOutput),
                    UInt32(targetRange.lowerBound), UInt32(targetRange.upperBound), buffer.baseAddress!,
                    UInt32(buffer.count), UInt32(preRollFrames), UInt32(tailFrames))
            }
        }
        guard bassComponent == nil, bassSubOutput == nil else { return false }
        return excitation.withUnsafeBufferPointer { buffer in
            AMRMatrixStartMeasurement(
                handle,
                UInt32(output),
                buffer.baseAddress!,
                UInt32(buffer.count),
                UInt32(preRollFrames),
                UInt32(tailFrames)
            )
        }
    }

    public func stopMeasurement() {
        AMRMatrixStopMeasurement(handle)
    }

    public var measurementIsComplete: Bool {
        AMRMatrixMeasurementIsComplete(handle)
    }

    public func copyMeasurementCapture() -> [Float] {
        let count = Int(AMRMatrixGetMeasurementCaptureFrameCount(handle))
        guard count > 0 else { return [] }
        var values = Array(repeating: Float.zero, count: count)
        let copied = values.withUnsafeMutableBufferPointer { buffer in
            AMRMatrixCopyMeasurementCapture(handle, buffer.baseAddress!, UInt32(buffer.count))
        }
        if copied < count { values.removeLast(count - Int(copied)) }
        return values
    }

    public var renderCount: UInt64 {
        AMRMatrixGetRenderCount(handle)
    }

    public var clippedSampleCount: UInt64 {
        AMRMatrixGetClippedSampleCount(handle)
    }

    func reset() {
        AMRMatrixReset(handle)
    }
}
