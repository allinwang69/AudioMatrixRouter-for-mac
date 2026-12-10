import Foundation

/// One measured point in the acoustic level versus Router Master experiment.
/// The microphone value remains explicitly separate from the optional absolute
/// SPL estimate: a UMIK frequency-response file alone does not establish an
/// absolute sound-pressure reference.
public struct LoudnessMasterMeasurementPoint: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let routerMasterDB: Double
    public let microphoneLevelDBFS: Double
    public let isoAdjustedLevelDBFS: Double
    public let estimatedSPL: Double?
    public let estimatedPhon: Double?
    public let targetPhon: Double
    public let isoCorrectionDB: Double
    public let signalToNoiseDB: Double

    public init(
        id: Int,
        routerMasterDB: Double,
        microphoneLevelDBFS: Double,
        isoAdjustedLevelDBFS: Double,
        estimatedSPL: Double?,
        estimatedPhon: Double?,
        targetPhon: Double,
        isoCorrectionDB: Double,
        signalToNoiseDB: Double
    ) {
        self.id = id
        self.routerMasterDB = routerMasterDB
        self.microphoneLevelDBFS = microphoneLevelDBFS
        self.isoAdjustedLevelDBFS = isoAdjustedLevelDBFS
        self.estimatedSPL = estimatedSPL
        self.estimatedPhon = estimatedPhon
        self.targetPhon = targetPhon
        self.isoCorrectionDB = isoCorrectionDB
        self.signalToNoiseDB = signalToNoiseDB
    }
}

public struct LoudnessMasterMeasurementReport: Codable, Equatable, Sendable {
    public let outputIndex: Int
    public let outputName: String
    public let frequencyHz: Double
    public let signalLevelDBFS: Double
    public let noiseLevelDBFS: Double
    public let referencePhon: Double
    public let absoluteSPL: Bool
    public let splOffsetDB: Double
    /// Fixed attenuation contributed by the active FIR bank. The measurement
    /// keeps the user-controlled Router Master as its x-axis, but records this
    /// offset so the ISO interpretation is reproducible.
    public let firHeadroomTrimDB: Double
    public let points: [LoudnessMasterMeasurementPoint]
    public let slopeDBPerMasterDB: Double?
    public let interceptDB: Double?
    public let rSquared: Double?

    public init(
        outputIndex: Int,
        outputName: String,
        frequencyHz: Double,
        signalLevelDBFS: Double,
        noiseLevelDBFS: Double,
        referencePhon: Double,
        absoluteSPL: Bool,
        splOffsetDB: Double,
        firHeadroomTrimDB: Double = 0,
        points: [LoudnessMasterMeasurementPoint],
        slopeDBPerMasterDB: Double?,
        interceptDB: Double?,
        rSquared: Double?
    ) {
        self.outputIndex = outputIndex
        self.outputName = outputName
        self.frequencyHz = frequencyHz
        self.signalLevelDBFS = signalLevelDBFS
        self.noiseLevelDBFS = noiseLevelDBFS
        self.referencePhon = referencePhon
        self.absoluteSPL = absoluteSPL
        self.splOffsetDB = splOffsetDB
        self.firHeadroomTrimDB = firHeadroomTrimDB
        self.points = points
        self.slopeDBPerMasterDB = slopeDBPerMasterDB
        self.interceptDB = interceptDB
        self.rSquared = rSquared
    }
}

/// Math shared by the acoustic loudness measurement workflow and offline
/// tests. It deliberately does not claim that a frequency-response file is an
/// SPL calibrator.
public enum LoudnessMasterMeasurementMath {
    public static func RMSDecibels(_ rms: Double) -> Double {
        guard rms.isFinite, rms > 0 else { return -120 }
        return max(-120, 20 * log10(rms))
    }

    public static func acousticRMS(signalRMS: Double, noiseRMS: Double) -> Double {
        guard signalRMS.isFinite, noiseRMS.isFinite else { return 0 }
        return sqrt(max(0, signalRMS * signalRMS - noiseRMS * noiseRMS))
    }

