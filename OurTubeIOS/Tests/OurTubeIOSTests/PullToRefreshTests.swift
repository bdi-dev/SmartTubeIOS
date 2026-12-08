import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("Pull to refresh keeps the list", .serialized)
@MainActor
struct PullToRefreshTests {
    private func videos(_ ids: [String]) -> [Video] {
        ids.map { Video(id: $0, title: $0, channelTitle: "Channel") }
    }

    private func loadedHome(_ api: MockInnerTubeAPI) async -> HomeViewModel {
        api.homeRowsResult = [VideoGroup(title: "Rec", videos: videos(["rec_old_001"]))]
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: videos(["sub_old_001"]))
        let vm = HomeViewModel(api: api)
        await vm.refresh()
        return vm
    }

    @Test("Home swaps in the new feed when refresh returns")
    func homeReplacesFeed() async {
        let api = MockInnerTubeAPI()
        let vm = await loadedHome(api)
        defer { vm.cancel() }
        api.homeRowsResult = [VideoGroup(title: "Rec", videos: videos(["rec_new_001"]))]
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: videos(["sub_new_001"]))

        await vm.refresh()

        #expect(vm.mergedVideos.map(\.id) == ["rec_new_001", "sub_new_001"])
        #expect(!vm.isRefreshing)
    }

    @Test("A failed Home refresh leaves the feed as it was")
    func homeFailureKeepsFeed() async {
        let api = MockInnerTubeAPI()
        let vm = await loadedHome(api)
        defer { vm.cancel() }
        let before = vm.mergedVideos.map(\.id)
        api.errorToThrow = URLError(.notConnectedToInternet)

        await vm.refresh()

        #expect(vm.mergedVideos.map(\.id) == before)
        #expect(!vm.isRefreshing)
    }

    @Test("A section chip keeps its videos when the refresh fails, and replaces them when it works")
    func sectionRefresh() async {
        let api = MockInnerTubeAPI()
        api.musicResult = VideoGroup(title: "Music", videos: videos(["music_old01"]))
        let vm = BrowseViewModel(api: api, initialSection: BrowseSection(id: "music", title: "Music", type: .music))
        await vm.refresh()

        api.errorToThrow = URLError(.notConnectedToInternet)
        await vm.refresh()
        #expect(vm.videoGroups.flatMap(\.videos).map(\.id) == ["music_old01"])

        api.errorToThrow = nil
        api.musicResult = VideoGroup(title: "Music", videos: videos(["music_new01"]))
        await vm.refresh()
        #expect(vm.videoGroups.flatMap(\.videos).map(\.id) == ["music_new01"])
    }

    @Test("A playlist refresh replaces the list without repeating it")
    func playlistRefresh() async {
        let api = MockInnerTubeAPI()
        api.playlistVideosResult = VideoGroup(title: "Playlist", videos: videos(["list_000001"]))
        let vm = PlaylistViewModel(api: api)
        await vm.refresh()
        await vm.refresh()

        #expect(vm.videos.map(\.id) == ["list_000001"])
        #expect(!vm.isLoading)
    }

    private struct FakeQueue: QueuedPlaylistLoader {
        let queued: [Video]
        func loadQueuedVideos(for playlistId: String) async -> [Video]? {
            await Task.yield()
            return playlistId == "queue" ? queued : nil
        }
    }

    @Test("Refreshing the current queue keeps showing the queue")
    func queueRefresh() async {
        let api = MockInnerTubeAPI()
        let vm = PlaylistViewModel(api: api, queueLoader: FakeQueue(queued: videos(["queued_0001"])))
        vm.load(playlistId: "queue")
        await vm.refresh()

        #expect(vm.videos.map(\.id) == ["queued_0001"])
        #expect(!api.calls.contains { $0.method == "fetchPlaylistVideos" })
    }
}
