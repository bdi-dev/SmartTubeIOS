import CryptoKit
import Foundation

/// Whose NAS settings the change stamps on this device belong to. Device-local.
///
/// Stamps say "this value is newer than yours". That is only true within one person's settings, so
/// when the identity changes they are dropped and the new person's copy wins.
public struct SettingsOwner: Equatable, Sendable {
    /// Digest of the server address and profile (see `profileIdentity`).
    public var identity: String
    /// Digest of the address and token the identity was last confirmed with; nil when it is only
    /// known from the iCloud copy.
    public var fingerprint: String?

    public init(identity: String, fingerprint: String?) {
        self.identity = identity
        self.fingerprint = fingerprint
    }

    /// The identity of a server profile (`GET /v1/me`). A new token for the same profile keeps it.
    public static func profileIdentity(url: URL, profileID: String) -> String {
        digest(["profile", normalised(url), profileID])
    }

    /// The identity on a server without profiles: only the token tells people apart.
    public static func tokenIdentity(url: URL, token: String) -> String {
        digest(["token", normalised(url), token])
    }

    /// Changes whenever the address or the token does. The token cannot be read back from it.
    public static func fingerprint(url: URL, token: String) -> String {
        digest(["credentials", normalised(url), token])
    }

    private static func normalised(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let (scheme, host) = (parts?.scheme?.lowercased(), parts?.host?.lowercased())
        parts?.scheme = scheme
        parts?.host = host
        var text = parts?.string ?? url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
