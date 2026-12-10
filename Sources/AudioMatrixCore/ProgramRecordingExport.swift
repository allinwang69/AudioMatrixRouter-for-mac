import CryptoKit
import Foundation

public struct ProgramRecordingParameterFrame: Sendable {
    public let elapsedSeconds: Double
    public let hostTime: UInt64
    public let json: Data
    public init(elapsedSeconds: Double, hostTime: UInt64, json: Data) {
        self.elapsedSeconds = elapsedSeconds; self.hostTime = hostTime; self.json = json
    }
}
public struct ProgramRecordingAttachment: Sendable {
    public let relativePath: String
    public let data: Data
    public init(_ relativePath: String, data: Data) { self.relativePath = relativePath; self.data = data }
}
public struct ProgramRecordingFileReceipt: Codable, Sendable {
    public let path: String
    public let byteCount: Int
    public let sha256: String
}
public struct ProgramRecordingManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let plan: ProgramRecordingPlan
    public let diagnostics: ProgramRecordingDiagnostics
    public let stopReason: String
    public let outputTap: String
    public let microphoneTap: String
    public let parameterObservationIntervalSeconds: Double
    public let parameterFrameCount: Int
    public let analysisAvailable: Bool
    public let files: [ProgramRecordingFileReceipt]
    public let notes: [String]
}
public struct ProgramRecordingExportResult: Sendable {
    public let directory: URL
    public let analysis: ProgramRecordingAnalysis?
    public let notes: [String]
}

