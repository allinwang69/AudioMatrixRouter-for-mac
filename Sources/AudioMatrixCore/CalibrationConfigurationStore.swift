import Foundation

public struct CalibrationConfigurationStore {
    public let fileURL: URL
    public let assetsDirectoryURL: URL

    public init(fileURL: URL? = nil, assetsDirectoryURL: URL? = nil) {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let root = applicationSupport.appendingPathComponent("AudioMatrixRouter", isDirectory: true)
        self.fileURL = fileURL ?? root.appendingPathComponent("calibration.json")
        self.assetsDirectoryURL = assetsDirectoryURL
            ?? root.appendingPathComponent("CalibrationAssets", isDirectory: true)
    }

    public func load() -> CalibrationWorkspace {
        guard let data = try? Data(contentsOf: fileURL),
              var workspace = try? Self.decoder.decode(CalibrationWorkspace.self, from: data) else {
            return CalibrationWorkspace()
        }
        workspace.normalize()
        return workspace
    }

    public func save(_ workspace: CalibrationWorkspace) throws {
        var normalized = workspace
        normalized.normalize()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.encoder.encode(normalized).write(to: fileURL, options: .atomic)
    }

    public func copyAsset(
        from sourceURL: URL,
        kind: CalibrationAssetKind,
        endpointID: String?
    ) throws -> CalibrationAsset {
        try FileManager.default.createDirectory(at: assetsDirectoryURL, withIntermediateDirectories: true)
        let assetID = UUID()
        let suffix = sourceURL.pathExtension.isEmpty ? "data" : sourceURL.pathExtension.lowercased()
        let storedFilename = "\(assetID.uuidString).\(suffix)"
        let destination = assetsDirectoryURL.appendingPathComponent(storedFilename)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return CalibrationAsset(
            id: assetID,
            kind: kind,
            displayName: sourceURL.lastPathComponent,
            storedFilename: storedFilename,
            endpointID: endpointID
        )
    }

    public func removeAssetFile(_ asset: CalibrationAsset) throws {
        let url = assetsDirectoryURL.appendingPathComponent(asset.storedFilename)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    public func writeFIRCoefficientAsset(
        coefficients: [Float],
        sampleRate: Double,
        displayName: String,
        endpointID: String?
    ) throws -> (metadata: CalibrationAsset, asset: FIRCoefficientAsset) {
        try FileManager.default.createDirectory(at: assetsDirectoryURL, withIntermediateDirectories: true)
        let assetID = UUID()
        let storedFilename = "\(assetID.uuidString).amfir"
        let destination = assetsDirectoryURL.appendingPathComponent(storedFilename)
        let asset = try FIRCoefficientAssetCodec.write(
            coefficients: coefficients,
            sampleRate: sampleRate,
            to: destination
        )
        return (
            CalibrationAsset(
                id: assetID,
                kind: .firCoefficients,
                displayName: displayName,
                storedFilename: storedFilename,
                endpointID: endpointID,
                notes: "SHA-256 \(asset.checksum)"
            ),
            asset
        )
    }

    public func writeRawMeasurementAssets(
        excitation: [Float],
        capture: [Float],
        impulse: [Float],
        sampleRate: Double,
        impulseSampleRate: Double,
        displayStem: String,
        endpointID: String?
    ) throws -> [CalibrationAsset] {
        let payloads: [(CalibrationAssetKind, String, [Float], Double)] = [
            (.rawSweepExcitation, "excitation", excitation, sampleRate),
            (.rawMicrophoneCapture, "capture", capture, sampleRate),
            (.rawImpulseResponse, "impulse", impulse, impulseSampleRate)
        ]
        return try writeRawAssets(payloads: payloads, displayStem: displayStem, endpointID: endpointID)
    }

    /// Save before analysis, including captures rejected by SNR/pilot gates.
    public func writeCommonTimingInputs(excitation: [Float], capture: [Float], sampleRate: Double,
                                        displayStem: String, endpointID: String) throws -> [CalibrationAsset] {
        try writeRawAssets(payloads: [(.rawSweepExcitation, "excitation", excitation, sampleRate),
                                      (.rawMicrophoneCapture, "capture", capture, sampleRate)],
                           displayStem: displayStem, endpointID: endpointID)
    }

    public func writeCommonTimingImpulse(_ impulse: [Float], sampleRate: Double,
                                         displayStem: String, endpointID: String) throws -> [CalibrationAsset] {
        try writeRawAssets(payloads: [(.rawImpulseResponse, "impulse", impulse, sampleRate)],
                           displayStem: displayStem, endpointID: endpointID)
    }

    private func writeRawAssets(payloads: [(CalibrationAssetKind, String, [Float], Double)],
                                displayStem: String, endpointID: String?) throws -> [CalibrationAsset] {
        try FileManager.default.createDirectory(at: assetsDirectoryURL, withIntermediateDirectories: true)
        var writtenURLs: [URL] = []
        var metadata: [CalibrationAsset] = []
        do {
            for (kind, suffix, samples, assetSampleRate) in payloads {
                let id = UUID()
                let storedFilename = "\(id.uuidString).amrraw"
                let url = assetsDirectoryURL.appendingPathComponent(storedFilename)
                let raw = try RawMeasurementAssetCodec.write(
                    samples: samples,
                    sampleRate: assetSampleRate,
                    kind: kind,
                    to: url
                )
                writtenURLs.append(url)
                metadata.append(.init(
                    id: id,
                    kind: kind,
                    displayName: "\(displayStem)-\(suffix).amrraw",
                    storedFilename: storedFilename,
                    endpointID: endpointID,
                    notes: "Float32 · \(samples.count) samples @ \(Int(assetSampleRate.rounded())) Hz · SHA-256 \(raw.checksum)"
                ))
            }
            return metadata
        } catch {
            for url in writtenURLs { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
