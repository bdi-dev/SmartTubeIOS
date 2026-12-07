import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

/// Answers `/v1/me` with a scripted result. Every other call is unused here.
private final class AccountFakeClient: YtDlpServerClient, @unchecked Sendable {
    let reply: Result<YtDlpMe, Error>
    init(_ reply: Result<YtDlpMe, Error>) { self.reply = reply }

    // swiftlint:disable:next async_without_await
    func me() async throws -> YtDlpMe { try reply.get() }
    // swiftlint:disable:next async_without_await
    func status() async throws -> YtDlpServerStatus {
        throw YtDlpServerError(message: "not used by these tests")
    }
    // swiftlint:disable:next async_without_await
    func createJob(_ request: YtDlpJobRequest) async throws -> YtDlpJobState {
        throw YtDlpServerError(message: "not used by these tests")
    }
    // swiftlint:disable:next async_without_await
    func jobState(videoId: String) async throws -> YtDlpJobState {
        throw YtDlpServerError(message: "not used by these tests")
    }
    // swiftlint:disable:next async_without_await
    func health() async throws -> YtDlpHealth { YtDlpHealth(ok: true, ytdlpVersion: nil) }
    // swiftlint:disable:next async_without_await
    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        YtDlpLibraryPage(items: [], nextCursor: nil)
    }
    // swiftlint:disable:next async_without_await
    func setKeep(videoId: String, keep: Bool) async throws {}
    // swiftlint:disable:next async_without_await
    func deleteFromServer(videoId: String) async throws {}
}

@Suite("NAS account state")
@MainActor
struct NASAccountViewModelTests {
    @Test("a valid token shows the name and role")
    func signedIn() async {
        let client = AccountFakeClient(.success(YtDlpMe(id: "u1", name: "Sam", role: .user)))
        let vm = NASAccountViewModel()
        await vm.load(client: client)
        #expect(vm.state == .signedIn(name: "Sam", role: .user))
    }

    @Test("an admin token reports the admin role")
    func adminRole() async {
        let client = AccountFakeClient(.success(YtDlpMe(id: "admin", name: "Ian", role: .admin)))
        let vm = NASAccountViewModel()
        await vm.load(client: client)
        #expect(vm.state == .signedIn(name: "Ian", role: .admin))
    }

    @Test("a 401 means the token is revoked or wrong")
    func rejected() async {
        let client = AccountFakeClient(.failure(YtDlpServerError(message: "rejected", status: 401)))
        let vm = NASAccountViewModel()
        await vm.load(client: client)
        #expect(vm.state == .rejected)
    }

    @Test("a 404 means an older server without /v1/me, which hides the row")
    func unsupported() async {
        let client = AccountFakeClient(.failure(YtDlpServerError(message: "no route", status: 404)))
        let vm = NASAccountViewModel()
        await vm.load(client: client)
        #expect(vm.state == .unsupported)
    }

    @Test("no reply from the server is reported as unreachable")
    func unreachable() async {
        let client = AccountFakeClient(.failure(YtDlpServerError(message: "offline", status: nil)))
        let vm = NASAccountViewModel()
        await vm.load(client: client)
        #expect(vm.state == .unreachable)
    }

    @Test("with no client (no URL or token) the state is idle")
    func noClient() async {
        let vm = NASAccountViewModel()
        await vm.load(client: nil)
        #expect(vm.state == .idle)
    }
}

// MARK: - Test connection

