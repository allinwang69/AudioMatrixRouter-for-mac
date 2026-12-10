import Foundation

public struct FIRCommonPreTrimRecommendation: Equatable, Sendable {
    public var inputTrimDB: Double
    public var maximumFIRPeakBoostDB: Double
    public var safetyMarginDB: Double
    public var limitingFilterID: FIRFilterID?
    public var limitingSpeakerName: String?

    public init(
        inputTrimDB: Double,
        maximumFIRPeakBoostDB: Double,
        safetyMarginDB: Double,
        limitingFilterID: FIRFilterID?,
        limitingSpeakerName: String?
    ) {
        self.inputTrimDB = inputTrimDB
        self.maximumFIRPeakBoostDB = maximumFIRPeakBoostDB
        self.safetyMarginDB = safetyMarginDB
        self.limitingFilterID = limitingFilterID
        self.limitingSpeakerName = limitingSpeakerName
    }
}

/// Calculates one attenuation shared by every lane from the validated FIR
/// coefficients. This deliberately uses the measured FFT peak instead of the
/// solver receipt so coefficient quantization/taper changes cannot under-trim.
public enum FIRCommonPreTrimPlanner {
    public static func recommend(
        plan: FIRBankPlan,
        validatedAssets: [FIRFilterID: ValidatedFIRCoefficientAsset],
        safetyMarginDB: Double = 1
    ) -> FIRCommonPreTrimRecommendation? {
        guard safetyMarginDB.isFinite, safetyMarginDB >= 0, safetyMarginDB <= 6 else {
            return nil
        }
        var limitingFilterID: FIRFilterID?
        var limitingSpeakerName: String?
        var maximumBoostDB = 0.0
        var foundCorrection = false
        for lane in plan.lanes where lane.mode == .correction {
            guard let filterID = lane.filterID,
                  let coefficients = validatedAssets[filterID]?.asset.coefficients,
                  let peak = FIRFrequencyPeakGainEstimator.maximumMagnitude(
                    coefficients: coefficients),
                  peak.isFinite, peak > 0 else { return nil }
            foundCorrection = true
            let boostDB = max(0, 20 * log10(peak))
            if limitingFilterID == nil || boostDB > maximumBoostDB {
                maximumBoostDB = boostDB
                limitingFilterID = filterID
                limitingSpeakerName = lane.speakerName
            }
        }
        guard foundCorrection else { return nil }
        let trim = max(-24, -(maximumBoostDB + safetyMarginDB))
        return .init(
            inputTrimDB: trim,
            maximumFIRPeakBoostDB: maximumBoostDB,
            safetyMarginDB: safetyMarginDB,
            limitingFilterID: limitingFilterID,
            limitingSpeakerName: limitingSpeakerName
        )
    }

    public static func applying(
        _ recommendation: FIRCommonPreTrimRecommendation,
        to plan: FIRBankPlan
    ) -> FIRBankPlan {
        var adjusted = plan
        adjusted.headroomPolicy = .init(
            inputTrimDB: recommendation.inputTrimDB,
            maximumDesignedBoostDB: recommendation.maximumFIRPeakBoostDB,
            overloadBehavior: plan.headroomPolicy.overloadBehavior
        )
        for index in adjusted.lanes.indices {
            adjusted.lanes[index].headroomTrimDB = recommendation.inputTrimDB
        }
        return adjusted
    }
}
