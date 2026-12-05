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

/// Keeps settings in step between the device, iCloud and the NAS (newest change wins per key).
@MainActor @Observable
public final class SettingsSyncCoordinator {
    /// Seconds a local change waits before it is pushed.
    public static let debounceSeconds: TimeInterval = 3
    /// Push attempts per sync when the NAS answers 409.
    public static let maxConflictRetries = 3

    public private(set) var cloudStatus: SettingsSyncStatus = .off
    public private(set) var remoteStatus: SettingsSyncStatus = .off
    /// Keys applied by the most recent sync that changed something (for a "restored" toast).
    public private(set) var lastAppliedKeys: [String] = []

    @ObservationIgnored private let host: any SettingsSyncHost
    @ObservationIgnored private let tracker: SettingsChangeTracker
    @ObservationIgnored private let cloud: any SettingsCloudStore
    @ObservationIgnored private let remote: any SettingsRemoteStore
    @ObservationIgnored private let serverDefaults: (any SettingsServerDefaultsApplying)?
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let deviceTag: String?

    @ObservationIgnored private var cachedRemote: SettingsRemoteSnapshot?
    @ObservationIgnored private var remoteUnavailable = false
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var resyncRequested = false
    @ObservationIgnored private var resyncNeedsFetch = false
    @ObservationIgnored var pendingPush: Task<Void, Never>?
    @ObservationIgnored var cloudObservation: Task<Void, Never>?
    @ObservationIgnored var startupSync: Task<Void, Never>?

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
                    await self.syncNow(fetchRemote: false)
                }
            }
        }
        startupSync = Task { [weak self] in await self?.syncNow() }
    }

    /// A setting changed locally (already stamped). Pushes after the debounce; further changes in
    /// the window coalesce into one push.
    public func localDidChange(keys: [String]) {
        guard host.isSyncEnabled, !keys.isEmpty else { return }
        pendingPush?.cancel()
        let delay = Self.debounceSeconds
        pendingPush = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self.syncNow(fetchRemote: false)
        }
    }

    /// Waits for a pending debounced push (and the sync it triggers).
    public func flushPendingPush() async {
        await pendingPush?.value
    }

    /// Full sync: reads iCloud and fetches the NAS, merges, applies and pushes.
    public func syncNow() async {
        await syncNow(fetchRemote: true)
    }

    /// The person signed in to the NAS: pull their settings first, then let server defaults fill gaps.
    public func remoteSignedIn() async {
        remoteUnavailable = false
        cachedRemote = nil
        await syncNow(fetchRemote: true)
        if host.isSyncEnabled { await serverDefaults?.applyServerDefaults() }
    }

    /// Deletes the NAS copy. Local settings and iCloud are untouched.
    public func resetRemoteCopy() async {
        do {
            try await remote.reset()
            cachedRemote = nil
            remoteStatus = .idle(lastSync: now())
        } catch {
            remoteStatus = .failed(Self.message(for: error))
        }
    }

    /// The "Sync settings" switch changed.
    public func syncEnabledDidChange() {
        if host.isSyncEnabled {
            refreshIdleStatuses()
            Task { [weak self] in await self?.syncNow() }
        } else {
            pendingPush?.cancel()
            cloudStatus = .off
            remoteStatus = .off
        }
    }

    // MARK: Sync

    private func refreshIdleStatuses() {
        guard host.isSyncEnabled else {
            cloudStatus = .off
            remoteStatus = .off
            return
        }
        cloudStatus = cloud.isAvailable ? .idle(lastSync: nil) : .unavailable(cloud.unavailableReason)
        remoteStatus = remote.isConfigured ? .idle(lastSync: nil) : .off
    }

    private func syncNow(fetchRemote: Bool) async {
        guard host.isSyncEnabled else {
            refreshIdleStatuses()
            return
        }
        if isSyncing {
            resyncRequested = true
            resyncNeedsFetch = resyncNeedsFetch || fetchRemote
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
    }

    private func performSync(fetchRemote: Bool) async {
        var local = tracker.blob(for: host.currentSettings, destination: .iCloud, device: deviceTag)
        var merged = local

        // iCloud (a synchronous local store). Never touched while unavailable.
        var cloudBlob: SettingsBlob?
        if cloud.isAvailable {
            cloudStatus = .syncing
            cloudBlob = cloud.read()
                .flatMap { try? SettingsBlobCodec.decode($0) }
                .map { SettingsSyncPolicy.projection(of: $0, for: .iCloud) }
            merged = SettingsMerge.merge(local: merged, remote: cloudBlob ?? SettingsBlob(), now: now()).merged
        } else {
            cloudStatus = .unavailable(cloud.unavailableReason)
        }

        // NAS fetch.
        var remoteSnapshot: SettingsRemoteSnapshot?
        let useRemote = remote.isConfigured && !remoteUnavailable
        if useRemote {
            remoteStatus = .syncing
            if let cached = cachedRemote, !fetchRemote {
                remoteSnapshot = cached
            } else {
                do {
                    remoteSnapshot = try await remote.fetch()
                } catch {
                    handleRemoteFailure(error)
                }
            }
        } else if !remote.isConfigured {
            remoteStatus = .off
        }
        if let snapshot = remoteSnapshot {
            let theirs = SettingsSyncPolicy.projection(of: snapshot.blob ?? SettingsBlob(), for: .nas)
            merged = SettingsMerge.merge(local: merged, remote: theirs, now: now()).merged
        }

        // Apply whatever beat the local copy.
        local = SettingsSyncPolicy.projection(of: local, for: .iCloud)
        let winners = merged.entries.filter { key, entry in
            guard let mine = local.entries[key] else { return true }
            return !mine.hasSameContent(as: entry)
        }
        if !winners.isEmpty {
            let result = tracker.applyRemote(entries: winners, to: host.currentSettings)
            if !result.appliedKeys.isEmpty {
                host.applyRemoteSettings(result.settings)
                lastAppliedKeys = result.appliedKeys
            }
            if !result.rejectedKeys.isEmpty {
                syncLog.notice("rejected \(result.rejectedKeys.count) remote settings keys")
            }
            for key in result.rejectedKeys { merged.entries[key] = local.entries[key] }
        }

        // Push iCloud.
        if cloud.isAvailable {
            let wanted = SettingsSyncPolicy.projection(of: merged, for: .iCloud)
            let stale = !(cloudBlob.map { wanted.hasSameContent(as: $0) } ?? wanted.isEmpty)
            if stale {
                do { cloud.write(try SettingsBlobCodec.encodeForUpload(wanted).data) } catch {
                    cloudStatus = .failed(Self.message(for: error))
                    return await finishRemote(merged: merged, snapshot: remoteSnapshot)
                }
            }
            cloudStatus = .idle(lastSync: now())
        }
        await finishRemote(merged: merged, snapshot: remoteSnapshot)
    }

    /// Pushes the merged blob to the NAS, merging and retrying on 409.
    private func finishRemote(merged: SettingsBlob, snapshot: SettingsRemoteSnapshot?) async {
        guard var current = snapshot else { return }
        var blob = SettingsSyncPolicy.projection(of: merged, for: .nas)
        var attempts = 0
        while true {
            let raw = current.blob ?? SettingsBlob()
            let theirs = SettingsSyncPolicy.projection(of: raw, for: .nas)
            let result = SettingsMerge.merge(local: blob, remote: theirs, now: now())
            blob = result.merged
            // A copy holding keys the NAS must not carry is also stale: rewriting it removes them.
            let carriesForeignKeys = theirs.entries.count != raw.entries.count
            guard result.remoteIsStale || carriesForeignKeys else {
                cachedRemote = current
                remoteStatus = .idle(lastSync: now())
                return
            }
            do {
                let upload = try SettingsBlobCodec.encodeForUpload(blob)
                let revision = try await remote.put(baseRevision: current.revision, blob: blob)
                if !upload.droppedKeys.isEmpty { syncLog.notice("NAS upload dropped oversize keys") }
                cachedRemote = SettingsRemoteSnapshot(revision: revision, blob: blob)
                remoteStatus = .idle(lastSync: now())
                return
            } catch SettingsRemoteError.conflict(let latest) {
                attempts += 1
                guard attempts < Self.maxConflictRetries else {
                    cachedRemote = nil
                    remoteStatus = .failed("The NAS settings changed too often; try again")
                    return
                }
                current = SettingsRemoteSnapshot(
                    revision: latest.revision,
                    blob: latest.blob.map { SettingsSyncPolicy.projection(of: $0, for: .nas) })
            } catch {
                handleRemoteFailure(error)
                return
            }
        }
    }

    private func handleRemoteFailure(_ error: Error) {
        cachedRemote = nil
        if case SettingsRemoteError.serverTooOld = error {
            remoteUnavailable = true
            remoteStatus = .unavailable("This NAS server does not support settings sync yet")
        } else {
            remoteStatus = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: Error) -> String {
        switch error {
        case SettingsRemoteError.rejected: "The NAS did not accept the sign-in"
        case SettingsRemoteError.failed(let message): message
        case SettingsBlobError.tooLarge: "Settings are too large to sync"
        default: "Sync failed"
        }
    }
}
