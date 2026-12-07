import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

@MainActor
@Suite("NASLibraryViewModel batch actions")
struct NASLibraryBatchTests {
    private static func loaded(_ ids: [String]) async -> (NASLibraryViewModel, NASFakeClient) {
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: ids.map { nasItem($0) }, nextCursor: nil)])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()
        return (vm, client)
    }

    @Test("batch keep marks every row and leaves no message")
    func keepAll() async {
        let (vm, client) = await Self.loaded(["a", "b", "c"])

        await vm.setKeep(videoIds: ["a", "b", "c"], keep: true)

        #expect(client.keepCalls.map(\.videoId) == ["a", "b", "c"])
        #expect(vm.items.map(\.keep) == [true, true, true])
        #expect(vm.batchMessage == nil)
    }

    @Test("a partial batch keep reports the failures and still keeps the rest")
    func keepPartial() async {
        let (vm, client) = await Self.loaded(["a", "b", "c"])
        client.keepFailures["b"] = YtDlpServerError(message: "boom", status: 500)

        await vm.setKeep(videoIds: ["a", "b", "c"], keep: true)

        #expect(vm.items.map(\.keep) == [true, false, true])
        #expect(vm.batchMessage == "Could not keep 1 of 3: boom")
    }

    @Test("batch delete removes only what the server deleted; a busy download stays")
    func deletePartial() async {
        let (vm, client) = await Self.loaded(["a", "b", "c"])
        client.deleteFailures["b"] = YtDlpServerError(message: "conflict", status: 409)

        await vm.deleteFromNAS(videoIds: ["a", "b", "c"])

        #expect(client.deletedIds == ["a", "c"])
        #expect(vm.items.map(\.videoId) == ["b"])
        #expect(vm.batchMessage == "Could not delete 1 of 3: Still downloading on the NAS")
    }

    @Test("a page that loads afterwards keeps the batch message; a refresh or Dismiss clears it")
    func batchMessageSurvivesPageLoad() async {
        let client = NASFakeClient(pages: [
            YtDlpLibraryPage(items: nasItems("p", 20), nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("q")], nextCursor: nil),
        ])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()
        client.keepFailures["p0"] = YtDlpServerError(message: "boom", status: 500)
        await vm.setKeep(videoIds: ["p0"], keep: true)

        await vm.loadMoreIfNeeded(after: "p19")
        #expect(vm.batchMessage == "Could not keep 1 of 1: boom")

        await vm.refresh()
        #expect(vm.batchMessage == nil)

        await vm.setKeep(videoIds: ["p0"], keep: true)
        vm.dismissBatchMessage()
        #expect(vm.batchMessage == nil)
    }
}

@MainActor
@Suite("NASLibraryViewModel whole-library loading")
struct NASLibraryWholeLoadTests {
    private static let size = NASLibraryViewModel.pageSize

    private static func threePages(_ prefix: String = "p") -> [YtDlpLibraryPage] {
        [
            YtDlpLibraryPage(items: nasItems(prefix, size), nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("\(prefix)q")], nextCursor: "c2"),
            YtDlpLibraryPage(items: [nasItem("\(prefix)r")], nextCursor: nil),
        ]
    }

    @Test("loading all pages follows the cursor to the end, only while the query needs it")
    func loadAll() async {
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()

        await vm.loadAllPages()
        #expect(client.cursors == [nil])

        vm.setNeedsWholeLibrary(true)
        await vm.loadAllPages()

        #expect(client.cursors == [nil, "c1", "c2"])
        #expect(vm.items.count == Self.size + 2)
        #expect(vm.nextCursor == nil)
        #expect(!vm.isLoading)
        let loads = vm.finishedLoads
        await vm.loadAllPages()
        #expect(vm.finishedLoads == loads)
    }

    @Test("a whole-library load does not stop the quiet reload once the query is cleared")
    func quietReloadAfterLoadAll() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()
        vm.setNeedsWholeLibrary(true)
        await vm.loadAllPages()
        vm.setNeedsWholeLibrary(false)

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        client.pages = [YtDlpLibraryPage(items: [nasItem("new")], nextCursor: nil)]
        await vm.appear()

        #expect(vm.items.map(\.videoId) == ["new"])
    }

    @Test("a row seen past page 1 does stop the quiet reload")
    func deepRowSkipsQuietReload() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()
        vm.setNeedsWholeLibrary(true)
        await vm.loadAllPages()
        // Seen while the query was on: says nothing about how far the person scrolled.
        vm.rowAppeared("pr")
        vm.setNeedsWholeLibrary(false)
        vm.rowAppeared("pq")

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        await vm.appear()

        #expect(client.cursors == [nil, "c1", "c2"])
    }

    @Test("while the query needs the library, a quiet reload reloads every page")
    func quietReloadUnderQuery() async {
        let clock = NASTestClock()
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore(), now: { clock.now })
        await vm.appear()
        vm.setNeedsWholeLibrary(true)
        await vm.loadAllPages()

        clock.advance(NASLibraryViewModel.quietReloadInterval + 1)
        client.pages = Self.threePages("n")
        await vm.appear()

        #expect(client.cursors == [nil, "c1", "c2", nil, "c1", "c2"])
        #expect(vm.items.count == Self.size + 2)
        #expect(vm.items.last?.videoId == "nr")
        #expect(vm.nextCursor == nil)
    }

    @Test("a first load under a query already set loads every page")
    func firstLoadUnderQuery() async {
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        vm.setNeedsWholeLibrary(true)

        await vm.appear()

        #expect(client.cursors == [nil, "c1", "c2"])
    }

    @Test("clearing the query or cancelling stops after the request in flight", arguments: [true, false])
    func stops(byClearing: Bool) async {
        let client = NASFakeClient(pages: Self.threePages())
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()
        let gate = NASHealthGate()
        client.pageGate = gate
        vm.setNeedsWholeLibrary(true)
        let load = Task { await vm.loadAllPages() }
        await gate.waitUntilStarted()

        if byClearing { vm.setNeedsWholeLibrary(false) } else { load.cancel() }
        await gate.release()
        await load.value

        #expect(client.cursors == [nil, "c1"])
        #expect(!vm.isLoading)
    }

    @Test("a server that repeats a cursor does not loop")
    func repeatingCursor() async {
        let client = NASFakeClient(pages: [
            YtDlpLibraryPage(items: nasItems("p", 20), nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("q")], nextCursor: "c2"),
            YtDlpLibraryPage(items: [nasItem("r")], nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("s")], nextCursor: "c1"),
        ])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()
        vm.setNeedsWholeLibrary(true)

        await vm.loadAllPages()

        #expect(client.cursors == [nil, "c1", "c2"])
        #expect(vm.nextCursor == nil)
    }

    @Test("a failed page is not retried until the query is set again")
    func failedPageNotRetried() async {
        let client = NASFakeClient(pages: [YtDlpLibraryPage(items: nasItems("p", 20), nextCursor: "c1")])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()
        client.libraryFailure = YtDlpServerError(message: "boom", status: 500)
        vm.setNeedsWholeLibrary(true)

        await vm.loadAllPages()
        await vm.loadAllPages()
        #expect(client.cursors == [nil, "c1"])

        vm.setNeedsWholeLibrary(false)
        vm.setNeedsWholeLibrary(true)
        await vm.loadAllPages()
        #expect(client.cursors == [nil, "c1", "c1"])
    }
}
