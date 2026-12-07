import Foundation
import OurTubeIOSCore

// MARK: - Key-value store seam

/// The three calls made on `NSUbiquitousKeyValueStore`, so tests can count them.
protocol UbiquitousKeyValueStoring: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ value: Data?, forKey key: String)
    @discardableResult
    func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: UbiquitousKeyValueStoring {}

// MARK: - UbiquitousSettingsCloudStore

/// The iCloud copy of the synced settings: one value in the key-value store. While unavailable (no
/// entitlement in this build, or signed out) it never touches `NSUbiquitousKeyValueStore`.
public final class UbiquitousSettingsCloudStore: SettingsCloudStore {
    static let key = "ourtube_settings_v1"

    private let availability: @Sendable () -> ICloudAvailability
    private let makeStore: @Sendable () -> any UbiquitousKeyValueStoring
    private let center: @Sendable () -> NotificationCenter

    public convenience init() {
        self.init(
            availability: { ICloudAvailability.current() },
            makeStore: { NSUbiquitousKeyValueStore.default })
    }

    init(
        availability: @escaping @Sendable () -> ICloudAvailability,
        makeStore: @escaping @Sendable () -> any UbiquitousKeyValueStoring,
        center: @escaping @Sendable () -> NotificationCenter = { .default }
    ) {
        self.availability = availability
        self.makeStore = makeStore
        self.center = center
    }

    public var isAvailable: Bool { availability() == .available }

    public var unavailableReason: String {
        switch availability() {
        case .available: ""
        case .notInBuild: String(localized: "iCloud sync is not part of this build", bundle: .module)
        case .signedOut: String(localized: "Sign in to iCloud to sync settings", bundle: .module)
        }
    }

    public func read() -> Data? {
        guard isAvailable else { return nil }
        return makeStore().data(forKey: Self.key)
    }

    public func write(_ data: Data) {
        guard isAvailable else { return }
        let store = makeStore()
        store.set(data, forKey: Self.key)
        store.synchronize()
    }

    /// A change that names no keys counts, to be safe.
    static func concernsSettings(_ userInfo: [AnyHashable: Any]?) -> Bool {
        let keys = userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
        return keys?.contains(key) ?? true
    }

    /// Finishes at once while unavailable.
    public var changes: AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        guard isAvailable else {
            continuation.finish()
            return stream
        }
        let center = center()
        // The token is only handed back to `removeObserver`, which is safe from any thread.
        nonisolated(unsafe) let observer = center.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: nil
        ) { note in
            if Self.concernsSettings(note.userInfo) { continuation.yield() }
        }
        continuation.onTermination = { _ in center.removeObserver(observer) }
        // Asks for the initial download after a reinstall; its arrival posts the notification.
        makeStore().synchronize()
        return stream
    }
}
