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
    func applyServerDefaults() async {
        recorder.add("defaults after \(remote.fetchCount) fetch(es)")
    }
}

@MainActor
private struct Env {
    let host = FakeHost()
    let stamping = InMemoryStamping()
    let clock = SyncTestClock()
    let recorder = Recorder()
    let cloud: FakeCloudStore
    let remote: FakeRemoteStore
    let coordinator: SettingsSyncCoordinator

    init(cloud: FakeCloudStore = FakeCloudStore(), remote: FakeRemoteStore = FakeRemoteStore(), defaults: Bool = false) {
        self.cloud = cloud
        self.remote = remote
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
        #expect(env.recorder.events == ["defaults after 1 fetch(es)"])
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

    @Test("Unknown keys from a newer version are kept and written back to both stores")
    func unknownRoundTrip() async throws {
        let future = SettingsBlob(
            schema: 2, entries: ["fromTheFuture": entry(.object(["x": .number(1)]), 10)], extras: ["flags": .number(1)])
        let env = Env(remote: FakeRemoteStore(revision: 1, blob: future))
        env.userChange { $0.playbackSpeed = 2 }
        await env.coordinator.flushPendingPush()
        let uploaded = try #require(env.remote.current.blob)
        #expect(uploaded.entries["fromTheFuture"]?.value == .object(["x": .number(1)]))
        #expect(uploaded.entries["playbackSpeed"] != nil)
        #expect(uploaded.schema == 2)
        #expect(uploaded.extras["flags"] == .number(1))
        let inCloud = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(inCloud.entries["fromTheFuture"] != nil)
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
extension Env {
    fileprivate var cloudStatusIsUnavailable: Bool {
        if case .unavailable = coordinator.cloudStatus { return true }
        return false
    }
    fileprivate var cloudObservationIsNil: Bool { coordinator.cloudObservation == nil }
}
