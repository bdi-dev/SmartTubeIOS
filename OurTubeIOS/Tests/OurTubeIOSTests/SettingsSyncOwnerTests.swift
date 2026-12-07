import Foundation
import Testing

@testable import OurTubeIOSCore

/// A NAS with one settings copy per profile; the token decides which one a request reaches.
private final class FakeNAS: SettingsRemoteStore, @unchecked Sendable {
    private let lock = NSLock()
    private var current: String? = "token-a"
    private var profiles = ["token-a": "A", "token-a2": "A", "token-b": "B"]
    private var copies: [String: SettingsRemoteSnapshot] = [:]
    private var writtenTo: [String] = []
    private var identityFailure: SettingsRemoteError?
    var fetchGate: AsyncGate?

    func signIn(_ token: String?) { lock.withLock { current = token } }
    func failIdentity(_ error: SettingsRemoteError?) { lock.withLock { identityFailure = error } }
    func store(_ blob: SettingsBlob, for profile: String) {
        lock.withLock { copies[profile] = SettingsRemoteSnapshot(revision: 1, blob: blob) }
    }
    func copy(of profile: String) -> SettingsBlob? { lock.withLock { copies[profile]?.blob } }
    var writes: [String] { lock.withLock { writtenTo } }
    var token: String? { lock.withLock { current } }

    var isConfigured: Bool { token != nil }
    var credentialFingerprint: String? { token.map { "credentials-\($0)" } }
    func pinned() -> any SettingsRemoteStore { Session(nas: self, token: token ?? "") }

    // Only sessions talk to the server; the coordinator never calls these on the unpinned store.
    func identity() throws -> String { throw SettingsRemoteError.failed("not pinned") }
    func fetch() throws -> SettingsRemoteSnapshot { throw SettingsRemoteError.failed("not pinned") }
    func put(baseRevision: Int, blob: SettingsBlob) throws -> Int { throw SettingsRemoteError.failed("not pinned") }
    func reset() throws { throw SettingsRemoteError.failed("not pinned") }

    private struct Session: SettingsRemoteStore {
        let nas: FakeNAS
        let token: String

        var isConfigured: Bool { true }
        var credentialFingerprint: String? { "credentials-\(token)" }
        func pinned() -> any SettingsRemoteStore { self }
        private var profile: String { nas.lock.withLock { nas.profiles[token] ?? "nobody" } }

        func identity() throws -> String {
            if let error = nas.lock.withLock({ nas.identityFailure }) { throw error }
            return "profile-\(profile)"
        }

        func fetch() async throws -> SettingsRemoteSnapshot {
            await nas.fetchGate?.pass()
            let name = profile
            return nas.lock.withLock { nas.copies[name] ?? SettingsRemoteSnapshot(revision: 0, blob: nil) }
        }

        func put(baseRevision: Int, blob: SettingsBlob) throws -> Int {
            let name = profile
            return nas.lock.withLock {
                nas.writtenTo.append(name)
                nas.copies[name] = SettingsRemoteSnapshot(revision: baseRevision + 1, blob: blob)
                return baseRevision + 1
            }
        }

        func reset() throws {
            let name = profile
            nas.lock.withLock { nas.copies[name] = nil }
        }
    }
}

@MainActor
private struct Device {
    let host = FakeHost()
    let stamping: InMemoryStamping
    let clock = SyncTestClock()
    let nas: FakeNAS
    let cloud: FakeCloudStore
    let coordinator: SettingsSyncCoordinator

    init(
        nas: FakeNAS = FakeNAS(), cloud: FakeCloudStore = FakeCloudStore(available: false),
        stamping: InMemoryStamping = InMemoryStamping()
    ) {
        self.nas = nas
        self.cloud = cloud
        self.stamping = stamping
        let clock = clock
        coordinator = SettingsSyncCoordinator(
            host: host, tracker: SettingsChangeTracker(stamping: stamping, now: { clock.now }), cloud: cloud,
            remote: nas, now: { clock.now }, sleep: { _ in try Task.checkCancellation() })
    }

    func userChange(_ mutate: (inout AppSettings) -> Void) async {
        let old = host.currentSettings
        var new = old
        mutate(&new)
        host.currentSettings = new
        let clock = clock
        coordinator.localDidChange(
            keys: SettingsChangeTracker(stamping: stamping, now: { clock.now }).record(old: old, new: new))
        await coordinator.flushPendingPush()
    }

