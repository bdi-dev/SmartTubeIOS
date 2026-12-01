import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

@MainActor
private final class SearchMockAPI: MockInnerTubeAPI {
    var searchHandler: ((String, String?, SearchFilter) async throws -> VideoGroup)?
    var suggestionsHandler: ((String) async throws -> [String])?

    override func search(query: String, continuationToken: String?, filter: SearchFilter) async throws -> VideoGroup {
        if let searchHandler { return try await searchHandler(query, continuationToken, filter) }
        return try await super.search(query: query, continuationToken: continuationToken, filter: filter)
    }

    override func fetchSearchSuggestions(query: String) async throws -> [String] {
        if let suggestionsHandler { return try await suggestionsHandler(query) }
        return try await super.fetchSearchSuggestions(query: query)
    }
}

@MainActor
private final class SearchResponseGate<Value: Sendable> {
    private var response: CheckedContinuation<Value, Never>?
    private var requestWaiter: CheckedContinuation<Void, Never>?

    func waitForRequest() async {
        if response != nil { return }
        await withCheckedContinuation { requestWaiter = $0 }
    }

    func suspend() async -> Value {
        await withCheckedContinuation {
            response = $0
            requestWaiter?.resume()
            requestWaiter = nil
        }
    }

    func resolve(_ value: Value) {
        response?.resume(returning: value)
        response = nil
    }
}

@Suite("Search failures and pagination", .serialized)
@MainActor
struct SearchFailureTests {
    private func makeVM(_ api: MockInnerTubeAPI) -> SearchViewModel {
        SearchViewModel(api: api, historyStore: SearchHistoryStore(suiteName: "test-\(UUID().uuidString)"))
    }

    private func video(_ id: String) -> Video {
        Video(id: id, title: "Video \(id)", channelTitle: "Channel")
    }

    @Test("initial and pagination failures retry without losing results")
    func failureAndRetry() async {
        let mock = SearchMockAPI()
        let vm = makeVM(mock)
        mock.errorToThrow = NSError(domain: "SearchTest", code: 1)
        vm.query = "test"
        vm.search()
        await vm.searchTask?.value
        #expect(vm.error != nil)
        #expect(!vm.hasCompletedSearch)

        mock.errorToThrow = nil
        mock.searchResult = VideoGroup(videos: [video("first")], nextPageToken: "page")
        vm.retry()
        await vm.searchTask?.value
        #expect(vm.error == nil)
        #expect(vm.results.map(\.id) == ["first"])

        mock.errorToThrow = NSError(domain: "SearchTest", code: 1)
        vm.loadMore()
        await vm.searchTask?.value
        #expect(vm.pageError != nil)
        #expect(vm.results.map(\.id) == ["first"])
        let calls = mock.calls.count
        vm.loadMore()
        #expect(mock.calls.count == calls)
        mock.errorToThrow = nil
        mock.searchResult = VideoGroup(videos: [video("second")])
        vm.retry()
        await vm.searchTask?.value
        #expect(vm.pageError == nil)
        #expect(vm.results.map(\.id) == ["first", "second"])
    }

    @Test("edited query and filter invalidate delayed responses")
    func staleSearchResponses() async {
        let mock = SearchMockAPI()
        let gate = SearchResponseGate<VideoGroup>()
        mock.searchHandler = { query, _, _ in
            if query == "old" { return await gate.suspend() }
            return VideoGroup(videos: [self.video("new")])
        }
        let vm = makeVM(mock)
        vm.query = "old"
        vm.search()
        let oldTask = vm.searchTask
        await gate.waitForRequest()
        vm.query = "new"
        vm.search()
        await vm.searchTask?.value
        gate.resolve(VideoGroup(videos: [video("old")]))
        await oldTask?.value
        #expect(vm.results.map(\.id) == ["new"])
        #expect(!vm.isLoading)

        let filterGate = SearchResponseGate<VideoGroup>()
        mock.searchHandler = { _, _, filter in
            if filter.isDefault { return await filterGate.suspend() }
            return VideoGroup(videos: [self.video("filtered")])
        }
        vm.search()
        let unfilteredTask = vm.searchTask
        await filterGate.waitForRequest()
        vm.applyFilter(SearchFilter(sortOrder: .viewCount))
        await vm.searchTask?.value
        filterGate.resolve(VideoGroup(videos: [video("unfiltered")]))
        await unfilteredTask?.value
        #expect(vm.results.map(\.id) == ["filtered"])
    }

