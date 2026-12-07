import Foundation
import OSLog
import Observation
import OurTubeIOSCore

private let settingsLog = Logger(subsystem: appSubsystem, category: "Settings")

// MARK: - SettingsStore
//
// Persists `AppSettings` in `UserDefaults` and notifies observers via
// `@Observable`.  Used as an `@Environment` value throughout the app.
//
// It is also the host of settings sync (docs/how-to/settings-sync.md): every change the
// person makes is stamped; values written by sync or by the NAS server's defaults are not.

@MainActor
@Observable
public final class SettingsStore: SettingsSyncHost {

    public var settings: AppSettings {
        didSet {
            if self.settings.hideShorts != oldValue.hideShorts {
                settingsLog.notice(
                    "hideShorts \(oldValue.hideShorts ? "ON" : "OFF", privacy: .public) → \(self.settings.hideShorts ? "ON" : "OFF", privacy: .public)"
                )
            }
            self.save()
            self.recordChange(from: oldValue)
        }
    }

    /// The device-local "Sync settings" switch. Kept outside `AppSettings` so it is never synced.
    public var isSyncEnabled: Bool {
        didSet {
            guard isSyncEnabled != oldValue else { return }
            if !ephemeral { UserDefaults.standard.set(isSyncEnabled, forKey: Self.syncEnabledKey) }
            sync?.syncEnabledDidChange()
        }
    }

    /// The running sync; nil until `startSync`. It holds this store, and both live as long as the app.
    public private(set) var sync: SettingsSyncCoordinator?

    static let syncEnabledKey = "ourtube_settings_sync_enabled"

    /// nil while `init` runs, so launch-argument overrides are not recorded as the person's changes.
    @ObservationIgnored private var tracker: SettingsChangeTracker?
    @ObservationIgnored private var recordedValues: [String: JSONValue] = [:]
    @ObservationIgnored private var isWritingUnstamped = false
    @ObservationIgnored private var tokenObservation: Task<Void, Never>?

    /// Whether iOS uses the YouTube IFrame (TOS-compliant) player instead of AVPlayer.
    /// Persisted in `AppSettings`; UI tests override it with launch arguments. Read only by
    /// PlayerRouter (`#if os(iOS)`).
    public var useTOSPlayerOnIOS: Bool {
        get { settings.useTOSPlayerOnIOS }
        set { settings.useTOSPlayerOnIOS = newValue }
    }

    private static let key = AppSettings.persistenceKey
    private let ephemeral: Bool

