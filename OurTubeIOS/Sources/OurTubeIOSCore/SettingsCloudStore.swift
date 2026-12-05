import Foundation

/// The iCloud side of settings sync: one small value in the key-value store. The real implementation
/// (`NSUbiquitousKeyValueStore`) lives in the app target; Core only sees this protocol.
public protocol SettingsCloudStore: Sendable {
    /// `false` when this build has no iCloud entitlement or the person is not signed in to iCloud.
    /// While `false`, the coordinator makes no other call on the store.
    var isAvailable: Bool { get }
    /// Shown in Settings while `isAvailable` is `false`.
    var unavailableReason: String { get }
    /// The stored blob bytes, or `nil` if nothing has arrived yet.
    func read() -> Data?
    func write(_ data: Data)
    /// Yields once per external change (including the initial sync after a reinstall).
    var changes: AsyncStream<Void> { get }
}
