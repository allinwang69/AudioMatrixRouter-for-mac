import CoreAudio
import Foundation

public enum AudioRouterError: LocalizedError, Equatable {
    case noInputSelected
    case noOutputSelected
    case noMatchingDevice(String)
    case noMatchingProcess(String)
    case tooManyChannels(direction: String, available: Int)
    case unsupportedSampleRate(device: String, rate: Double)
    case unsupportedStreamFormat(stream: String)
    case aggregateCreationFailed
    case tapCreationFailed(String)
    case dspAllocationFailed
    case osStatus(operation: String, status: OSStatus)
    case invalidConfiguration(String)

    public var errorDescription: String? {
        switch self {
        case .noInputSelected:
            return L("請至少選擇一個硬體輸入、App 音訊或全系統音訊來源。", "Please select at least one hardware input, app audio, or system-wide audio source.")
        case .noOutputSelected:
            return L("請至少選擇一個輸出裝置。", "Please select at least one output device.")
        case .noMatchingDevice(let uid):
            return L("找不到音訊裝置：\(uid)", "Audio device not found: \(uid)")
        case .noMatchingProcess(let bundleID):
            return L("App 目前沒有可擷取的音訊程序：\(bundleID)", "App currently has no capturable audio process: \(bundleID)")
        case .tooManyChannels(let direction, let available):
            return L(
                "\(direction) 共 \(available) 聲道，超過 Matrix 上限 \(routerMaximumChannelCount)。",
                "\(direction) has \(available) channels, exceeding the Matrix limit of \(routerMaximumChannelCount)."
            )
        case .unsupportedSampleRate(let device, let rate):
            return L("\(device) 不支援 \(Int(rate)) Hz。", "\(device) does not support \(Int(rate)) Hz.")
        case .unsupportedStreamFormat(let stream):
            return L("\(stream) 無法切換為 HAL Float32 PCM 格式。", "\(stream) could not switch to HAL Float32 PCM format.")
        case .aggregateCreationFailed:
            return L("Core Audio 無法建立 private Aggregate Device。", "Core Audio could not create a private Aggregate Device.")
        case .tapCreationFailed(let name):
            return L("無法建立 \(name) 的 Core Audio Process Tap。", "Failed to create Core Audio Process Tap for \(name).")
        case .dspAllocationFailed:
            return L("無法配置動態 Matrix DSP。", "Failed to allocate dynamic Matrix DSP.")
        case .osStatus(let operation, let status):
            return L(
                "\(operation) 失敗（OSStatus \(Self.fourCC(status)) / \(status)）。",
                "\(operation) failed (OSStatus \(Self.fourCC(status)) / \(status))."
            )
        case .invalidConfiguration(let reason):
            return reason
        }
    }

    private static func fourCC(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
        guard bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }) else {
            return "----"
        }
        return String(bytes: bytes, encoding: .ascii) ?? "----"
    }
}

@inline(__always)
func throwIfError(_ status: OSStatus, operation: String) throws {
    guard status != noErr else { return }
    throw AudioRouterError.osStatus(operation: operation, status: status)
}
