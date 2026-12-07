import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

private final class FakeTransport: SettingsHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<(Int, String), Error>]
    private var requests: [URLRequest] = []

    init(_ replies: [Result<(Int, String), Error>]) { queue = replies }

    var seen: [URLRequest] { lock.withLock { requests } }

    // swiftlint:disable:next async_without_await
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let reply = lock.withLock { () -> Result<(Int, String), Error> in
            requests.append(request)
            return queue.isEmpty ? .success((500, "")) : queue.removeFirst()
        }
        let (code, body) = try reply.get()
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badURL) }
        return (Data(body.utf8), response)
    }
}

private let blobJSON = #"{"schema":1,"entries":{"hideShorts":{"v":true,"t":1000,"d":"A"}}}"#

private func config(token: String? = "tok", url: String? = "https://nas.example:8787") -> YtDlpServerConfig {
    YtDlpServerConfig(mode: .fallback, baseURL: url.flatMap(URL.init(string:)), token: token)
}

private func store(_ replies: [Result<(Int, String), Error>]) -> (URLSessionSettingsRemote, FakeTransport) {
    let transport = FakeTransport(replies)
    return (URLSessionSettingsRemote(config: { config() }, transport: transport), transport)
}

private func sampleBlob() throws -> SettingsBlob { try SettingsBlobCodec.decode(Data(blobJSON.utf8)) }