public enum ProgramRecordingExporter {
    public static func export(snapshot: ProgramRecordingSnapshot, microphone: MicrophoneCalibrationCurve?,
        parameterFrames: [ProgramRecordingParameterFrame], attachments: [ProgramRecordingAttachment],
        banks: [FIRPlaybackDeployment], stopReason: String, directory: URL,
        additionalNotes: [String] = []) throws -> ProgramRecordingExportResult {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: directory.path) else { throw CocoaError(.fileWriteFileExists) }
        let pending = directory.deletingLastPathComponent().appendingPathComponent(".partial-\(directory.lastPathComponent)-\(UUID().uuidString)")
        try manager.createDirectory(at: pending, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        func write(_ data: Data, path: String) throws {
            let target = pending.appendingPathComponent(path).standardizedFileURL
            guard target.path.hasPrefix(pending.standardizedFileURL.path + "/"), !path.contains(".."), !path.hasPrefix("/") else {
                throw ProgramRecordingError(L("錄音附件路徑無效。", "Invalid recording attachment path."))
            }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        }
        try Float32WAVWriter.writePlanar(snapshot.outputSamples, sampleRate: snapshot.plan.outputSampleRate,
            to: pending.appendingPathComponent("amr-output.wav"))
        try Float32WAVWriter.writePlanar([snapshot.microphoneSamples], sampleRate: snapshot.plan.microphoneSampleRate,
            to: pending.appendingPathComponent("microphone.wav"))
        for item in attachments { try write(item.data, path: item.relativePath) }
        struct ParameterIndex: Codable { let elapsedSeconds: Double; let hostTime: UInt64; let path: String }
        var index: [ParameterIndex] = []
        for (number, frame) in parameterFrames.enumerated() {
            let path = String(format: "parameters/%04d.json", number)
            try write(frame.json, path: path)
            index.append(.init(elapsedSeconds: frame.elapsedSeconds, hostTime: frame.hostTime, path: path))
        }
        try write(try encoder.encode(index), path: "parameter-timeline.json")
        func marksCSV(_ marks: [ProgramRecordingTimeMark]) -> Data {
            var text = "frame_index,host_ticks,sample_time,frame_count,timestamp_flags\n"
            for m in marks { text += "\(m.frameIndex),\(m.hostTime),\(m.sampleTime),\(m.frameCount),\(m.timestampFlags)\n" }
            return Data(text.utf8)
        }
        try write(marksCSV(snapshot.outputTimeMarks), path: "timing-output.csv")
        try write(marksCSV(snapshot.microphoneTimeMarks), path: "timing-microphone.csv")
        struct Lane: Codable {
            let logicalOutput: Int; let filterID: String?; let speaker: String; let role: String
            let mode: String; let preTrimDB: Double; let dryReferenceDB: Double; let coefficientFile: String
        }
        struct Bank: Codable {
            let id: UUID; let sampleRate: Double; let requestedBufferFrames: Int; let qualifiedCallbackFrames: Int
            let partitionSize: Int; let headroomGain: Float; let evidenceID: UUID; let evidenceChecksum: String
            let outputDeviceUIDs: [String]; let lanes: [Lane]
        }
        for bank in banks {
            let prefix = "fir/\(bank.id.uuidString)"
            try manager.createDirectory(at: pending.appendingPathComponent(prefix), withIntermediateDirectories: true)
            var lanes: [Lane] = []
            for lane in bank.lanes {
                let path = "\(prefix)/output-\(lane.logicalOutputIndex + 1).amfir"
                _ = try FIRCoefficientAssetCodec.write(coefficients: lane.coefficients, sampleRate: bank.sampleRate,
                    to: pending.appendingPathComponent(path))
                lanes.append(.init(logicalOutput: lane.logicalOutputIndex, filterID: lane.lane.filterID?.rawValue,
                    speaker: lane.lane.speakerName, role: lane.lane.role.rawValue, mode: lane.lane.mode.rawValue,
                    preTrimDB: lane.lane.headroomTrimDB, dryReferenceDB: lane.dryReferenceGainDB, coefficientFile: path))
            }
            let metadata = Bank(id: bank.id, sampleRate: bank.sampleRate, requestedBufferFrames: bank.bufferFrames,
                qualifiedCallbackFrames: bank.qualifiedCallbackFrames, partitionSize: bank.partitionSize,
                headroomGain: bank.headroomGain, evidenceID: bank.evidenceID, evidenceChecksum: bank.evidenceChecksum,
                outputDeviceUIDs: bank.outputDeviceUIDs, lanes: lanes)
            try write(try encoder.encode(metadata), path: "\(prefix)/bank.json")
        }
        var notes = additionalNotes
        let analysis: ProgramRecordingAnalysis?
        do {
            let result = try ProgramRecordingAnalyzer.analyze(snapshot, microphone: microphone)
            try write(try encoder.encode(result), path: "analysis.json")
            var csv = "track_id,kind,logical_output_zero_based,frequency_hz,band_rms_dbfs,normalized_db\n"
            for track in result.tracks {
                for band in track.bands {
                    csv += "\(track.id),\(track.kind),\(track.logicalOutput.map(String.init) ?? ""),\(band.frequencyHz),\(band.rmsDBFS.map(String.init(describing:)) ?? ""),\(band.normalizedDB.map(String.init(describing:)) ?? "")\n"
                }
            }
            try write(Data(csv.utf8), path: "spectrum.csv")
            analysis = result
        } catch {
            analysis = nil
            notes.append(L("基本分析失敗，原始 WAV 與參數仍保留：\(error.localizedDescription)", "Basic analysis failed; raw WAV files and parameters were still preserved: \(error.localizedDescription)"))
            try write(try encoder.encode(["error": error.localizedDescription]), path: "analysis-error.json")
        }
        let readme = L("""
        # AMR 輸出與量測麥克風同步錄音

        這是被動錄音，沒有產生測試音，也沒有更改 Matrix、Bass、FIR、Loudness 或音量。

        - amr-output.wav：Float32 多聲道，順序對應 manifest.plan.outputs（索引由 0 起）。
        - microphone.wav：選定麥克風聲道的原生取樣率 Float32 單聲道。
        - timing-*.csv：每個 callback 的 frame、裝置 host tick、sample time、時戳旗標。
        - analysis.json / spectrum.csv：Hann / Welch 三分之一倍頻程 RMS；正規化參考 50–1000 Hz。
        - parameter-timeline.json 與 parameters/：每次觀察到設定改變的快照；最長約 0.5 秒觀察間隔，並非 DSP sample 精確事件時間。
        - control-commands.json：控制執行緒發出 Matrix gain／Final gain／Wet／Loudness 指令的 host tick；不是音訊 sample 精確生效時間。其他設定由快照保存。
        - fir/：錄音期間觀察到的 active/staged/candidate/rollback bank 的實際 Float32 係數與各 lane trim；實際作用狀態見參數快照。
        - loudness/：已成功提交的 Loudness FIR／SOS 實際係數、backend、generation 與設計參數；作用狀態見時間軸。
        - workspace-start/end.json：完整校準設定與來源索引；歷史 Raw 檔案不會一併複製。
        - hardware-start/end.json：裝置速率／音量、callback 與丟幀計數；manifest.notes 記錄缺漏或 App Direct 限制。

        給後續分析者：先讀 manifest.json、analysis.json、parameter-timeline.json，再核對原始音訊、FIR 與校準檔。JSON 使用 nil/null 表示無法估計，不能當作 0 dB。
        數位輸出與麥克風 dBFS 不是同一增益基準。形狀正規化不代表絕對 SPL、傳遞函數或校準通過。
        麥克風同時包含所有正在播放的喇叭與房間，不能將它當作所選單一輸出的獨立頻響。兩個裝置可有獨立時鐘；共同 host 時段與漂移估計不等於聲學相位對齊。
        檢查資料缺失、clipping、設定變更及 timing 警告後，才比較頻帶；本功能不自動產生 acoustic PASS，也不自動套用 EQ。
        """, """
        # AMR Output and Measurement Microphone Program Recording

        This is a passive recording. No test signal was generated, and Matrix, Bass, FIR, Loudness, and volume settings were not modified.

        - amr-output.wav: Multichannel Float32 audio ordered by manifest.plan.outputs (0-based indices).
        - microphone.wav: Mono Float32 audio at the native sample rate of the selected microphone channel.
        - timing-*.csv: Per-callback frame counts, device host ticks, sample times, and timestamp flags.
        - analysis.json / spectrum.csv: Hann / Welch 1/3-octave RMS spectra normalized to 50–1000 Hz.
        - parameter-timeline.json and parameters/: Snapshots recorded whenever configuration changes are observed (up to ~0.5 s polling interval; not sample-accurate DSP timestamps).
        - control-commands.json: Host ticks when the control thread issued Matrix gain / Final gain / Wet / Loudness commands (not sample-accurate audio activation times). Other settings are recorded in parameter snapshots.
        - fir/: Actual Float32 coefficients and per-lane trims for active/staged/candidate/rollback banks observed during recording; see parameter snapshots for active state.
        - loudness/: Successfully committed Loudness FIR/SOS coefficients, backend, generation, and design parameters; see timeline for active state.
        - workspace-start/end.json: Full calibration settings and source index; historical Raw Capture files are not copied.
        - hardware-start/end.json: Device sample rates/volumes, callbacks, and dropped-frame counts; manifest.notes records omissions or App Direct limitations.

        For downstream analysis: read manifest.json, analysis.json, and parameter-timeline.json first, then cross-check raw audio, FIR banks, and calibration files. JSON null values indicate unestimable quantities and must not be treated as 0 dB.
        Digital output and microphone dBFS do not share the same gain reference. Shape normalization does not represent absolute SPL, a transfer function, or calibration PASS.
        The microphone captures all active speakers and the room combined and must not be treated as the isolated frequency response of a single output. The two devices may run on independent clocks; a common host window and drift estimate do not imply acoustic phase alignment.
        Verify missing data, clipping, setting changes, and timing warnings before comparing bands; this feature never generates an acoustic PASS or applies EQ automatically.
        """)
        try write(Data(readme.utf8), path: "README.md")
        var receipts: [ProgramRecordingFileReceipt] = []
        if let files = manager.enumerator(at: pending, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in files {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let file = try FileHandle(forReadingFrom: url); var digest = SHA256(); var bytes = 0
                while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { digest.update(data: data); bytes += data.count }
                try file.close()
                let canonicalFile = url.standardizedFileURL.resolvingSymlinksInPath().path
                let canonicalRoot = pending.standardizedFileURL.resolvingSymlinksInPath().path + "/"
                guard canonicalFile.hasPrefix(canonicalRoot) else {
                    throw ProgramRecordingError(L("錄音清單路徑超出資料夾。", "Recording manifest path escapes target folder."))
                }
                receipts.append(.init(path: String(canonicalFile.dropFirst(canonicalRoot.count)), byteCount: bytes,
                    sha256: digest.finalize().map { String(format: "%02x", $0) }.joined()))
            }
        }
        let manifest = ProgramRecordingManifest(schemaVersion: 1, plan: snapshot.plan, diagnostics: snapshot.diagnostics,
            stopReason: stopReason,
            outputTap: "after FIR/ISO/final gain/peak protection; primary AUHAL client buffer where hardwareOutputMask is set, otherwise logical post-trim output before secondary-device SRC; not DAC analog output",
            microphoneTap: "independent input-only AUHAL at native nominal rate; never fed into Matrix",
            parameterObservationIntervalSeconds: 0.5, parameterFrameCount: index.count,
            analysisAvailable: analysis != nil, files: receipts.sorted { $0.path < $1.path }, notes: notes)
        try write(try encoder.encode(manifest), path: "manifest.json")
        try manager.moveItem(at: pending, to: directory)
        return .init(directory: directory, analysis: analysis, notes: notes)
    }
}
