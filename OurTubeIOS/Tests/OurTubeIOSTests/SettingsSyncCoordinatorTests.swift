import Foundation
import Testing

@testable import OurTubeIOSCore

@MainActor
private final class FakeHost: SettingsSyncHost {
    var currentSettings = AppSettings()
    var isSyncEnabled = true
    private(set) var applyCount = 0

    func applyRemoteSettings(_ settings: AppSettings) {
        currentSettings = settings
        applyCount += 1
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private var slept: [TimeInterval] = []

    func add(_ item: String) { lock.withLock { items.append(item) } }
    func addSleep(_ seconds: TimeInterval) { lock.withLock { slept.append(seconds) } }
    var events: [String] { lock.withLock { items } }
    var sleeps: [TimeInterval] { lock.withLock { slept } }
}

private struct RecordingDefaults: SettingsServerDefaultsApplying {
    let recorder: Recorder
    let remote: FakeRemoteStore
    // swiftlint:disable:next async_without_await
    func applyServerDefaults(onlyForKeys unstampedKeys: Set<String>) async {
        recorder.add(
            "defaults after \(remote.fetchCount) fetch(es), playbackSpeed unstamped=\(unstampedKeys.contains("playbackSpeed"))")
    }
}

@MainActor
private struct Env {
    let host = FakeHost()
    let stamping: InMemoryStamping
    let clock: SyncTestClock
    let recorder = Recorder()
    let cloud: FakeCloudStore
    let remote: FakeRemoteStore
    let coordinator: SettingsSyncCoordinator

    init(
        cloud: FakeCloudStore = FakeCloudStore(), remote: FakeRemoteStore = FakeRemoteStore(), defaults: Bool = false,
        migrated: Bool = true, clock: SyncTestClock = SyncTestClock()
    ) {
        self.cloud = cloud
        self.remote = remote
        self.clock = clock
        stamping = InMemoryStamping(migrated: migrated)
        let clock = clock
        let recorder = recorder
        let tracker = SettingsChangeTracker(stamping: stamping, now: { clock.now })
        coordinator = SettingsSyncCoordinator(
            host: host, tracker: tracker, cloud: cloud, remote: remote,
            serverDefaults: defaults ? RecordingDefaults(recorder: recorder, remote: remote) : nil,
            deviceTag: "t", now: { clock.now },
            sleep: { seconds in
                recorder.addSleep(seconds)
                try Task.checkCancellation()
            })
    }

    /// The user changes a setting: mutate, stamp, and tell the coordinator.
    func userChange(_ mutate: (inout AppSettings) -> Void) {
        let old = host.currentSettings
        var new = old
        mutate(&new)
        host.currentSettings = new
        let keys = SettingsChangeTracker(stamping: stamping, now: { clock.now }).record(old: old, new: new)
        coordinator.localDidChange(keys: keys)
    }

    var ms: Int64 { SettingsChangeTracker.milliseconds(clock.now) }
}

private func entry(_ value: JSONValue, _ stamp: Int64) -> SettingsEntry {
    SettingsEntry(value: value, stamp: stamp)
}

@MainActor
@Suite("SettingsSyncCoordinator")
struct SettingsSyncCoordinatorTests {
    @Test("A local change pushes once, after the 3 second debounce")
    func debouncedPush() async throws {
        let env = Env()
        env.userChange { $0.playbackSpeed = 2 }
        #expect(env.remote.putCount == 0)  // nothing before the debounce elapsed
        await env.coordinator.flushPendingPush()
        #expect(env.recorder.sleeps == [3])
        #expect(env.remote.putCount == 1)
        #expect(env.cloud.writeCount == 1)
        let uploaded = try #require(env.remote.current.blob)
        #expect(uploaded.entries["playbackSpeed"]?.value == .number(2))
        #expect(env.remote.current.revision == 1)
        #expect(env.coordinator.remoteStatus == .idle(lastSync: env.clock.now))
        #expect(env.coordinator.cloudStatus == .idle(lastSync: env.clock.now))
    }

