import CryptoKit
import Foundation

public struct RawMeasurementAsset: Equatable, Sendable {
    public static let version: UInt32 = 1

    public var kind: CalibrationAssetKind
    public var sampleRate: Double
    public var samples: [Float]
    public var checksum: String
}

public enum RawMeasurementAssetCodec {
    private static let magic = Data([0x41, 0x4d, 0x52, 0x52, 0x41, 0x57, 0x31, 0x00])

    public static func write(
        samples: [Float],
        sampleRate: Double,
        kind: CalibrationAssetKind,
        to url: URL
    ) throws -> RawMeasurementAsset {
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite),
              sampleRate >= 8_000, sampleRate <= 384_000,
              kindCode(kind) != nil else {
            throw error(L(
                "Raw measurement samples、sample rate 或 kind 無效。",
                "Invalid raw measurement samples, sample rate, or kind."
            ))
        }
        var data = magic
        append(UInt64(RawMeasurementAsset.version), to: &data)
        append(UInt64(kindCode(kind)!), to: &data)
        append(sampleRate.bitPattern, to: &data)
        append(UInt64(samples.count), to: &data)
        for sample in samples { append(UInt64(sample.bitPattern), byteCount: 4, to: &data) }
        try data.write(to: url, options: .atomic)
        return .init(
            kind: kind,
            sampleRate: sampleRate,
            samples: samples,
            checksum: sha256(data)
        )
    }

    public static func read(from url: URL) throws -> RawMeasurementAsset {
        let data = try Data(contentsOf: url)
        guard data.count >= 40, data.prefix(8) == magic else {
            throw error(L("Raw asset header 無效。", "Invalid raw asset header."))
        }
        var offset = 8
        let version = UInt32(try readUInt64(data, offset: &offset))
        guard version == RawMeasurementAsset.version else {
            throw error(L("不支援 raw asset v\(version)。", "Unsupported raw asset v\(version)."))
        }
        guard let kind = kind(for: try readUInt64(data, offset: &offset)) else {
            throw error(L("Raw asset kind 無效。", "Invalid raw asset kind."))
        }
        let sampleRate = Double(bitPattern: try readUInt64(data, offset: &offset))
        let count = try readUInt64(data, offset: &offset)
        guard count > 0, count <= 16_777_216,
              data.count == offset + Int(count) * 4 else {
            throw error(L("Raw asset sample count 無效。", "Invalid raw asset sample count."))
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(count))
        for _ in 0..<count {
            samples.append(Float(bitPattern: UInt32(try readUInt64(data, byteCount: 4, offset: &offset))))
        }
        guard samples.allSatisfy(\.isFinite), sampleRate >= 8_000, sampleRate <= 384_000 else {
            throw error(L("Raw asset 包含無效數值。", "Raw asset contains invalid values."))
        }
        return .init(kind: kind, sampleRate: sampleRate, samples: samples, checksum: sha256(data))
    }

    private static func kindCode(_ kind: CalibrationAssetKind) -> UInt32? {
        switch kind {
        case .rawSweepExcitation: return 1
        case .rawMicrophoneCapture: return 2
        case .rawImpulseResponse: return 3
        default: return nil
        }
    }

    private static func kind(for code: UInt64) -> CalibrationAssetKind? {
        switch code {
        case 1: return .rawSweepExcitation
        case 2: return .rawMicrophoneCapture
        case 3: return .rawImpulseResponse
        default: return nil
        }
    }

    private static func append(_ value: UInt64, byteCount: Int = 8, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0.prefix(byteCount)) }
    }

    private static func readUInt64(
        _ data: Data,
        byteCount: Int = 8,
        offset: inout Int
    ) throws -> UInt64 {
        guard byteCount == 4 || byteCount == 8, offset + byteCount <= data.count else {
            throw error(L("Raw asset truncated。", "Raw asset truncated."))
        }
        var value: UInt64 = 0
        for index in 0..<byteCount {
            value |= UInt64(data[offset + index]) << UInt64(index * 8)
        }
        offset += byteCount
        return value
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.RawMeasurementAsset",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
