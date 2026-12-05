import Foundation

/// Storage for the per-key change stamps (`key -> ms since 1970`). Device-local: it is never synced
/// itself; entries in the blob carry the stamps.
public protocol SettingsStamping: Sendable {
    func readStamps() -> [String: Int64]
    func writeStamps(_ stamps: [String: Int64])
}

/// `UserDefaults`-backed stamp table under `ourtube_settings_stamps`.
public struct UserDefaultsSettingsStamping: SettingsStamping, @unchecked Sendable {
    public static let defaultsKey = "ourtube_settings_stamps"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func readStamps() -> [String: Int64] {
        guard let raw = defaults.dictionary(forKey: Self.defaultsKey) else { return [:] }
        var result: [String: Int64] = [:]
        for (key, value) in raw {
            if let number = value as? NSNumber { result[key] = number.int64Value }
        }
        return result
    }

    public func writeStamps(_ stamps: [String: Int64]) {
        defaults.set(stamps, forKey: Self.defaultsKey)
    }
}
