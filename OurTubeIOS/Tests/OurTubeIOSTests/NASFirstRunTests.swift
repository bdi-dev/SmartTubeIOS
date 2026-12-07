import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

@Suite("NASFirstRunPolicy")
struct NASFirstRunPolicyTests {
    private static let token = String(repeating: "a", count: 43)

    @Test(
        "the card shows only with no server and no dismissal",
        arguments: [(false, false, true), (false, true, false), (true, false, false), (true, true, false)])
    func truthTable(configured: Bool, dismissed: Bool, shows: Bool) {
        #expect(NASFirstRunPolicy.shouldShow(configured: configured, dismissed: dismissed) == shows)
    }

    @Test("the dismissal key is stable")
    func key() {
        #expect(NASFirstRunPolicy.dismissedKey == "ourtube_nas_firstrun_dismissed")
    }

    @Test("an invite link is found in pasted text")
    func pasted() throws {
        let invite = try #require(
            NASFirstRunPolicy.invite(
                fromPasted: "Here you go:\n ourtube://nas?url=http://nas.local:8080&token=abc \nenjoy"))
        #expect(invite.serverURL.absoluteString == "http://nas.local:8080")
        #expect(invite.token == "abc")
        #expect(NASFirstRunPolicy.invite(fromPasted: "https://example.com") == nil)
        #expect(NASFirstRunPolicy.invite(fromPasted: "") == nil)
    }

    @Test("typed details become the same invite a link would, only when both are valid")
    func typed() throws {
        let invite = try #require(
            NASFirstRunPolicy.invite(address: " https://nas.example:8443/yt ", token: " \(Self.token)\n"))
        #expect(invite.serverURL.absoluteString == "https://nas.example:8443/yt")
        #expect(invite.token == Self.token)
        #expect(NASFirstRunPolicy.invite(address: "nas.example", token: Self.token) == nil)
        #expect(NASFirstRunPolicy.invite(address: "https://nas.example", token: "short") == nil)
    }
}

/// Answers `health`, `me` and `library` from fixed results.
private final class ProbeClient: YtDlpServerClient, @unchecked Sendable {
    var healthResult: Result<YtDlpHealth, Error> = .success(YtDlpHealth(ok: true, ytdlpVersion: "x", apiVersion: 6))
    var meResult: Result<YtDlpMe, Error> = .success(YtDlpMe(id: "1", name: "Sam", role: .user))
    var libraryFailure: Error?
    private(set) var calls: [String] = []

    func health() throws -> YtDlpHealth {
        calls.append("health")
        return try healthResult.get()
    }

    func me() throws -> YtDlpMe {
        calls.append("me")
        return try meResult.get()
    }

    func library(cursor: String?, limit: Int) throws -> YtDlpLibraryPage {
        calls.append("library")
        if let libraryFailure { throw libraryFailure }
        return YtDlpLibraryPage(items: [], nextCursor: nil)
    }

    private func unused() -> YtDlpServerError { YtDlpServerError(message: "not used by these tests") }
    func setKeep(videoId: String, keep: Bool) throws { throw unused() }
    func deleteFromServer(videoId: String) throws { throw unused() }
    func status() throws -> YtDlpServerStatus { throw unused() }
    func createJob(_ request: YtDlpJobRequest) throws -> YtDlpJobState { throw unused() }
    func jobState(videoId: String) throws -> YtDlpJobState { throw unused() }
}

@MainActor
@Suite("NASFirstRunViewModel")
struct NASFirstRunViewModelTests {
    private func probe(_ client: ProbeClient) async -> NASConnectionResult? {
        await NASAccountViewModel().testConnection(client: client, host: "nas.example")
    }

    @Test("a working server names the person")
    func connected() async {
        let result = await probe(ProbeClient())
        #expect(result == .connected(name: "Sam", version: 6))
    }

    @Test("a refused token is reported")
    func badToken() async {
        let client = ProbeClient()
        client.meResult = .failure(YtDlpServerError(message: "no", status: 401))
        let result = await probe(client)
        #expect(result == .badToken)
    }

    @Test("a server without /v1/me is checked through the library")
    func oldServer() async {
        let client = ProbeClient()
        client.meResult = .failure(YtDlpServerError(message: "none", status: 404))
        let ok = await probe(client)
        #expect(ok == .connected(name: nil, version: 6))
        #expect(client.calls == ["health", "me", "library"])

        client.libraryFailure = YtDlpServerError(message: "no", status: 401)
        let refused = await probe(client)
        #expect(refused == .badToken)
    }

    @Test("no answer is unreachable; a wrong answer is not an OurTube server")
    func healthFailures() async {
        let client = ProbeClient()
        client.healthResult = .failure(YtDlpServerError(message: "offline", isTransient: true))
        let offline = await probe(client)
        guard case .unreachable(let reason) = offline else {
            Issue.record("expected unreachable, got \(String(describing: offline))")
            return
        }
        #expect(reason.contains("nas.example"))

        client.healthResult = .failure(YtDlpServerError(message: "HTTP 404", status: 404))
        let wrong = await probe(client)
        #expect(wrong == .notAnOurTubeServer)

        client.healthResult = .success(YtDlpHealth(ok: false, ytdlpVersion: nil, apiVersion: nil))
        let notOK = await probe(client)
        #expect(notOK == .notAnOurTubeServer)
    }

    @Test("typing asks nothing; a test runs once, and editing a field drops its result")
    func draft() async {
        let client = ProbeClient()
        let model = NASFirstRunViewModel { _, _ in client }
        model.address = "https://nas.example"
        for _ in 0..<43 { model.token.append("a") }
        #expect(client.calls.isEmpty)

        await model.test()
        #expect(client.calls == ["health", "me"])
        #expect(model.result == .connected(name: "Sam", version: 6))

        model.token.append("b")
        #expect(model.result == nil)
    }

    @Test("hints appear only for text that is wrong, and no message holds the token")
    func hints() {
        let model = NASFirstRunViewModel()
        #expect(model.addressHint == nil)
        #expect(model.tokenHint == nil)
        model.address = "nas.local"
        model.token = "has a space in it somewhere"
        #expect(model.addressHint != nil)
        #expect(model.tokenHint != nil)
        #expect(model.invite == nil)
        #expect(!NASFirstRunViewModel.message(for: .badToken).contains(model.token))
    }
}
