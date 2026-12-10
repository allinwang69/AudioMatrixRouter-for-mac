import AudioMatrixCore
import AppKit
import CryptoKit
import Foundation

final class PreparedRouterBackup: @unchecked Sendable {
    let extractedRootURL: URL
    let configuration: RouterConfiguration
    let workspace: CalibrationWorkspace
    let preferences: [String: Any]
    let createdAt: Date

    init(
        extractedRootURL: URL,
        configuration: RouterConfiguration,
        workspace: CalibrationWorkspace,
        preferences: [String: Any],
        createdAt: Date
    ) {
        self.extractedRootURL = extractedRootURL
        self.configuration = configuration
        self.workspace = workspace
        self.preferences = preferences
        self.createdAt = createdAt
    }

    var assetCount: Int {
        Set(workspace.profiles.flatMap(\.assets).map(\.storedFilename)).count
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: extractedRootURL.deletingLastPathComponent())
    }

    deinit { cleanUp() }
}

enum RouterBackupError: LocalizedError {
    case invalidArchive(String)
    case unsupportedVersion(Int)
    case missingAsset(String)
    case routerMustBeStopped
    case calibrationMustBeIdle

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let reason): return L("備份檔無法驗證：\(reason)", "Backup archive could not be verified: \(reason)")
        case .unsupportedVersion(let version): return L("不支援的備份格式版本：\(version)", "Unsupported backup format version: \(version)")
        case .missingAsset(let filename): return L("備份缺少校準資產：\(filename)", "Backup is missing calibration asset: \(filename)")
        case .routerMustBeStopped: return L("還原前請先停止 Router。為避免中斷播放，還原不會自動停止音訊。", "Stop the Router before restoring. To avoid interrupting playback, restore does not stop audio automatically.")
        case .calibrationMustBeIdle: return L("校準工作仍在進行；請先停止或等待完成，再還原備份。", "Calibration is still in progress; stop it or wait for completion before restoring a backup.")
        }
    }
}

enum RouterBackupManager {
    private static let archiveRootName = "AudioMatrixRouterBackup"
    private static let manifestFilename = "manifest.json"
    private static let maximumArchiveBytes: Int64 = 8 * 1_024 * 1_024 * 1_024
    private static let maximumExpandedBytes: Int64 = 8 * 1_024 * 1_024 * 1_024
    private static let maximumFileCount = 10_000

    /// Only app-owned preferences are exported. System preferences, credentials,
    /// LAN secrets, and unrelated apps' defaults are deliberately excluded.
    static let preferenceKeys: [String] = [
        MatrixRoutingProfileLibrary.preferencesKey, MatrixRoutingProfileLibrary.selectionKey,
        "audioMatrixSelectedMainPage", "interfaceTextSizeLevel", "calibrationSelectedSection",
        "matrixZoom", "matrixMeterDisplayGainDB", "matrixHiddenInputChannels",
        "matrixHiddenOutputChannels", "audioFlowMasterAttenuationDB", "audioFlowTextScale",
        "audioFlowNightAttenuationDB", "audioFlowLowFrequencySafetyAttenuationDB",
        "audioFlowLowFrequencySafetyEnabled", "dolbyLFEPlaybackAlignmentEnabled",
        "dolbyLFEHeadroomMode", "dolbyLFEHeadroomPolicyVersion",
        "loudnessPreviewReferencePhon", "loudnessPreviewBassMaximumDB",
        "loudnessPreviewTrebleMaximumDB", "drcAutoEqualLoudnessEnabled",
        "loudnessRuntimeEnabled", "loudnessRuntimeBackend", "loudnessRuntimeLFEMode",
        "loudnessRuntimeMaximumLowFrequencyDB", "bassManagementEnabled",
        "bassManagementCrossoverHz", "bassManagementMainOrder", "bassManagementSubOrder", "bassManagementPlaybackSettings",
        "bassManagementRedirectMainBass", "bassManagementRouteLFE", "bassManagementSubGainDB",
        "bassManagementLFEGainDB", "bassManagementSubDelayMS",
        "bassManagementSubPolarityInverted", "drcLabShowUnassignedSpeakers",
        "synchronousDRCExitLayout", "firPlaybackABMode", "firPlaybackBChoice",
        "drcAutoBoostCeilingDB", "multiPositionCaptureStartDelaySeconds",
        "multiPositionCaptureSweepLevelDBFS", "levelCalibrationStartDelaySeconds",
        "levelCalibrationSignalDBFS", "sweepCalibrationStartDelaySeconds",
        "sweepCalibrationSignalDBFS", "sweepCalibrationDurationSeconds",
        "lowFrequencyCalibrationStartDelaySeconds", "lowFrequencyCalibrationLevelDBFS",
        "lowFrequencyCalibrationSweepDBFS", "commonTimingMaximumAttemptsPerChannel"
    ]

