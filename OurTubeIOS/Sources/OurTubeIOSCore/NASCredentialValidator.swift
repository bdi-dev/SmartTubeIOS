import Foundation

/// Pure checks for the server address and token fields. They only produce hints while typing;
/// nothing is saved or sent here.
public enum NASCredentialValidator {
    public enum TokenIssue: Equatable, Sendable {
        case empty
        case containsWhitespace
        case tooShort
        case tooLong
        case invalidCharacters
    }

    public enum URLIssue: Equatable, Sendable {
        case empty
        case notHTTP
        case missingHost
    }

    /// Server tokens are `token_urlsafe(32)` (43 chars) or, for the admin token, 64 hex chars.
    public static let tokenLengthRange = 16...128

    /// The token with surrounding whitespace removed (what gets saved).
    public static func normalizedToken(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// nil when the token is acceptable.
    public static func tokenIssue(_ text: String) -> TokenIssue? {
        let token = normalizedToken(text)
        if token.isEmpty { return .empty }
        if token.contains(where: { $0.isWhitespace }) { return .containsWhitespace }
        if token.count < tokenLengthRange.lowerBound { return .tooShort }
        if token.count > tokenLengthRange.upperBound { return .tooLong }
        let allowed = token.allSatisfy { char in
            char.isASCII && (char.isLetter || char.isNumber || char == "-" || char == "_")
        }
        return allowed ? nil : .invalidCharacters
    }

    /// The URL for `text` when it is http or https with a host; nil otherwise.
    public static func serverURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// nil when the address is acceptable.
    public static func urlIssue(_ text: String) -> URLIssue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if serverURL(trimmed) != nil { return nil }
        let lower = trimmed.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") ? .missingHost : .notHTTP
    }
}
