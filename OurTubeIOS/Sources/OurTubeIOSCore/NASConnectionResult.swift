import Foundation

/// Outcome of "Test connection" against the companion server (`GET /v1/health`, then `GET /v1/me`).
public enum NASConnectionResult: Equatable, Sendable {
    /// Reachable and the token works. `name` is nil when the server has no `/v1/me` (API older than 4).
    case connected(name: String?, version: Int)
    /// Reachable, but the token was refused (401).
    case badToken
    /// Could not reach the server; `reason` is plain language for the person.
    case unreachable(reason: String)
    /// Something answered, but its health reply is not from an OurTube server.
    case notAnOurTubeServer
}