    @Test("clearing a query prevents a delayed suggestion response")
    func staleSuggestions() async {
        let mock = SearchMockAPI()
        let gate = SearchResponseGate<[String]>()
        mock.suggestionsHandler = { _ in await gate.suspend() }
        let vm = makeVM(mock)
        vm.query = "old"
        vm.fetchSuggestions(for: "old")
        let oldTask = vm.suggestTask
        await gate.waitForRequest()
        vm.query = ""
        let recommended = vm.suggestions
        gate.resolve(["stale"])
        await oldTask?.value
        #expect(vm.suggestions == recommended)
        #expect(!vm.suggestions.contains("stale"))
    }

    @Test("pagination uses submitted query and filter after editing")
    func paginationUsesSubmittedSearch() async {
        struct Request {
            let query: String
            let token: String?
            let filter: SearchFilter
        }
        let mock = SearchMockAPI()
        var requests: [Request] = []
        mock.searchHandler = { query, token, filter in
            requests.append(Request(query: query, token: token, filter: filter))
            return VideoGroup(videos: [self.video(token ?? "first")], nextPageToken: token == nil ? "next" : nil)
        }
        let vm = makeVM(mock)
        vm.query = " original "
        let filter = SearchFilter(sortOrder: .viewCount)
        vm.applyFilter(filter)
        await vm.searchTask?.value
        vm.query = "edited"
        vm.loadMore()
        await vm.searchTask?.value
        #expect(requests.count == 2)
        #expect(requests.last?.query == "original")
        #expect(requests.last?.token == "next")
        #expect(requests.last?.filter == filter)
    }

    @Test("hidden pages advance with a bounded automatic load and manual continuation")
    func hiddenPages() async {
        let mock = SearchMockAPI()
        var page = 0
        mock.searchHandler = { _, _, _ in
            page += 1
            return VideoGroup(videos: [self.video("page\(page)")], nextPageToken: page < 5 ? "token\(page)" : nil)
        }
        let vm = makeVM(mock)
        vm.query = "test"
        vm.search()
        await vm.searchTask?.value
        for _ in 0..<4 {
            vm.loadMoreIfPageHidden(visibleVideoIDs: [])
            await vm.searchTask?.value
        }
        #expect(page == 4)
        #expect(vm.hasMore)
        vm.loadMore()
        await vm.searchTask?.value
        #expect(page == 5)
        #expect(vm.results.last?.id == "page5")
        #expect(!vm.hasMore)
    }

    @Test("a hidden first page advances to a visible page")
    func hiddenFirstPage() async {
        let mock = SearchMockAPI()
        var page = 0
        mock.searchHandler = { _, _, _ in
            page += 1
            return VideoGroup(videos: [self.video(page == 1 ? "hidden" : "visible")], nextPageToken: "next")
        }
        let vm = makeVM(mock)
        vm.query = "test"
        vm.search()
        await vm.searchTask?.value
        vm.loadMoreIfPageHidden(visibleVideoIDs: [])
        await vm.searchTask?.value
        vm.loadMoreIfPageHidden(visibleVideoIDs: ["visible"])
        #expect(page == 2)
        #expect(vm.results.map(\.id) == ["hidden", "visible"])
    }

    @Test("the same visible card does not repeatedly trigger pagination")
    func repeatedVisibleCard() async {
        let mock = SearchMockAPI()
        var page = 0
        mock.searchHandler = { _, _, _ in
            page += 1
            return VideoGroup(videos: [self.video("page\(page)")], nextPageToken: "next")
        }
        let vm = makeVM(mock)
        vm.query = "test"
        vm.search()
        await vm.searchTask?.value
        vm.loadMoreFromVisibleCard(id: "page1")
        await vm.searchTask?.value
        vm.loadMoreFromVisibleCard(id: "page1")
        #expect(page == 2)
        vm.loadMoreFromVisibleCard(id: "page2")
        await vm.searchTask?.value
        #expect(page == 3)
    }
}