    /// Inverts the ISO 226 contour at one frequency. A result is returned only
    /// inside the standard's supported 20–100 phon range; this avoids showing
    /// a plausible-looking extrapolation outside the model's scope.
    public static func estimatedPhon(
        frequencyHz: Double,
        soundPressureLevelDB: Double
    ) -> Double? {
        guard soundPressureLevelDB.isFinite,
              (ISO2262023.minimumFrequencyHz...ISO2262023.maximumFrequencyHz)
                .contains(frequencyHz) else { return nil }
        let lowerPhon = ISO2262023.supportedPhonRange.lowerBound
        let upperPhon = ISO2262023.informativeUpperPhon(for: frequencyHz)
            ?? ISO2262023.supportedPhonRange.upperBound
        guard let lowerLevel = contourLevel(frequencyHz: frequencyHz, phon: lowerPhon),
              let upperLevel = contourLevel(frequencyHz: frequencyHz, phon: upperPhon),
              soundPressureLevelDB >= lowerLevel,
              soundPressureLevelDB <= upperLevel else {
            return nil
        }

        var lower = lowerPhon
        var upper = upperPhon
        for _ in 0..<40 {
            let middle = (lower + upper) / 2
            guard let level = contourLevel(frequencyHz: frequencyHz, phon: middle) else {
                return nil
            }
            if level < soundPressureLevelDB {
                lower = middle
            } else {
                upper = middle
            }
        }
        return (lower + upper) / 2
    }

    public static func contourLevel(frequencyHz: Double, phon: Double) -> Double? {
        guard frequencyHz.isFinite,
              (ISO2262023.minimumFrequencyHz...ISO2262023.maximumFrequencyHz)
                .contains(frequencyHz),
              ISO2262023.supportedPhonRange.contains(phon) else { return nil }
        let contour = ISO2262023.contour(loudnessPhon: phon)
        guard let first = contour.first, let last = contour.last else { return nil }
        if frequencyHz <= first.frequencyHz { return first.soundPressureLevelDB }
        if frequencyHz >= last.frequencyHz { return last.soundPressureLevelDB }
        guard let upperIndex = contour.firstIndex(where: { $0.frequencyHz >= frequencyHz }),
              upperIndex > 0 else { return nil }
        let lower = contour[upperIndex - 1]
        let upper = contour[upperIndex]
        let denominator = log(upper.frequencyHz / lower.frequencyHz)
        guard denominator > 0 else { return lower.soundPressureLevelDB }
        let ratio = log(frequencyHz / lower.frequencyHz) / denominator
        return lower.soundPressureLevelDB
            + ratio * (upper.soundPressureLevelDB - lower.soundPressureLevelDB)
    }

    public static func linearRegression(
        points: [LoudnessMasterMeasurementPoint],
        useISOAdjustedLevel: Bool = true
    ) -> (slope: Double, intercept: Double, rSquared: Double)? {
        guard points.count >= 2 else { return nil }
        let values = points.map { point in
            (
                x: point.routerMasterDB,
                y: useISOAdjustedLevel ? point.isoAdjustedLevelDBFS : point.microphoneLevelDBFS
            )
        }.filter { $0.x.isFinite && $0.y.isFinite }
        guard values.count >= 2 else { return nil }
        let meanX = values.map(\.x).reduce(0, +) / Double(values.count)
        let meanY = values.map(\.y).reduce(0, +) / Double(values.count)
        let denominator = values.reduce(0) { partial, value in
            partial + (value.x - meanX) * (value.x - meanX)
        }
        guard denominator > 0 else { return nil }
        let numerator = values.reduce(0) { partial, value in
            partial + (value.x - meanX) * (value.y - meanY)
        }
        let slope = numerator / denominator
        let intercept = meanY - slope * meanX
        let total = values.reduce(0) { partial, value in
            partial + (value.y - meanY) * (value.y - meanY)
        }
        let residual = values.reduce(0) { partial, value in
            let predicted = slope * value.x + intercept
            return partial + (value.y - predicted) * (value.y - predicted)
        }
        let rSquared = total > 0 ? max(0, min(1, 1 - residual / total)) : 1
        return (slope, intercept, rSquared)
    }
}
