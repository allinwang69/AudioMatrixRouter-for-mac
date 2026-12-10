import Foundation

/// Supported interface and content languages for Audio Matrix Router.
/// Default is Traditional Chinese (`zh-Hant`) to preserve existing user behavior
/// and offline test expectations; US English (`en-US`) can be toggled live at any
/// time without restarting the app or interrupting realtime Core Audio playback.
public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case zhHant = "zh-Hant"
    case enUS = "en-US"

    public static let storageKey = "appLanguage"
    public static let defaultLanguage: AppLanguage = .zhHant

    public var id: String { rawValue }

    /// Native self-identifying name shown in language pickers regardless of active language.
    public var nativeDisplayName: String {
        switch self {
        case .zhHant: return "繁體中文"
        case .enUS: return "English (US)"
        }
    }

    public var shortCode: String {
        switch self {
        case .zhHant: return "繁中"
        case .enUS: return "EN"
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .zhHant: return "zh_TW"
        case .enUS: return "en_US"
        }
    }

    public var locale: Locale {
        Locale(identifier: localeIdentifier)
    }

    public var htmlLang: String { rawValue }
}

public extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("AudioMatrixRouter.appLanguageDidChange")
}

/// Thread-safe localization state shared by `AudioMatrixCore`, `AudioMatrixRouter`,
/// offline report builders, CLI tools, and unit tests. Never accessed from realtime
/// C11 audio callbacks.
public enum AppLocalization {
    private static let lock = NSLock()
    private static var overrideLanguage: AppLanguage?

    public static var current: AppLanguage {
        lock.lock()
        let explicit = overrideLanguage
        lock.unlock()
        if let explicit { return explicit }
        if let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey),
           let parsed = AppLanguage(rawValue: raw) {
            return parsed
        }
        return AppLanguage.defaultLanguage
    }

    public static func setCurrent(_ language: AppLanguage, persist: Bool = true) {
        lock.lock()
        overrideLanguage = language
        lock.unlock()
        if persist {
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
        }
    }

    /// Clears any in-process override so `current` resolves from `UserDefaults` again.
    public static func clearOverride() {
        lock.lock()
        overrideLanguage = nil
        lock.unlock()
    }

    /// Executes `body` synchronously under a scoped language override (ideal for
    /// offline report generation, previews, and deterministic bilingual unit tests).
    public static func withLanguage<T>(_ language: AppLanguage, _ body: () throws -> T) rethrows -> T {
        lock.lock()
        let previous = overrideLanguage
        overrideLanguage = language
        lock.unlock()
        defer {
            lock.lock()
            overrideLanguage = previous
            lock.unlock()
        }
        return try body()
    }
}

/// Bilingual string selector. Uses `@autoclosure` so only the active language's
/// string expression / interpolation is evaluated at runtime.
@inline(__always)
public func L(
    _ zhHant: @autoclosure () -> String,
    _ enUS: @autoclosure () -> String,
    language: AppLanguage = AppLocalization.current
) -> String {
    switch language {
    case .zhHant: return zhHant()
    case .enUS: return enUS()
    }
}
