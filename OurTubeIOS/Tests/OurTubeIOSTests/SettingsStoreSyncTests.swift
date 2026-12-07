import Foundation
import OurTubeIOSCore
import Testing

@testable import OurTubeIOS

/// The app side of settings sync: what `SettingsStore` stamps, pushes and applies.
@MainActor
@Suite("SettingsStore sync")
struct SettingsStoreSyncTests {
    @MainActor
    private struct Rig {
        let store: SettingsStore
        let cloud: FakeCloudStore
        let remote: FakeRemoteStore

        init(cloud: FakeCloudStore = FakeCloudStore(), remote: FakeRemoteStore = FakeRemoteStore()) {
            store = SettingsStore(ephemeral: true)
            self.cloud = cloud
            self.remote = remote
            // The debounce passes at once, and no other suite's token changes reach this store.
            store.startSync(cloud: cloud, remote: remote, center: NotificationCenter(), sleep: { _ in })
        }

        func settle() async {
            await store.sync?.syncNow()
            await store.sync?.flushPendingPush()
        }
    }

    private func blob(_ key: String, _ value: JSONValue, stamp: Int64 = 1_000) -> SettingsBlob {
        SettingsBlob(entries: [key: SettingsEntry(value: value, stamp: stamp)])
    }

    @Test("a change the person makes is stamped and pushed to iCloud and the NAS")
    func localChangeIsPushed() async throws {
        let rig = Rig()
        await rig.settle()
        #expect(rig.remote.putCount == 0)

        rig.store.settings.loopEnabled = true
        await rig.store.sync?.flushPendingPush()

        #expect(rig.remote.current.blob?.entries["loopEnabled"]?.value == .bool(true))
        let cloudData = try #require(rig.cloud.stored)
        #expect(try SettingsBlobCodec.decode(cloudData).entries.keys.sorted() == ["loopEnabled"])
    }

    @Test("a remote value is applied without a new stamp and is not echoed back")
    func remoteIsNotEchoed() async {
        let rig = Rig(remote: FakeRemoteStore(revision: 4, blob: blob("loopEnabled", .bool(true))))
        await rig.settle()

        #expect(rig.store.settings.loopEnabled)
        #expect(rig.remote.putCount == 0)
        #expect(rig.remote.current.blob?.entries["loopEnabled"]?.stamp == 1_000)
    }

    @Test("without iCloud in the build, the NAS still syncs and iCloud is never touched")
    func freeAccountBuild() async {
        let rig = Rig(cloud: FakeCloudStore(available: false))
        rig.store.settings.loopEnabled = true
        await rig.settle()

        #expect(rig.remote.current.blob?.entries["loopEnabled"] != nil)
        #expect(rig.cloud.readCount == 0)
        #expect(rig.cloud.writeCount == 0)
        #expect(rig.store.sync?.cloudStatus == .unavailable(rig.cloud.unavailableReason))
    }

    @Test("switching sync off stops all traffic")
    func switchedOff() async {
        let rig = Rig()
        await rig.settle()
        rig.store.isSyncEnabled = false
        let fetches = rig.remote.fetchCount

        rig.store.settings.loopEnabled = true
        rig.store.syncOnForeground()
        await rig.settle()

        #expect(rig.remote.fetchCount == fetches)
        #expect(rig.remote.putCount == 0)
        #expect(rig.store.sync?.remoteStatus == .off)
    }

    @Test("a server without the settings route stays unavailable, also after switching off and on")
    func serverTooOld() async throws {
        let remote = FakeRemoteStore()
        remote.failFetch(with: .serverTooOld)
        let rig = Rig(remote: remote)
        await rig.settle()
        rig.store.isSyncEnabled = false
        rig.store.isSyncEnabled = true
        await rig.settle()

        let status = try #require(rig.store.sync?.remoteStatus)
        guard case .unavailable = status else {
            Issue.record("expected unavailable, got \(status)")
            return
        }
        #expect(!SettingsSyncText.canReset(status))
        #expect(remote.fetchCount == 1)
    }

    @Test("server suggestions are not stamped, so the person's NAS copy wins over them")
    func restoredBeatsDefaults() async {
        let rig = Rig(remote: FakeRemoteStore(revision: 1, blob: blob("downloadQuality", .string("p1080"))))
        rig.store.applyServerDefaults { settings, unstamped in
            NASDefaultsApplier.apply(
                NASSetupDefaults(downloadMaxHeight: 720, autoDownloadWatchLater: true), to: &settings,
                onlyForKeys: unstamped)
        }
        #expect(rig.store.settings.downloadQuality == .p720)

        await rig.store.nasDidSignIn(turnServerOn: false)?.value

        #expect(rig.store.settings.downloadQuality == .p1080)
        #expect(rig.store.settings.autoDownloadWatchLater)
        #expect(rig.remote.putCount == 0)
    }