    @Test("Two quick changes coalesce into one push carrying both")
    func coalesce() async throws {
        let env = Env()
        env.userChange { $0.playbackSpeed = 2 }
        env.userChange { $0.hideShorts = true }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.putCount == 1)
        #expect(env.cloud.writeCount == 1)
        let uploaded = try #require(env.remote.current.blob)
        #expect(Set(uploaded.entries.keys) == ["playbackSpeed", "hideShorts"])
    }

    @Test("An unchanged blob is not pushed again")
    func noRedundantPush() async {
        let env = Env()
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        await env.coordinator.syncNow()
        #expect(env.remote.putCount == 1)
        #expect(env.cloud.writeCount == 1)
    }

    @Test("A change arriving from iCloud merges and applies, and its stamp is the remote one")
    func cloudChangeApplies() async throws {
        let env = Env(remote: FakeRemoteStore(configured: false))
        env.coordinator.start()
        await env.coordinator.startupSync?.value
        try env.cloud.deliver(SettingsBlob(entries: ["themeName": entry(.string("Dark"), env.ms - 1_000)]))
        env.cloud.finish()
        await env.coordinator.cloudObservation?.value
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.themeName == .dark)
        #expect(env.stamping.readStamps()["themeName"] == env.ms - 1_000)
        #expect(env.coordinator.lastAppliedKeys == ["themeName"])
    }

    @Test("A newer local change beats an older cloud value")
    func localNewerWins() async throws {
        let cloudBlob = SettingsBlob(entries: ["themeName": entry(.string("Light"), 1_000)])
        let env = Env(cloud: FakeCloudStore(data: try SettingsBlobCodec.encode(cloudBlob)))
        env.userChange { $0.themeName = .dark }
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.themeName == .dark)
        let stored = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(stored.entries["themeName"]?.value == .string("Dark"))
    }

    @Test("A 409 merges the returned blob and retries")
    func conflictRetries() async throws {
        let theirs = SettingsBlob(entries: ["hideShorts": entry(.bool(true), 5)])
        let env = Env(remote: FakeRemoteStore(revision: 1, blob: SettingsBlob()))
        env.remote.queueConflict(SettingsRemoteSnapshot(revision: 4, blob: theirs))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.putCount == 2)
        let final = try #require(env.remote.current.blob)
        #expect(Set(final.entries.keys) == ["playbackSpeed", "hideShorts"])
        #expect(env.remote.current.revision == 5)
        #expect(env.coordinator.remoteStatus == .idle(lastSync: env.clock.now))
    }

    @Test("Three conflicts in a row give up with .failed")
    func conflictGivesUp() async {
        let env = Env(remote: FakeRemoteStore(revision: 1, blob: SettingsBlob()))
        for revision in 2...4 {
            env.remote.queueConflict(
                SettingsRemoteSnapshot(
                    revision: revision, blob: SettingsBlob(entries: ["hideShorts": entry(.bool(true), Int64(revision))])))
        }
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.putCount == 3)
        guard case .failed = env.coordinator.remoteStatus else {
            Issue.record("expected failed, got \(env.coordinator.remoteStatus)")
            return
        }
    }

    @Test("First launch with empty local and populated cloud applies everything and uploads nothing")
    func firstLaunchRestore() async throws {
        let cloudBlob = SettingsBlob(entries: [
            "playbackSpeed": entry(.number(1.5), 100), "hideShorts": entry(.bool(true), 200),
        ])
        let env = Env(
            cloud: FakeCloudStore(data: try SettingsBlobCodec.encode(cloudBlob)), remote: FakeRemoteStore(configured: false))
        env.coordinator.start()
        await env.coordinator.startupSync?.value
        #expect(env.host.currentSettings.playbackSpeed == 1.5)
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.cloud.writeCount == 0)
        #expect(env.stamping.readStamps() == ["playbackSpeed": 100, "hideShorts": 200])
    }

    @Test("First launch with iCloud empty uploads nothing, then the initial sync arrives and applies")
    func initialSyncArrivesLater() async throws {
        let env = Env(remote: FakeRemoteStore(configured: false))
        env.coordinator.start()
        await env.coordinator.startupSync?.value
        #expect(env.cloud.writeCount == 0)
        #expect(env.host.applyCount == 0)
        try env.cloud.deliver(SettingsBlob(entries: ["hideShorts": entry(.bool(true), 50)]))
        env.cloud.finish()
        await env.coordinator.cloudObservation?.value
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.cloud.writeCount == 0)
    }

    @Test("A change made in the first seconds is newer than the restored value and wins")
    func earlyChangeWins() async throws {
        let env = Env(remote: FakeRemoteStore(configured: false))
        env.userChange { $0.hideShorts = false }  // no-op, stamps nothing
        env.userChange { $0.playbackSpeed = 2 }
        try env.cloud.deliver(SettingsBlob(entries: ["playbackSpeed": entry(.number(0.5), env.ms - 5_000)]))
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.playbackSpeed == 2)
    }

    @Test("Cloud unavailable: the NAS still syncs, the cloud store is never called, status is unavailable")
    func cloudUnavailable() async throws {
        let remoteBlob = SettingsBlob(entries: ["hideShorts": entry(.bool(true), 10)])
        let env = Env(cloud: FakeCloudStore(available: false), remote: FakeRemoteStore(revision: 2, blob: remoteBlob))
        env.coordinator.start()
        await env.coordinator.startupSync?.value
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.hideShorts)  // pulled from the NAS
        #expect(env.remote.putCount == 1)  // pushed to the NAS
        #expect(env.cloud.readCount == 0)
        #expect(env.cloud.writeCount == 0)
        #expect(env.cloudStatusIsUnavailable)
        #expect(env.cloudObservationIsNil)
    }

    @Test("Remote not configured: iCloud only, NAS never called")
    func remoteNotConfigured() async {
        let env = Env(remote: FakeRemoteStore(configured: false))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.cloud.writeCount == 1)
        #expect(env.remote.fetchCount == 0 && env.remote.putCount == 0)
        #expect(env.coordinator.remoteStatus == .off)
    }

    @Test("Sign-in pulls the NAS before server defaults apply")
    func signInOrder() async {
        let remoteBlob = SettingsBlob(entries: ["themeName": entry(.string("Dark"), 10)])
        let env = Env(remote: FakeRemoteStore(revision: 3, blob: remoteBlob), defaults: true)
        await env.coordinator.remoteSignedIn()
        #expect(env.host.currentSettings.themeName == .dark)
        #expect(env.recorder.events == ["defaults after 1 fetch(es), playbackSpeed unstamped=true"])
    }

    @Test("A server without the route makes the NAS unavailable and is not retried")
    func serverTooOld() async {
        let env = Env()
        env.remote.failFetch(with: .serverTooOld)
        await env.coordinator.syncNow()
        await env.coordinator.syncNow()
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.fetchCount == 1)
        #expect(env.remote.putCount == 0)
        guard case .unavailable = env.coordinator.remoteStatus else {
            Issue.record("expected unavailable, got \(env.coordinator.remoteStatus)")
            return
        }
        #expect(env.cloud.writeCount == 1)  // iCloud keeps working
    }

    @Test("Signing in again after a too-old server retries the NAS once")
    func signInResetsUnavailable() async {
        let env = Env()
        env.remote.failFetch(with: .serverTooOld)
        await env.coordinator.syncNow()
        env.remote.failFetch(with: nil)
        await env.coordinator.remoteSignedIn()
        #expect(env.remote.fetchCount == 2)
        #expect(env.coordinator.remoteStatus == .idle(lastSync: env.clock.now))
    }

    @Test("A rejected token shows .failed and does not stop iCloud")
    func rejected() async {
        let env = Env()
        env.remote.failFetch(with: .rejected)
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        guard case .failed = env.coordinator.remoteStatus else {
            Issue.record("expected failed")
            return
        }
        #expect(env.cloud.writeCount == 1)
    }

    @Test("Disabling the sync flag stops pushes and pulls")
    func disabled() async {
        let env = Env()
        env.host.isSyncEnabled = false
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        await env.coordinator.syncNow()
        await env.coordinator.remoteSignedIn()
        #expect(env.remote.fetchCount == 0 && env.remote.putCount == 0)
        #expect(env.cloud.readCount == 0 && env.cloud.writeCount == 0)
        #expect(env.recorder.sleeps.isEmpty)
        #expect(env.coordinator.cloudStatus == .off && env.coordinator.remoteStatus == .off)
    }

    @Test("Secrets and device-local keys never reach either store, and a remote copy of them is ignored")
    func secretsStayLocal() async throws {
        let hostile = SettingsBlob(entries: [
            "settingsPINHash": entry(.string("evil"), 9_999_999_999_999),
            "gridColumnsPortrait": entry(.number(3), 9_999_999_999_999),
            "ytDlpServerURL": entry(.string("https://evil.example.com"), 9_999_999_999_999),
        ])
        let env = Env(remote: FakeRemoteStore(revision: 1, blob: hostile))
        env.host.currentSettings.settingsPINHash = "my-pin-hash"
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.settingsPINHash == "my-pin-hash")
        #expect(env.host.currentSettings.gridColumnsPortrait == AppSettings().gridColumnsPortrait)
        #expect(env.host.currentSettings.ytDlpServerURL == nil)  // class I from the NAS is not accepted
        let nasText = String(bytes: try SettingsBlobCodec.encode(try #require(env.remote.current.blob)), encoding: .utf8) ?? ""
        let cloudText = String(bytes: try #require(env.cloud.stored), encoding: .utf8) ?? ""
        for text in [nasText, cloudText] {
            #expect(!text.contains("my-pin-hash") && !text.contains("settingsPINHash"))
            #expect(!text.contains("evil"))
        }
    }

    @Test("Resetting the NAS copy clears the remote and leaves local settings alone")
    func resetRemote() async {
        let env = Env(remote: FakeRemoteStore(revision: 4, blob: SettingsBlob(entries: ["a": entry(.null, 1)])))
        env.host.currentSettings.playbackSpeed = 2
        await env.coordinator.resetRemoteCopy()
        #expect(env.remote.current == SettingsRemoteSnapshot(revision: 0, blob: nil))
        #expect(env.host.currentSettings.playbackSpeed == 2)
    }
}

@MainActor
@Suite("SettingsSyncCoordinator safety")
struct SettingsSyncCoordinatorSafetyTests {
    private func cloudData(_ blob: SettingsBlob) throws -> Data { try SettingsBlobCodec.encode(blob) }

    // MARK: Unreadable and newer copies are never overwritten

    @Test("An unreadable iCloud copy is not overwritten; the NAS still syncs")
    func unreadableCloud() async {
        let garbage = Data("{not json".utf8)
        let env = Env(cloud: FakeCloudStore(data: garbage))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.cloud.writeCount == 0)
        #expect(env.cloud.stored == garbage)
        guard case .failed = env.coordinator.cloudStatus else {
            Issue.record("expected failed")
            return
        }
        #expect(env.remote.putCount == 1)
    }

    @Test("An unreadable NAS copy is not overwritten; iCloud still syncs")
    func unreadableRemote() async {
        let env = Env()
        env.remote.failFetch(with: .unreadable)
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.putCount == 0)
        guard case .failed = env.coordinator.remoteStatus else {
            Issue.record("expected failed")
            return
        }
        #expect(env.cloud.writeCount == 1)
    }

    @Test("A store with a newer schema is read but never written; the other store is still written")
    func newerSchemaReadOnly() async throws {
        let newer = SettingsBlob(schema: 2, entries: ["themeName": entry(.string("Dark"), 50)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(newer)), remote: FakeRemoteStore(revision: 3, blob: newer))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.themeName == .dark)  // still read
        #expect(env.cloud.writeCount == 0)
        #expect(env.remote.putCount == 0)
        guard case .failed = env.coordinator.cloudStatus, case .failed = env.coordinator.remoteStatus else {
            Issue.record("expected both failed")
            return
        }
    }

    @Test("Newer schema on one store only: the other store is written with this app's schema")
    func newerSchemaOneSide() async throws {
        let env = Env(remote: FakeRemoteStore(revision: 1, blob: SettingsBlob(schema: 2)))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        #expect(env.remote.putCount == 0)
        let stored = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(stored.schema == SettingsBlob.currentSchema)
    }

    @Test("Unknown keys stay in the store they came from and are not copied to the other")
    func unknownKeysStayPut() async throws {
        let nasOnly = SettingsBlob(
            entries: ["nasFuture": SettingsEntry(value: .bool(true), stamp: 5, extras: ["n": .number(1)])], extras: ["x": .null])
        let cloudOnly = SettingsBlob(entries: ["cloudFuture": entry(.number(7), 6)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(cloudOnly)), remote: FakeRemoteStore(revision: 1, blob: nasOnly))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        let nas = try #require(env.remote.current.blob)
        #expect(nas.entries["nasFuture"]?.extras["n"] == .number(1))
        #expect(nas.extras["x"] == .null)
        #expect(nas.entries["cloudFuture"] == nil)
        let inCloud = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(inCloud.entries["cloudFuture"] != nil)
        #expect(inCloud.entries["nasFuture"] == nil)
        #expect(nas.entries["playbackSpeed"] != nil && inCloud.entries["playbackSpeed"] != nil)
    }

    @Test("A malformed entry is reported and kept; other entries still apply")
    func malformedEntry() async throws {
        let json = #"{"schema":1,"entries":{"playbackSpeed":{"v":1.5,"t":100},"hideShorts":{"v":true},"zzz":3}}"#
        let env = Env(cloud: FakeCloudStore(data: Data(json.utf8)), remote: FakeRemoteStore(configured: false))
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.playbackSpeed == 1.5)
        #expect(env.coordinator.lastRejectedKeys == ["hideShorts"])
        #expect(!env.host.currentSettings.hideShorts)
        // iCloud was not rewritten in a way that drops the malformed entries.
        let stored = env.cloud.stored.flatMap { try? SettingsBlobCodec.decode($0) } ?? SettingsBlob()
        #expect(stored.malformedEntries["zzz"] == .number(3))
    }

    @Test("Out-of-range remote values are rejected and reported")
    func rangeRejected() async throws {
        let blob = SettingsBlob(entries: ["playbackSpeed": entry(.number(99), 5), "seekBackSeconds": entry(.number(0), 5)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(blob)), remote: FakeRemoteStore(configured: false))
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.playbackSpeed == AppSettings().playbackSpeed)
        #expect(env.coordinator.lastRejectedKeys == ["playbackSpeed", "seekBackSeconds"])
    }

    // MARK: Races

    @Test("A local edit made while the NAS fetch is in flight is not overwritten")
    func localEditDuringFetch() async throws {
        let theirs = SettingsBlob(entries: ["playbackSpeed": entry(.number(1.25), 1_000)])
        let remote = FakeRemoteStore(revision: 1, blob: theirs)
        let gate = AsyncGate()
        remote.fetchGate = gate
        let env = Env(remote: remote)
        let sync = Task { await env.coordinator.syncNow() }
        await gate.waitUntilEntered()
        env.clock.advance(60)
        env.userChange { $0.playbackSpeed = 2 }  // newer than the remote's stamp
        gate.open()
        await sync.value
        await env.coordinator.flushPendingPush()
        #expect(env.host.currentSettings.playbackSpeed == 2)
        #expect(env.remote.current.blob?.entries["playbackSpeed"]?.value == .number(2))
    }

    @Test("An iCloud value that arrives while the NAS fetch is in flight is not clobbered")
    func cloudChangeDuringFetch() async throws {
        let remote = FakeRemoteStore(revision: 1, blob: SettingsBlob(entries: ["hideShorts": entry(.bool(true), 10)]))
        let gate = AsyncGate()
        remote.fetchGate = gate
        let env = Env(remote: remote)
        let sync = Task { await env.coordinator.syncNow() }
        await gate.waitUntilEntered()
        try env.cloud.deliver(SettingsBlob(entries: ["themeName": entry(.string("Dark"), env.ms + 1_000)]))
        gate.open()
        await sync.value
        #expect(env.host.currentSettings.themeName == .dark)
        let stored = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(stored.entries["themeName"]?.value == .string("Dark"))
        #expect(stored.entries["hideShorts"]?.value == .bool(true))
    }

    @Test("A debounce restart does not cancel a sync that is already running")
    func debounceRestartKeepsSync() async {
        let remote = FakeRemoteStore()
        let gate = AsyncGate()
        remote.fetchGate = gate
        let env = Env(remote: remote)
        env.userChange { $0.playbackSpeed = 2 }
        await gate.waitUntilEntered()
        env.userChange { $0.hideShorts = true }  // restarts the debounce while the first sync is in flight
        gate.open()
        gate.open()
        await env.coordinator.flushPendingPush()
        #expect(env.coordinator.remoteStatus == .idle(lastSync: env.clock.now))
        #expect(env.remote.current.blob?.entries["hideShorts"] != nil)
    }

    @Test("Turning sync off mid-sync leaves both statuses off and writes nothing")
    func disableMidSync() async {
        let remote = FakeRemoteStore()
        let gate = AsyncGate()
        remote.fetchGate = gate
        let env = Env(remote: remote)
        env.userChange { $0.playbackSpeed = 2 }
        let sync = Task { await env.coordinator.syncNow() }
        await gate.waitUntilEntered()
        env.host.isSyncEnabled = false
        env.coordinator.syncEnabledDidChange()
        gate.open()
        await sync.value
        #expect(env.coordinator.cloudStatus == .off && env.coordinator.remoteStatus == .off)
        #expect(env.remote.putCount == 0 && env.cloud.writeCount == 0)
    }

    @Test("stop() cancels the iCloud observer")
    func stopCancels() {
        let env = Env(remote: FakeRemoteStore(configured: false))
        env.coordinator.start()
        env.coordinator.stop()
        #expect(env.coordinator.cloudObservation == nil)
    }

    // MARK: Server defaults

    @Test("A failed NAS fetch applies no server defaults")
    func failedFetchNoDefaults() async {
        let env = Env(defaults: true)
        env.remote.failFetch(with: .failed("offline"))
        await env.coordinator.remoteSignedIn()
        #expect(env.recorder.events.isEmpty)
    }

    @Test("Sign-in during a running sync waits for it, pulls again, then applies defaults to unstamped keys only")
    func signInWaitsForRunningSync() async {
        let remote = FakeRemoteStore(revision: 2, blob: SettingsBlob(entries: ["themeName": entry(.string("Dark"), 5)]))
        let gate = AsyncGate()
        remote.fetchGate = gate
        let env = Env(remote: remote, defaults: true)
        env.userChange { $0.playbackSpeed = 2 }  // stamped: must not be offered to the defaults applier
        env.coordinator.stop()  // drop the debounce; only the explicit sync runs
        let running = Task { await env.coordinator.syncNow() }
        await gate.waitUntilEntered()
        let signIn = Task { await env.coordinator.remoteSignedIn() }
        gate.open()
        gate.open()
        await running.value
        await signIn.value
        #expect(env.recorder.events == ["defaults after 2 fetch(es), playbackSpeed unstamped=false"])
        #expect(env.host.currentSettings.themeName == .dark)
    }

    // MARK: Size cap

    @Test("Over the cap: the NAS gets the trimmed blob and a second sync does not rewrite either store")
    func oversizeTrimmed() async throws {
        let env = Env()
        env.userChange {
            for index in 0..<2_500 { $0.blockedChannels["UC\(index)"] = String(repeating: "n", count: 40) }
            $0.playbackSpeed = 2
        }
        await env.coordinator.flushPendingPush()
        let uploaded = try #require(env.remote.current.blob)
        #expect(uploaded.entries["blockedChannels"] == nil)
        #expect(uploaded.entries["playbackSpeed"] != nil)
        #expect(env.coordinator.remoteStatus == .idle(lastSync: env.clock.now))
        let (puts, writes) = (env.remote.putCount, env.cloud.writeCount)
        await env.coordinator.syncNow()
        await env.coordinator.syncNow()
        #expect(env.remote.putCount == puts && env.cloud.writeCount == writes)
        #expect(env.host.currentSettings.blockedChannels.count == 2_500)  // local copy is untouched
    }

    // MARK: Clock skew

    @Test("Two devices more than 5 minutes apart settle after a bounded number of writes")
    func skewTerminates() async {
        let cloud = FakeCloudStore()
        let base = SyncTestClock()
        let fast = SyncTestClock(base.now.addingTimeInterval(600))
        let deviceA = Env(cloud: cloud, remote: FakeRemoteStore(configured: false), clock: fast)
        let deviceB = Env(cloud: cloud, remote: FakeRemoteStore(configured: false), clock: base)
        deviceA.userChange { $0.playbackSpeed = 2 }
        deviceA.coordinator.stop()
        var writesPerRound: [Int] = []
        for _ in 0..<5 {
            let before = cloud.writeCount
            await deviceA.coordinator.syncNow()
            await deviceB.coordinator.syncNow()
            writesPerRound.append(cloud.writeCount - before)
        }
        #expect(cloud.writeCount <= 3, "writes: \(writesPerRound)")
        #expect(writesPerRound.suffix(2) == [0, 0], "writes: \(writesPerRound)")
        #expect(deviceB.host.currentSettings.playbackSpeed == 2)
    }

    // MARK: Server address from iCloud

    @Test("An iCloud server address replacing a different local one waits for confirmation")
    func addressNeedsConfirmation() async throws {
        let hostile = SettingsBlob(entries: ["ytDlpServerURL": entry(.string("https://evil.example.com"), env0 + 1)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(hostile)), remote: FakeRemoteStore(configured: false))
        env.host.currentSettings.ytDlpServerURL = URL(string: "https://nas.example.com")
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.ytDlpServerURL == URL(string: "https://nas.example.com"))
        #expect(env.coordinator.pendingConfirmation == ["ytDlpServerURL"])
        env.coordinator.confirmReplacing(keys: ["ytDlpServerURL"])
        #expect(env.host.currentSettings.ytDlpServerURL == URL(string: "https://evil.example.com"))
        #expect(env.coordinator.pendingConfirmation.isEmpty)
    }

    @Test("An iCloud server address is applied automatically when there is none locally")
    func addressAppliedWhenEmpty() async throws {
        let blob = SettingsBlob(entries: ["ytDlpServerURL": entry(.string("https://nas.example.com"), env0 + 1)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(blob)), remote: FakeRemoteStore(configured: false))
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.ytDlpServerURL == URL(string: "https://nas.example.com"))
        #expect(env.coordinator.pendingConfirmation.isEmpty)
    }

    @Test("A legitimate newer-build value this app rejects is left alone in its store and does not ping-pong")
    func rejectedValueNotPingPonged() async throws {
        // 99 is out of range for this build; a newer build may allow it. It is newer than our own entry.
        let theirs = SettingsBlob(entries: ["playbackSpeed": entry(.number(99), 5_000)])
        let cloudData = try cloudData(theirs)
        let env = Env(cloud: FakeCloudStore(data: cloudData), remote: FakeRemoteStore(revision: 1, blob: SettingsBlob()))
        env.stamping.writeStamps(["playbackSpeed": 10])
        env.host.currentSettings.playbackSpeed = 1.5
        await env.coordinator.syncNow()
        #expect(env.cloud.stored == cloudData)  // untouched: not reverted to 1.5, not deleted
        #expect(env.cloud.writeCount == 0)
        #expect(env.host.currentSettings.playbackSpeed == 1.5)
        #expect(env.remote.current.blob?.entries["playbackSpeed"]?.value == .number(1.5))  // store lacking it gets local
        let (writes, puts) = (env.cloud.writeCount, env.remote.putCount)
        await env.coordinator.syncNow()
        await env.coordinator.syncNow()
        #expect(env.cloud.writeCount == writes && env.remote.putCount == puts)
        #expect(env.coordinator.lastRejectedKeys == ["playbackSpeed"])
    }

    @Test("Declining a server-address replacement is remembered for that value")
    func declineAddress() async throws {
        let blob = SettingsBlob(entries: ["ytDlpServerURL": entry(.string("https://other.example.com"), env0 + 1)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(blob)), remote: FakeRemoteStore(configured: false))
        env.host.currentSettings.ytDlpServerURL = URL(string: "https://nas.example.com")
        await env.coordinator.syncNow()
        #expect(env.coordinator.pendingConfirmation == ["ytDlpServerURL"])
        env.coordinator.declineReplacing(keys: ["ytDlpServerURL"])
        await env.coordinator.syncNow()
        #expect(env.coordinator.pendingConfirmation.isEmpty)
        #expect(env.host.currentSettings.ytDlpServerURL == URL(string: "https://nas.example.com"))
    }

    @Test("confirmReplacing does nothing while sync is off")
    func confirmWhileOff() async throws {
        let blob = SettingsBlob(entries: ["ytDlpServerURL": entry(.string("https://other.example.com"), env0 + 1)])
        let env = Env(cloud: FakeCloudStore(data: try cloudData(blob)), remote: FakeRemoteStore(configured: false))
        env.host.currentSettings.ytDlpServerURL = URL(string: "https://nas.example.com")
        await env.coordinator.syncNow()
        env.host.isSyncEnabled = false
        env.coordinator.confirmReplacing(keys: ["ytDlpServerURL"])
        #expect(env.host.currentSettings.ytDlpServerURL == URL(string: "https://nas.example.com"))
    }

    @Test("A cancelled NAS fetch is not reported as a failure")
    func cancelledFetch() async {
        let env = Env()
        env.remote.failFetchWithCancellation()
        await env.coordinator.syncNow()
        if case .failed = env.coordinator.remoteStatus { Issue.record("cancellation shown as failure") }
    }

    @Test("A restored value with a clamped local stamp does not repeat the restored list every sync")
    func clampedLocalNotReapplied() async throws {
        let env = Env(remote: FakeRemoteStore(configured: false))
        let future = env.ms + 3_600_000
        env.stamping.writeStamps(["hideShorts": future])
        env.host.currentSettings.hideShorts = true
        await env.coordinator.syncNow()
        let applied = env.host.applyCount
        await env.coordinator.syncNow()
        await env.coordinator.syncNow()
        #expect(env.host.applyCount == applied)
    }

    // MARK: Upgrade migration

    @Test("First sync of an installed app stamps customised settings so they upload and beat an older remote")
    func migrationUploads() async {
        let remote = FakeRemoteStore(revision: 1, blob: SettingsBlob(entries: ["hideShorts": entry(.bool(false), 5)]))
        let env = Env(remote: remote, migrated: false)
        env.host.currentSettings.hideShorts = true  // customised before sync existed, no stamp
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.remote.current.blob?.entries["hideShorts"]?.value == .bool(true))
        #expect(env.stamping.readStamps()["hideShorts"] != nil)
        #expect(env.stamping.isMigrationDone())
    }

    @Test("Upgrade: settings equal to the defaults stay unstamped, so a reinstall restores from the remote")
    func migrationLeavesDefaults() async {
        let remote = FakeRemoteStore(revision: 1, blob: SettingsBlob(entries: ["hideShorts": entry(.bool(true), 5)]))
        let env = Env(remote: remote, migrated: false)
        await env.coordinator.syncNow()
        #expect(env.stamping.readStamps().keys.contains("hideShorts"))  // stamped by the remote apply, with its own stamp
        #expect(env.stamping.readStamps()["hideShorts"] == 5)
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.cloud.stored.flatMap { try? SettingsBlobCodec.decode($0) }?.entries.count == 1)
    }
}

/// A stamp comfortably in the future of the shared test clock's start (2027-01-15).
private let env0: Int64 = 1_800_000_000_000

@MainActor
extension Env {
    fileprivate var cloudStatusIsUnavailable: Bool {
        if case .unavailable = coordinator.cloudStatus { return true }
        return false
    }
    fileprivate var cloudObservationIsNil: Bool { coordinator.cloudObservation == nil }
}
