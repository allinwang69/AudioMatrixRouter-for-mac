import AudioMatrixCore
import Foundation

extension MCPJSON {
    static func lane(_ value: FIRBankLane) -> [String: Any] {
        [
            "speakerID": value.speakerID.rawValue, "speaker": value.speakerName,
            "role": value.role.rawValue,
            "deviceUID": value.endpointBinding.deviceUID, "channel": value.endpointBinding.channel,
            "mode": value.mode.rawValue,
            "filterID": value.filterID?.rawValue as Any? ?? NSNull(),
            "headroomTrimDB": value.headroomTrimDB,
        ]
    }
    static func object(_ value: FIRBankPlan) throws -> Any {
        [
            "sampleRate": value.sampleRate, "maximumTapCount": value.maximumTapCount,
            "partitionSize": value.partitionSize,
            "canLoad": value.canLoad, "lanes": value.lanes.map(lane),
            "issues": value.issues.map {
                ["id": $0.id, "message": $0.message, "blocking": $0.isBlocking] as [String: Any]
            },
        ]
    }
    static func object(_ value: FIRPlaybackDeployment) throws -> Any {
        [
            "id": value.id.uuidString, "sampleRate": value.sampleRate, "bufferFrames": value.bufferFrames,
            "qualifiedCallbackFrames": value.qualifiedCallbackFrames,
            "maximumTapCount": value.maximumTapCount, "partitionSize": value.partitionSize,
            "evidenceID": value.evidenceID.uuidString, "evidenceChecksum": value.evidenceChecksum,
            "outputDeviceUIDs": value.outputDeviceUIDs,
            "lanes": value.lanes.map { deployed -> [String: Any] in
                var item = lane(deployed.lane)
                item["logicalOutput"] = deployed.logicalOutputIndex + 1
                item["dryReferenceGainDB"] = deployed.dryReferenceGainDB
                item["tapCount"] = deployed.coefficients.count
                return item
            },
        ]
    }
    static func object(_ report: RawESSReanalysisReport) throws -> Any {
        [
            "sessionID": report.sessionID.rawValue, "passed": report.passed,
            "reanalyzedAt": report.reanalyzedAt.ISO8601Format(),
            "arrivalMS": report.arrivalMilliseconds,
            "repeatabilityArrivalMS": report.repeatabilityArrivalMilliseconds,
            "timingConfidence": report.timingConfidence,
            "timingEligible": report.timingPhaseEligible, "captureSampleRate": report.captureSampleRate,
            "response": try object(report.repeatabilityFrequencyResponse),
            "spatialMagnitude": try object(report.spatialMagnitudeResponse),
            "clockCorrectionError": report.clockDriftCorrectionError as Any? ?? NSNull(),
            "checksumValidatedAssets": report.checksumValidatedAssetCount,
            "impulseRMSResidual": report.impulseRMSResidual,
            "impulseMaximumResidual": report.impulseMaximumResidual,
        ]
    }
    static func object(_ report: ESSRepeatabilityReport) throws -> Any {
        [
            "groupID": report.groupID.rawValue, "sessionIDs": report.sessionIDs.map(\.rawValue),
            "passed": report.passed,
            "magnitudePassed": report.magnitudePassed, "timingPassed": report.timingPassed,
            "failureReasons": report.failureReasons,
        ]
    }
    static func object(_ reports: [RawESSExitGateReport]) throws -> Any {
        reports.map {
            [
                "groupID": $0.groupID.rawValue, "sessionIDs": $0.sessionIDs.map(\.rawValue),
                "passed": $0.passed,
                "magnitudePassed": $0.magnitudePassed, "timingPassed": $0.timingPassed,
                "failureReasons": $0.failureReasons,
            ] as [String: Any]
        }
    }
}
