import Foundation

/// Admission for an offline main + physical SUB comparison. A separate
/// simultaneous acoustic sweep is still required before realtime crossover.
public enum BassManagementAdmission {
    public static func rejectionReasons(
        main: MeasurementProvenance,
        sub: MeasurementProvenance,
        mainRole: CalibrationChannelRole,
        subRole: CalibrationChannelRole,
        positionKind: MeasurementPositionKind?,
        mainRawPassed: Bool,
        subRawPassed: Bool,
        mainTimingPhaseEligible: Bool,
        subTimingPhaseEligible: Bool
    ) -> [String] {
        var reasons: [String] = []
        if mainRole == .unassigned || mainRole.isLowFrequency {
            reasons.append(L("主聲道 session 必須指向已指派的全頻實體喇叭。", "The main-channel session must point to an assigned full-range physical speaker."))
        }
        if subRole != .subwoofer {
            reasons.append(L("SUB session 必須指向 physical SUB；LFE 內容聲道不能代替 SUB。", "The SUB session must point to a physical subwoofer; an LFE content channel cannot substitute for SUB."))
        }
        if main.physicalSpeakerID == sub.physicalSpeakerID
            || main.endpointBinding == sub.endpointBinding {
            reasons.append(L("主聲道與 SUB 必須是不同的實體輸出。", "The main channel and SUB must be distinct physical outputs."))
        }
        if main.measurementPositionID != sub.measurementPositionID
            || positionKind != .mainListeningPosition {
            reasons.append(L("兩份 session 必須來自同一個主聽音位置。", "Both sessions must be measured at the same Main Listening Position (MLP)."))
        }
        if abs(main.sampleRate - sub.sampleRate) > 0.5 {
            reasons.append(L("兩份 session 的取樣率不同。", "The two sessions have different sample rates."))
        }
        if main.endpointBinding.deviceUID != sub.endpointBinding.deviceUID {
            reasons.append(L("兩份 session 來自不同輸出裝置；尚無共同時鐘證據。", "The two sessions come from different output devices with no shared clock evidence."))
        }
        if main.microphoneInputDeviceUID != sub.microphoneInputDeviceUID
            || main.microphoneCalibrationAssetID == nil
            || main.microphoneCalibrationAssetID != sub.microphoneCalibrationAssetID
            || main.microphoneOrientation != sub.microphoneOrientation {
            reasons.append(L("兩份 session 必須使用相同麥克風、校正檔與方向。", "Both sessions must use the same microphone, calibration file, and orientation."))
        }
        if main.appliedFIRFilterID != nil || sub.appliedFIRFilterID != nil {
            reasons.append(L("目前只接受未套用 FIR 的 Before 量測。", "Only uncorrected Before measurements without FIR applied are currently accepted."))
        }
        if !mainRawPassed || !subRawPassed
            || main.rawAssetIDs.count != 3 || sub.rawAssetIDs.count != 3 {
            reasons.append(L("兩份 session 都必須通過 raw ESS reanalysis，並保有完整 raw assets。", "Both sessions must pass raw ESS reanalysis and retain complete raw assets."))
        }
        if !mainTimingPhaseEligible || !subTimingPhaseEligible {
            reasons.append(L("兩份 session 都需要通過同步 pilot／clock-drift 相位資格。", "Both sessions must pass sync-pilot / clock-drift phase qualification."))
        }
        guard let mainLevel = main.sweepLevelDBFS,
              let subLevel = sub.sweepLevelDBFS,
              mainLevel.isFinite, subLevel.isFinite,
              abs(mainLevel - subLevel) <= 0.1 else {
            reasons.append(L("兩份 sweep 播放電平必須相同（誤差不超過 0.1 dB）。", "Both sweep playback levels must match (within 0.1 dB)."))
            return reasons
        }
        return reasons
    }
}
