import CryptoKit
import Foundation

public struct FIRCoefficientAsset: Equatable, Sendable {
    public static let formatVersion: UInt32 = 1
    public static let maximumTapCount = 1_048_576

    public var sampleRate: Double
    public var channelCount: Int
    public var coefficients: [Float]
    public var checksum: String

    public var tapCount: Int { coefficients.count }
}

public enum FIRCoefficientAssetError: LocalizedError, Equatable {
    case invalidMagic
    case unsupportedVersion(UInt32)
    case invalidHeader
    case invalidSampleRate
    case invalidChannelCount(Int)
    case invalidTapCount(Int)
    case invalidPayloadLength
    case nonFiniteCoefficient(Int)
    case checksumMismatch(expected: String, actual: String)
    case sampleRateMismatch(expected: Double, actual: Double)
    case tapCountMismatch(expected: Int, actual: Int)
    case unsafeStoredFilename

    public var errorDescription: String? {
        switch self {
        case .invalidMagic: return L("不是 Audio Matrix FIR asset。", "Not an Audio Matrix FIR asset.")
        case .unsupportedVersion(let value): return L("不支援 FIR asset version \(value)。", "Unsupported FIR asset version \(value).")
        case .invalidHeader: return L("FIR asset header 損毀。", "FIR asset header is corrupted.")
        case .invalidSampleRate: return L("FIR asset sample rate 無效。", "FIR asset sample rate is invalid.")
        case .invalidChannelCount(let value): return L("FIR asset channel count 必須是 1，實際為 \(value)。", "FIR asset channel count must be 1, got \(value).")
        case .invalidTapCount(let value): return L("FIR tap count 無效：\(value)。", "Invalid FIR tap count: \(value).")
        case .invalidPayloadLength: return L("FIR coefficient payload 長度不符。", "FIR coefficient payload length mismatch.")
        case .nonFiniteCoefficient(let index): return L("FIR coefficient \(index) 是 NaN/Infinity。", "FIR coefficient \(index) is NaN/Infinity.")
        case .checksumMismatch(let expected, let actual):
            return L("FIR checksum 不符（預期 \(expected)，實際 \(actual)）。", "FIR checksum mismatch (expected \(expected), actual \(actual)).")
        case .sampleRateMismatch(let expected, let actual):
            return L("FIR sample rate 不符（預期 \(Int(expected))，實際 \(Int(actual)) Hz）。", "FIR sample rate mismatch (expected \(Int(expected)), actual \(Int(actual)) Hz).")
        case .tapCountMismatch(let expected, let actual):
            return L("FIR tap count 不符（預期 \(expected)，實際 \(actual)）。", "FIR tap count mismatch (expected \(expected), actual \(actual)).")
        case .unsafeStoredFilename: return L("FIR asset 路徑不安全。", "FIR asset path is unsafe.")
        }
    }
}

public enum FIRCoefficientAssetCodec {
    private static let magic = Data("AMRFIR01".utf8)
    private static let headerByteCount = 40

    public static func encode(coefficients: [Float], sampleRate: Double) throws -> Data {
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else {
            throw FIRCoefficientAssetError.invalidSampleRate
        }
        guard !coefficients.isEmpty, coefficients.count <= FIRCoefficientAsset.maximumTapCount else {
            throw FIRCoefficientAssetError.invalidTapCount(coefficients.count)
        }
        for (index, coefficient) in coefficients.enumerated() where !coefficient.isFinite {
            throw FIRCoefficientAssetError.nonFiniteCoefficient(index)
        }
        var data = Data()
        data.reserveCapacity(headerByteCount + coefficients.count * MemoryLayout<Float>.size)
        data.append(magic)
        append(UInt32(FIRCoefficientAsset.formatVersion), to: &data)
        append(UInt32(headerByteCount), to: &data)
        append(sampleRate.bitPattern, to: &data)
        append(UInt32(coefficients.count), to: &data)
        append(UInt32(1), to: &data)
        append(UInt64(coefficients.count * MemoryLayout<Float>.size), to: &data)
        for coefficient in coefficients { append(coefficient.bitPattern, to: &data) }
        return data
    }

