import Foundation

/// When the "Connect to your home server" card shows on the Downloads tab, and how what a person
/// pastes or types there becomes an invite. Nothing here saves anything.
public enum NASFirstRunPolicy {
    /// UserDefaults key set by "Not now". Device-local, not synced.
    public static let dismissedKey = "ourtube_nas_firstrun_dismissed"

    public static func shouldShow(configured: Bool, dismissed: Bool) -> Bool {
        !configured && !dismissed
    }

    /// The first invite link in pasted text; a link copied from a chat often has words around it.
    public static func invite(fromPasted text: String) -> NASInviteLink? {
        text.split(whereSeparator: \.isWhitespace).lazy
            .compactMap { URL(string: String($0)).flatMap(NASInviteLink.init(url:)) }
            .first
    }

    /// The typed address and token as an invite, so they go through the same check and choices as a
    /// link. nil unless both pass `NASCredentialValidator`.
    public static func invite(address: String, token: String) -> NASInviteLink? {
        guard let server = NASCredentialValidator.serverURL(address),
            NASCredentialValidator.tokenIssue(token) == nil
        else { return nil }
        var components = URLComponents()
        components.scheme = OurTubeURLScheme.scheme
        components.host = "nas"
        components.queryItems = [
            URLQueryItem(name: "url", value: server.absoluteString),
            URLQueryItem(name: "token", value: NASCredentialValidator.normalizedToken(token)),
        ]
        return components.url.flatMap(NASInviteLink.init(url:))
    }
}
