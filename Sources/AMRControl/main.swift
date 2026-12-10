import Foundation
import AudioMatrixCore

typealias Object = [String: Any]

struct ControlError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

func json(_ value: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]), as: UTF8.self)
}

func serve() {
    var initialized = false
    while let line = readLine() {
        var id: Any = NSNull()
        func send(_ body: Object) {
            var value = body
            value["jsonrpc"] = "2.0"
            value["id"] = id
            if let data = try? JSONSerialization.data(withJSONObject: value) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
        }
        func fail(_ n: Int, _ text: String) { send(["error": ["code": n, "message": text]]) }
        guard line.utf8.count < 131072, let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            fail(-32700, "Parse error"); continue
        }
        guard let request = message as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { fail(-32600, "Invalid Request"); continue }
        guard let requestID = request["id"] else { continue }
        guard requestID is String || (requestID is NSNumber && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID()) else {
            fail(-32600, "Invalid request id"); continue
        }
        id = requestID
        let params = request["params"] as? Object ?? [:]
        switch method {
        case "initialize":
            guard params["protocolVersion"] is String else { fail(-32602, "Missing protocolVersion"); continue }
            initialized = true
            send(["result": ["protocolVersion": AMRControlProtocol.version, "capabilities": ["tools": Object()],
                             "serverInfo": ["name": "amrctl", "version": "1.0"]]])
        case "ping": send(["result": Object()])
        default:
            guard initialized else { fail(-32002, "Initialize first"); continue }
            switch method {
            case "tools/list": send(["result": ["tools": AMRControlProtocol.tools]])
            case "tools/call":
                guard let name = params["name"] as? String, AMRControlProtocol.names.contains(name),
                      params["arguments"] == nil || params["arguments"] is Object else {
                    fail(-32602, "Invalid tool call"); continue
                }
                do {
                    let result = try AMRControlProtocol.call(name, params["arguments"] as? Object ?? [:])
                    var reply: Object = ["content": [["type": "text", "text": try json(result)]]]
                    if let object = result as? Object { reply["structuredContent"] = object }
                    send(["result": reply])
                } catch {
                    send(["result": ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]])
                }
            default: fail(-32601, "Method not found")
            }
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    if args == ["mcp"] { serve() }
    else if args == ["list"] { print(try json(AMRControlProtocol.tools)) }
    else if (1...2).contains(args.count), AMRControlProtocol.names.contains(args[0]) {
        let arguments = try JSONSerialization.jsonObject(with: Data((args.count == 2 ? args[1] : "{}").utf8))
        guard let object = arguments as? Object else { throw ControlError("Arguments must be a JSON object") }
        print(try json(AMRControlProtocol.call(args[0], object)))
    } else { throw ControlError("Usage: amrctl mcp | list | amr_<tool> [JSON object]") }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}

