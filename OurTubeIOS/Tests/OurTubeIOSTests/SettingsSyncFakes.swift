import Foundation

@testable import OurTubeIOSCore

/// Thread-safe in-memory stamp table.
final class InMemoryStamping: SettingsStamping, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Int64]
    private var migrated: Bool

    /// `migrated` defaults to true so tests that are not about the upgrade step see no extra stamps.
    private var owner: SettingsOwner?
    private var unconfirmed: [String] = []

    init(_ initial: [String: Int64] = [:], migrated: Bool = true) {
        table = initial
        self.migrated = migrated
    }

    func readStamps() -> [String: Int64] { lock.withLock { table } }
    func writeStamps(_ stamps: [String: Int64]) { lock.withLock { table = stamps } }
    func isMigrationDone() -> Bool { lock.withLock { migrated } }
    func markMigrationDone() { lock.withLock { migrated = true } }
    func readOwner() -> SettingsOwner? { lock.withLock { owner } }
    func writeOwner(_ new: SettingsOwner) { lock.withLock { owner = new } }
    func readUnconfirmed() -> [String] { lock.withLock { unconfirmed } }
    func writeUnconfirmed(_ new: [String]) { lock.withLock { unconfirmed = new } }
}

/// A one-shot gate a fake can suspend on, without sleeping. `entered` tells the test the fake is waiting.
final class AsyncGate: @unchecked Sendable {
    private let opens: AsyncStream<Void>
    private let openContinuation: AsyncStream<Void>.Continuation
    private let entries: AsyncStream<Void>
    private let entryContinuation: AsyncStream<Void>.Continuation

    init() {
        (opens, openContinuation) = AsyncStream.makeStream(of: Void.self)
        (entries, entryContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Called by the fake: announces itself, then suspends until `open()`.
    func pass() async {
        entryContinuation.yield()
        for await _ in opens { return }
    }

    /// Called by the test: returns once the fake is suspended inside `pass()`.
    func waitUntilEntered() async {
        for await _ in entries { return }
    }

    func open() { openContinuation.yield() }
}

/// A clock the test moves by hand.
final class SyncTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

    var now: Date { lock.withLock { current } }
    func set(_ date: Date) { lock.withLock { current = date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Fake iCloud store that records every call.
final class FakeCloudStore: SettingsCloudStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var reads = 0
    private var writes: [Data] = []
    private let available: Bool
    let changes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init(available: Bool = true, data: Data? = nil) {
        self.available = available
        self.data = data
        (changes, continuation) = AsyncStream.makeStream(of: Void.self)
    }

    var isAvailable: Bool { available }
    var unavailableReason: String { "iCloud sync is not part of this build" }
    func read() -> Data? {
        lock.withLock {
            reads += 1
            return data
        }
    }
    func write(_ data: Data) {
        lock.withLock {
            self.data = data
            writes.append(data)
        }
    }

    var readCount: Int { lock.withLock { reads } }
    var writeCount: Int { lock.withLock { writes.count } }
    var stored: Data? { lock.withLock { data } }

    /// Simulates a remote change arriving.
    func deliver(_ blob: SettingsBlob) throws {
        lock.withLock { data = try? SettingsBlobCodec.encode(blob) }
        continuation.yield()
    }
    func finish() { continuation.finish() }
}

/// Fake NAS with a scripted conflict queue.
final class FakeRemoteStore: SettingsRemoteStore, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: SettingsRemoteSnapshot
    private var fetchError: SettingsRemoteError?
    private var fetchCancelled = false
    private var conflictsToThrow: [SettingsRemoteSnapshot] = []
    private(set) var fetches = 0
    private(set) var puts: [(base: Int, blob: SettingsBlob)] = []
    private(set) var resets = 0
    private let configured: @Sendable () -> Bool
    var fetchGate: AsyncGate?

    convenience init(configured: Bool = true, revision: Int = 0, blob: SettingsBlob? = nil) {
        self.init(configuredWhen: { configured }, revision: revision, blob: blob)
    }

    /// Configured only while `configuredWhen` says so, like a store that reads the app's settings.
    init(configuredWhen: @escaping @Sendable () -> Bool, revision: Int = 0, blob: SettingsBlob? = nil) {
        configured = configuredWhen
        snapshot = SettingsRemoteSnapshot(revision: revision, blob: blob)
    }

    var isConfigured: Bool { configured() }
    var credentialFingerprint: String? { isConfigured ? "fake-credentials" : nil }
    var tokenDigest: String? { isConfigured ? "fake-token" : nil }
    func pinned() -> any SettingsRemoteStore { self }
    // swiftlint:disable:next async_without_await
    func owner() async throws -> SettingsOwner {
        SettingsOwner(identity: "fake-profile", fingerprint: "fake-credentials")
    }
    var fetchCount: Int { lock.withLock { fetches } }
    var putCount: Int { lock.withLock { puts.count } }
    var current: SettingsRemoteSnapshot { lock.withLock { snapshot } }

    func failFetch(with error: SettingsRemoteError?) { lock.withLock { fetchError = error } }
    func failFetchWithCancellation() { lock.withLock { fetchCancelled = true } }
    func queueConflict(_ latest: SettingsRemoteSnapshot) { lock.withLock { conflictsToThrow.append(latest) } }

    func fetch() async throws -> SettingsRemoteSnapshot {
        await fetchGate?.pass()
        return try lock.withLock {
            fetches += 1
            if fetchCancelled { throw CancellationError() }
            if let fetchError { throw fetchError }
            return snapshot
        }
    }

    // swiftlint:disable:next async_without_await
    func put(baseRevision: Int, blob: SettingsBlob) async throws -> Int {
        try lock.withLock {
            puts.append((baseRevision, blob))
            if !conflictsToThrow.isEmpty {
                let latest = conflictsToThrow.removeFirst()
                snapshot = latest
                throw SettingsRemoteError.conflict(latest)
            }
            guard baseRevision == snapshot.revision else { throw SettingsRemoteError.conflict(snapshot) }
            snapshot = SettingsRemoteSnapshot(revision: snapshot.revision + 1, blob: blob)
            return snapshot.revision
        }
    }

    // swiftlint:disable:next async_without_await
    func reset() async throws {
        lock.withLock {
            resets += 1
            snapshot = SettingsRemoteSnapshot(revision: 0, blob: nil)
        }
    }
}
