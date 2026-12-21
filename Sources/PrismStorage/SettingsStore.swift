import Foundation
import PrismCore

public enum SettingsStoreError: Error, Sendable, CustomStringConvertible {
    case encodingFailed

    public var description: String {
        switch self {
        case .encodingFailed: "Unable to encode AppSettings"
        }
    }
}

/// JSON-backed, non-sensitive settings. Secrets, controller credentials and
/// tokens must use `KeychainSecretStore` instead.
///
/// Production always uses `UserDefaults.standard`: a regular (non App Group)
/// macOS app must not open a `UserDefaults` suite named after its own bundle
/// identifier, because Foundation rejects that domain and logging the error on
/// every launch is noisy. The `suiteName` initializer parameter therefore only
/// accepts an isolated suite for tests; nil, an empty string, the main bundle
/// identifier and the legacy `defaultSuiteName` are all normalized to
/// `UserDefaults.standard`.
public final class SettingsStore: @unchecked Sendable {
    /// Kept for source compatibility with older callers. It is deliberately
    /// never handed to `UserDefaults(suiteName:)` by this module.
    public static let defaultSuiteName = "com.jqbuilds.Prism"
    public static let settingsKey = "prism.settings.v1"

    private let defaults: UserDefaults
    private let suiteName: String?
    private let lock = NSLock()

    public init(suiteName: String? = nil) {
        let resolvedSuiteName = Self.resolveSuiteName(suiteName)
        self.suiteName = resolvedSuiteName
        if let resolvedSuiteName, let defaults = UserDefaults(suiteName: resolvedSuiteName) {
            self.defaults = defaults
        } else {
            self.defaults = .standard
        }
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        self.suiteName = nil
    }

    /// `nil` when the store is bound to `UserDefaults.standard` (the production
    /// path). A non-nil value is an explicitly injected test suite.
    public var resolvedSuiteName: String? { suiteName }

    public func load() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: Self.settingsKey),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings
    }

    public func save(_ settings: AppSettings) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(settings)
        } catch {
            throw SettingsStoreError.encodingFailed
        }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: Self.settingsKey)
    }

    /// Removes the persisted payload and returns the frozen defaults.
    @discardableResult
    public func resetToDefaults() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: Self.settingsKey)
        return AppSettings()
    }

    /// Test and uninstall helper. Only an isolated injected suite may clear a
    /// whole persistent domain; the standard domain is shared with AppKit, so
    /// it must only ever lose this module's own settings key.
    public func removePersistentDomain() {
        lock.lock()
        defer { lock.unlock() }
        if let suiteName {
            defaults.removePersistentDomain(forName: suiteName)
        } else {
            defaults.removeObject(forKey: Self.settingsKey)
        }
    }

    public var storedData: Data? {
        lock.lock()
        defer { lock.unlock() }
        return defaults.data(forKey: Self.settingsKey)
    }

    public var allKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(defaults.dictionaryRepresentation().keys)
    }

    /// Collapses every "this is the app's own domain" spelling to `nil` so the
    /// caller binds to `UserDefaults.standard` without calling
    /// `UserDefaults(suiteName:)` at all.
    private static func resolveSuiteName(_ candidate: String?) -> String? {
        guard let candidate else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == defaultSuiteName { return nil }
        if let bundleIdentifier = Bundle.main.bundleIdentifier, trimmed == bundleIdentifier {
            return nil
        }
        return trimmed
    }
}
