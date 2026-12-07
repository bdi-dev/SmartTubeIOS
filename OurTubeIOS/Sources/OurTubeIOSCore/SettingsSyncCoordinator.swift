import Foundation
import Observation
import os

private let syncLog = Logger(subsystem: appSubsystem, category: "SettingsSync")

/// Status of one store (iCloud or NAS).
public enum SettingsSyncStatus: Equatable, Sendable {
    case off
    case unavailable(String)
    case idle(lastSync: Date?)
    case syncing
    case failed(String)
}

/// What the coordinator needs from the app's settings store.
@MainActor
public protocol SettingsSyncHost: AnyObject {
    var currentSettings: AppSettings { get }
    /// The device-local "Sync settings" switch.
    var isSyncEnabled: Bool { get }
    /// Replaces the settings with remote-applied values. The host must not stamp or re-push this change.
    func applyRemoteSettings(_ settings: AppSettings)
}

/// What the coordinator knows about one store after reading it.
private struct StoreCopy {
    enum State { case absent, readable, unreadable }

    var state: State
    /// The blob as read (empty when absent or unreadable).
    var raw: SettingsBlob
    /// Tracked entries this store may carry; the only part that is merged.
    var known: SettingsBlob
    /// What stays in this store only: unknown keys from a newer app, unknown top-level fields.
    var passthrough: SettingsBlob
    /// Tracked keys whose entry was malformed.
    var rejected: [String]

    var isReadOnly: Bool { raw.isFromNewerSchema }

    init(state: State, raw: SettingsBlob, destination: SettingsSyncDestination) {
        self.state = state
        self.raw = raw
        var known = SettingsBlob()
        var passthrough = SettingsBlob(extras: raw.extras)
        for (key, entry) in raw.entries {
            if SettingsSyncPolicy.classification(of: key) == nil {
                passthrough.entries[key] = entry
            } else if SettingsSyncPolicy.trackedKeys.contains(key), SettingsSyncPolicy.allows(key, in: destination) {
                known.entries[key] = entry
            }
        }
        self.known = known
        self.passthrough = passthrough
        rejected = raw.malformedEntries.keys.filter { SettingsSyncPolicy.trackedKeys.contains($0) }.sorted()
    }
}

/// Keeps settings in step between the device, iCloud and the NAS (newest change wins per key).
///
/// Only tracked keys are merged between stores. Unknown keys (written by a newer app) and unknown
/// top-level fields stay in the store they came from and are never copied to the other one. A store
/// whose schema is newer than this app's, or that cannot be read, is never written.
@MainActor @Observable
public final class SettingsSyncCoordinator {
    /// Seconds a change waits before it is synced.
    public static let debounceSeconds: TimeInterval = 3
    /// Push attempts per sync when the NAS answers 409.
    public static let maxConflictRetries = 3
    static let serverTooOldMessage = "This NAS server does not support settings sync yet"
    /// iCloud status when the copy there belongs to a different NAS profile than this device's.
    public static let foreignCloudMessage = "iCloud holds settings for another NAS profile"
    /// iCloud status while new NAS credentials have not been matched to a profile.
    public static let unknownProfileMessage = "Waiting for the NAS to say whose profile this is"
    private static let newerMessage = "This copy is from a newer app or unreadable; not updating it"

    public private(set) var cloudStatus: SettingsSyncStatus = .off
    public internal(set) var remoteStatus: SettingsSyncStatus = .off
    /// Keys applied by the most recent sync that changed something (for a "restored" toast).
    public private(set) var lastAppliedKeys: [String] = []
    /// Keys the last sync refused (wrong type, out of range, malformed entry).
    public private(set) var lastRejectedKeys: [String] = []
    /// Server-address keys from iCloud that would replace a different local address. The app layer
    /// asks the user, then calls `confirmReplacing(keys:)`.
    public internal(set) var pendingConfirmation: [String] = []

    @ObservationIgnored let host: any SettingsSyncHost
    @ObservationIgnored let tracker: SettingsChangeTracker
    @ObservationIgnored let cloud: any SettingsCloudStore
    @ObservationIgnored let remote: any SettingsRemoteStore
    @ObservationIgnored private let serverDefaults: (any SettingsServerDefaultsApplying)?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let deviceTag: String?

