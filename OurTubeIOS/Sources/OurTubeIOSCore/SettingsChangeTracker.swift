import Foundation

/// Stamps each setting the user changes. `SettingsStore` calls `record(old:new:)` from its
/// `didSet`; the coordinator calls `applyRemote` so a remote value keeps the remote stamp.
public struct SettingsChangeTracker: Sendable {
    private let stamping: any SettingsStamping
    private let now: @Sendable () -> Date

    public init(stamping: any SettingsStamping, now: @escaping @Sendable () -> Date = { Date() }) {
        self.stamping = stamping
        self.now = now
    }

    /// Current stamp table.
    public var stamps: [String: Int64] { stamping.readStamps() }

    /// Milliseconds since 1970 for `date`.
    public static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// Stamps every tracked key whose JSON differs between `old` and `new` and returns those keys
    /// (sorted). A stamp never goes backwards: if the clock reads earlier than the key's last stamp,
    /// the new stamp is that stamp plus one millisecond.
    @discardableResult
    public func record(old: AppSettings, new: AppSettings) -> [String] {
        let before = SettingsSnapshot.values(of: old)
        let after = SettingsSnapshot.values(of: new)
        let changed = after.keys.filter { before[$0] != after[$0] }.sorted()
        guard !changed.isEmpty else { return [] }
        var table = stamping.readStamps()
        let stamp = Self.milliseconds(now())
        for key in changed { table[key] = max(stamp, (table[key] ?? Int64.min) + 1) }
        stamping.writeStamps(table)
        return changed
    }

    /// Applies winning remote `entries` to `settings` and stores each applied entry's own stamp (not
    /// "now"), so the change is not echoed back as newer. Rejected keys keep their old stamp.
    public func applyRemote(entries: [String: SettingsEntry], to settings: AppSettings) -> SettingsApplyResult {
        let result = SettingsSnapshot.apply(entries: entries, to: settings)
        guard !result.appliedKeys.isEmpty else { return result }
        var table = stamping.readStamps()
        for key in result.appliedKeys {
            if let entry = entries[key] { table[key] = entry.stamp }
        }
        stamping.writeStamps(table)
        return result
    }

    /// The local blob for `destination` from `settings` and the stored stamps.
    public func blob(
        for settings: AppSettings,
        destination: SettingsSyncDestination,
        device: String? = nil
    ) -> SettingsBlob {
        SettingsSnapshot.blob(settings: settings, stamps: stamping.readStamps(), for: destination, device: device)
    }
}
