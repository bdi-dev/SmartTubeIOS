import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

/// A clock the test moves by hand.
final class NASTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

@MainActor
@Suite("NASLibraryViewModel gate and quiet reload")
struct NASLibraryViewModelGateTests {
    private func firstPage() -> [YtDlpLibraryPage] {
        [YtDlpLibraryPage(items: [nasItem("p0")], nextCursor: nil)]
    }

    @Test(
        "a cancelled health check sets no message, keeps checking and is not retried",
        arguments: [CancellationError(), URLError(.cancelled)] as [any Error])
    func cancellationLeavesGate(error: any Error) async {
        let client = NASFakeClient(pages: firstPage())
        client.healthResult = .failure(error)
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)

        await vm.appear()

        #expect(vm.gate == .visible)
        #expect(vm.message == nil)
        #expect(client.healthCalls == 1)
        #expect(client.cursors.isEmpty)
    }

    @Test("a cancelled recheck keeps the earlier failure message and the visible section")
    func cancelledRecheckKeepsHidden() async {
        let client = NASFakeClient(pages: firstPage())
        client.healthResult = .failure(YtDlpServerError(message: "old", status: 404))
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)
        await vm.appear()
        #expect(vm.gate == .visible)
        #expect(vm.message == "old")

        client.healthResult = .failure(CancellationError())
        await vm.refresh()

        #expect(vm.gate == .visible)
        #expect(vm.message == "old")
    }

    @Test("a persistent transient failure shows a message after one retry and stops checking")
    func persistentFailureHidden() async {
        let client = NASFakeClient(pages: firstPage())
        client.healthResult = .failure(URLError(.timedOut))
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)

        await vm.appear()

        #expect(vm.gate == .visible)
        #expect(vm.message != nil)
        #expect(vm.isChecking == false)
        #expect(client.healthCalls == 2)
    }

    @Test("a raw transient URL error is retried")
    func rawTransientRetried() async {
        let client = NASFakeClient(pages: firstPage())
        client.healthResult = .failure(URLError(.cannotConnectToHost))
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)

        await vm.appear()

        #expect(client.healthCalls == 2)
    }

    @Test(
        "a definite answer is not retried",
        arguments: [
            YtDlpServerError(message: "rejected", status: 401), YtDlpServerError(message: "boom", status: 500),
            YtDlpServerError(message: "bad body", status: nil),
        ])
    func definiteAnswerNotRetried(error: YtDlpServerError) async {
        let client = NASFakeClient(pages: firstPage())
        client.healthResult = .failure(error)
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)

        await vm.appear()

        #expect(client.healthCalls == 1)
        #expect(vm.gate == .visible)
        #expect(vm.message != nil)
        #expect(vm.isChecking == false)
    }

    @Test("a first load that ends without a result stops the checking state")
    func firstLoadWithoutResultStopsChecking() async {
        let client = NASFakeClient(pages: firstPage())
        client.libraryFailure = CancellationError()
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        #expect(vm.isChecking)

        await vm.appear()

        #expect(vm.gate == .visible)
        #expect(vm.items.isEmpty)
        #expect(vm.message == nil)
        #expect(vm.isChecking == false)
    }

    @Test("a returning screen reloads quietly: rows stay and are replaced when the page arrives")
    func quietReloadReplacesRows() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: nasItems("p", 3), nextCursor: nil)])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        client.pages = [YtDlpLibraryPage(items: nasItems("q", 2), nextCursor: nil)]
        await vm.appear()

        #expect(client.cursors == [nil, nil])
        #expect(client.healthCalls == 1)
        #expect(vm.items.map(\.videoId) == ["q0", "q1"])
        #expect(vm.isChecking == false)
    }

    @Test("a quiet reload that fails keeps the rows and sets the message")
    func quietReloadFailureKeepsRows() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: nasItems("p", 3), nextCursor: nil)])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        client.libraryFailure = YtDlpServerError(message: "offline", status: nil)
        await vm.appear()

        #expect(vm.items.count == 3)
        #expect(vm.message == "NAS unreachable")
        #expect(vm.gate == .visible)
        #expect(vm.isChecking == false)
    }

    @Test("quick tab flips do not reload more than once per interval")
    func quietReloadThrottled() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: nasItems("p", 3), nextCursor: nil)])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()

        clock.advance(NASLibraryViewModel.quietReloadInterval - 1)
        await vm.appear()
        #expect(client.cursors == [nil])

        clock.advance(2)
        await vm.appear()
        #expect(client.cursors == [nil, nil])
    }
}