    /// The NAS copy as last seen, with the credentials it was read with.
    @ObservationIgnored var cachedRemote: (snapshot: SettingsRemoteSnapshot, fingerprint: String)?
    @ObservationIgnored var remoteUnavailable = false
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored var resyncRequested = false
    @ObservationIgnored var resyncNeedsFetch = false
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var clampWritten: Set<String> = []
    @ObservationIgnored var pendingEntries: [String: SettingsEntry] = [:]
    @ObservationIgnored var declined: Set<String> = []
    /// Remote entries this app refused in the current sync (a legitimate newer-build value, say).
    /// They are never reverted and never copied: each store keeps its own copy untouched.
    @ObservationIgnored private var rejectedRemoteKeys: Set<String> = []
    @ObservationIgnored private var currentLocal = SettingsBlob()
    @ObservationIgnored var pendingPush: Task<Void, Never>?
    @ObservationIgnored var cloudObservation: Task<Void, Never>?
    @ObservationIgnored var startupSync: Task<Void, Never>?
    @ObservationIgnored var enableTask: Task<Void, Never>?

    public init(
        host: any SettingsSyncHost,
        tracker: SettingsChangeTracker,
        cloud: any SettingsCloudStore,
        remote: any SettingsRemoteStore,
        serverDefaults: (any SettingsServerDefaultsApplying)? = nil,
        deviceTag: String? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.host = host
        self.tracker = tracker
        self.cloud = cloud
        self.remote = remote
        self.serverDefaults = serverDefaults
        self.deviceTag = deviceTag
        self.now = now
        self.sleep = sleep
    }

    // MARK: Entry points

    /// Starts observing iCloud changes and runs a first sync.
    public func start() {
        refreshIdleStatuses()
        if cloud.isAvailable, cloudObservation == nil {
            let changes = cloud.changes
            cloudObservation = Task { [weak self] in
                for await _ in changes {
                    guard let self else { return }
                    self.scheduleDebouncedSync()
                }
            }
        }
        startupSync = Task { [weak self] in
            guard let self else { return }
            if self.host.isSyncEnabled { await self.syncNow() } else { await self.recordOwner() }
        }
    }

    /// Stops observing and cancels pending work. Safe to call more than once.
    public func stop() {
        cloudObservation?.cancel()
        cloudObservation = nil
        pendingPush?.cancel()
        pendingPush = nil
        enableTask?.cancel()
        enableTask = nil
        startupSync?.cancel()
        startupSync = nil
    }

    /// A setting changed locally (already stamped). Syncs after the debounce; further changes in the
    /// window coalesce into one sync.
    public func localDidChange(keys: [String]) {
        guard host.isSyncEnabled, !keys.isEmpty else { return }
        scheduleDebouncedSync()
    }

