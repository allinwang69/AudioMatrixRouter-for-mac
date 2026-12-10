import AudioMatrixCore
import Foundation

/// Local control is opt-in. Publish an unguessable endpoint only after the
/// main-runloop listener is ready. The descriptor is private to the login.
@MainActor
final class CalibrationMessagePort {
    private var port: CFMessagePort?
    private let descriptor: URL
    init(descriptor: URL = AMRControlProtocol.descriptor) { self.descriptor = descriptor }
    deinit { if let port { CFMessagePortInvalidate(port) } }
    private var name: String?
    private var handle: ((String, [String: Any]) throws -> Any)?
    func start(_ handler: @escaping (String, [String: Any]) throws -> Any) throws {
        close()
        let name = "amr.control." + UUID().uuidString
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: CFMessagePortCallBack = { _, _, input, info in
            guard let input, let info else { return nil }
            let data = MainActor.assumeIsolated {
                Unmanaged<CalibrationMessagePort>.fromOpaque(info).takeUnretainedValue().reply(input as Data)
            }
            return Unmanaged.passRetained(data as CFData)
        }
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, callback, &context, nil),
              let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else {
            throw CalibrationFailure(L("無法建立 macOS 本機控制通道。", "Unable to create the macOS local control port."))
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.port = port
        self.name = name
        handle = handler
        let url = descriptor
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(name.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { close(); throw error }
    }
    private func reply(_ data: Data) -> Data {
        let response: [String: Any]
        do {
            guard data.count < 65536, let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = body["name"] as? String, let args = body["arguments"] as? [String: Any],
                  AMRControlProtocol.valid(method, arguments: args), let handle else {
                throw CalibrationFailure(L("不支援的命令或參數。", "Unsupported command or arguments."))
            }
            response = ["result": try handle(method, args)]
        } catch { response = ["error": error.localizedDescription] }
        return (try? JSONSerialization.data(withJSONObject: response)) ?? Data(#"{"error":"Invalid result"}"#.utf8)
    }
    func close() {
        if let port { CFMessagePortInvalidate(port) }
        if let name, (try? String(contentsOf: descriptor, encoding: .utf8)) == name {
            try? FileManager.default.removeItem(at: descriptor)
        }
        port = nil
        name = nil
        handle = nil
    }
}

