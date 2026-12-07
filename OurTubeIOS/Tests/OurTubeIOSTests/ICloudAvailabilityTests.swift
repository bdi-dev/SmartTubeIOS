import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

@Suite("iCloud availability")
struct ICloudAvailabilityTests {
    @Test("without the entitlement it is not in the build, and the token is never asked for")
    func notEntitled() {
        var asked = false
        let result = ICloudAvailability(
            entitled: false,
            hasIdentityToken: {
                asked = true
                return true
            }())
        #expect(result == .notInBuild)
        #expect(asked == false)
    }

    @Test("entitled but signed out asks the person to sign in")
    func signedOut() {
        #expect(ICloudAvailability(entitled: true, hasIdentityToken: false) == .signedOut)
    }

    @Test("entitled and signed in is available")
    func available() {
        #expect(ICloudAvailability(entitled: true, hasIdentityToken: true) == .available)
    }

    @Test("only a true boolean in Info.plist counts as entitled")
    func infoValue() {
        #expect(ICloudAvailability.isEntitled(infoValue: true))
        #expect(ICloudAvailability.isEntitled(infoValue: false) == false)
        #expect(ICloudAvailability.isEntitled(infoValue: nil) == false)
        #expect(ICloudAvailability.isEntitled(infoValue: "true") == false)
    }
}

@Suite("Sync to iCloud toggle")
@MainActor
struct ICloudToggleReasonTests {
    @Test("the toggle is disabled with a reason unless iCloud is available")
    func reasons() {
        #expect(SettingsView.iCloudUnavailableReason(.available) == nil)
        #expect(SettingsView.iCloudUnavailableReason(.notInBuild) == "iCloud sync is not part of this build")
        #expect(SettingsView.iCloudUnavailableReason(.signedOut) == "Sign in to iCloud to use iCloud sync")
    }
}

// MARK: - The cloud store

private final class RecordingKeyValueStore: UbiquitousKeyValueStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    private var count = 0

    /// Every call, of any kind.
    var calls: Int { lock.withLock { count } }

    func data(forKey key: String) -> Data? {
        lock.withLock {
            count += 1
            return values[key]
        }
    }
    func set(_ value: Data?, forKey key: String) {
        lock.withLock {
            count += 1
            values[key] = value
        }
    }
    func synchronize() -> Bool {
        lock.withLock { count += 1 }
        return true
    }
}

@MainActor
private final class StubSyncHost: SettingsSyncHost {
    var currentSettings = AppSettings()
    var isSyncEnabled: Bool { true }
    func applyRemoteSettings(_ settings: AppSettings) { currentSettings = settings }
}

@Suite("Ubiquitous settings cloud store")
@MainActor
struct UbiquitousSettingsCloudStoreTests {
    private func store(
        _ availability: ICloudAvailability, _ backing: RecordingKeyValueStore,
        center: NotificationCenter = NotificationCenter()
    ) -> UbiquitousSettingsCloudStore {
        nonisolated(unsafe) let center = center
        return UbiquitousSettingsCloudStore(
            availability: { availability }, makeStore: { backing }, center: { center })
    }

    @Test(
        "unavailable never touches the key-value store",
        arguments: [ICloudAvailability.notInBuild, ICloudAvailability.signedOut])
    func untouched(availability: ICloudAvailability) async {
        let backing = RecordingKeyValueStore()
        let cloud = store(availability, backing)
        #expect(cloud.isAvailable == false)
        #expect(cloud.unavailableReason.isEmpty == false)
        cloud.write(Data("x".utf8))
        #expect(cloud.read() == nil)
        for await _ in cloud.changes {}
        #expect(backing.calls == 0)
    }

    @Test("a free-account build still syncs with the NAS")
    func nasStillSyncs() async {
        let backing = RecordingKeyValueStore()
        let cloud = store(.notInBuild, backing)
        let remote = FakeRemoteStore()
        let host = StubSyncHost()
        let tracker = SettingsChangeTracker(stamping: InMemoryStamping())
        let coordinator = SettingsSyncCoordinator(host: host, tracker: tracker, cloud: cloud, remote: remote)
        var changed = host.currentSettings
        changed.hideShorts.toggle()
        let keys = tracker.record(old: host.currentSettings, new: changed)
        host.currentSettings = changed
        #expect(keys.isEmpty == false)

        coordinator.start()
        await coordinator.syncNow()
        coordinator.stop()

        #expect(remote.putCount >= 1)
        #expect(coordinator.cloudStatus == .unavailable("iCloud sync is not part of this build"))
        #expect(backing.calls == 0)
    }

    @Test("available reads and writes the one settings key")
    func roundTrip() {
        let backing = RecordingKeyValueStore()
        let cloud = store(.available, backing)
        cloud.write(Data("blob".utf8))
        #expect(cloud.read() == Data("blob".utf8))
        #expect(backing.data(forKey: "ourtube_settings_v1") == Data("blob".utf8))
    }

    @Test("an external change to the settings key is reported")
    func changes() async {
        let center = NotificationCenter()
        let cloud = store(.available, RecordingKeyValueStore(), center: center)
        var iterator = cloud.changes.makeAsyncIterator()
        center.post(
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil,
            userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: [UbiquitousSettingsCloudStore.key]])
        #expect(await iterator.next() != nil)
    }

    @Test("only changes naming the settings key, or naming none, concern settings sync")
    func changedKeys() {
        let keys = NSUbiquitousKeyValueStoreChangedKeysKey
        #expect(UbiquitousSettingsCloudStore.concernsSettings([keys: ["other"]]) == false)
        #expect(UbiquitousSettingsCloudStore.concernsSettings([keys: [UbiquitousSettingsCloudStore.key]]))
        #expect(UbiquitousSettingsCloudStore.concernsSettings(nil))
    }
}