    /// Cancels only the waiting part of an earlier request; a sync already running is never cancelled.
    private func scheduleDebouncedSync() {
        guard host.isSyncEnabled else { return }
        pendingPush?.cancel()
        let delay = Self.debounceSeconds
        pendingPush = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            // Unstructured, so cancelling this debounce task cannot cancel the sync itself.
            await Task { await self.syncNow(fetchRemote: false) }.value
        }
    }

    /// Waits for a pending debounced sync.
    public func flushPendingPush() async {
        await pendingPush?.value
    }

    /// Full sync: reads iCloud and fetches the NAS, merges, applies and pushes.
    public func syncNow() async {
        await syncNow(fetchRemote: true)
    }

    /// The person signed in to the NAS: pull their settings first, then let server defaults fill gaps.
    /// Defaults are applied only after a successful pull and only to keys that have no stamp.
    public func remoteSignedIn() async {
        remoteUnavailable = false
        cachedRemote = nil
        if !host.isSyncEnabled { await recordOwner() }
        await syncNow(fetchRemote: true)
        guard host.isSyncEnabled, case .idle = remoteStatus, let serverDefaults else { return }
        let unstamped = SettingsSyncPolicy.trackedKeys.subtracting(tracker.stamps.keys)
        await serverDefaults.applyServerDefaults(onlyForKeys: unstamped)
    }

    /// Deletes the NAS copy. Local settings and iCloud are untouched.
    public func resetRemoteCopy() async {
        do {
            try await remote.pinned().reset()
            cachedRemote = nil
            remoteStatus = .idle(lastSync: now())
        } catch {
            remoteStatus = .failed(Self.message(for: error))
        }
    }

    /// The "Sync settings" switch changed.
    public func syncEnabledDidChange() {
        enableTask?.cancel()
        if host.isSyncEnabled {
            refreshIdleStatuses()
            enableTask = Task { [weak self] in await self?.syncNow() }
        } else {
            pendingPush?.cancel()
            cloudStatus = .off
            remoteStatus = .off
        }
    }

    // MARK: Statuses

    private func setCloud(_ status: SettingsSyncStatus) {
        cloudStatus = host.isSyncEnabled ? status : .off
    }

    func setRemote(_ status: SettingsSyncStatus) {
        remoteStatus = host.isSyncEnabled ? status : .off
    }

    private func refreshIdleStatuses() {
        guard host.isSyncEnabled else {
            cloudStatus = .off
            remoteStatus = .off
            return
        }
        cloudStatus = cloud.isAvailable ? .idle(lastSync: nil) : .unavailable(cloud.unavailableReason)
        if !remote.isConfigured {
            remoteStatus = .off
        } else {
            remoteStatus = remoteUnavailable ? .unavailable(Self.serverTooOldMessage) : .idle(lastSync: nil)
        }
    }

    // MARK: Sync loop

    private func syncNow(fetchRemote: Bool) async {
        guard host.isSyncEnabled else {
            refreshIdleStatuses()
            return
        }
        if isSyncing {
            resyncRequested = true
            resyncNeedsFetch = resyncNeedsFetch || fetchRemote
            await withCheckedContinuation { waiters.append($0) }
            return
        }
        isSyncing = true
        var fetch = fetchRemote
        repeat {
            resyncRequested = false
            resyncNeedsFetch = false
            await performSync(fetchRemote: fetch)
            fetch = resyncNeedsFetch
        } while resyncRequested
        isSyncing = false
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }

    private func readCloud() -> StoreCopy {
        guard let data = cloud.read(), !data.isEmpty else {
            return StoreCopy(state: .absent, raw: SettingsBlob(), destination: .iCloud)
        }
        guard let blob = try? SettingsBlobCodec.decode(data) else {
            return StoreCopy(state: .unreadable, raw: SettingsBlob(), destination: .iCloud)
        }
        return StoreCopy(state: .readable, raw: blob, destination: .iCloud)
    }

    private func performSync(fetchRemote: Bool) async {
        guard host.isSyncEnabled else {
            refreshIdleStatuses()
            return
        }
        tracker.migrateIfNeeded(settings: host.currentSettings)
        setCloud(cloud.isAvailable ? .syncing : .unavailable(cloud.unavailableReason))

        // Phase 1: the only awaits before local state is read. Everything the merge needs from the
        // device and from iCloud is read after them, so an edit made while the NAS was answering wins.
        let nas = await openNAS(fetchRemote: fetchRemote)
        guard host.isSyncEnabled else {
            refreshIdleStatuses()
            return
        }
        var pass: NASPass?
        var holdCloud = false
        switch nas {
        case .ready(let ready): pass = ready
        case .unknownProfile: holdCloud = true
        case .superseded:
            requestResync()
            return
        case .none: break
        }

        // Phase 2: synchronous. Read, merge, apply and write iCloud with no suspension point.
        let local = tracker.blob(for: host.currentSettings, destination: .iCloud, device: deviceTag)
        var merged = local
        var clamped: Set<String> = []
        var rejected: [String] = []
        var cloudCopy: StoreCopy?
        var foreignCloud = false
        if cloud.isAvailable, !holdCloud {
            var copy = readCloud()
            if belongsToAnotherProfile(copy.raw) {
                // Only the server addresses are the Apple ID's business; the rest is somebody else's.
                foreignCloud = true
                copy.known.entries = copy.known.entries.filter { !SettingsSyncPolicy.allows($0.key, in: .nas) }
            }
            cloudCopy = copy
            rejected += copy.rejected
            if copy.state != .unreadable {
                let result = SettingsMerge.merge(local: merged, remote: copy.known, now: now())
                merged = result.merged
                clamped.formUnion(result.clampedKeys)
            }
        }
        var remoteCopy: StoreCopy?
        if let snapshot = pass?.snapshot {
            let copy = StoreCopy(state: .readable, raw: snapshot.blob ?? SettingsBlob(), destination: .nas)
            remoteCopy = copy
            rejected += copy.rejected
            let result = SettingsMerge.merge(local: merged, remote: copy.known, now: now())
            merged = result.merged
            clamped.formUnion(result.clampedKeys)
        }

        applyWinners(merged: &merged, local: local, rejected: &rejected)
        lastRejectedKeys = Array(Set(rejected)).sorted()

        if holdCloud, cloud.isAvailable {
            setCloud(.unavailable(Self.unknownProfileMessage))
        } else if foreignCloud {
            setCloud(.unavailable(Self.foreignCloudMessage))
        } else if let copy = cloudCopy {
            writeCloud(copy, merged: merged, clamped: clamped)
        }
        if let pass, let snapshot = pass.snapshot, let copy = remoteCopy {
            await finishRemote(pass, merged: merged, snapshot: snapshot, firstCopy: copy, clamped: clamped)
        }
    }

    /// Applies what beat the local copy. Local entries are compared after the same skew clamp the
    /// merge used, so a clamped stamp does not look like a new remote change every sync. Rejected
    /// remote entries are left alone in the stores that hold them; address keys that would replace a
    /// different address wait for confirmation.
    private func applyWinners(merged: inout SettingsBlob, local: SettingsBlob, rejected: inout [String]) {
        let comparable = SettingsMerge.clamped(local, now: now())
        let winners = merged.entries.filter { key, entry in
            guard let mine = comparable.entries[key] else { return true }
            return !mine.hasSameContent(as: entry)
        }
        pendingEntries = [:]
        rejectedRemoteKeys = []
        currentLocal = local
        guard !winners.isEmpty else {
            pendingConfirmation = []
            return
        }
        let result = tracker.applyRemote(entries: winners, to: host.currentSettings)
        if !result.appliedKeys.isEmpty {
            host.applyRemoteSettings(result.settings)
            lastAppliedKeys = result.appliedKeys
        }
        if !result.rejectedKeys.isEmpty { syncLog.notice("rejected \(result.rejectedKeys.count) remote settings keys") }
        for key in result.rejectedKeys { merged.entries[key] = nil }
        rejectedRemoteKeys = Set(result.rejectedKeys)
        rejected += result.rejectedKeys
        var pending: [String] = []
        for key in result.pendingConfirmation {
            guard let entry = winners[key], !declined.contains(Self.declineSignature(key, entry)) else { continue }
            pendingEntries[key] = entry
            pending.append(key)
        }
        pendingConfirmation = pending
    }

    // MARK: Writing

    /// The blob to store: merged tracked entries for `destination`, plus what already lives only in
    /// this store (unknown keys, unknown fields, malformed entries), with this app's schema.
    private func target(
        for copy: StoreCopy, merged: SettingsBlob, destination: SettingsSyncDestination
    )
        -> SettingsBlob
    {
        var blob = SettingsSyncPolicy.projection(of: merged, for: destination)
        blob.schema = SettingsBlob.currentSchema
        blob.extras = copy.passthrough.extras
        for (key, entry) in copy.passthrough.entries { blob.entries[key] = entry }
        for key in rejectedRemoteKeys where SettingsSyncPolicy.allows(key, in: destination) {
            // Keep this store's own entry untouched; a store without one gets the local entry, if any.
            blob.entries[key] = copy.raw.entries[key] ?? currentLocal.entries[key]
        }
        blob.malformedEntries = copy.raw.malformedEntries.filter { blob.entries[$0.key] == nil }
        return blob
    }

    /// A stamp clamped for clock skew is written back at most once per key per session, so two
    /// devices whose clocks differ by more than the allowance cannot rewrite the same value forever.
    private func applyClampGuard(_ blob: inout SettingsBlob, existing: SettingsBlob, clamped: Set<String>) {
        for key in clamped where clampWritten.contains(key) {
            if let have = existing.entries[key], let want = blob.entries[key], have.value == want.value {
                blob.entries[key] = have
            }
        }
    }

    /// The target as it will be stored, trimmed to the size cap, with the bytes to send.
    private func prepared(_ target: SettingsBlob) throws -> (blob: SettingsBlob, data: Data) {
        let upload = try SettingsBlobCodec.encodeForUpload(target)
        return (try SettingsBlobCodec.decode(upload.data), upload.data)
    }

    private func writeCloud(_ copy: StoreCopy, merged: SettingsBlob, clamped: Set<String>) {
        guard copy.state != .unreadable, !copy.isReadOnly else {
            setCloud(.failed(Self.newerMessage))
            return
        }
        var wanted = target(for: copy, merged: merged, destination: .iCloud)
        applyClampGuard(&wanted, existing: copy.raw, clamped: clamped)
        tagWithOwner(&wanted, exists: copy.state == .readable)
        do {
            let ready = try prepared(wanted)
            if !ready.blob.hasSameContent(as: copy.raw) {
                cloud.write(ready.data)
                clampWritten.formUnion(clamped.intersection(ready.blob.entries.keys))
            }
            setCloud(.idle(lastSync: now()))
        } catch {
            setCloud(.failed(Self.message(for: error)))
        }
    }

    /// Pushes to the NAS, merging the server's copy and retrying on 409.
    private func finishRemote(
        _ pass: NASPass, merged: SettingsBlob, snapshot: SettingsRemoteSnapshot, firstCopy: StoreCopy,
        clamped: Set<String>
    ) async {
        var current = snapshot
        var copy = firstCopy
        var wanted = merged
        var attempts = 0
        var conflicted = false
        while host.isSyncEnabled {
            // Checked before every write: the person may have signed in as somebody else meanwhile.
            guard isCurrent(pass.fingerprint) else {
                cachedRemote = nil
                requestResync()
                return
            }
            if copy.isReadOnly {
                cachedRemote = nil
                setRemote(.failed(Self.newerMessage))
                return
            }
            wanted = SettingsMerge.merge(local: wanted, remote: copy.known, now: now()).merged
            var blob = target(for: copy, merged: wanted, destination: .nas)
            applyClampGuard(&blob, existing: copy.raw, clamped: clamped)
            let ready: (blob: SettingsBlob, data: Data)
            do { ready = try prepared(blob) } catch {
                setRemote(.failed(Self.message(for: error)))
                return
            }
            guard !ready.blob.hasSameContent(as: copy.raw) else {
                cachedRemote = (current, pass.fingerprint)
                setRemote(.idle(lastSync: now()))
                requestResyncIfNeeded(conflicted)
                return
            }
            do {
                let revision = try await pass.store.put(baseRevision: current.revision, blob: ready.blob)
                cachedRemote = (SettingsRemoteSnapshot(revision: revision, blob: ready.blob), pass.fingerprint)
                clampWritten.formUnion(clamped.intersection(ready.blob.entries.keys))
                setRemote(.idle(lastSync: now()))
                requestResyncIfNeeded(conflicted)
                return
            } catch SettingsRemoteError.conflict(let latest) {
                attempts += 1
                conflicted = true
                guard attempts < Self.maxConflictRetries else {
                    cachedRemote = nil
                    setRemote(.failed("The NAS settings changed too often; try again"))
                    return
                }
                current = latest
                copy = StoreCopy(state: .readable, raw: latest.blob ?? SettingsBlob(), destination: .nas)
            } catch {
                handleRemoteFailure(error)
                return
            }
        }
        refreshIdleStatuses()
    }

    /// After a conflict the server's newer entries are in what we pushed but not yet in the local
    /// settings; one more pass (using the cached copy) applies them.
    private func requestResyncIfNeeded(_ conflicted: Bool) {
        if conflicted { resyncRequested = true }
    }

    func handleRemoteFailure(_ error: Error) {
        cachedRemote = nil
        if error is CancellationError {
            setRemote(.idle(lastSync: nil))
            return
        }
        if case SettingsRemoteError.serverTooOld = error {
            remoteUnavailable = true
            setRemote(.unavailable(Self.serverTooOldMessage))
        } else {
            setRemote(.failed(Self.message(for: error)))
        }
    }
}