    private struct Manifest: Codable {
        var formatVersion: Int
        var createdAt: Date
        var applicationVersion: String
        var applicationBuild: String
        var files: [ManifestFile]
    }

    private struct ManifestFile: Codable {
        var path: String
        var byteCount: Int64
        var sha256: String
    }

    static func export(to destinationURL: URL) throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory
            .appendingPathComponent("AudioMatrixRouterBackup-\(UUID().uuidString)", isDirectory: true)
        let packageURL = temporaryRoot.appendingPathComponent(archiveRootName, isDirectory: true)
        let stagingArchiveURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".amr-backup-\(UUID().uuidString).tmp")
        defer {
            try? fileManager.removeItem(at: temporaryRoot)
            try? fileManager.removeItem(at: stagingArchiveURL)
        }

        let configurationStore = ConfigurationStore()
        let calibrationStore = CalibrationConfigurationStore()
        let routerData = try Data(contentsOf: configurationStore.fileURL)
        let calibrationData = try Data(contentsOf: calibrationStore.fileURL)
        let configuration = try JSONDecoder().decode(RouterConfiguration.self, from: routerData)
        let workspace = try CalibrationConfigurationStore.decoder.decode(
            CalibrationWorkspace.self,
            from: calibrationData
        )

        try fileManager.createDirectory(
            at: packageURL.appendingPathComponent("CalibrationAssets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try routerData.write(to: packageURL.appendingPathComponent("router.json"), options: .atomic)
        try calibrationData.write(to: packageURL.appendingPathComponent("calibration.json"), options: .atomic)
        let preferences = capturePreferences()
        let preferenceData = try PropertyListSerialization.data(
            fromPropertyList: preferences,
            format: .xml,
            options: 0
        )
        try preferenceData.write(
            to: packageURL.appendingPathComponent("preferences.plist"),
            options: .atomic
        )

        let assets = uniqueAssets(in: workspace)
        for asset in assets.values {
            try validateStoredFilename(asset.storedFilename)
            let sourceURL = calibrationStore.assetsDirectoryURL
                .appendingPathComponent(asset.storedFilename, isDirectory: false)
            guard try isRegularFile(sourceURL) else {
                throw RouterBackupError.missingAsset(asset.storedFilename)
            }
            let destination = packageURL.appendingPathComponent("CalibrationAssets", isDirectory: true)
                .appendingPathComponent(asset.storedFilename, isDirectory: false)
            try fileManager.copyItem(at: sourceURL, to: destination)
        }

        var manifest = Manifest(
            formatVersion: 1,
            createdAt: Date(),
            applicationVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            applicationBuild: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            files: []
        )
        let payloadURLs = try regularFiles(in: packageURL)
        manifest.files = try payloadURLs.map { fileURL in
            let relativePath = String(fileURL.path.dropFirst(packageURL.path.count + 1))
            let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
            return ManifestFile(
                path: relativePath,
                byteCount: Int64(values.fileSize ?? 0),
                sha256: try checksum(of: fileURL)
            )
        }.sorted { $0.path < $1.path }
        try jsonEncoder().encode(manifest).write(
            to: packageURL.appendingPathComponent(manifestFilename),
            options: .atomic
        )

        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/zip") else {
            throw RouterBackupError.invalidArchive(L("找不到 macOS 內建 ZIP 工具。", "Built-in macOS ZIP tool not found."))
        }
        _ = try runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-X", "-q", "-r", stagingArchiveURL.path, archiveRootName],
            currentDirectory: temporaryRoot
        )
        try replaceOrMove(stagingArchiveURL, to: destinationURL)
        _ = configuration // Decoding above also verifies the router JSON before export.
    }

    static func prepareRestore(from archiveURL: URL) throws -> PreparedRouterBackup {
        let fileManager = FileManager.default
        guard try isRegularFile(archiveURL) else {
            throw RouterBackupError.invalidArchive(L("選取的項目不是一般備份檔。", "The selected item is not a regular backup file."))
        }
        let archiveSize = Int64(try archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard archiveSize > 0, archiveSize <= maximumArchiveBytes else {
            throw RouterBackupError.invalidArchive(L("備份檔大小超出允許範圍。", "Backup file size is outside the allowed limit."))
        }

        let temporaryRoot = fileManager.temporaryDirectory
            .appendingPathComponent("AudioMatrixRouterRestore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        do {
            let listing = try runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: ["-Z1", archiveURL.path]
            )
            try validateArchiveListing(listing)
            let detailedListing = try runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/zipinfo"),
                arguments: ["-l", archiveURL.path]
            )
            try validateArchiveEntryTypes(detailedListing)
            _ = try runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: ["-qq", archiveURL.path, "-d", temporaryRoot.path]
            )

            let extractedRoot = temporaryRoot.appendingPathComponent(archiveRootName, isDirectory: true)
            guard try isDirectory(extractedRoot) else {
                throw RouterBackupError.invalidArchive(L("備份資料夾結構不正確。", "Backup folder structure is invalid."))
            }
            let manifestURL = extractedRoot.appendingPathComponent(manifestFilename)
            let manifestData = try boundedData(at: manifestURL, maximumBytes: 1_000_000)
            let manifest = try jsonDecoder().decode(Manifest.self, from: manifestData)
            guard manifest.formatVersion == 1 else {
                throw RouterBackupError.unsupportedVersion(manifest.formatVersion)
            }
            guard manifest.files.count <= maximumFileCount else {
                throw RouterBackupError.invalidArchive(L("備份內檔案數量過多。", "Backup contains too many files."))
            }

            let actualFiles = try regularFiles(in: extractedRoot)
            var actualPaths = Set(actualFiles.map {
                String($0.path.dropFirst(extractedRoot.path.count + 1))
            })
            actualPaths.remove(manifestFilename)
            let manifestPaths = manifest.files.map(\.path)
            guard Set(manifestPaths).count == manifestPaths.count,
                  Set(manifestPaths) == actualPaths else {
                throw RouterBackupError.invalidArchive(L("備份清單與實際檔案不一致。", "Backup manifest does not match actual files."))
            }

            var expandedBytes: Int64 = 0
            for record in manifest.files {
                try validatePayloadPath(record.path)
                let fileURL = extractedRoot.appendingPathComponent(record.path)
                let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
                let byteCount = Int64(values.fileSize ?? -1)
                guard byteCount >= 0, byteCount == record.byteCount else {
                    throw RouterBackupError.invalidArchive(L("檔案大小驗證失敗：\(record.path)", "File size verification failed: \(record.path)"))
                }
                guard byteCount <= maximumExpandedBytes - expandedBytes else {
                    throw RouterBackupError.invalidArchive(L("解壓後的備份超過允許容量。", "Extracted backup exceeds the allowed size limit."))
                }
                expandedBytes += byteCount
                guard try checksum(of: fileURL) == record.sha256 else {
                    throw RouterBackupError.invalidArchive(L("檔案校驗失敗：\(record.path)", "File checksum verification failed: \(record.path)"))
                }
            }

            let routerData = try boundedData(
                at: extractedRoot.appendingPathComponent("router.json"),
                maximumBytes: 64 * 1_024 * 1_024
            )
            var configuration = try JSONDecoder().decode(RouterConfiguration.self, from: routerData)
            configuration.normalize()
            let calibrationData = try boundedData(
                at: extractedRoot.appendingPathComponent("calibration.json"),
                maximumBytes: 128 * 1_024 * 1_024
            )
            var workspace = try CalibrationConfigurationStore.decoder.decode(
                CalibrationWorkspace.self,
                from: calibrationData
            )
            workspace.normalize()
            let preferences = try decodePreferences(
                at: extractedRoot.appendingPathComponent("preferences.plist")
            )
            try validateWorkspaceAssets(workspace, extractedRoot: extractedRoot, manifest: manifest)

            return PreparedRouterBackup(
                extractedRootURL: extractedRoot,
                configuration: configuration,
                workspace: workspace,
                preferences: preferences,
                createdAt: manifest.createdAt
            )
        } catch {
            try? fileManager.removeItem(at: temporaryRoot)
            throw error
        }
    }

    @MainActor
    static func restore(
        _ backup: PreparedRouterBackup,
        router: RouterStore,
        calibration: CalibrationWorkspaceStore,
        drcWorkspace: DRCWorkspaceSession
    ) throws {
        defer { backup.cleanUp() }
        guard !router.topologyLocked, !router.calibrationAudioActive else {
            throw RouterBackupError.routerMustBeStopped
        }
        guard !calibration.isBackupRestoreBlocked else {
            throw RouterBackupError.calibrationMustBeIdle
        }

        try router.saveNow()
        try calibration.saveNow()
        let configurationStore = ConfigurationStore()
        let calibrationStore = CalibrationConfigurationStore()
        let previousRouterData = try Data(contentsOf: configurationStore.fileURL)
        let previousCalibrationData = try Data(contentsOf: calibrationStore.fileURL)
        let previousPreferences = capturePreferences()
        let previousConfiguration = router.configuration
        let previousWorkspace = calibration.workspace

        var restoredWorkspace = backup.workspace
        let stagedFiles = try stageAssets(
            from: backup,
            workspace: &restoredWorkspace,
            destinationDirectory: calibrationStore.assetsDirectoryURL
        )
        defer { try? FileManager.default.removeItem(at: stagedFiles.stagingDirectory) }

        do {
            try commitAssets(stagedFiles, into: calibrationStore.assetsDirectoryURL)
            try configurationStore.save(backup.configuration)
            try calibrationStore.save(restoredWorkspace)
            replacePreferences(with: backup.preferences)
            try router.installRestoredConfiguration(backup.configuration)
            calibration.installRestoredWorkspace(restoredWorkspace)
            router.applyRestoredPersistentPreferences()
            router.applyCalibrationProfile(calibration.activeProfile)
            drcWorkspace.resetForProfileChange()
        } catch {
            replacePreferences(with: previousPreferences)
            calibration.installRestoredWorkspace(previousWorkspace)
            var rollbackErrors: [String] = []
            do {
                try router.installRestoredConfiguration(previousConfiguration)
            } catch {
                rollbackErrors.append(L("記憶體中的 Router 設定：\(error.localizedDescription)", "In-memory Router settings: \(error.localizedDescription)"))
            }
            router.applyRestoredPersistentPreferences()
            router.applyCalibrationProfile(calibration.activeProfile)
            do {
                try restoreFile(previousRouterData, at: configurationStore.fileURL)
                try restoreFile(previousCalibrationData, at: calibrationStore.fileURL)
            } catch {
                rollbackErrors.append(L("磁碟上的設定：\(error.localizedDescription)", "On-disk settings: \(error.localizedDescription)"))
            }
            if !rollbackErrors.isEmpty {
                let separator = L("；", "; ")
                throw RouterBackupError.invalidArchive(
                    L(
                        "還原失敗；回復原狀時另有錯誤（\(rollbackErrors.joined(separator: separator))）。Router 保持停止。",
                        "Restore failed; additional errors occurred during rollback (\(rollbackErrors.joined(separator: separator))). The Router remains stopped."
                    )
                )
            }
            throw error
        }
    }

    private struct StagedAssets {
        var stagingDirectory: URL
        var filenamesToInstall: [String]
    }

    private static func stageAssets(
        from backup: PreparedRouterBackup,
        workspace: inout CalibrationWorkspace,
        destinationDirectory: URL
    ) throws -> StagedAssets {
        let fileManager = FileManager.default
        let stagingDirectory = destinationDirectory.deletingLastPathComponent()
            .appendingPathComponent(".amr-restore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        do {
            var renames: [String: String] = [:]
            var filenamesToInstall: [String] = []
            let unique = uniqueAssets(in: workspace)
            for asset in unique.values.sorted(by: { $0.storedFilename < $1.storedFilename }) {
                try validateStoredFilename(asset.storedFilename)
                let sourceURL = backup.extractedRootURL.appendingPathComponent("CalibrationAssets", isDirectory: true)
                    .appendingPathComponent(asset.storedFilename, isDirectory: false)
                let destinationURL = destinationDirectory.appendingPathComponent(asset.storedFilename, isDirectory: false)
                guard try isRegularFile(sourceURL) else {
                    throw RouterBackupError.missingAsset(asset.storedFilename)
                }

                if fileManager.fileExists(atPath: destinationURL.path) {
                    guard try isRegularFile(destinationURL) else {
                        throw RouterBackupError.invalidArchive(L("現有校準資產不是一般檔案：\(asset.storedFilename)", "Existing calibration asset is not a regular file: \(asset.storedFilename)"))
                    }
                    if try checksum(of: sourceURL) == checksum(of: destinationURL) {
                        continue
                    }
                    let ext = URL(fileURLWithPath: asset.storedFilename).pathExtension
                    let suffix = ext.isEmpty ? "data" : ext
                    var uniqueName = "\(UUID().uuidString).\(suffix)"
                    while fileManager.fileExists(atPath: destinationDirectory.appendingPathComponent(uniqueName).path) {
                        uniqueName = "\(UUID().uuidString).\(suffix)"
                    }
                    renames[asset.storedFilename] = uniqueName
                    try fileManager.copyItem(
                        at: sourceURL,
                        to: stagingDirectory.appendingPathComponent(uniqueName)
                    )
                    filenamesToInstall.append(uniqueName)
                } else {
                    try fileManager.copyItem(
                        at: sourceURL,
                        to: stagingDirectory.appendingPathComponent(asset.storedFilename)
                    )
                    filenamesToInstall.append(asset.storedFilename)
                }
            }

            if !renames.isEmpty {
                for profileIndex in workspace.profiles.indices {
                    for assetIndex in workspace.profiles[profileIndex].assets.indices {
                        let oldName = workspace.profiles[profileIndex].assets[assetIndex].storedFilename
                        if let newName = renames[oldName] {
                            workspace.profiles[profileIndex].assets[assetIndex].storedFilename = newName
                        }
                    }
                }
            }
            return StagedAssets(stagingDirectory: stagingDirectory, filenamesToInstall: filenamesToInstall)
        } catch {
            try? fileManager.removeItem(at: stagingDirectory)
            throw error
        }
    }

    private static func commitAssets(_ staged: StagedAssets, into destinationDirectory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        for filename in staged.filenamesToInstall {
            let source = staged.stagingDirectory.appendingPathComponent(filename)
            let destination = destinationDirectory.appendingPathComponent(filename)
            guard !fileManager.fileExists(atPath: destination.path) else {
                throw RouterBackupError.invalidArchive(L("校準資產匯入時發生檔名衝突：\(filename)", "Filename conflict while importing calibration asset: \(filename)"))
            }
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    private static func capturePreferences() -> [String: Any] {
        let defaults = UserDefaults.standard
        var values: [String: Any] = [:]
        for key in preferenceKeys {
            if let value = defaults.object(forKey: key) { values[key] = value }
        }
        // New backups explicitly represent an empty library; absence is reserved
        // for legacy backups, which must not erase profiles created afterwards.
        if values[MatrixRoutingProfileLibrary.preferencesKey] == nil {
            values[MatrixRoutingProfileLibrary.preferencesKey] = try? MatrixRoutingProfileLibrary().encoded()
        }
        return values
    }

    private static func replacePreferences(with values: [String: Any]) {
        let defaults = UserDefaults.standard
        let legacy = values[MatrixRoutingProfileLibrary.preferencesKey] == nil
        for key in preferenceKeys {
            if legacy && [MatrixRoutingProfileLibrary.preferencesKey, MatrixRoutingProfileLibrary.selectionKey].contains(key) { continue }
            defaults.removeObject(forKey: key)
        }
        for (key, value) in values where preferenceKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
    }

    private static func decodePreferences(at url: URL) throws -> [String: Any] {
        let data = try boundedData(at: url, maximumBytes: 32 * 1_024 * 1_024)
        let propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let values = propertyList as? [String: Any],
              Set(values.keys).isSubset(of: Set(preferenceKeys)),
              PropertyListSerialization.propertyList(values, isValidFor: .xml) else {
            throw RouterBackupError.invalidArchive(L("App 偏好設定格式或項目不合法。", "App preferences format or entries are invalid."))
        }
        if let object = values[MatrixRoutingProfileLibrary.preferencesKey] {
            guard let libraryData = object as? Data else { throw RouterBackupError.invalidArchive(L("Matrix Profile 清單格式不合法。", "Matrix Profile library format is invalid.")) }
            _ = try MatrixRoutingProfileLibrary.decode(libraryData)
        }
        if let object = values[MatrixRoutingProfileLibrary.selectionKey] {
            guard let id = object as? String, UUID(uuidString: id) != nil else { throw RouterBackupError.invalidArchive(L("Matrix Profile 選取值不合法。", "Matrix Profile selection value is invalid.")) }
        }
        return values
    }

    private static func uniqueAssets(in workspace: CalibrationWorkspace) -> [String: CalibrationAsset] {
        var result: [String: CalibrationAsset] = [:]
        for asset in workspace.profiles.flatMap(\.assets) {
            result[asset.storedFilename] = asset
        }
        return result
    }

    private static func validateWorkspaceAssets(
        _ workspace: CalibrationWorkspace,
        extractedRoot: URL,
        manifest: Manifest
    ) throws {
        let expectedAssets = Set(uniqueAssets(in: workspace).keys.map { "CalibrationAssets/\($0)" })
        let listedAssets = Set(manifest.files.map(\.path).filter { $0.hasPrefix("CalibrationAssets/") })
        guard expectedAssets == listedAssets else {
            throw RouterBackupError.invalidArchive(L("校準資產清單與校準資料引用不一致。", "Calibration asset list does not match calibration data references."))
        }
        for filename in uniqueAssets(in: workspace).keys {
            try validateStoredFilename(filename)
            let url = extractedRoot.appendingPathComponent("CalibrationAssets", isDirectory: true)
                .appendingPathComponent(filename, isDirectory: false)
            guard try isRegularFile(url) else { throw RouterBackupError.missingAsset(filename) }
        }
        let requiredFiles: Set<String> = ["router.json", "calibration.json", "preferences.plist"]
        let listedRequired = Set(manifest.files.map(\.path).filter { requiredFiles.contains($0) })
        guard listedRequired == requiredFiles else {
            throw RouterBackupError.invalidArchive(L("備份缺少必要的設定檔。", "Backup is missing required configuration files."))
        }
    }

    private static func validateArchiveListing(_ listing: String) throws {
        let entries = listing.split(whereSeparator: \.isNewline).map(String.init)
        guard !entries.isEmpty, entries.count <= maximumFileCount + 2 else {
            throw RouterBackupError.invalidArchive(L("備份內檔案數量不合理。", "Backup contains an invalid number of files."))
        }
        var seen = Set<String>()
        for entry in entries {
            guard !entry.hasPrefix("/"), !entry.contains("\\"), !entry.contains(":") else {
                throw RouterBackupError.invalidArchive(L("備份含有不安全的檔案路徑。", "Backup contains an unsafe file path."))
            }
            let components = entry.split(separator: "/").map(String.init)
            guard !components.isEmpty,
                  components.first == archiveRootName,
                  !components.contains("."), !components.contains(".."),
                  seen.insert(entry).inserted else {
                throw RouterBackupError.invalidArchive(L("備份含有不安全或重複的檔案路徑。", "Backup contains an unsafe or duplicate file path."))
            }
            if components.count == 1 || (components.count == 2 && components[1] == "CalibrationAssets") {
                continue
            }
            if components.count == 2,
               ["manifest.json", "router.json", "calibration.json", "preferences.plist"].contains(components[1]) {
                continue
            }
            guard components.count == 3, components[1] == "CalibrationAssets" else {
                throw RouterBackupError.invalidArchive(L("備份含有未支援的檔案結構。", "Backup contains an unsupported file structure."))
            }
            try validateStoredFilename(components[2])
        }
    }

    private static func validateArchiveEntryTypes(_ listing: String) throws {
        var expandedBytes: Int64 = 0
        for line in listing.split(whereSeparator: \.isNewline).map(String.init) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard let mode = columns.first, mode.count == 10 else { continue }
            guard mode.first == "-" || mode.first == "d" else {
                throw RouterBackupError.invalidArchive(L("備份不接受 symbolic link 或特殊檔案。", "Backups do not allow symbolic links or special files."))
            }
            if mode.first == "-" {
                guard columns.count > 3, let byteCount = Int64(columns[3]), byteCount >= 0,
                      byteCount <= maximumExpandedBytes - expandedBytes else {
                    throw RouterBackupError.invalidArchive(L("備份解壓後容量不合理或超過上限。", "Extracted backup size is invalid or exceeds the limit."))
                }
                expandedBytes += byteCount
            }
        }
    }

    private static func validatePayloadPath(_ path: String) throws {
        let components = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
              !components.contains("."), !components.contains("..") else {
            throw RouterBackupError.invalidArchive(L("備份清單含有不安全路徑。", "Backup manifest contains an unsafe path."))
        }
        if components.count == 1,
           ["router.json", "calibration.json", "preferences.plist"].contains(components[0]) {
            return
        }
        guard components.count == 2, components[0] == "CalibrationAssets" else {
            throw RouterBackupError.invalidArchive(L("備份清單含有未支援的路徑。", "Backup manifest contains an unsupported path."))
        }
        try validateStoredFilename(components[1])
    }

    private static func validateStoredFilename(_ filename: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard !filename.isEmpty, filename.count <= 160,
              filename == URL(fileURLWithPath: filename).lastPathComponent,
              filename.unicodeScalars.allSatisfy(allowed.contains),
              filename != ".", filename != ".." else {
            throw RouterBackupError.invalidArchive(L("校準資產檔名不安全。", "Calibration asset filename is unsafe."))
        }
    }

    private static func regularFiles(in directoryURL: URL) throws -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        var result: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else {
                throw RouterBackupError.invalidArchive(L("備份不接受 symbolic link。", "Backups do not allow symbolic links."))
            }
            if values.isRegularFile == true { result.append(url) }
            guard result.count <= maximumFileCount else {
                throw RouterBackupError.invalidArchive(L("備份內檔案數量過多。", "Backup contains too many files."))
            }
        }
        return result
    }

    private static func boundedData(at url: URL, maximumBytes: Int) throws -> Data {
        guard try isRegularFile(url) else {
            throw RouterBackupError.invalidArchive(L("缺少必要檔案：\(url.lastPathComponent)", "Missing required file: \(url.lastPathComponent)"))
        }
        let count = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard count <= maximumBytes else {
            throw RouterBackupError.invalidArchive(L("檔案超出允許大小：\(url.lastPathComponent)", "File exceeds allowed size: \(url.lastPathComponent)"))
        }
        return try Data(contentsOf: url)
    }

    private static func checksum(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isRegularFile(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func isDirectory(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func jsonEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func jsonDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func runProcess(
        executable: URL,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw RouterBackupError.invalidArchive(L("無法啟動系統封存工具：\(error.localizedDescription)", "Unable to launch system archive tool: \(error.localizedDescription)"))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let reason = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw RouterBackupError.invalidArchive(reason.isEmpty ? L("封存檔讀寫失敗。", "Archive read/write failed.") : reason)
        }
        return output
    }

    private static func replaceOrMove(_ source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: source)
        } else {
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    private static func restoreFile(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
}