    func switchTo(_ token: String?) async {
        nas.signIn(token)
        await coordinator.remoteSignedIn()
    }

    var ms: Int64 { SettingsChangeTracker.milliseconds(clock.now) }
}

@MainActor
@Suite("Settings sync ownership")
struct SettingsSyncOwnerTests {
    @Test("switching profile leaves the new profile's copy intact and takes its values")
    func switchKeepsTheirCopy() async {
        let device = Device()
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        // B's choice is older than A's, which must not matter.
        let theirs = SettingsBlob(entries: ["loopEnabled": entry(.bool(false), 5)])
        device.nas.store(theirs, for: "B")

        await device.switchTo("token-b")

        #expect(device.nas.copy(of: "B") == theirs)
        #expect(!device.host.currentSettings.loopEnabled)
        #expect(device.nas.writes == ["A"])
    }

    @Test("switching to an empty profile uploads nothing of the previous person's")
    func switchToEmpty() async {
        let device = Device()
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }

        await device.switchTo("token-b")
        await device.coordinator.syncNow()

        #expect(device.nas.copy(of: "B") == nil)
        #expect(device.nas.writes == ["A"])

        // What the new person changes from now on is theirs and is uploaded.
        await device.userChange { $0.shuffleEnabled = true }
        #expect(device.nas.copy(of: "B")?.entries.keys.sorted() == ["shuffleEnabled"])
    }

    @Test("a new token for the same profile keeps the stamps")
    func tokenRotation() async {
        let device = Device()
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        let stamps = device.stamping.readStamps()

        await device.switchTo("token-a2")

        #expect(device.stamping.readStamps() == stamps)
        #expect(device.host.currentSettings.loopEnabled)
        await device.userChange { $0.shuffleEnabled = true }
        #expect(device.nas.copy(of: "A")?.entries.keys.sorted() == ["loopEnabled", "shuffleEnabled"])
    }

    @Test("signing out and in as somebody else is a switch too")
    func signOutThenOther() async {
        let device = Device()
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        await device.switchTo(nil)

        await device.switchTo("token-b")

        #expect(device.nas.copy(of: "B") == nil)
    }

    @Test("a switch made while sync is off is still noticed")
    func switchWhileOff() async {
        let device = Device()
        device.host.isSyncEnabled = false
        await device.coordinator.remoteSignedIn()
        await device.userChange { $0.loopEnabled = true }
        await device.switchTo("token-b")

        device.host.isSyncEnabled = true
        await device.coordinator.syncNow()

        #expect(device.nas.copy(of: "B") == nil)
        #expect(device.nas.writes.isEmpty)
    }

    @Test("a switch while a sync is in flight writes nothing of the old profile anywhere")
    func inFlightSwitch() async {
        let nas = FakeNAS()
        let device = Device(nas: nas)
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        let theirs = SettingsBlob(entries: ["hideShorts": entry(.bool(true), 5)])
        nas.store(theirs, for: "B")
        // A change A has not pushed yet, in a sync that is waiting for A's copy.
        device.host.currentSettings.shuffleEnabled = true
        device.stamping.writeStamps(device.stamping.readStamps().merging(["shuffleEnabled": device.ms]) { $1 })
        let gate = AsyncGate()
        nas.fetchGate = gate
        let sync = Task { await device.coordinator.syncNow() }
        await gate.waitUntilEntered()

        nas.fetchGate = nil
        nas.signIn("token-b")
        gate.open()
        await sync.value

        #expect(nas.copy(of: "B") == theirs)
        #expect(nas.writes == ["A"])
        #expect(device.host.currentSettings.hideShorts)
    }

    @Test("until the new profile is known, nothing is written and iCloud is left alone")
    func unknownProfile() async {
        let cloud = FakeCloudStore()
        let device = Device(cloud: cloud)
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        let writes = cloud.writeCount
        device.nas.failIdentity(.failed("offline"))

        await device.switchTo("token-b")

        #expect(device.nas.writes == ["A"])
        #expect(cloud.writeCount == writes)
        #expect(device.coordinator.cloudStatus == .unavailable(SettingsSyncCoordinator.unknownProfileMessage))
    }

    @Test("first sign-in uploads this device's settings to an empty copy")
    func firstSignIn() async {
        let nas = FakeNAS()
        nas.signIn(nil)
        let device = Device(nas: nas)
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }

        await device.switchTo("token-a")

        #expect(nas.copy(of: "A")?.entries.keys.sorted() == ["loopEnabled"])
    }

    @Test("a reinstall signed in as the same person restores")
    func reinstall() async {
        let nas = FakeNAS()
        nas.store(SettingsBlob(entries: ["loopEnabled": entry(.bool(true), 5)]), for: "A")
        let device = Device(nas: nas)

        await device.coordinator.syncNow()

        #expect(device.host.currentSettings.loopEnabled)
        #expect(nas.writes.isEmpty)
    }

    @Test("the previous person's iCloud copy does not reach the new profile, and is not overwritten")
    func iCloudStaysWithItsProfile() async throws {
        let cloud = FakeCloudStore()
        let device = Device(cloud: cloud)
        await device.coordinator.syncNow()
        await device.userChange { $0.loopEnabled = true }
        let before = try #require(cloud.stored)
        #expect(try SettingsBlobCodec.decode(before).extras["nasProfile"] == .string("profile-A"))

        await device.switchTo("token-b")
        await device.userChange { $0.shuffleEnabled = true }

        #expect(cloud.stored == before)
        #expect(device.nas.copy(of: "B")?.entries.keys.sorted() == ["shuffleEnabled"])
        #expect(device.coordinator.cloudStatus == .unavailable(SettingsSyncCoordinator.foreignCloudMessage))
    }

    @Test("settings restored from iCloud before signing in as somebody else are not uploaded")
    func restoredFromICloudThenOtherProfile() async throws {
        let blob = SettingsBlob(
            entries: ["loopEnabled": entry(.bool(true), 1_000)], extras: ["nasProfile": .string("profile-A")])
        let nas = FakeNAS()
        nas.signIn(nil)
        let device = Device(nas: nas, cloud: FakeCloudStore(data: try SettingsBlobCodec.encode(blob)))
        await device.coordinator.syncNow()
        #expect(device.host.currentSettings.loopEnabled)

        await device.switchTo("token-b")

        #expect(nas.copy(of: "B") == nil)
    }

    @Test("an unmarked iCloud copy is marked as the previous person's at the switch")
    func unmarkedCopyIsClaimed() async throws {
        let blob = SettingsBlob(entries: ["loopEnabled": entry(.bool(true), 1_000)])
        let cloud = FakeCloudStore(data: try SettingsBlobCodec.encode(blob))
        let stamping = InMemoryStamping()
        stamping.writeOwner(SettingsOwner(identity: "profile-A", fingerprint: "credentials-token-a"))
        let nas = FakeNAS()
        nas.signIn("token-b")
        let device = Device(nas: nas, cloud: cloud, stamping: stamping)

        await device.coordinator.syncNow()

        let stored = try SettingsBlobCodec.decode(try #require(cloud.stored))
        #expect(stored.extras["nasProfile"] == .string("profile-A"))
        #expect(!device.host.currentSettings.loopEnabled)
        #expect(nas.copy(of: "B") == nil)
    }

    @Test("a value from before sync existed fills an empty copy but loses to a real change")
    func migratedValues() async {
        let nas = FakeNAS()
        nas.store(SettingsBlob(entries: ["loopEnabled": entry(.bool(false), 2)]), for: "A")
        let device = Device(nas: nas, stamping: InMemoryStamping(migrated: false))
        device.host.currentSettings.loopEnabled = true
        device.host.currentSettings.shuffleEnabled = true

        await device.coordinator.syncNow()

        #expect(!device.host.currentSettings.loopEnabled)
        #expect(nas.copy(of: "A")?.entries["shuffleEnabled"]?.stamp == SettingsChangeTracker.migrationStamp)
    }

    @Test("identities follow address and profile; the token does not appear in any of them")
    func identities() throws {
        let url = try #require(URL(string: "http://NAS.local:8080/"))
        let same = try #require(URL(string: "http://nas.local:8080"))
        let other = try #require(URL(string: "http://other.local:8080"))
        let identity = SettingsOwner.profileIdentity(url: url, profileID: "admin")
        #expect(identity == SettingsOwner.profileIdentity(url: same, profileID: "admin"))
        #expect(identity != SettingsOwner.profileIdentity(url: other, profileID: "admin"))
        #expect(identity != SettingsOwner.profileIdentity(url: url, profileID: "sam-1"))
        let secret = "tok-0123456789abcdef"
        #expect(!SettingsOwner.fingerprint(url: url, token: secret).contains(secret))
        #expect(!SettingsOwner.tokenIdentity(url: url, token: secret).contains(secret))
    }
}
