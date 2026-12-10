import Foundation

public enum Float32WAVWriter {
    /// Bounded chunks; callers run this after capture, never from IOProc.
    public static func writePlanar(_ channels: [[Float]], sampleRate: Double, to url: URL) throws {
        guard let frameCount = channels.first?.count, (1...32).contains(channels.count),
              channels.allSatisfy({ $0.count == frameCount }), sampleRate.isFinite,
              (8000...384000).contains(sampleRate),
              frameCount <= (Int(UInt32.max) - 36) / (channels.count * 4) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let bytes = frameCount * channels.count * 4, rate = UInt32(sampleRate.rounded())
        var header = Data()
        header.append(contentsOf: Array("RIFF".utf8)); header.appendLittleEndian(UInt32(36 + bytes))
        header.append(contentsOf: Array("WAVEfmt ".utf8)); header.appendLittleEndian(UInt32(16))
        header.appendLittleEndian(UInt16(3)); header.appendLittleEndian(UInt16(channels.count))
        header.appendLittleEndian(rate); header.appendLittleEndian(rate * UInt32(channels.count * 4))
        header.appendLittleEndian(UInt16(channels.count * 4)); header.appendLittleEndian(UInt16(32))
        header.append(contentsOf: Array("data".utf8)); header.appendLittleEndian(UInt32(bytes))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav-writing")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: temp)
        do {
            try file.write(contentsOf: header)
            var chunk = Data(); chunk.reserveCapacity(65536)
            for frame in 0..<frameCount {
                for channel in channels { chunk.appendLittleEndian(channel[frame].bitPattern) }
                if chunk.count >= 65536 { try file.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
            }
            if !chunk.isEmpty { try file.write(contentsOf: chunk) }
            try file.close()
            try FileManager.default.moveItem(at: temp, to: url)
        } catch {
            try? file.close(); try? FileManager.default.removeItem(at: temp); throw error
        }
    }

    public static func writeStereo(
        input: [Float],
        output: [Float],
        sampleRate: Double,
        to url: URL
    ) throws {
        guard input.count == output.count,
              !input.isEmpty,
              sampleRate.isFinite,
              sampleRate >= 8_000,
              sampleRate <= 384_000 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let frameCount = input.count
        guard frameCount <= (Int(UInt32.max) - 36) / 8 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let dataByteCount = frameCount * 2 * MemoryLayout<Float>.size
        let rate = UInt32(sampleRate.rounded())
        var data = Data()
        data.reserveCapacity(44 + dataByteCount)
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
        data.appendLittleEndian(UInt32(36 + dataByteCount))
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // fmt
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(3)) // IEEE Float
        data.appendLittleEndian(UInt16(2))
        data.appendLittleEndian(rate)
        data.appendLittleEndian(rate * 8)
        data.appendLittleEndian(UInt16(8))
        data.appendLittleEndian(UInt16(32))
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
        data.appendLittleEndian(UInt32(dataByteCount))
        for frame in 0..<frameCount {
            data.appendLittleEndian(input[frame].bitPattern)
            data.appendLittleEndian(output[frame].bitPattern)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { bytes in
            append(contentsOf: bytes)
        }
    }
}
