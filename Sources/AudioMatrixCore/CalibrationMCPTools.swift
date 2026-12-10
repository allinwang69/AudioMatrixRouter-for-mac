import CoreFoundation
import Foundation

/// The native page, CLI and server share the same catalogue and validation.
public enum CalibrationMCPTools {
    private static func string(_ values: [String]? = nil) -> [String: Any] {
        var result: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 4096]
        if let values { result["enum"] = values }
        return result
    }
    private static func number(_ lower: Double, _ upper: Double, integer: Bool = false) -> [String:
        Any]
    {
        ["type": integer ? "integer" : "number", "minimum": lower, "maximum": upper]
    }
    private static let boolean: [String: Any] = ["type": "boolean"]
    private static let ids: [String: Any] = [
        "type": "array", "items": string(), "minItems": 1, "maxItems": 64, "uniqueItems": true,
    ]
    private static func object(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        [
            "type": "object", "properties": properties, "required": required,
            "additionalProperties": false,
        ]
    }
    private static func tool(
        _ suffix: String, _ title: String, _ category: String, _ description: String,
        _ properties: [String: Any], required: [String] = [], readOnly: Bool = false
    ) -> [String: Any] {
        [
            "name": "amr_calibration_" + suffix, "title": title, "description": description,
            "inputSchema": object(properties, required: required),
            "annotations": [
                "readOnlyHint": readOnly, "destructiveHint": !readOnly, "openWorldHint": false,
            ],
            "_meta": ["amr/category": category],
        ]
    }
    public static let settingsSchema = object([
        "tapCount": number(256, 131072, integer: true), "lowerHz": number(10, 20000),
        "upperHz": number(20, 24000),
        "maximumBoostDB": number(0, 12), "maximumCutDB": number(0, 30), "deepNullDB": number(3, 30),
        "bassLiftDB": number(-12, 12), "trebleDB": number(-12, 6), "regularization": boolean,
        "lowStrength": number(0, 1), "lowMidStrength": number(0, 1), "midStrength": number(0, 1),
        "highStrength": number(0, 1),
    ])
    private static var campaignTool: [String: Any] {
        return tool(
            "campaign", L("單點 Campaign", "Single-Point Campaigns"), L("單點 DRC", "Single-Point DRC"),
            "Create/update/select single-point capture campaigns. Query campaign plans to find pending speaker cells. Measuring a cell uses amr_calibration_measure after selecting its Main Listening Position. Physical microphone placement must be confirmed locally.",
            [
                "action": string(["create", "update", "plan", "rebind", "delete"]), "profileID": string(),
                "id": string(), "name": string(), "preset": string(["one"]),
                "speakerIDs": ids, "positionIDs": ids, "mainPositionID": string(), "confirm": boolean,
            ], required: ["action", "profileID"])
    }

    private static var drcTool: [String: Any] {
        return tool(
            "drc", L("FIR 設計與儲存", "FIR Design & Save"), L("單點 DRC", "Single-Point DRC"),
            "Asynchronous bounded minimum-phase FIR design or auto-optimization for single-point MLP measurements. Design returns previewId and metrics. save requires that previewId, unchanged source evidence and headroom. It preserves old filters. Does not engage playback. Static ISO in FIR targets is archived.",
            [
                "action": string(["preview", "optimize", "save"]), "profileID": string(),
                "sessionID": string(), "speakerID": string(),
                "previewID": string(), "settings": settingsSchema,
            ], required: ["action", "profileID"])
    }

    public static var tools: [[String: Any]] {
        [
            tool(
                "read", L("讀取 Calibration 資料", "Read Calibration Data"), L("資料與報告", "Data & Reports"),
                "Read current identities and evidence. Lists are paginated. Use id for a complete saved item or job result. Arrival/confidence is not inter-speaker alignment. No test sounds.",
                [
                    "section": string([
                        "overview", "profiles", "channels", "speakers", "positions", "campaigns", "sessions",
                        "groups", "filters", "assets", "timing", "bass", "loudness", "jobs", "events",
                        "diagnostics",
                    ]), "id": string(), "offset": number(0, 100000, integer: true),
                    "limit": number(1, 100, integer: true),
                ], required: ["section"], readOnly: true),
            tool(
                "profile", L("Profile 與設備設定", "Profile & Device Setup"), L("設定與設備", "Setup & Devices"),
                "Manage profiles and microphone selection. Supply the current profileID for writes. Delete/import/select require the local playback permission. Import/export paths refer to local JSON files. save flushes persistence.",
                [
                    "action": string([
                        "create", "duplicate", "select", "update", "save", "export", "import", "delete",
                        "sync_outputs",
                    ]), "profileID": string(), "id": string(), "path": string(), "name": string(),
                    "notes": string(), "microphoneUID": string(),
                    "orientation": string(CalibrationMicrophoneOrientation.allCases.map(\.rawValue)),
                    "targetSPL": number(50, 100), "subProbeDB": number(-60, 0), "rewURL": string(),
                    "confirm": boolean,
                ], required: ["action", "profileID"]),
            tool(
                "speaker", L("實體喇叭", "Physical Speakers"), L("設定與設備", "Setup & Devices"),
                "Update an existing physical speaker by exact id. Endpoint changes require local playback permission. Query speakers and channels first.",
                [
                    "profileID": string(), "id": string(), "name": string(),
                    "role": string(CalibrationChannelRole.allCases.map(\.rawValue)), "deviceUID": string(),
                    "channel": number(1, 128, integer: true), "notes": string(),
                ], required: ["profileID", "id"]),
            tool(
                "position", L("聆聽位置", "Listening Positions"), L("設定與設備", "Setup & Devices"),
                "Create, update or select a listening position. Pose uses x/y/z metres and yaw/pitch/roll degrees. Selection requires local permission and invalidates measurements with other contexts.",
                [
                    "action": string(["create", "update", "select"]), "profileID": string(), "id": string(),
                    "name": string(), "kind": string(["mainListeningPosition", "secondary", "validation"]),
                    "pose": object([
                        "x": number(-100, 100), "y": number(-100, 100), "z": number(-100, 100),
                        "yaw": number(-360, 360), "pitch": number(-90, 90), "roll": number(-360, 360),
                    ]), "clearPose": boolean,
                ], required: ["action", "profileID"]),
            campaignTool,
            tool(
                "group", L("量測組與補量", "Measurement Groups & Retakes"), L("量測工作台", "Measurement Workbench"),
                "Create/select a saved measurement group without discarding earlier attempts. Retry exact channels using measure and the same groupID. Failed attempts remain recorded.",
                [
                    "action": string(["create", "select"]), "profileID": string(), "id": string(),
                    "name": string(),
                ], required: ["action", "profileID"]),
            tool(
                "measure", L("量測與單顆補量", "Measure & Single-Speaker Retake"), L("量測工作台", "Measurement Workbench"),
                "Start an asynchronous workbench job. Emits test sounds and requires local permission. All eight measurement purposes use the normal workbench checks. Supply positionID, explicit channelIDs and groupID to continue a group. Before/Timing need referenceID. LFE in-band uses C as reference and one LFE. LFE never emits high-frequency pilots. Returns jobId, inspect via read/jobs. No implicit apply.",
                [
                    "profileID": string(), "positionID": string(),
                    "purpose": string(MeasurementPurpose.allCases.map(\.rawValue)), "channelIDs": ids,
                    "groupID": string(), "referenceID": string(), "signalDBFS": number(-60, -18),
                    "subAttenuationDB": number(-66, 0), "delaySeconds": number(0, 120, integer: true),
                    "durationSeconds": number(1, 4), "maximumAttempts": number(2, 12, integer: true),
                    "crossoverHz": number(30, 200), "frequencyHz": number(20, 20000),
                    "masterPoints": [
                        "type": "array", "items": number(-48, 0), "minItems": 1, "maxItems": 49,
                        "uniqueItems": true,
                    ], "referencePhon": number(40, 100), "absoluteSPL": boolean,
                    "splOffsetDB": number(-120, 160), "adaptive": boolean,
                    "rounds": number(1, 6, integer: true), "trialTrimDB": number(-66, 0),
                    "referenceBoostDB": number(0, 18),
                    "bandsHz": [
                        "type": "array", "items": number(20, 200), "minItems": 1, "maxItems": 12,
                        "uniqueItems": true,
                    ], "bassComponent": string(["main", "sub", "sum"]),
                    "mainsHumExclusion": string(MainsHumFrequencyExclusion.allCases.map(\.rawValue)),
                    "compensatePreTrim": boolean,
                ], required: ["profileID", "positionID", "purpose", "channelIDs"]),
            tool(
                "automatic", L("自動校準設定與啟動", "Automatic Calibration Setup & Run"), L("量測工作台", "Measurement Workbench"),
                "Configure or run the integrated C/LFE workflow. Run requires local permission and respects local signal/SUB/Master ceilings. Options preserve the normal FIR, Timing and After gates.",
                [
                    "action": string(["configure", "run"]), "profileID": string(),
                    "signalDBFS": number(-50, -25), "subCeilingDB": number(-66, 0),
                    "cutLimitDB": number(3, 12), "tapCount": number(8192, 131072, integer: true),
                    "rounds": number(1, 6, integer: true), "timing": boolean, "verifyBass": boolean,
                ], required: ["action", "profileID"]),
            tool(
                "low_frequency", L("LFE／SUB 專用量測", "Dedicated LFE / SUB Measurement"), L("量測工作台", "Measurement Workbench"),
                "Run the dedicated low-frequency wake/63Hz level/role-band ESS flow for explicit channels. Uses the profile SUB base and a bounded additional sweep/pilot attenuation. Returns a job and retains results in the selected group. Optional apply uses the existing qualified full-range reference. Independent common Timing and After are available through measure.",
                [
                    "profileID": string(), "positionID": string(), "channelIDs": ids, "referenceID": string(),
                    "groupID": string(), "levelDBFS": number(-60, -20), "sweepDBFS": number(-50, -18),
                    "subAttenuationDB": number(-66, 0), "delaySeconds": number(0, 120, integer: true),
                    "apply": boolean,
                ], required: ["profileID", "positionID", "channelIDs"]),
            tool(
                "stop", L("停止 MCP 工作", "Stop MCP Job"), L("工作控制", "Job Control"),
                "Stop an MCP-owned job by jobId, cancel measurement/soak/recording and retain evidence. Permission is not needed to stop. Does not cancel unrelated local jobs.",
                ["jobId": string()], required: ["jobId"]),
            tool(
                "output", L("輸出校正與共用來源", "Output Correction & Shared Sources"), L("輸出校正", "Output Correction"),
                "Update live output correction or import a same-speaker qualified session. Live writes require local permission. Import preserves Timing unless resetTiming is explicit. Manual PEQ remains a saved design record. match_levels pairs measured speakers within role groups and preserves dedicated low-frequency alignments. timing_apply requires a current common-reference plan; check After separately.",
                [
                    "action": string([
                        "update", "enable", "import_measurement", "reset_timing", "match_levels",
                        "timing_apply", "timing_restore", "lfe_apply", "lfe_restore", "level_pair_apply",
                        "level_alignment_remove", "peq_add", "peq_update", "peq_remove",
                    ]), "profileID": string(), "channelID": string(), "sessionID": string(),
                    "enabled": boolean, "included": boolean,
                    "role": string(CalibrationChannelRole.allCases.map(\.rawValue)), "trimDB": number(-48, 0),
                    "delayMS": number(0, 100), "invertPolarity": boolean, "phaseEnabled": boolean,
                    "phaseHz": number(10, 20000), "phaseDegrees": number(0, 179),
                    "measuredSPL": number(0, 150), "notes": string(), "resetTiming": boolean,
                    "polarity": boolean, "phase": boolean, "filterID": string(),
                    "kind": string(CalibrationFilterKind.allCases.map(\.rawValue)),
                    "frequencyHz": number(10, 24000), "gainDB": number(-24, 12), "q": number(0.05, 50),
                    "referenceID": string(),
                ], required: ["action", "profileID"]),
            tool(
                "analysis", L("Raw 與離線校準分析", "Raw & Offline Calibration Analysis"), L("資料與報告", "Data & Reports"),
                "Reanalyse raw ESS, evaluate repeatability pairs, compute offline 500–2,000 Hz broadband ESS trim recommendations (with optional active FIR), or run offline complex crossover phase/delay/polarity optimization from saved Bass After captures without emitting sound. REW checks the profile's saved URL. Purely advisory; never writes live playback parameters.",
                [
                    "action": string([
                        "raw", "repeatability", "rew", "exit_gates", "broadband_levels",
                        "crossover_optimize",
                    ]), "profileID": string(),
                    "sessionID": string(),
                    "channelID": string(),
                    "channelIDs": ids,
                    "includeActiveFIR": boolean,
                    "searchSpanMS": number(1, 100),
                    "signalDBFS": number(-50, -18),
                    "referenceID": string(),
                    "mainsHumExclusion": string(MainsHumFrequencyExclusion.allCases.map(\.rawValue)),
                ], required: ["action", "profileID"]),
            drcTool,
            tool(
                "playback", L("FIR Bank 與 A/B 驗證", "FIR Bank & A/B Verification"), L("播放與驗證", "Playback & Verification"),
                "Build/admit a bank from explicit filter IDs or latest compatible filters, stage, engage, switch matched dry/wet, rollback, clear, or run real playback soak. Every live change requires local permission. Admission uses real callback evidence and does not waive workload checks. Asynchronous admission returns a job and bankId. stage requires stopped Router; routing can Stop/Stage/Restart/Engage.",
                [
                    "action": string([
                        "plan", "admit", "stage", "routing", "wet", "rollback", "clear", "soak", "hot_swap",
                    ]), "profileID": string(), "filterIDs": ids, "bankID": string(), "enabled": boolean,
                    "mix": number(0, 1), "rampMS": number(0, 5000),
                    "seconds": number(10, 3600, integer: true),
                ], required: ["action", "profileID"]),
            tool(
                "bass", L("低頻管理", "Bass Management"), L("低頻管理", "Bass Management"),
                "Inspect or configure per-main crossover, SUB endpoint, slopes, route LFE, branch gains, integrated headroom and level-matched bypass. Uses the normal validated Bass Management implementation and may restart playback. Requires local permission for changes.",
                [
                    "action": string(["read", "apply"]), "profileID": string(),
                    "settings": object([
                        "enabled": boolean, "integratedHeadroom": boolean, "comparisonLevelMatch": boolean,
                        "subChannelID": string(),
                        "mains": [
                            "type": "array", "maxItems": 32,
                            "items": object(
                                ["channelID": string(), "crossoverHz": number(30, 200)],
                                required: ["channelID", "crossoverHz"]),
                        ], "highPassOrder": string(["linkwitzRiley2", "linkwitzRiley4"]),
                        "lowPassOrder": string(["linkwitzRiley2", "linkwitzRiley4"]),
                        "lfeCutoffHz": number(30, 200), "routeLFE": boolean,
                        "redirectedGainDB": number(-24, 12), "lfeGainDB": number(-24, 12),
                    ]),
                ], required: ["action", "profileID"]),
            tool(
                "asset", L("校正檔與離線資產", "Calibration Files & Offline Assets"), L("REW／離線資料", "REW / Offline Data"),
                "Import local mic calibration/REW/FIR assets with normal parsers. Choose orientation for microphoneCalibration. export resolves exact assetID and copies to a new local path. remove requires confirm and local permission; referenced FIR/raw assets are protected. No file chooser is required.",
                [
                    "action": string(["import", "export", "remove"]), "profileID": string(), "id": string(),
                    "path": string(), "kind": string(CalibrationAssetKind.allCases.map(\.rawValue)),
                    "channelID": string(),
                    "orientation": string(CalibrationMicrophoneOrientation.allCases.map(\.rawValue)),
                    "confirm": boolean,
                ], required: ["action", "profileID"]),
            tool(
                "recording", L("同步錄音分析", "Program Recording Analysis"), L("資料與報告", "Data & Reports"),
                "Record normal AMR output plus measurement microphone and all parameter snapshots. Requires local permission to use the microphone. No generated test tone. Start returns jobId, stop saves and analyses. analyze reloads the latest saved spectra.",
                [
                    "action": string(["start", "stop", "analyze"]), "profileID": string(), "channelIDs": ids,
                    "seconds": number(1, 30), "microphoneChannel": number(1, 128, integer: true),
                    "note": string(),
                ], required: ["action", "profileID"]),
            tool(
                "diagnostics", L("FIR 離線實驗與驗證", "Offline FIR Lab & Verification"), L("進階工具", "Advanced Tools"),
                "Run offline coefficient validation, summed-headroom analysis, FIR reference/partitioned benchmark, matrix benchmark, bank cost, complex-MAC comparison or activation validation. Lab results never substitute for real hardware or room acceptance. Returns a job with results.",
                [
                    "action": string([
                        "coefficients", "headroom", "fir_benchmark", "matrix_benchmark", "bank_cost",
                        "complex_mac", "activation", "reference", "dual_bank", "long_run", "lifecycle_load",
                        "lifecycle_start", "lifecycle_stop", "bank_load", "bank_start", "bank_stop",
                        "bank_rollback", "fixtures_create", "fixtures_remove",
                    ]), "profileID": string(), "tapCount": number(256, 131072, integer: true),
                    "seconds": number(1, 10, integer: true),
                ], required: ["action", "profileID"]),
        ]
    }

    public static func valid(_ name: String, arguments: [String: Any]) -> Bool {
        guard let tool = tools.first(where: { $0["name"] as? String == name }),
            let schema = tool["inputSchema"] as? [String: Any]
        else { return false }
        return validate(arguments, schema: schema)
    }
    private static func validate(_ value: Any, schema: [String: Any]) -> Bool {
        switch schema["type"] as? String {
        case "object":
            guard let object = value as? [String: Any],
                let properties = schema["properties"] as? [String: Any],
                Set(schema["required"] as? [String] ?? []).isSubset(of: Set(object.keys)),
                Set(object.keys).isSubset(of: Set(properties.keys))
            else { return false }
            return object.allSatisfy { key, value in
                guard let child = properties[key] as? [String: Any] else { return false }
                return validate(value, schema: child)
            }
        case "string":
            guard let text = value as? String, !text.isEmpty,
                text.utf8.count <= (schema["maxLength"] as? Int ?? 4096)
            else { return false }
            return (schema["enum"] as? [String])?.contains(text) ?? true
        case "boolean":
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        case "number", "integer":
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                n.doubleValue.isFinite,
                n.doubleValue >= (schema["minimum"] as? Double ?? -.infinity),
                n.doubleValue <= (schema["maximum"] as? Double ?? .infinity)
            else { return false }
            return schema["type"] as? String != "integer" || n.doubleValue.rounded() == n.doubleValue
        case "array":
            guard let values = value as? [Any], let child = schema["items"] as? [String: Any],
                values.count >= (schema["minItems"] as? Int ?? 0),
                values.count <= (schema["maxItems"] as? Int ?? 100),
                values.allSatisfy({ validate($0, schema: child) })
            else { return false }
            if schema["uniqueItems"] as? Bool == true {
                let encoded = values.compactMap {
                    try? JSONSerialization.data(
                        withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys])
                }
                return Set(encoded).count == values.count
            }
            return true
        default: return false
        }
    }
}

public struct MCPActivityEntry: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var started = Date()
    public var updated = Date()
    public var tool: String
    public var title: String
    public var arguments: String
    public var state: String
    public var result: String
    public var jobID: UUID?
    public var count = 1
    public init(tool: String, title: String, arguments: String, state: String, result: String) {
        self.tool = tool
        self.title = title
        self.arguments = arguments
        self.state = state
        self.result = result
    }
}
