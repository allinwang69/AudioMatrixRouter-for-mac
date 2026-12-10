import AudioMatrixCore
import Foundation

typealias CalibrationFailure = LFEInBandCalibration.Failure

@main struct ControlPortTest {
    @MainActor static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("endpoint")
        let bridge = CalibrationMessagePort(descriptor: file)
        defer { bridge.close(); try? FileManager.default.removeItem(at: directory) }
        var handled = 0
        try bridge.start { name, args in
            precondition(Thread.isMainThread)
            handled += 1
            if name == "amr_status" {
                precondition(args.isEmpty)
                return ["state": "fixture"]
            }
            precondition(name == "amr_calibration_read" && args["section"] as? String == "overview")
            return ["profileID": "fixture-only", "measurementBusy": false]
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let result = try? AMRControlProtocol.call("amr_status", [:], at: file) as? [String: String]
            precondition(result?["state"] == "fixture")
            let calibration = try? AMRControlProtocol.call("amr_calibration_read", ["section": "overview"], at: file) as? [String: Any]
            precondition(calibration?["profileID"] as? String == "fixture-only")
            do {
                _ = try AMRControlProtocol.call("amr_calibration_measure", ["purpose": "before"], at: file)
                fatalError("Malformed measurement reached the app")
            } catch {}
            done.signal()
        }
        let deadline = Date().addingTimeInterval(8)
        while done.wait(timeout: .now()) != .success {
            precondition(Date() < deadline)
            _ = CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
        precondition(handled == 2)
        bridge.close()
        precondition(!FileManager.default.fileExists(atPath: file.path))
        do {
            _ = try AMRControlProtocol.call("amr_status", [:], at: file)
            fatalError("closed connection accepted a command")
        } catch {}
        print("Local model bridge round-trip and disconnect passed without audio hardware")
    }
}

