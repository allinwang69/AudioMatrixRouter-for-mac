import AppKit
import AudioMatrixCore
import Foundation

/// Read-only launcher for the offline interactive calibration spectrum explorer HTML.
/// Builds a fresh live JSON snapshot off the main thread from the current workspace,
/// staged FIR deployment, Bass Management settings, and `.amrraw`/`.amfir` assets,
/// injects it into the bundled offline zero-CDN HTML template, writes atomically into
/// Application Support, and opens it in the user's browser without embedding WebKit
/// inside the realtime audio process.
enum CalibrationSpectrumReportLauncher {
    static let bundleResourceName = "CalibrationSpectrumExplorer"
    static let bundleResourceExtension = "html"
    static let exportedFileName = "calibration_spectrum_explorer.html"
    static let dataStartMarker = "/*__AMR_SPECTRUM_DATA_START__*/"
    static let dataEndMarker = "/*__AMR_SPECTRUM_DATA_END__*/"

    enum LaunchError: LocalizedError {
        case missingBundledReport
        case invalidTemplateMarkers
        case failedToOpenBrowser(URL)

        var errorDescription: String? {
            switch self {
            case .missingBundledReport:
                return L("找不到內建的離線頻譜總覽樣板（CalibrationSpectrumExplorer.html）。請重新打包或確認 App 套件完整。",
                         "Bundled offline Spectrum Explorer template (CalibrationSpectrumExplorer.html) is missing. Rebuild or verify the app bundle.")
            case .invalidTemplateMarkers:
                return L("內建頻譜總覽樣板缺少資料注入標記，無法更新即時量測資料。",
                         "Spectrum Explorer template is missing its data injection markers and cannot embed live measurements.")
            case .failedToOpenBrowser(let url):
                return L("無法使用預設瀏覽器開啟頻譜總覽：\(url.path)",
                         "Could not open Spectrum Explorer in the default browser: \(url.path)")
            }
        }
    }

    static var reportsDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("AudioMatrixRouter", isDirectory: true)
            .appendingPathComponent("Reports", isDirectory: true)
    }

    static var exportedReportURL: URL {
        reportsDirectoryURL.appendingPathComponent(exportedFileName, isDirectory: false)
    }

    static func injectJSON(_ json: String, into templateHTML: String) throws -> String {
        guard let startRange = templateHTML.range(of: dataStartMarker),
              let endRange = templateHTML.range(of: dataEndMarker, range: startRange.upperBound..<templateHTML.endIndex) else {
            throw LaunchError.invalidTemplateMarkers
        }
        // Prevent any literal `</script` inside profile names from closing the script block.
        let safeJSON = json.replacingOccurrences(of: "</", with: "<\\/")
        var result = templateHTML
        let replacement = "\nconst DATA = \(safeJSON);\n"
        result.replaceSubrange(startRange.upperBound..<endRange.lowerBound, with: replacement)
        return result
    }

    /// Generates and writes the live spectrum explorer HTML on the caller's thread
    /// (designed to be called from `Task.detached` so main thread & audio stay untouched).
    nonisolated static func generateReport(
        snapshot: CalibrationSpectrumReportBuilder.Snapshot,
        templateURL: URL?,
        destinationURL: URL = exportedReportURL,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let templateURL,
              let templateHTML = try? String(contentsOf: templateURL, encoding: .utf8) else {
            if fileManager.fileExists(atPath: destinationURL.path) {
                return destinationURL
            }
            throw LaunchError.missingBundledReport
        }

        let liveJSON = try CalibrationSpectrumReportBuilder.buildJSON(from: snapshot)
        let renderedHTML = try injectJSON(liveJSON, into: templateHTML)
        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = Data(renderedHTML.utf8)
        try data.write(to: destinationURL, options: .atomic)
        return destinationURL
    }

    static func resolveTemplateURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: bundleResourceName, withExtension: bundleResourceExtension)
    }

    @MainActor
    @discardableResult
    static func openURLInBrowser(_ url: URL) throws -> URL {
        guard NSWorkspace.shared.open(url) else {
            throw LaunchError.failedToOpenBrowser(url)
        }
        return url
    }
}
