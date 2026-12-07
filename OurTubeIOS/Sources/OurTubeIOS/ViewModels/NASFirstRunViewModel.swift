import Foundation
import OurTubeIOSCore

// MARK: - NASFirstRunViewModel

/// The "Enter server details" draft on the first-run card: the typed address and token, their hints
/// and "Test connection". Nothing is saved here; "Connect" turns the draft into an invite.
@MainActor
@Observable
final class NASFirstRunViewModel {
    var address = "" {
        didSet { if address != oldValue { result = nil } }
    }
    var token = "" {
        didSet { if token != oldValue { result = nil } }
    }
    private(set) var isTesting = false
    /// The last test of the current fields, nil once they change.
    private(set) var result: NASConnectionResult?

    typealias MakeClient = @Sendable (_ baseURL: URL, _ token: String) -> any YtDlpServerClient
    private let makeClient: MakeClient

    init(makeClient: @escaping MakeClient = { URLSessionYtDlpServerClient(baseURL: $0, token: $1) }) {
        self.makeClient = makeClient
    }

    /// The draft as an invite; nil until both fields are valid.
    var invite: NASInviteLink? { NASFirstRunPolicy.invite(address: address, token: token) }

    /// A hint under the address field. An untouched field has none.
    var addressHint: String? {
        switch NASCredentialValidator.urlIssue(address) {
        case nil, .empty: return nil
        case .notHTTP: return String(localized: "Start the address with https:// or http://", bundle: .module)
        case .missingHost: return String(localized: "The address is missing the server name", bundle: .module)
        }
    }

    var tokenHint: String? {
        switch NASCredentialValidator.tokenIssue(token) {
        case nil, .empty: return nil
        case .containsWhitespace: return String(localized: "The code cannot contain spaces", bundle: .module)
        case .tooShort: return String(localized: "The code is too short", bundle: .module)
        case .tooLong: return String(localized: "The code is too long", bundle: .module)
        case .invalidCharacters:
            return String(localized: "The code has characters it should not have", bundle: .module)
        }
    }

    func test() async {
        guard !isTesting, let invite else { return }
        isTesting = true
        defer { isTesting = false }
        let tested = (address, token)
        let outcome = await Self.probe(makeClient(invite.serverURL, invite.token))
        // A reply for fields that have since changed says nothing about them.
        guard tested == (address, token) else { return }
        result = outcome
    }

    /// `GET /v1/health` (is it there), then `GET /v1/me` (does the token work). A server without
    /// `/v1/me` is checked with a one-item library request. nil when cancelled.
    static func probe(_ client: any YtDlpServerClient) async -> NASConnectionResult? {
        let health: YtDlpHealth
        do {
            health = try await client.health()
        } catch is CancellationError {
            return nil
        } catch let error as YtDlpServerError where error.status != nil || !isUnreachable(error) {
            return .notAnOurTubeServer
        } catch {
            return .unreachable(reason: error.localizedDescription)
        }
        guard health.ok else { return .notAnOurTubeServer }
        let version = health.apiVersion ?? 0
        do {
            do {
                return .connected(name: try await client.me().name, version: version)
            } catch let error as YtDlpServerError where error.status == 404 {
                _ = try await client.library(cursor: nil, limit: 1)
                return .connected(name: nil, version: version)
            }
        } catch is CancellationError {
            return nil
        } catch let error as YtDlpServerError where error.status == 401 {
            return .badToken
        } catch {
            return .unreachable(reason: error.localizedDescription)
        }
    }

    /// No answer at all, as opposed to an answer that could not be read.
    private static func isUnreachable(_ error: YtDlpServerError) -> Bool {
        error.isTransient || error.message.hasPrefix("Could not reach")
    }

    static func message(for result: NASConnectionResult) -> String {
        switch result {
        case .connected(let name?, _):
            return String(localized: "Connected. Signed in as \(name).", bundle: .module)
        case .connected(nil, _):
            return String(localized: "Connected.", bundle: .module)
        case .badToken:
            return String(localized: "The server did not accept this code.", bundle: .module)
        case .unreachable:
            return String(localized: "Could not reach the server. Are you on Wi-Fi or Tailscale?", bundle: .module)
        case .notAnOurTubeServer:
            return String(localized: "That address is not an OurTube server.", bundle: .module)
        }
    }
}
