import CryptoKit
import Foundation

/// Whose NAS settings the change stamps on this device belong to. Device-local.
///
/// Stamps say "this value is newer than yours". That is only true within one person's settings, so
/// when the identity changes they are dropped and the new person's copy wins.
public struct SettingsOwner: Equatable, Sendable, Codable {
    /// Digest of the server address and profile (see `profileIdentity`).
    public var identity: String
    /// Identities the same person has had at other server addresses.
    public var aliases: [String]
    /// Digest of the address and token the identity was last confirmed with; nil when it is only
    /// known from the iCloud copy.
    public var fingerprint: String?
    /// Digests of the token and of the profile id alone, to recognise the same person at another
    /// address. Never synced.
    public var tokenDigest: String?
    public var profileDigest: String?

    public init(identity: String, fingerprint: String?, aliases: [String] = []) {
        self.identity = identity
        self.fingerprint = fingerprint
        self.aliases = aliases
    }

    /// Whoever `token` belongs to at `url`. `profileID` is nil on a server without profiles.
    public init(url: URL, token: String, profileID: String?) {
        identity =
            profileID.map { Self.profileIdentity(url: url, profileID: $0) }
            ?? Self.tokenIdentity(url: url, token: token)
        aliases = []
        fingerprint = Self.fingerprint(url: url, token: token)
        tokenDigest = Self.tokenDigest(token)
        profileDigest = profileID.map { Self.digest(["profile-id", $0]) }
    }

    public var identities: Set<String> { Set(aliases).union([identity]) }

    /// One of the same addresses and profiles, or the same token for the same profile elsewhere.
    public func isSamePerson(as earlier: SettingsOwner) -> Bool {
        if !identities.isDisjoint(with: earlier.identities) { return true }
        return tokenDigest != nil && tokenDigest == earlier.tokenDigest && profileDigest == earlier.profileDigest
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

    /// The token alone, whatever the address. Cannot be read back either.
    public static func tokenDigest(_ token: String) -> String {
        digest(["token-only", token])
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