    public init(ephemeral: Bool = false) {
        self.ephemeral = ephemeral
        if ephemeral {
            self.isSyncEnabled = true
            self.settings = AppSettings()
            startRecording(stamping: EphemeralSettingsStamping())
            return
        }
        self.isSyncEnabled = UserDefaults.standard.object(forKey: Self.syncEnabledKey) as? Bool ?? true
        if let data = UserDefaults.standard.data(forKey: Self.key),
            let decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }
        // Reset settings to defaults when launched for UI testing so each test
        // suite starts from a clean, known state and prior runs cannot bleed in.
        if ProcessInfo.processInfo.arguments.contains("--uitesting-reset-settings") {
            self.settings = AppSettings()
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-disable-sponsorblock") {
            self.settings.sponsorBlockEnabled = false
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-audio-only-mode") {
            self.settings.audioOnlyMode = true
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-hide-shorts") {
            self.settings.hideShorts = true
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-enable-mpv-player") {
            self.settings.useMPVPlayerOnTV = true
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-enable-tos-player-on-ios") {
            self.useTOSPlayerOnIOS = true
        }
        // useTOSPlayerOnIOS defaults to true on iOS, so suites that exercise the
        // AVPlayer-based pipeline (quality picker, captions, SponsorBlock, mini player,
        // PIP, DASH switching, etc.) opt back into it with this flag.
        if ProcessInfo.processInfo.arguments.contains("--uitesting-disable-tos-player-on-ios") {
            self.useTOSPlayerOnIOS = false
        }
        startRecording(stamping: UserDefaultsSettingsStamping())
    }

    private func save() {
        guard !ephemeral else { return }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
        iCloudSyncManager.shared.syncEnabled = settings.iCloudSyncEnabled
    }

    /// Settings a reset leaves alone, so that the NAS stays set up and in use (as the token does).
    private static let keptByReset: Set<String> = ["ytDlpServerURL", "poTokenServiceURL", "ytDlpMode"]

    /// "Reset All Settings". With sync on, the defaults are a change like any other and reach the
    /// other devices. With sync off the stamps are dropped instead, so nothing is pushed later and
    /// the synced copy comes back.
    public func reset() {
        var defaults = AppSettings()
        defaults.ytDlpServerURL = settings.ytDlpServerURL
        defaults.poTokenServiceURL = settings.poTokenServiceURL
        defaults.ytDlpMode = settings.ytDlpMode
        guard isSyncEnabled else {
            tracker?.clearStamps(except: Self.keptByReset)
            writeUnstamped(defaults)
            return
        }
        settings = defaults
    }

    /// A sign-in that already knows whose profile it is calls this before writing anything for it.
    func adoptNASOwner(_ owner: SettingsOwner) {
        if let sync {
            sync.adopt(owner)
        } else if let tracker {
            tracker.migrateIfNeeded(settings: settings)
            tracker.adopt(owner)
        }
    }

    // MARK: - Change stamps

    private func startRecording(stamping: any SettingsStamping) {
        tracker = SettingsChangeTracker(stamping: stamping)
        recordedValues = SettingsSnapshot.values(of: settings)
    }

    private func recordChange(from oldValue: AppSettings) {
        guard let tracker else { return }
        if isWritingUnstamped {
            recordedValues = SettingsSnapshot.values(of: settings)
        } else {
            let recorded = tracker.record(from: recordedValues, to: settings)
            recordedValues = recorded.values
            sync?.localDidChange(keys: recorded.changedKeys)
        }
        // The cached NAS copy belongs to the old server.
        if settings.ytDlpServerURL != oldValue.ytDlpServerURL { nasCredentialsDidChange() }
    }

    private func writeUnstamped(_ newSettings: AppSettings) {
        isWritingUnstamped = true
        defer { isWritingUnstamped = false }
        settings = newSettings
    }

    /// Lets the NAS server's suggestions change settings the person never set. `change` gets the keys
    /// that have no stamp and must leave the others alone; what it writes is not stamped, so the
    /// person's synced copy still wins over it.
    func applyServerDefaults(_ change: (inout AppSettings, _ unstampedKeys: Set<String>) -> Void) {
        guard let tracker else { return }
        // Settings customised before sync existed get their stamps first.
        tracker.migrateIfNeeded(settings: settings)
        var updated = settings
        change(&updated, SettingsSyncPolicy.trackedKeys.subtracting(tracker.stamps.keys))
        writeUnstamped(updated)
    }

    // MARK: - SettingsSyncHost

    public var currentSettings: AppSettings { settings }

    public func applyRemoteSettings(_ settings: AppSettings) {
        writeUnstamped(settings)
    }

    // MARK: - Sync lifecycle

    /// Starts syncing with iCloud and the NAS. Safe to call more than once; does nothing for an
    /// ephemeral store (UI-test fixtures).
    public func startSync() {
        guard !ephemeral else { return }
        startSync(
            cloud: UbiquitousSettingsCloudStore(),
            remote: URLSessionSettingsRemote(config: { YtDlpServerConfig.current() }))
    }

    /// Tests pass fakes.
    func startSync(
        cloud: any SettingsCloudStore,
        remote: any SettingsRemoteStore,
        center: NotificationCenter = .default,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        guard sync == nil, let tracker else { return }
        tracker.migrateIfNeeded(settings: settings)
        let coordinator = SettingsSyncCoordinator(
            host: self, tracker: tracker, cloud: cloud, remote: remote, sleep: sleep)
        sync = coordinator
        coordinator.start()
        // A new token (typed in Settings, an invite, sign out) may mean another profile.
        let changes = center.notifications(named: YtDlpServerConfig.tokenDidChange).map { _ in () }
        tokenObservation = Task { [weak self] in
            for await _ in changes { self?.nasCredentialsDidChange() }
        }
    }

    /// Picks up changes made on other devices while the app was away.
    public func syncOnForeground() {
        guard let sync else { return }
        Task { await sync.syncNow() }
    }

    /// The person signed in to the NAS: pulls their settings from it. With `turnServerOn` ("Set up
    /// everything") the server is on afterwards even if the pulled copy had it off.
    @discardableResult
    func nasDidSignIn(turnServerOn: Bool) -> Task<Void, Never>? {
        guard let sync else { return nil }
        return Task {
            await sync.remoteSignedIn()
            if turnServerOn, settings.ytDlpMode == .off { settings.ytDlpMode = .always }
        }
    }

    private func nasCredentialsDidChange() {
        guard let sync else { return }
        Task { await sync.remoteSignedIn() }
    }
}

// MARK: - EphemeralSettingsStamping

/// Stamps for a store that persists nothing.
private final class EphemeralSettingsStamping: SettingsStamping, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Int64] = [:]
    private var migrated = false
    private var owner: SettingsOwner?
    private var unconfirmed: [String] = []

    func readStamps() -> [String: Int64] { lock.withLock { table } }
    func writeStamps(_ stamps: [String: Int64]) { lock.withLock { table = stamps } }
    func isMigrationDone() -> Bool { lock.withLock { migrated } }
    func markMigrationDone() { lock.withLock { migrated = true } }
    func readOwner() -> SettingsOwner? { lock.withLock { owner } }
    func writeOwner(_ new: SettingsOwner) { lock.withLock { owner = new } }
    func readUnconfirmed() -> [String] { lock.withLock { unconfirmed } }
    func writeUnconfirmed(_ new: [String]) { lock.withLock { unconfirmed = new } }
}