@Suite("URLSessionSettingsRemote")
struct URLSessionSettingsRemoteTests {
    @Test("fetch decodes revision and blob, with bearer auth on /v1/settings")
    func fetchDecodes() async throws {
        let (remote, transport) = store([.success((200, #"{"revision":4,"updatedAt":"x","blob":\#(blobJSON)}"#))])
        let snapshot = try await remote.fetch()
        #expect(snapshot.revision == 4)
        #expect(snapshot.blob == (try sampleBlob()))
        let request = try #require(transport.seen.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/v1/settings")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }

    @Test("fetch of an empty server gives a nil blob")
    func fetchEmpty() async throws {
        let (remote, _) = store([.success((200, #"{"revision":0,"updatedAt":null,"blob":null}"#))])
        let snapshot = try await remote.fetch()
        #expect(snapshot == SettingsRemoteSnapshot(revision: 0, blob: nil))
    }

    @Test("an unparsable blob is unreadable")
    func unreadable() async {
        let (remote, _) = store([.success((200, #"{"revision":2,"updatedAt":null,"blob":{"nope":1}}"#))])
        await #expect(throws: SettingsRemoteError.unreadable) { try await remote.fetch() }
    }

    @Test("put sends baseRevision and blob and returns the new revision")
    func putBody() async throws {
        let (remote, transport) = store([.success((200, #"{"revision":5,"updatedAt":"x"}"#))])
        let revision = try await remote.put(baseRevision: 4, blob: try sampleBlob())
        #expect(revision == 5)
        let request = try #require(transport.seen.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["baseRevision"] as? Int == 4)
        let sent = try JSONSerialization.data(withJSONObject: try #require(object["blob"]))
        #expect(try SettingsBlobCodec.decode(sent) == (try sampleBlob()))
    }

    @Test("409 carries the server's current copy")
    func conflict() async throws {
        let (remote, _) = store([
            .success((409, #"{"error":"conflict","revision":7,"blob":\#(blobJSON)}"#))
        ])
        let expected = SettingsRemoteSnapshot(revision: 7, blob: try sampleBlob())
        await #expect(throws: SettingsRemoteError.conflict(expected)) {
            try await remote.put(baseRevision: 3, blob: try sampleBlob())
        }
    }

    @Test("409 with a null blob decodes to a nil blob")
    func conflictNullBlob() async throws {
        let (remote, _) = store([.success((409, #"{"error":"conflict","revision":7,"blob":null}"#))])
        await #expect(throws: SettingsRemoteError.conflict(SettingsRemoteSnapshot(revision: 7, blob: nil))) {
            try await remote.put(baseRevision: 3, blob: try sampleBlob())
        }
    }

    @Test("status mapping: 404 too old, 401 and 403 rejected, 400 and 500 failed, 413 too large")
    func statusMapping() async throws {
        let cases: [(Int, SettingsRemoteError)] = [
            (404, .serverTooOld), (401, .rejected), (403, .rejected),
            (400, .failed("The NAS returned HTTP 400")), (500, .failed("The NAS returned HTTP 500")),
        ]
        for (code, expected) in cases {
            let (remote, _) = store([.success((code, "{}")), .success((code, "{}"))])
            await #expect(throws: expected) { try await remote.fetch() }
            await #expect(throws: expected) { try await remote.put(baseRevision: 0, blob: try sampleBlob()) }
        }
        let (tooBig, _) = store([.success((413, "{}"))])
        await #expect(throws: SettingsRemoteError.failed("The NAS says the settings are too large")) {
            try await tooBig.put(baseRevision: 0, blob: try sampleBlob())
        }
    }

    @Test("transport errors become failed; cancellation stays cancellation")
    func transportErrors() async {
        let (offline, _) = store([.failure(URLError(.notConnectedToInternet))])
        do {
            _ = try await offline.fetch()
            Issue.record("expected an error")
        } catch let error as SettingsRemoteError {
            if case .failed = error {} else { Issue.record("wrong error \(error)") }
        } catch { Issue.record("wrong error \(error)") }

        let (cancelled, _) = store([.failure(URLError(.cancelled))])
        await #expect(throws: CancellationError.self) { try await cancelled.fetch() }
    }

    @Test("reset sends DELETE; 404 means server too old")
    func reset() async throws {
        let (remote, transport) = store([.success((200, #"{"deleted":true}"#)), .success((404, "{}"))])
        try await remote.reset()
        #expect(transport.seen.first?.httpMethod == "DELETE")
        #expect(transport.seen.first?.url?.path == "/v1/settings")
        await #expect(throws: SettingsRemoteError.serverTooOld) { try await remote.reset() }
    }

    @Test("isConfigured follows the live config; unconfigured calls fail without a request")
    func configured() async {
        let transport = FakeTransport([])
        let remote = URLSessionSettingsRemote(config: { config(token: nil) }, transport: transport)
        #expect(!remote.isConfigured)
        await #expect(throws: SettingsRemoteError.failed("The NAS is not set up")) { try await remote.fetch() }
        #expect(transport.seen.isEmpty)
        #expect(URLSessionSettingsRemote(config: { config() }, transport: transport).isConfigured)
    }

    @Test("the owner is the profile from /v1/me; the token only on a server older than that route")
    func owner() async throws {
        let url = try #require(URL(string: "https://nas.example:8787"))
        let (remote, transport) = store([
            .success((200, #"{"id":"sam-1","name":"Sam","role":"user"}"#)),
            .success((404, "")),
            .success((200, #"{"ok":true,"apiVersion":3}"#)),
        ])
        #expect(try await remote.owner() == SettingsOwner(url: url, token: "tok", profileID: "sam-1"))
        #expect(try await remote.owner() == SettingsOwner(url: url, token: "tok", profileID: nil))
        #expect(transport.seen.map { $0.url?.path } == ["/v1/me", "/v1/me", "/v1/health"])
    }

    @Test("anything else at the address is an error, never a person")
    func notAnOwner() async {
        let replies: [[Result<(Int, String), Error>]] = [
            [.success((404, "<html>router</html>")), .success((404, ""))],
            [.success((404, "")), .success((200, "<html>portal</html>"))],
            [.success((404, "")), .success((200, #"{"ok":true,"apiVersion":7}"#))],
            [.success((200, "{}"))],
            [.success((500, ""))],
            [.failure(URLError(.notConnectedToInternet))],
        ]
        for reply in replies {
            let (remote, _) = store(reply)
            await #expect(throws: SettingsRemoteError.self) { try await remote.owner() }
        }
    }

    @Test("a pinned store keeps the token it was made with")
    func pinned() async throws {
        let tokens = Tokens()
        let transport = FakeTransport([.success((200, #"{"revision":1,"blob":null}"#))])
        let remote = URLSessionSettingsRemote(config: { config(token: tokens.current) }, transport: transport)
        let pinned = remote.pinned()
        let before = pinned.credentialFingerprint
        tokens.current = "other"

        _ = try await pinned.fetch()

        #expect(transport.seen.first?.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(pinned.credentialFingerprint == before)
        #expect(remote.credentialFingerprint != before)
    }
}

private final class Tokens: @unchecked Sendable {
    var current = "tok"
}
