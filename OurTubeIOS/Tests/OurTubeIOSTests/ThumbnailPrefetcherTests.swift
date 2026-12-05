import Foundation
import Testing

@testable import OurTubeIOS

/// A URL protocol that records requests and holds each one until the test finishes it.
private class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var started: [URL] = []
    nonisolated(unsafe) private static var live: [StubURLProtocol] = []
    nonisolated(unsafe) private static var failing = Set<URL>()
    nonisolated(unsafe) private static var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    static func reset(failing urls: Set<URL> = []) {
        lock.withLock {
            started = []
            live = []
            failing = urls
            waiters = []
        }
    }

    static var startedURLs: [URL] { lock.withLock { started } }

    /// Returns once at least `count` requests have started in total.
    static func waitForStarted(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool in
                if started.count >= count { return true }
                waiters.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    /// Completes the oldest held request.
    static func finishOldest() {
        let oldest = lock.withLock { () -> StubURLProtocol? in
            live.isEmpty ? nil : live.removeFirst()
        }
        oldest?.finish()
    }

    /// Completes every held request (failing the ones marked to fail).
    static func finishAll() {
        let held = lock.withLock { () -> [StubURLProtocol] in
            defer { live = [] }
            return live
        }
        for request in held { request.finish() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let ready = Self.lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            if let url = request.url { Self.started.append(url) }
            Self.live.append(self)
            let count = Self.started.count
            let due = Self.waiters.filter { $0.count <= count }
            Self.waiters.removeAll { $0.count <= count }
            return due.map(\.continuation)
        }
        ready.forEach { $0.resume() }
    }

    override func stopLoading() {}

    private func finish() {
        guard let url = request.url else { return }
        if Self.lock.withLock({ Self.failing.contains(url) }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = URLResponse(url: url, mimeType: "image/jpeg", expectedContentLength: 1, textEncodingName: nil)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([1]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func url(_ index: Int) -> URL { URL(string: "https://example.test/\(index).jpg") ?? URL(fileURLWithPath: "/") }

/// A clock the test moves by hand.
private final class PrefetchClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

@MainActor
@Suite("ThumbnailPrefetcher", .serialized)
struct ThumbnailPrefetcherTests {
    @Test("at most maxInFlight requests run at once, and the newest queued URL goes first")
    func capAndLIFO() async {
        StubURLProtocol.reset()
        let prefetcher = ThumbnailPrefetcher(session: stubSession())
        let max = ThumbnailPrefetcher.maxInFlight

        // First call fills the in-flight slots; the second queues behind them.
        prefetcher.enqueue((0..<max).map(url))
        await StubURLProtocol.waitForStarted(max)
        prefetcher.enqueue([url(100), url(101)])
        prefetcher.enqueue([url(200), url(201)])
        #expect(StubURLProtocol.startedURLs.count == max)

        // One slot at a time, so each start is the one queued request that was picked next.
        for step in 1...4 {
            StubURLProtocol.finishOldest()
            await StubURLProtocol.waitForStarted(max + step)
        }
        // Newest call first, and nearest-first inside a call.
        #expect(StubURLProtocol.startedURLs.suffix(4) == [url(200), url(201), url(100), url(101)])

        StubURLProtocol.finishAll()
        await prefetcher.waitUntilIdle()
    }

    @Test("a URL already requested is not requested again")
    func dedupe() async {
        StubURLProtocol.reset()
        let prefetcher = ThumbnailPrefetcher(session: stubSession())

        prefetcher.enqueue([url(1), url(2)])
        prefetcher.enqueue([url(2), url(1), url(3)])
        await StubURLProtocol.waitForStarted(3)
        StubURLProtocol.finishAll()
        await prefetcher.waitUntilIdle()

        #expect(Set(StubURLProtocol.startedURLs) == [url(1), url(2), url(3)])
        #expect(StubURLProtocol.startedURLs.count == 3)
    }

    @Test("a URL that failed is not retried during the backoff, then can be requested again")
    func retryAfterBackoff() async {
        StubURLProtocol.reset(failing: [url(1)])
        let clock = PrefetchClock()
        let prefetcher = ThumbnailPrefetcher(session: stubSession(), now: { clock.now })

        prefetcher.enqueue([url(1)])
        await StubURLProtocol.waitForStarted(1)
        StubURLProtocol.finishAll()
        await prefetcher.waitUntilIdle()

        clock.advance(ThumbnailPrefetcher.failureBackoff - 1)
        prefetcher.enqueue([url(1)])
        #expect(prefetcher.pendingCount == 0)
        #expect(StubURLProtocol.startedURLs == [url(1)])

        clock.advance(2)
        prefetcher.enqueue([url(1)])
        await StubURLProtocol.waitForStarted(2)
        StubURLProtocol.finishAll()
        await prefetcher.waitUntilIdle()

        #expect(StubURLProtocol.startedURLs == [url(1), url(1)])
    }

    @Test("URLs dropped by the pending cap are forgotten, so they can be queued again")
    func pendingCapForgetsDropped() async {
        StubURLProtocol.reset()
        let prefetcher = ThumbnailPrefetcher(session: stubSession())
        let max = ThumbnailPrefetcher.maxInFlight
        prefetcher.enqueue((0..<max).map(url))
        await StubURLProtocol.waitForStarted(max)

        // Nearest first: 1000 is nearest, so the farthest ones (the end of the batch) are dropped.
        let batch = (1000..<(1000 + ThumbnailPrefetcher.maxPending + 5)).map(url)
        prefetcher.enqueue(batch)
        #expect(prefetcher.pendingCount == ThumbnailPrefetcher.maxPending)

        let dropped = url(1000 + ThumbnailPrefetcher.maxPending + 4)
        prefetcher.enqueue([dropped])
        #expect(prefetcher.pendingCount == ThumbnailPrefetcher.maxPending)
        StubURLProtocol.finishOldest()
        await StubURLProtocol.waitForStarted(max + 1)
        #expect(StubURLProtocol.startedURLs.last == dropped)

        StubURLProtocol.reset()
    }

    @Test("the dedicated session refuses constrained networks and shares the URL cache")
    func sessionConfiguration() {
        let configuration = ThumbnailPrefetcher.makeSession().configuration
        #expect(configuration.allowsConstrainedNetworkAccess == false)
        #expect(configuration.urlCache === URLCache.shared)
    }
}