    @Test("set up everything leaves the server on even when the restored copy had it off")
    func turnServerOn() async {
        let rig = Rig(remote: FakeRemoteStore(revision: 1, blob: blob("ytDlpMode", .string("off"))))
        await rig.store.nasDidSignIn(turnServerOn: true)?.value
        await rig.settle()

        #expect(rig.store.settings.ytDlpMode == .always)
        #expect(rig.remote.current.blob?.entries["ytDlpMode"]?.value == .string("always"))
    }

    @Test("reset with sync on reaches the other copies and keeps the server set up")
    func resetPropagates() async {
        let rig = Rig()
        rig.store.settings.ytDlpServerURL = URL(string: "http://mine.local:8080")
        rig.store.settings.ytDlpMode = .always
        rig.store.settings.loopEnabled = true
        await rig.settle()

        rig.store.reset()
        await rig.settle()

        #expect(rig.store.settings.ytDlpMode == .always)

        #expect(!rig.store.settings.loopEnabled)
        #expect(rig.store.settings.ytDlpServerURL?.host() == "mine.local")
        #expect(rig.remote.current.blob?.entries["loopEnabled"]?.value == .bool(false))
    }

    @Test("reset with sync off keeps the server set up, is never pushed, and the synced copy comes back")
    func resetWhileOff() async throws {
        let store = SettingsStore(ephemeral: true)
        // Like the real client: configured only while the app has a server address.
        let remote = FakeRemoteStore(configuredWhen: { [weak store] in
            MainActor.assumeIsolated { store?.settings.ytDlpServerURL != nil }
        })
        store.startSync(
            cloud: FakeCloudStore(available: false), remote: remote, center: NotificationCenter(), sleep: { _ in })
        let server = try #require(URL(string: "http://mine.local:8080"))
        let tokens = try #require(URL(string: "http://tokens.local:4416"))
        store.settings.ytDlpServerURL = server
        store.settings.poTokenServiceURL = tokens
        store.settings.ytDlpMode = .always
        store.settings.loopEnabled = true
        await store.sync?.syncNow()
        await store.sync?.flushPendingPush()
        let puts = remote.putCount
        store.isSyncEnabled = false

        store.reset()
        #expect(!store.settings.loopEnabled)
        #expect(store.settings.ytDlpServerURL == server)
        #expect(store.settings.poTokenServiceURL == tokens)
        #expect(store.settings.ytDlpMode == .always)
        store.isSyncEnabled = true
        await store.sync?.syncNow()
        await store.sync?.flushPendingPush()

        #expect(store.settings.loopEnabled)
        #expect(remote.putCount == puts)
        #expect(remote.current.blob?.entries["loopEnabled"]?.value == .bool(true))
    }

    @Test("signing in to another profile drops the previous person's stamps before the defaults")
    func adoptBeforeDefaults() {
        let rig = Rig(remote: FakeRemoteStore(configured: false))
        rig.store.adoptNASOwner(SettingsOwner(identity: "someone", fingerprint: "a"))
        rig.store.settings.downloadQuality = .p1080

        rig.store.adoptNASOwner(SettingsOwner(identity: "someone-else", fingerprint: "b"))
        rig.store.applyServerDefaults { settings, unstamped in
            NASDefaultsApplier.apply(NASSetupDefaults(downloadMaxHeight: 720), to: &settings, onlyForKeys: unstamped)
        }

        #expect(rig.store.settings.downloadQuality == .p720)
    }

    @Test("the reset warning says who is affected")
    func resetWarning() {
        #expect(SettingsSyncText.resetWarning(syncEnabled: true).contains("every device"))
        #expect(SettingsSyncText.resetWarning(syncEnabled: false).contains("this device only"))
        for enabled in [true, false] {
            #expect(SettingsSyncText.resetWarning(syncEnabled: enabled).contains("Settings PIN"))
        }
    }

    @Test("a different server address from iCloud waits for the person")
    func addressNeedsConfirmation() async throws {
        let cloud = FakeCloudStore()
        let rig = Rig(cloud: cloud, remote: FakeRemoteStore(configured: false))
        rig.store.settings.ytDlpServerURL = URL(string: "http://mine.local:8080")
        // Make iCloud's entry the newer one.
        try cloud.deliver(
            blob(
                "ytDlpServerURL", .string("http://other.local:8080"),
                stamp: SettingsChangeTracker.milliseconds(Date()) + 60_000))
        await rig.settle()
        let sync = try #require(rig.store.sync)

        #expect(rig.store.settings.ytDlpServerURL?.host() == "mine.local")
        #expect(sync.pendingConfirmation == ["ytDlpServerURL"])
        #expect(sync.pendingAddress(for: "ytDlpServerURL") == "http://other.local:8080")

        sync.confirmReplacing(keys: ["ytDlpServerURL"])
        #expect(rig.store.settings.ytDlpServerURL?.host() == "other.local")
        #expect(sync.pendingConfirmation.isEmpty)
    }
}
