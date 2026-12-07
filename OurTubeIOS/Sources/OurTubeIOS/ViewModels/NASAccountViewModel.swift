import Foundation
import OurTubeIOSCore

// MARK: - NASAccountViewModel

/// Who the saved token belongs to on the NAS server, for the "Signed in as" row in Settings.
/// A server too old for `/v1/me` (404) yields `.unsupported`, which hides the row.
@MainActor
@Observable
final class NASAccountViewModel {
    enum State: Equatable {
        case idle
        case signedIn(name: String, role: YtDlpMe.Role)
        /// The server is up but does not accept the token.
        case rejected
        /// The server could not be reached.
        case unreachable
        /// The server predates `/v1/me`.
        case unsupported
    }

    private(set) var state: State = .idle
    /// Bumped by every request, so a late reply for older details is dropped.
    @ObservationIgnored private var generation = 0

    /// Asks the server who the token belongs to. A nil client (no URL or token) resets to `.idle`.
    func load(client: (any YtDlpServerClient)?) async {
        generation += 1
        let mine = generation
        state = .idle
        guard let client else { return }
        let next: State
        do {
            let me = try await client.me()
            next = .signedIn(name: me.name, role: me.role)
        } catch is CancellationError {
            return
        } catch let error as YtDlpServerError where error.status == 401 {
            next = .rejected
        } catch let error as YtDlpServerError where error.status == 404 {
            next = .unsupported
        } catch {
            next = .unreachable
        }
        if mine == generation { state = next }
    }

    // MARK: Test connection

    /// `GET /v1/health` (is it there, is it ours), then `GET /v1/me` (is the token good, whose is it).
    /// A server without `/v1/me` is checked with a one-item library request instead. Also updates
    /// `state`, so no second account request is needed. nil when cancelled.
    func testConnection(client: any YtDlpServerClient, host: String) async -> NASConnectionResult? {
        generation += 1
        let mine = generation
        guard let outcome = await Self.probe(client, host: host) else { return nil }
        if mine == generation { state = outcome.state }
        return outcome.result
    }

    private struct Probe {
        let result: NASConnectionResult
        let state: State
    }

    private static func probe(_ client: any YtDlpServerClient, host: String) async -> Probe? {
        let version: Int
        do {
            let health = try await client.health()
            guard health.ok else { return Probe(result: .notAnOurTubeServer, state: .idle) }
            version = health.apiVersion ?? 1
        } catch is CancellationError {
            return nil
        } catch {
            // Health needs no token: any answer that is not a server fault is from something else.
            let status = (error as? YtDlpServerError)?.status
            if neverReplied(error) || (status ?? 0) >= 500 { return failed(error, host: host) }
            return Probe(result: .notAnOurTubeServer, state: .idle)
        }
        do {
            let me = try await client.me()
            return Probe(
                result: .connected(name: me.name, version: version),
                state: .signedIn(name: me.name, role: me.role))
        } catch let error as YtDlpServerError where error.status == 404 {
            do {
                _ = try await client.library(cursor: nil, limit: 1)
                return Probe(result: .connected(name: nil, version: version), state: .unsupported)
            } catch is CancellationError {
                return nil
            } catch {
                return failed(error, host: host)
            }
        } catch is CancellationError {
            return nil
        } catch {
            return failed(error, host: host)
        }
    }

    /// `true` when no HTTP answer arrived at all (offline, refused, unknown host, timeout).
    private static func neverReplied(_ error: Error) -> Bool {
        guard let error = error as? YtDlpServerError else { return error is URLError }
        return error.status == nil && (error.isTransient || error.message.hasPrefix("Could not reach"))
    }

    private static func failed(_ error: Error, host: String) -> Probe {
        let status = (error as? YtDlpServerError)?.status
        if status == 401 { return Probe(result: .badToken, state: .rejected) }
        let reason: String
        if let status {
            reason = String(
                localized: "The server reported a problem (HTTP \(status)). Try again in a moment.", bundle: .module)
        } else if neverReplied(error) {
            reason = String(
                localized: "Could not reach \(host). Check the address, and that you are on home Wi-Fi or Tailscale.",
                bundle: .module)
        } else {
            reason = String(localized: "The server sent a reply the app could not read.", bundle: .module)
        }
        return Probe(result: .unreachable(reason: reason), state: .unreachable)
    }
}

// MARK: - Wording

extension NASConnectionResult {
    /// The line shown under "Test connection". Never contains the token.
    var message: String {
        switch self {
        case .connected(let name?, let version):
            String(localized: "Connected. Signed in as \(name). Server version \(version).", bundle: .module)
        case .connected(nil, let version):
            String(localized: "Connected. Server version \(version).", bundle: .module)
        case .badToken:
            String(
                localized: "The server did not accept the token. Check it, or ask for a new invite link.",
                bundle: .module)
        case .unreachable(let reason):
            reason
        case .notAnOurTubeServer:
            String(
                localized: "That address answered, but it is not an OurTube server. Check the address.",
                bundle: .module)
        }
    }
}