    public static func decode(
        data: Data,
        expectedChecksum: String? = nil,
        expectedSampleRate: Double? = nil,
        expectedTapCount: Int? = nil
    ) throws -> FIRCoefficientAsset {
        guard data.count >= headerByteCount else { throw FIRCoefficientAssetError.invalidHeader }
        guard data.prefix(magic.count) == magic else { throw FIRCoefficientAssetError.invalidMagic }
        let version = try readUInt32(data, offset: 8)
        guard version == FIRCoefficientAsset.formatVersion else {
            throw FIRCoefficientAssetError.unsupportedVersion(version)
        }
        let headerBytes = Int(try readUInt32(data, offset: 12))
        guard headerBytes == headerByteCount else { throw FIRCoefficientAssetError.invalidHeader }
        let sampleRate = Double(bitPattern: try readUInt64(data, offset: 16))
        guard sampleRate.isFinite, sampleRate >= 8_000, sampleRate <= 384_000 else {
            throw FIRCoefficientAssetError.invalidSampleRate
        }
        let tapCount = Int(try readUInt32(data, offset: 24))
        let channelCount = Int(try readUInt32(data, offset: 28))
        let payloadBytes = Int(try readUInt64(data, offset: 32))
        guard channelCount == 1 else {
            throw FIRCoefficientAssetError.invalidChannelCount(channelCount)
        }
        guard tapCount > 0, tapCount <= FIRCoefficientAsset.maximumTapCount else {
            throw FIRCoefficientAssetError.invalidTapCount(tapCount)
        }
        guard payloadBytes == tapCount * MemoryLayout<Float>.size,
              data.count == headerByteCount + payloadBytes else {
            throw FIRCoefficientAssetError.invalidPayloadLength
        }
        var coefficients = Array(repeating: Float.zero, count: tapCount)
        for index in coefficients.indices {
            coefficients[index] = Float(bitPattern: try readUInt32(
                data, offset: headerByteCount + index * MemoryLayout<Float>.size))
            if !coefficients[index].isFinite {
                throw FIRCoefficientAssetError.nonFiniteCoefficient(index)
            }
        }
        let checksum = sha256Hex(data)
        if let expectedChecksum {
            let normalized = expectedChecksum.lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized == checksum else {
                throw FIRCoefficientAssetError.checksumMismatch(expected: normalized, actual: checksum)
            }
        }
        if let expectedSampleRate, abs(expectedSampleRate - sampleRate) >= 0.5 {
            throw FIRCoefficientAssetError.sampleRateMismatch(
                expected: expectedSampleRate, actual: sampleRate)
        }
        if let expectedTapCount, expectedTapCount != tapCount {
            throw FIRCoefficientAssetError.tapCountMismatch(expected: expectedTapCount, actual: tapCount)
        }
        return .init(
            sampleRate: sampleRate,
            channelCount: channelCount,
            coefficients: coefficients,
            checksum: checksum
        )
    }

    public static func load(
        from url: URL,
        expectedChecksum: String? = nil,
        expectedSampleRate: Double? = nil,
        expectedTapCount: Int? = nil
    ) throws -> FIRCoefficientAsset {
        try decode(
            data: Data(contentsOf: url, options: [.mappedIfSafe]),
            expectedChecksum: expectedChecksum,
            expectedSampleRate: expectedSampleRate,
            expectedTapCount: expectedTapCount
        )
    }

