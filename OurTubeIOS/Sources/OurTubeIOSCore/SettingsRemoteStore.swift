import Foundation

/// What the NAS returned for the caller's settings.
public struct SettingsRemoteSnapshot: Equatable, Sendable {
    /// Server revision; 0 when nothing is stored.
    public var revision: Int
    public var blob: SettingsBlob?

    public init(revision: Int, blob: SettingsBlob?) {
        self.revision = revision
        self.blob = blob
    }
}

public enum SettingsRemoteError: Error, Equatable, Sendable {
    /// `baseRevision` was stale; carries the server's current copy.
    case conflict(SettingsRemoteSnapshot)
    /// The server has no settings route (HTTP 404): NAS sync is unavailable.
    case serverTooOld
    /// The NAS returned a settings document this app cannot read at all. Never overwritten.
    case unreadable
    /// The token was rejected (HTTP 401 or 403).
    case rejected
    /// Any other failure (network, 5xx, bad response), with a short message for the status line.
    case failed(String)
}

/// The NAS side of settings sync; the real client lives in the app target.
public protocol SettingsRemoteStore: Sendable {
    /// `false` when no NAS URL and token are set up. The coordinator then syncs iCloud only.
    var isConfigured: Bool { get }
    /// `SettingsOwner.fingerprint` of the address and token set up now; nil when not configured.
    var credentialFingerprint: String? { get }
    /// `SettingsOwner.tokenDigest` of the token set up now; nil when not configured.
    var tokenDigest: String? { get }
    /// A store bound to the address and token as they are now. One sync uses one of these, so a copy
    /// read with one person's token can never be written with another's.
    func pinned() -> any SettingsRemoteStore
    /// Whoever the token belongs to (asks the server). Throws rather than guess.
    func owner() async throws -> SettingsOwner
    func fetch() async throws -> SettingsRemoteSnapshot
    /// Stores `blob` if the server is still at `baseRevision`; returns the new revision.
    /// Throws `SettingsRemoteError.conflict` otherwise.
    func put(baseRevision: Int, blob: SettingsBlob) async throws -> Int
    func reset() async throws
}

/// Applies the NAS admin's per-profile defaults after sign-in (onboarding plan). The coordinator calls
/// it only after a successful settings pull, and passes the tracked keys that have no stamp: the
/// applier must touch only those, so a stamped (customised or restored) key is never overwritten.
public protocol SettingsServerDefaultsApplying: Sendable {
    func applyServerDefaults(onlyForKeys unstampedKeys: Set<String>) async
}
