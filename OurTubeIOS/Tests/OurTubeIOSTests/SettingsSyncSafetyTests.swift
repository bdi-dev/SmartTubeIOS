import Foundation
import Testing

@testable import OurTubeIOSCore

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
        let env = Env(
            cloud: FakeCloudStore(data: try cloudData(newer)), remote: FakeRemoteStore(revision: 3, blob: newer))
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
            entries: ["nasFuture": SettingsEntry(value: .bool(true), stamp: 5, extras: ["n": .number(1)])],
            extras: ["x": .null])
        let cloudOnly = SettingsBlob(entries: ["cloudFuture": entry(.number(7), 6)])
        let env = Env(
            cloud: FakeCloudStore(data: try cloudData(cloudOnly)), remote: FakeRemoteStore(revision: 1, blob: nasOnly))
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
        let blob = SettingsBlob(entries: [
            "playbackSpeed": entry(.number(99), 5), "seekBackSeconds": entry(.number(0), 5),
        ])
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
        let env = Env(
            cloud: FakeCloudStore(data: cloudData), remote: FakeRemoteStore(revision: 1, blob: SettingsBlob()))
        env.stamping.writeStamps(["playbackSpeed": 10])
        env.host.currentSettings.playbackSpeed = 1.5
        await env.coordinator.syncNow()
        // Written once, to mark whose copy it is; the entry is not reverted to 1.5 and not deleted.
        let stored = try SettingsBlobCodec.decode(try #require(env.cloud.stored))
        #expect(stored.entries == theirs.entries)
        #expect(env.cloud.writeCount == 1)
        #expect(env.host.currentSettings.playbackSpeed == 1.5)
        // store lacking it gets local
        #expect(env.remote.current.blob?.entries["playbackSpeed"]?.value == .number(1.5))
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

    @Test("First sync of an installed app uploads customised settings where the copy has none")
    func migrationUploads() async {
        let remote = FakeRemoteStore(revision: 1, blob: SettingsBlob(entries: ["themeName": entry(.string("Dark"), 5)]))
        let env = Env(remote: remote, migrated: false)
        env.host.currentSettings.hideShorts = true  // customised before sync existed, no stamp
        await env.coordinator.syncNow()
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.remote.current.blob?.entries["hideShorts"]?.value == .bool(true))
        #expect(env.stamping.readStamps()["hideShorts"] == SettingsChangeTracker.migrationStamp)
        #expect(env.stamping.isMigrationDone())
    }

    @Test("Upgrade: settings equal to the defaults stay unstamped, so a reinstall restores from the remote")
    func migrationLeavesDefaults() async {
        let remote = FakeRemoteStore(revision: 1, blob: SettingsBlob(entries: ["hideShorts": entry(.bool(true), 5)]))
        let env = Env(remote: remote, migrated: false)
        await env.coordinator.syncNow()
        // stamped by the remote apply, with its own stamp
        #expect(env.stamping.readStamps().keys.contains("hideShorts"))
        #expect(env.stamping.readStamps()["hideShorts"] == 5)
        #expect(env.host.currentSettings.hideShorts)
        #expect(env.cloud.stored.flatMap { try? SettingsBlobCodec.decode($0) }?.entries.count == 1)
    }
}

/// A stamp comfortably in the future of the shared test clock's start (2027-01-15).
let env0: Int64 = 1_800_000_000_000
