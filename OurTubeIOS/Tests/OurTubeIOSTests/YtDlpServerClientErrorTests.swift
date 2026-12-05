import Foundation
import Testing

@testable import OurTubeIOS

/// Answers every request from a closure the test sets, and records the requests it saw.
private class ClientStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reply: @Sendable (URLRequest) -> Result<Int, URLError> = { _ in .success(200)
    }
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static func set(_ reply: @escaping @Sendable (URLRequest) -> Result<Int, URLError>) {
        lock.withLock {
            Self.reply = reply
            seen = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (outcome, _) = Self.lock.withLock { () -> (Result<Int, URLError>, Void) in
            Self.seen.append(request)
            return (Self.reply(request), ())
        }
        switch outcome {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let status):
            guard let url = request.url,
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"ok":true,"ytdlpVersion":"x","apiVersion":2}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

private func makeClient(timeout: TimeInterval = 30) -> URLSessionYtDlpServerClient? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ClientStubProtocol.self]
    guard let base = URL(string: "https://nas.example.test") else { return nil }
    return URLSessionYtDlpServerClient(
        baseURL: base, token: "t", session: URLSession(configuration: configuration), timeout: timeout)
}

@Suite("URLSessionYtDlpServerClient errors and timeouts", .serialized)
struct YtDlpServerClientErrorTests {
    @Test("a cancelled request surfaces as CancellationError, not a server error")
    func cancelledMapsToCancellation() async throws {
        ClientStubProtocol.set { _ in .failure(URLError(.cancelled)) }
        let client = try #require(makeClient())

        await #expect(throws: CancellationError.self) { _ = try await client.me() }
    }

    @Test(
        "timeouts and offline errors are transient",
        arguments: [URLError.Code.timedOut, .notConnectedToInternet, .cannotConnectToHost, .networkConnectionLost])
    func transientErrors(code: URLError.Code) async throws {
        ClientStubProtocol.set { _ in .failure(URLError(code)) }
        let client = try #require(makeClient())

        let error = await #expect(throws: YtDlpServerError.self) { _ = try await client.me() }
        #expect(error?.isTransient == true)
        #expect(error?.status == nil)
    }

    @Test("a DNS failure is not transient", arguments: [URLError.Code.cannotFindHost, .badURL])
    func otherURLErrorsNotTransient(code: URLError.Code) async throws {
        ClientStubProtocol.set { _ in .failure(URLError(code)) }
        let client = try #require(makeClient())

        let error = await #expect(throws: YtDlpServerError.self) { _ = try await client.me() }
        #expect(error?.isTransient == false)
    }

    @Test("an HTTP error is a definite answer, never transient", arguments: [401, 500])
    func httpErrorsNotTransient(status: Int) async throws {
        ClientStubProtocol.set { _ in .success(status) }
        let client = try #require(makeClient())

        let error = await #expect(throws: YtDlpServerError.self) { _ = try await client.me() }
        #expect(error?.isTransient == false)
        #expect(error?.status == status)
    }

    @Test("health uses the short probe timeout; other calls keep the client timeout")
    func healthTimeoutCapped() async throws {
        ClientStubProtocol.set { _ in .success(200) }
        let client = try #require(makeClient(timeout: 30))

        _ = try await client.health()
        _ = try? await client.me()

        let timeouts = ClientStubProtocol.requests.map(\.timeoutInterval)
        #expect(timeouts == [ConfigurableDownloadFetcher.probeTimeout, 30])
    }

    @Test("a client timeout shorter than the probe timeout is kept for health")
    func shortClientTimeoutKept() async throws {
        ClientStubProtocol.set { _ in .success(200) }
        let client = try #require(makeClient(timeout: 2))

        _ = try await client.health()

        #expect(ClientStubProtocol.requests.map(\.timeoutInterval) == [2])
    }
}