    public static func write(
        coefficients: [Float],
        sampleRate: Double,
        to url: URL
    ) throws -> FIRCoefficientAsset {
        let data = try encode(coefficients: coefficients, sampleRate: sampleRate)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return try decode(data: data)
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private static func readUInt32(_ data: Data, offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw FIRCoefficientAssetError.invalidHeader
        }
        return UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    private static func readUInt64(_ data: Data, offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else {
            throw FIRCoefficientAssetError.invalidHeader
        }
        var value: UInt64 = 0
        for byte in 0..<8 { value |= UInt64(data[offset + byte]) << UInt64(byte * 8) }
        return value
    }
}

public struct ValidatedFIRCoefficientAsset: Equatable, Sendable {
    public var calibrationAssetID: UUID
    public var filterID: FIRFilterID
    public var fileURL: URL
    public var asset: FIRCoefficientAsset

    public init(
        calibrationAssetID: UUID,
        filterID: FIRFilterID,
        fileURL: URL,
        asset: FIRCoefficientAsset
    ) {
        self.calibrationAssetID = calibrationAssetID
        self.filterID = filterID
        self.fileURL = fileURL
        self.asset = asset
    }
}

public struct FIRCoefficientAssetValidation: Identifiable, Equatable, Sendable {
    public var filterID: FIRFilterID
    public var calibrationAssetID: UUID
    public var fileName: String
    public var validatedAsset: ValidatedFIRCoefficientAsset?
    public var errorMessage: String?

    public var id: FIRFilterID { filterID }
    public var isValid: Bool { validatedAsset != nil && errorMessage == nil }
}

public enum FIRCoefficientAssetCatalog {
    public static func validate(
        filters: [FIRFilterProvenance],
        calibrationAssets: [CalibrationAsset],
        assetsDirectoryURL: URL
    ) -> [FIRCoefficientAssetValidation] {
        let assetsByID = Dictionary(calibrationAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return filters.map { filter in
            guard let metadata = assetsByID[filter.coefficientAssetID] else {
                return .init(
                    filterID: filter.id,
                    calibrationAssetID: filter.coefficientAssetID,
                    fileName: "—",
                    validatedAsset: nil,
                    errorMessage: L("找不到 coefficient asset metadata。", "Coefficient asset metadata not found.")
                )
            }
            guard metadata.kind == .firCoefficients else {
                return .init(
                    filterID: filter.id,
                    calibrationAssetID: metadata.id,
                    fileName: metadata.storedFilename,
                    validatedAsset: nil,
                    errorMessage: L("Asset kind 不是 FIR coefficients。", "Asset kind is not FIR coefficients.")
                )
            }
            do {
                let url = try safeAssetURL(
                    storedFilename: metadata.storedFilename,
                    assetsDirectoryURL: assetsDirectoryURL
                )
                let asset = try FIRCoefficientAssetCodec.load(
                    from: url,
                    expectedChecksum: filter.coefficientChecksum,
                    expectedSampleRate: filter.sampleRate,
                    expectedTapCount: filter.tapCount
                )
                return .init(
                    filterID: filter.id,
                    calibrationAssetID: metadata.id,
                    fileName: metadata.storedFilename,
                    validatedAsset: .init(
                        calibrationAssetID: metadata.id,
                        filterID: filter.id,
                        fileURL: url,
                        asset: asset
                    ),
                    errorMessage: nil
                )
            } catch {
                return .init(
                    filterID: filter.id,
                    calibrationAssetID: metadata.id,
                    fileName: metadata.storedFilename,
                    validatedAsset: nil,
                    errorMessage: error.localizedDescription
                )
            }
        }
    }

    private static func safeAssetURL(
        storedFilename: String,
        assetsDirectoryURL: URL
    ) throws -> URL {
        guard !storedFilename.isEmpty,
              storedFilename == URL(fileURLWithPath: storedFilename).lastPathComponent else {
            throw FIRCoefficientAssetError.unsafeStoredFilename
        }
        let root = assetsDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = root.appendingPathComponent(storedFilename)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent() == root else {
            throw FIRCoefficientAssetError.unsafeStoredFilename
        }
        return candidate
    }
}
