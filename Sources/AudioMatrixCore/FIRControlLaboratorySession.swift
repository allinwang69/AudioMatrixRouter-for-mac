import AudioMatrixDSP
import Combine
import Foundation

public enum FIRControlLaboratoryState: String, Sendable {
    case unavailable
    case stoppedUnloaded
    case stoppedLoaded
    case running

    public var label: String {
        switch self {
        case .unavailable: return "Unavailable"
        case .stoppedUnloaded: return L("Stopped · 尚未載入", "Stopped · Unloaded")
        case .stoppedLoaded: return L("Stopped · 已載入", "Stopped · Loaded")
        case .running: return L("Running · 載入鎖定", "Running · Reload Locked")
        }
    }
}

/// A visual lifecycle sandbox. It owns an isolated FIR instance and never
/// connects it to Matrix or a hardware output.
@MainActor
public final class FIRControlLaboratorySession: ObservableObject {
    @Published public private(set) var state: FIRControlLaboratoryState
    @Published public private(set) var lastMessage: String
    @Published public private(set) var loadGeneration = 0
    @Published public private(set) var processedBlockCount: UInt64 = 0

    public let tapCount = 32_768
    public let partitionSize = 256
    private var convolver: OpaquePointer?

    public init() {
        convolver = AMRPartitionedFIRCreate(UInt32(tapCount), UInt32(partitionSize))
        if convolver == nil {
            state = .unavailable
            lastMessage = L("無法建立 FIR laboratory instance。", "Unable to create FIR laboratory instance.")
        } else {
            state = .stoppedUnloaded
            lastMessage = L("先載入測試濾波器，再開始處理。", "Load a test filter before starting processing.")
        }
    }

    deinit {
        if let convolver {
            AMRPartitionedFIREndProcessing(convolver)
            AMRPartitionedFIRDestroy(convolver)
        }
    }

    @discardableResult
    public func loadOrReload() -> Bool {
        guard let convolver else { return false }
        guard state != .running else {
            lastMessage = L("載入已拒絕：請先按停止，再重新載入。", "Load rejected: stop first before reloading.")
            return false
        }
        var coefficients = Array(repeating: Float.zero, count: tapCount)
        coefficients[0] = 1
        let loaded = coefficients.withUnsafeBufferPointer { buffer in
            AMRPartitionedFIRConfigure(convolver, buffer.baseAddress!, UInt32(buffer.count))
        }
        if loaded {
            loadGeneration += 1
            processedBlockCount = 0
            state = .stoppedLoaded
            lastMessage = loadGeneration == 1
                ? L("濾波器已載入；現在可以開始。", "Filter loaded; ready to start.")
                : L("停止狀態下重新載入成功（第 \(loadGeneration) 次）。", "Reloaded while stopped (load #\(loadGeneration)).")
        } else {
            lastMessage = L("濾波器載入失敗。", "Failed to load filter.")
        }
        return loaded
    }

    @discardableResult
    public func start() -> Bool {
        guard let convolver, state == .stoppedLoaded else {
            lastMessage = state == .stoppedUnloaded
                ? L("請先載入濾波器。", "Load a filter first.")
                : L("目前不能開始。", "Cannot start right now.")
            return false
        }
        guard AMRPartitionedFIRBeginProcessing(convolver) else {
            lastMessage = L("FIR 無法進入 Running。", "FIR failed to enter Running state.")
            return false
        }
        // Process one isolated block so this is more than a UI-only state toggle.
        var input = Array(repeating: Float.zero, count: partitionSize)
        var output = Array(repeating: Float.zero, count: partitionSize)
        input[0] = 1
        input.withUnsafeBufferPointer { inputBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                AMRPartitionedFIRProcess(
                    convolver,
                    inputBuffer.baseAddress!,
                    outputBuffer.baseAddress!,
                    UInt32(partitionSize)
                )
            }
        }
        processedBlockCount = AMRPartitionedFIRGetProcessedBlockCount(convolver)
        state = .running
        lastMessage = L("Running：濾波器載入已鎖定；按停止後即可重新載入。", "Running: filter reload is locked; stop to reload.")
        return true
    }

    public func stop() {
        guard let convolver, state == .running else { return }
        AMRPartitionedFIREndProcessing(convolver)
        processedBlockCount = AMRPartitionedFIRGetProcessedBlockCount(convolver)
        state = .stoppedLoaded
        lastMessage = L("已停止；現在可以按重新載入。", "Stopped; you can now reload.")
    }
}
