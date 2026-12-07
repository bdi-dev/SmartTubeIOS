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
        #expect(vm.message == nil)
    }

    @Test("a partial batch keep reports the failures and still keeps the rest")
    func keepPartial() async {
        let (vm, client) = await Self.loaded(["a", "b", "c"])
        client.keepFailures["b"] = YtDlpServerError(message: "boom", status: 500)

        await vm.setKeep(videoIds: ["a", "b", "c"], keep: true)

        #expect(vm.items.map(\.keep) == [true, false, true])
        #expect(vm.message == "Could not keep 1 of 3: boom")
    }

    @Test("batch delete removes only what the server deleted; a busy download stays")
    func deletePartial() async {
        let (vm, client) = await Self.loaded(["a", "b", "c"])
        client.deleteFailures["b"] = YtDlpServerError(message: "conflict", status: 409)

        await vm.deleteFromNAS(videoIds: ["a", "b", "c"])

        #expect(client.deletedIds == ["a", "c"])
        #expect(vm.items.map(\.videoId) == ["b"])
        #expect(vm.message == "Could not delete 1 of 3: Still downloading on the NAS")
    }

    @Test("loading all pages follows the cursor to the end")
    func loadAll() async {
        let client = NASFakeClient(pages: [
            YtDlpLibraryPage(items: nasItems("p", 20), nextCursor: "c1"),
            YtDlpLibraryPage(items: [nasItem("q")], nextCursor: "c2"),
            YtDlpLibraryPage(items: [nasItem("r")], nextCursor: nil),
        ])
        let vm = NASLibraryViewModel(client: client, store: nasMakeStore())
        await vm.appear()

        await vm.loadAllPages()

        #expect(client.cursors == [nil, "c1", "c2"])
        #expect(vm.items.count == 22)
        #expect(vm.nextCursor == nil)
        #expect(!vm.isLoading)
    }
}
