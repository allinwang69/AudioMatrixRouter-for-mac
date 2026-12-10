import Foundation

public struct MicrophoneCalibrationCurve: Sendable {
    public let points: [CalibrationFrequencyPoint]
    public let hasSensitivityMetadata: Bool

    public init(contents: String) throws {
        var parsed: [CalibrationFrequencyPoint] = []
        for line in contents.components(separatedBy: .newlines) {
            let fields = line
                .replacingOccurrences(of: ",", with: " ")
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2,
                  let frequency = Double(fields[0]),
                  let gain = Double(fields[1]),
                  frequency > 0,
                  gain.isFinite else { continue }
            parsed.append(.init(frequencyHz: frequency, magnitudeDB: gain, phaseDegrees: 0))
        }
        guard parsed.count >= 2,
              zip(parsed, parsed.dropFirst()).allSatisfy({ $0.frequencyHz < $1.frequencyHz }) else {
            throw NSError(
                domain: "AudioMatrixRouter.MicrophoneCalibration",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    L("檔案必須包含至少兩筆、頻率遞增的 Hz／dB calibration data。", "File must contain at least two Hz/dB calibration data points with strictly increasing frequencies.")]
            )
        }
        points = parsed
        let lowercased = contents.lowercased()
        hasSensitivityMetadata = lowercased.contains("sens factor")
            || lowercased.contains("sensitivity")
    }

    public init(contentsOf url: URL) throws {
        try self.init(contents: String(contentsOf: url, encoding: .utf8))
    }

    public func correctionDB(at frequencyHz: Double) -> Double {
        guard frequencyHz.isFinite, frequencyHz > 0,
              let first = points.first,
              let last = points.last else { return 0 }
        if frequencyHz <= first.frequencyHz { return first.magnitudeDB }
        if frequencyHz >= last.frequencyHz { return last.magnitudeDB }
        guard let upperIndex = points.firstIndex(where: { $0.frequencyHz >= frequencyHz }),
              upperIndex > 0 else { return 0 }
        let lower = points[upperIndex - 1]
        let upper = points[upperIndex]
        let denominator = log(upper.frequencyHz) - log(lower.frequencyHz)
        guard denominator > 0 else { return lower.magnitudeDB }
        let ratio = (log(frequencyHz) - log(lower.frequencyHz)) / denominator
        return lower.magnitudeDB + (upper.magnitudeDB - lower.magnitudeDB) * ratio
    }
}
