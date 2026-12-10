import Foundation

public enum AMRControlProtocol {
    public static let version = "2025-11-25"
    public static var descriptor: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AudioMatrixRouter/Control/endpoint")
    }
    public static let legacyNames = ["amr_status", "amr_plan", "amr_start", "amr_stop", "amr_report", "amr_recording_analysis"]
    public static var names: [String] { legacyNames + CalibrationMCPTools.tools.compactMap { $0["name"] as? String } }
    public static var tools: [[String: Any]] {
        let text = ["type": "string"]
        let descriptions = [
            "Read the active calibration job and latest progress.",
            "Inspect local settings, output identities, SUB ceiling and a locally armed plan ID.",
            "Run the locally armed acoustic calibration once. Emits test sounds and can apply verified corrections.",
            "Stop the specified job and restore its pending playback changes.",
            "Read the calibration report, per-band levels, decision log and evidence IDs.",
            "Read the latest saved passive AMR output and microphone spectra, clock quality and warnings."
        ]
        return legacyNames.enumerated().map { index, name in
            var properties: [String: Any] = [:]
            var required: [String] = []
            if name == "amr_start" {
                properties = ["planId": text, "cutLimitDB": ["type": "number", "minimum": 3, "maximum": 12]]
                required = ["planId"]
            }
            if name == "amr_stop" { properties = ["jobId": text]; required = ["jobId"] }
            if name == "amr_report" { properties = ["jobId": text] }
            let schema: [String: Any] = ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
            return ["name": name, "description": descriptions[index], "inputSchema": schema]
        } + CalibrationMCPTools.tools
    }
    public static func valid(_ name: String, arguments: [String: Any]) -> Bool {
        switch name {
        case "amr_status", "amr_plan", "amr_recording_analysis": return arguments.isEmpty
        case "amr_start":
            guard Set(arguments.keys).isSubset(of: ["planId", "cutLimitDB"]),
                  let id = arguments["planId"] as? String, UUID(uuidString: id) != nil else { return false }
            if let cut = arguments["cutLimitDB"] {
                guard let n = cut as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      (3...12).contains(n.doubleValue) else { return false }
            }
            return true
        case "amr_stop", "amr_report":
            if arguments.isEmpty { return name == "amr_report" }
            return arguments.count == 1 && (arguments["jobId"] as? String).flatMap(UUID.init(uuidString:)) != nil
        default: return CalibrationMCPTools.valid(name, arguments: arguments)
        }
    }
}


extension AMRControlProtocol {
    public static func call(_ name: String, _ args: [String: Any], at descriptorURL: URL = descriptor) throws -> Any {
        guard AMRControlProtocol.valid(name, arguments: args) else { throw LFEInBandCalibration.Failure("Invalid tool or arguments") }
        guard let address = try? String(contentsOf: descriptorURL, encoding: .utf8),
              let port = CFMessagePortCreateRemote(nil, address as CFString) else {
            throw LFEInBandCalibration.Failure(
                L("請在 AMR 的 MCP 頁面開啟「本機模型連線」。", "Please enable \"Local Model Connection\" on the MCP page in AMR.")
            )
        }
        let payload = try JSONSerialization.data(withJSONObject: ["name": name, "arguments": args])
        var reply: Unmanaged<CFData>?
        let code = CFMessagePortSendRequest(port, 1, payload as CFData, 2, 6, CFRunLoopMode.defaultMode.rawValue, &reply)
        guard code == kCFMessagePortSuccess, let data = reply?.takeRetainedValue() else {
            throw LFEInBandCalibration.Failure(
                L("AMR 未回覆。請用 amr_status 查詢工作進度。", "AMR did not respond. Use amr_status to check job progress.")
            )
        }
        guard let body = try JSONSerialization.jsonObject(with: data as Data) as? [String: Any] else { throw LFEInBandCalibration.Failure("Invalid AMR response") }
        if let error = body["error"] as? String { throw LFEInBandCalibration.Failure(error) }
        guard let result = body["result"] else { throw LFEInBandCalibration.Failure("Missing result") }
        return result
    }
}