/// A client that suspends in `health` or `library` until its task is cancelled, then reports how it
/// ended. Lets a test cancel a task that is really suspended in the view model.
private final class SuspendingClient: YtDlpServerClient, @unchecked Sendable {
    enum Point { case health, library }
    let point: Point
    let entered: AsyncStream<Void>
    private let enteredContinuation: AsyncStream<Void>.Continuation
    private let never: AsyncStream<Void>

    init(suspendAt point: Point) {
        self.point = point
        (entered, enteredContinuation) = AsyncStream.makeStream()
        (never, _) = AsyncStream.makeStream()
    }

    private func suspend() async throws {
        enteredContinuation.yield()
        // Ends only when the surrounding task is cancelled.
        for await _ in never {}
        try Task.checkCancellation()
    }

    func health() async throws -> YtDlpHealth {
        if point == .health { try await suspend() }
        return YtDlpHealth(ok: true, ytdlpVersion: "x", apiVersion: 2)
    }

    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        if point == .library { try await suspend() }
        return YtDlpLibraryPage(items: [], nextCursor: nil)
    }

    func setKeep(videoId: String, keep: Bool) throws {}
    func deleteFromServer(videoId: String) throws {}
    func me() throws -> YtDlpMe { throw YtDlpServerError(message: "unused") }
    func status() throws -> YtDlpServerStatus { throw YtDlpServerError(message: "unused") }
    func createJob(_ request: YtDlpJobRequest) throws -> YtDlpJobState {
        throw YtDlpServerError(message: "unused")
    }
    func jobState(videoId: String) throws -> YtDlpJobState { throw YtDlpServerError(message: "unused") }
}

@MainActor
@Suite("NASLibraryViewModel real cancellation")
struct NASLibraryViewModelCancellationTests {
    @Test("a task cancelled during the health check leaves the gate and the checking state as they were")
    func cancelDuringHealth() async {
        let client = SuspendingClient(suspendAt: .health)
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), gateRetryDelay: .zero)
        let task = Task { await vm.appear() }

        for await _ in client.entered { break }
        task.cancel()
        await task.value

        #expect(vm.gate == .visible)
        #expect(vm.message == nil)
        #expect(vm.isChecking)
    }

    @Test("a task cancelled during the first page keeps the section visible and still checking")
    func cancelDuringFirstPage() async {
        let client = SuspendingClient(suspendAt: .library)
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        let task = Task { await vm.appear() }

        for await _ in client.entered { break }
        task.cancel()
        await task.value

        #expect(vm.gate == .visible)
        #expect(vm.isChecking)
        #expect(vm.message == nil)
    }

    @Test("a keep or delete that is cancelled sets no message")
    func cancelledActionsSetNoMessage() async {
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: [nasItem("p0")], nextCursor: nil)])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()

        client.setKeepFailure = CancellationError()
        await vm.setKeep(videoId: "p0", keep: true)
        client.deleteFailure = CancellationError()
        await vm.deleteFromNAS(videoId: "p0")

        #expect(vm.message == nil)
        #expect(vm.items.map(\.videoId) == ["p0"])
    }

    @Test("scrolling to a further page does not reset the quiet-reload throttle")
    func paginationKeepsThrottle() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: nasItems("p", 20), nextCursor: "c1")])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()

        clock.advance(NASLibraryViewModel.quietReloadInterval - 1)
        client.pages = [YtDlpLibraryPage(items: [nasItem("q0")], nextCursor: nil)]
        await vm.loadMoreIfNeeded(after: "p19")
        clock.advance(2)
        client.pages = [YtDlpLibraryPage(items: nasItems("r", 3), nextCursor: nil)]
        await vm.appear()

        #expect(client.cursors == [nil, "c1", nil])
        #expect(vm.items.map(\.videoId) == ["r0", "r1", "r2"])
    }

    @Test("a quiet reload is skipped once the user has paged past the first page")
    func quietReloadSkippedWhenPagedDeep() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: [
            YtDlpLibraryPage(items: nasItems("p", NASLibraryViewModel.pageSize), nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("q0")], nextCursor: nil),
        ])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()
        await vm.loadMoreIfNeeded(after: "p\(NASLibraryViewModel.pageSize - 1)")

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        await vm.appear()

        #expect(client.cursors == [nil, "c1"])
        #expect(vm.items.count == NASLibraryViewModel.pageSize + 1)
    }
}
