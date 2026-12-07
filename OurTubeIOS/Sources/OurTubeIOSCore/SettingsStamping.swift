import Foundation

/// Storage for the per-key change stamps (`key -> ms since 1970`). Device-local: it is never synced
/// itself; entries in the blob carry the stamps.
public protocol SettingsStamping: Sendable {
    func readStamps() -> [String: Int64]
    func writeStamps(_ stamps: [String: Int64])
    /// Whether the one-time upgrade stamping of customised settings already ran on this device.
    func isMigrationDone() -> Bool
    func markMigrationDone()
    /// Whose settings the stamps are; nil until a NAS profile is known.
    func readOwner() -> SettingsOwner?
    func writeOwner(_ owner: SettingsOwner)
    /// `SettingsOwner.tokenDigest` of every token used here that no server has matched to a profile
    /// yet. Stamps made meanwhile may be that person's.
    func readUnconfirmed() -> [String]
    func writeUnconfirmed(_ tokenDigests: [String])
}

/// `UserDefaults`-backed stamp table under `ourtube_settings_stamps`.
public struct UserDefaultsSettingsStamping: SettingsStamping, @unchecked Sendable {
    public static let defaultsKey = "ourtube_settings_stamps"
    public static let migrationKey = "ourtube_settings_stamps_migrated"
    public static let ownerKey = "ourtube_settings_stamps_owner"
    public static let unconfirmedKey = "ourtube_settings_stamps_unconfirmed"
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

    public func isMigrationDone() -> Bool { defaults.bool(forKey: Self.migrationKey) }
    public func markMigrationDone() { defaults.set(true, forKey: Self.migrationKey) }

    public func readOwner() -> SettingsOwner? {
        guard let data = defaults.data(forKey: Self.ownerKey) else { return nil }
        return try? JSONDecoder().decode(SettingsOwner.self, from: data)
    }

    public func writeOwner(_ owner: SettingsOwner) {
        if let data = try? JSONEncoder().encode(owner) { defaults.set(data, forKey: Self.ownerKey) }
    }

    public func readUnconfirmed() -> [String] { defaults.stringArray(forKey: Self.unconfirmedKey) ?? [] }
    public func writeUnconfirmed(_ tokenDigests: [String]) {
        defaults.set(tokenDigests, forKey: Self.unconfirmedKey)
    }
}