/// Scripted health, me and library replies that records which calls were made.
final class ProbeFakeClient: YtDlpServerClient, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private let healthReply: Result<YtDlpHealth, Error>
    private let meReply: Result<YtDlpMe, Error>
    private let libraryError: Error?

    init(
        health: Result<YtDlpHealth, Error> = .success(YtDlpHealth(ok: true, ytdlpVersion: "x", apiVersion: 6)),
        me: Result<YtDlpMe, Error> = .success(YtDlpMe(id: "u1", name: "Sam", role: .user)),
        libraryError: Error? = nil
    ) {
        healthReply = health
        meReply = me
        self.libraryError = libraryError
    }

    var calls: [String] { lock.withLock { log } }
    private func record(_ call: String) { lock.withLock { log.append(call) } }

    // swiftlint:disable:next async_without_await
    func health() async throws -> YtDlpHealth {
        record("health")
        return try healthReply.get()
    }
    // swiftlint:disable:next async_without_await
    func me() async throws -> YtDlpMe {
        record("me")
        return try meReply.get()
    }
    // swiftlint:disable:next async_without_await
    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        record("library \(limit)")
        if let libraryError { throw libraryError }
        return YtDlpLibraryPage(items: [], nextCursor: nil)
    }
    // swiftlint:disable:next async_without_await
    func status() async throws -> YtDlpServerStatus { throw YtDlpServerError(message: "not used") }
    // swiftlint:disable:next async_without_await
    func createJob(_ request: YtDlpJobRequest) async throws -> YtDlpJobState {
        throw YtDlpServerError(message: "not used")
    }
    // swiftlint:disable:next async_without_await
    func jobState(videoId: String) async throws -> YtDlpJobState { throw YtDlpServerError(message: "not used") }
    // swiftlint:disable:next async_without_await
    func setKeep(videoId: String, keep: Bool) async throws {}
    // swiftlint:disable:next async_without_await
    func deleteFromServer(videoId: String) async throws {}
}

@Suite("NAS test connection")
@MainActor
struct NASTestConnectionTests {
    private func run(_ client: ProbeFakeClient) async -> (NASConnectionResult?, NASAccountViewModel.State) {
        let vm = NASAccountViewModel()
        let result = await vm.testConnection(client: client, host: "nas.local")
        return (result, vm.state)
    }

    @Test("connected shows the name and version, with no fake job probe")
    func connected() async {
        let client = ProbeFakeClient()
        let (result, state) = await run(client)
        #expect(result == .connected(name: "Sam", version: 6))
        #expect(state == .signedIn(name: "Sam", role: .user))
        #expect(client.calls == ["health", "me"])
        #expect(result?.message.contains("Sam") == true)
    }

    @Test("a 401 is a bad token")
    func badToken() async {
        let client = ProbeFakeClient(me: .failure(YtDlpServerError(message: "rejected", status: 401)))
        let (result, state) = await run(client)
        #expect(result == .badToken)
        #expect(state == .rejected)
    }

    @Test("a server without /v1/me is checked with a one-item library request")
    func oldServer() async {
        let client = ProbeFakeClient(
            health: .success(YtDlpHealth(ok: true, ytdlpVersion: nil, apiVersion: 2)),
            me: .failure(YtDlpServerError(message: "no route", status: 404)))
        let (result, state) = await run(client)
        #expect(result == .connected(name: nil, version: 2))
        #expect(state == .unsupported)
        #expect(client.calls == ["health", "me", "library 1"])
    }

    @Test("an old server that refuses the token on the library request is a bad token")
    func oldServerBadToken() async {
        let client = ProbeFakeClient(
            me: .failure(YtDlpServerError(message: "no route", status: 404)),
            libraryError: YtDlpServerError(message: "rejected", status: 401))
        #expect(await run(client).0 == .badToken)
    }

    @Test("no answer is unreachable, in plain language naming the host")
    func unreachable() async {
        let client = ProbeFakeClient(
            health: .failure(YtDlpServerError(message: "Could not reach the yt-dlp server: x", isTransient: true)))
        let (result, state) = await run(client)
        guard case .unreachable(let reason) = result else {
            Issue.record("expected unreachable, got \(String(describing: result))")
            return
        }
        #expect(reason.contains("nas.local"))
        #expect(reason.contains("Wi-Fi"))
        #expect(state == .unreachable)
        #expect(client.calls == ["health"])
    }

    @Test("something else answering is not an OurTube server")
    func notOurs() async {
        let replies: [Error] = [
            YtDlpServerError(message: "not found", status: 404),
            YtDlpServerError(message: "The yt-dlp server sent an unexpected reply"),
        ]
        for error in replies {
            let client = ProbeFakeClient(health: .failure(error))
            #expect(await run(client).0 == .notAnOurTubeServer)
        }
        let notOk = ProbeFakeClient(health: .success(YtDlpHealth(ok: false, ytdlpVersion: nil)))
        #expect(await run(notOk).0 == .notAnOurTubeServer)
    }
}