// MARK: - What the app shows

extension SettingsSyncCoordinator {
    /// The address waiting for confirmation under `key`, to show to the person; nil when the other
    /// copy has no address (it was removed there).
    public func pendingAddress(for key: String) -> String? {
        guard case .string(let address)? = pendingEntries[key]?.value else { return nil }
        return address
    }

    /// The person agreed to replace the existing server address(es) with the one from iCloud.
    public func confirmReplacing(keys: [String]) {
        guard host.isSyncEnabled else { return }
        let chosen = pendingEntries.filter { keys.contains($0.key) }
        guard !chosen.isEmpty else { return }
        let result = tracker.applyRemote(entries: chosen, to: host.currentSettings, allowReplacing: Set(chosen.keys))
        if !result.appliedKeys.isEmpty { host.applyRemoteSettings(result.settings) }
        for key in chosen.keys { pendingEntries[key] = nil }
        pendingConfirmation = pendingConfirmation.filter { pendingEntries[$0] != nil }
        scheduleDebouncedSync()
    }

    /// The person declined to replace the address(es). They are not offered again for the same value.
    public func declineReplacing(keys: [String]) {
        for key in keys {
            if let entry = pendingEntries[key] { declined.insert(Self.declineSignature(key, entry)) }
            pendingEntries[key] = nil
        }
        pendingConfirmation = pendingConfirmation.filter { pendingEntries[$0] != nil }
    }

    private static func declineSignature(_ key: String, _ entry: SettingsEntry) -> String {
        "\(key)=\(entry.value.canonicalString)"
    }

    private static func message(for error: Error) -> String {
        switch error {
        case SettingsRemoteError.rejected: "The NAS did not accept the sign-in"
        case SettingsRemoteError.unreadable: newerMessage
        case SettingsRemoteError.failed(let message): message
        case SettingsBlobError.tooLarge: "Settings are too large to sync"
        default: "Sync failed"
        }
    }
}
