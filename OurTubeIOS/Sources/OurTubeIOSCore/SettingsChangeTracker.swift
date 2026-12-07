import Foundation

/// Stamps each setting the user changes. `SettingsStore` calls `record(from:to:)` from its
/// `didSet`; the coordinator calls `applyRemote` so a remote value keeps the remote stamp.
public struct SettingsChangeTracker: Sendable {
    private let stamping: any SettingsStamping
    private let now: @Sendable () -> Date

    public init(stamping: any SettingsStamping, now: @escaping @Sendable () -> Date = { Date() }) {
        self.stamping = stamping
        self.now = now
    }

    /// The stamp of a value that was customised before stamps existed: it uploads to an empty copy and
    /// loses against any change that has a real time.
    public static let migrationStamp: Int64 = 1

    /// Current stamp table.
    public var stamps: [String: Int64] { stamping.readStamps() }

    /// Whose NAS settings the stamps belong to.
    public var owner: SettingsOwner? { stamping.readOwner() }

    /// Whether some token used here has not been matched to a profile yet.
    public var hasUnconfirmedCredentials: Bool { !stamping.readUnconfirmed().isEmpty }

    /// A token was used and no server said whose it is.
    public func noteUnconfirmed(tokenDigest: String) {
        var table = stamping.readUnconfirmed()
        guard !table.contains(tokenDigest) else { return }
        table.append(tokenDigest)
        stamping.writeUnconfirmed(table)
    }

    /// Takes the profile an iCloud copy names while this device knows none.
    public func noteCloudOwner(_ identities: [String]) {
        guard stamping.readOwner() == nil, let first = identities.first else { return }
        stamping.writeOwner(SettingsOwner(identity: first, fingerprint: nil, aliases: Array(identities.dropFirst())))
    }

    /// What `adopt` did when it dropped the stamps.
    public struct Dropped: Equatable, Sendable {
        /// The identities of the person before; empty when only an unconfirmed token was known; nil
        /// when the person is the same and only a stranger's token was used in between.
        public var previousIdentities: [String]?
    }

    /// Records whose settings this device now works with. If somebody else's stamps may be here
    /// (another profile before, or another token that was never confirmed), the stamps of every
    /// NAS-synced key are dropped, so this profile's copy wins and nothing of theirs is uploaded.
    @discardableResult
    public func adopt(_ owner: SettingsOwner) -> Dropped? {
        let previous = stamping.readOwner()
        let strangers = stamping.readUnconfirmed().filter { $0 != owner.tokenDigest }
        let samePerson = previous.map { owner.isSamePerson(as: $0) } ?? true
        var stored = owner
        if let previous, samePerson {
            stored.aliases = previous.identities.union(owner.identities).subtracting([owner.identity]).sorted()
        }
        stamping.writeOwner(stored)
        stamping.writeUnconfirmed([])
        guard !samePerson || !strangers.isEmpty else { return nil }
        stamping.writeStamps(stamping.readStamps().filter { !SettingsSyncPolicy.allows($0.key, in: .nas) })
        stamping.markMigrationDone()
        guard let previous else { return Dropped(previousIdentities: []) }
        return Dropped(previousIdentities: samePerson ? nil : previous.identities.sorted())
    }

    /// Forgets every change except those of `keys`, so that whatever the synced copies hold wins.
    public func clearStamps(except keys: Set<String> = []) {
        stamping.writeStamps(stamping.readStamps().filter { keys.contains($0.key) })
        stamping.markMigrationDone()
    }

    /// Milliseconds since 1970 for `date`.
    public static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// Result of `record(from:to:)`.
    public struct Recorded: Sendable {
        /// Tracked keys that changed (sorted).
        public var changedKeys: [String]
        /// The JSON values of `new`; keep them and pass them as `before` next time so the settings are
        /// encoded once per change.
        public var values: [String: JSONValue]
    }

    /// Stamps every tracked key whose JSON differs from `before`, encoding `new` once. A stamp never
    /// goes backwards: if the clock reads earlier than the key's last stamp, the new stamp is that
    /// stamp plus one millisecond.
    public func record(from before: [String: JSONValue], to new: AppSettings) -> Recorded {
        let after = SettingsSnapshot.values(of: new)
        let changed = after.keys.filter { before[$0] != after[$0] }.sorted()
        guard !changed.isEmpty else { return Recorded(changedKeys: [], values: after) }
        var table = stamping.readStamps()
        let stamp = Self.milliseconds(now())
        for key in changed { table[key] = max(stamp, (table[key] ?? Int64.min) + 1) }
        stamping.writeStamps(table)
        return Recorded(changedKeys: changed, values: after)
    }

    /// Convenience over `record(from:to:)` for callers that hold the old settings.
    @discardableResult
    public func record(old: AppSettings, new: AppSettings) -> [String] {
        record(from: SettingsSnapshot.values(of: old), to: new).changedKeys
    }

    /// One-time upgrade step: an installed app that predates sync has customised settings with no
    /// stamp. On the first call, every tracked key that has no stamp and differs from the default is
    /// given `migrationStamp`, so it uploads where there is no value yet but never beats a real change.
    /// Keys equal to the default stay unstamped, so a reinstall restores from the remote. Later calls
    /// do nothing.
    @discardableResult
    public func migrateIfNeeded(settings: AppSettings) -> [String] {
        guard !stamping.isMigrationDone() else { return [] }
        let current = SettingsSnapshot.values(of: settings)
        let defaults = SettingsSnapshot.values(of: AppSettings())
        var table = stamping.readStamps()
        var stamped: [String] = []
        for key in current.keys.sorted() where table[key] == nil && current[key] != defaults[key] {
            table[key] = Self.migrationStamp
            stamped.append(key)
        }
        if !stamped.isEmpty { stamping.writeStamps(table) }
        stamping.markMigrationDone()
        return stamped
    }

    /// Applies winning remote `entries` to `settings` and stores each applied entry's own stamp (not
    /// "now"), so the change is not echoed back as newer. Rejected and pending keys keep their stamp.
    public func applyRemote(
        entries: [String: SettingsEntry],
        to settings: AppSettings,
        allowReplacing: Set<String> = []
    ) -> SettingsApplyResult {
        let result = SettingsSnapshot.apply(entries: entries, to: settings, allowReplacing: allowReplacing)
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
