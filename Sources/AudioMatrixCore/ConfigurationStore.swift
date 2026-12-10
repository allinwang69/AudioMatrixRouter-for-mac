import Foundation

public struct ConfigurationStore {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let applicationSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            self.fileURL = applicationSupport
                .appendingPathComponent("AudioMatrixRouter", isDirectory: true)
                .appendingPathComponent("router.json", isDirectory: false)
        }
    }

    public func load() -> RouterConfiguration {
        guard let data = try? Data(contentsOf: fileURL),
              var value = try? JSONDecoder().decode(RouterConfiguration.self, from: data) else {
            return RouterConfiguration()
        }
        value.normalize()
        return value
    }

    public func save(_ configuration: RouterConfiguration) throws {
        var normalized = configuration
        normalized.normalize()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: fileURL, options: .atomic)
    }
}
