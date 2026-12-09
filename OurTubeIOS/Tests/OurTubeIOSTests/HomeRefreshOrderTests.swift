import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("Pulling Home down brings up different videos", .serialized)
@MainActor
struct HomeRefreshOrderTests {
    private func videos(_ ids: [String]) -> [Video] {
        ids.map { Video(id: $0, title: $0, channelTitle: "Channel") }
    }

    private func ids(_ prefix: String, _ range: ClosedRange<Int>) -> [String] {
        range.map { "\(prefix)\($0)" }
    }

    @Test("New videos lead, and the ones at the top move to the bottom")
    func order() {
        let previous = videos(ids("v", 1...20))
        let fetched = videos(ids("v", 1...20) + ["new1", "new2"])

        let shown = HomeViewModel.newFirst(fetched, after: previous).map(\.id)

        #expect(shown == ["new1", "new2"] + ids("v", 13...20) + ids("v", 1...12))
        #expect(HomeViewModel.newFirst(fetched, after: []).map(\.id) == fetched.map(\.id))
    }

    @Test("A refresh with little new reads one more page of recommendations")
    func topsUp() async {
        let api = MockInnerTubeAPI()
        api.homeRowsResult = [VideoGroup(title: "Rec", videos: videos(["same1", "same2"]), nextPageToken: "page2")]
        api.homeRowsMoreResult = [VideoGroup(title: "Rec", videos: videos(["same2", "extra1"]))]
        let vm = HomeViewModel(api: api)
        defer { vm.cancel() }
        await vm.refresh()
        #expect(vm.mergedVideos.map(\.id) == ["same1", "same2"])

        await vm.refresh()

        #expect(vm.mergedVideos.map(\.id) == ["extra1", "same1", "same2"])
    }
}

@Suite("Every video of a playlist")
@MainActor
struct PlaylistVideoListTests {
    private struct NoQueue: QueuedPlaylistLoader {
        func loadQueuedVideos(for playlistId: String) async -> [Video]? {
            await Task.yield()
            return nil
        }
    }

    @Test("All pages are read once each, without repeats, live streams or upcoming videos")
    func allPages() async throws {
        let api = MockInnerTubeAPI()
        api.playlistPageHandler = { token in
            guard token == nil else {
                // Hands back its own token, which must not be followed again.
                return VideoGroup(
                    title: "P",
                    videos: [
                        Video(id: "two", title: "two", channelTitle: "C"),
                        Video(id: "three", title: "three", channelTitle: "C"),
                        Video(id: "live", title: "live", channelTitle: "C", isLive: true),
                    ],
                    nextPageToken: "next")
            }
            return VideoGroup(
                title: "P",
                videos: ["one", "two"].map { Video(id: $0, title: $0, channelTitle: "C") },
                nextPageToken: "next")
        }

        let found = try await PlaylistVideoList.all(playlistId: "PL1", api: api, queueLoader: NoQueue())

        #expect(found.map(\.id) == ["one", "two", "three"])
        #expect(api.calls.filter { $0.method == "fetchPlaylistVideos" }.count == 2)
    }
}

@Suite("Channel pictures")
@MainActor
struct ChannelAvatarStoreTests {
    @Test("A channel is asked once, and its picture survives a relaunch")
    func resolvesOnce() async throws {
        let suite = "ChannelAvatarStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = MockInnerTubeAPI()
        api.channelThumbnailResult = URL(string: "https://example.com/a.jpg")
        let ids = (1...10).map { "UC\($0)" }

        let store = ChannelAvatarStore(defaults: defaults)
        await store.resolve(ids, api: api)
        await store.resolve(ids, api: api)

        #expect(store.urls.count == 10)
        #expect(api.calls.filter { $0.method == "fetchChannelThumbnailURL" }.count == 10)
        #expect(ChannelAvatarStore(defaults: defaults).urls == store.urls)
    }

    @Test("A cancelled caller does not strand the channels a second caller is waiting for")
    func cancelledCaller() async {
        let api = MockInnerTubeAPI()
        api.channelThumbnailResult = URL(string: "https://example.com/a.jpg")
        let store = ChannelAvatarStore(defaults: nil)
        let ids = (1...10).map { "UC\($0)" }

        let first = Task { await store.resolve(ids, api: api) }
        first.cancel()
        await store.resolve(ids + ["UC11"], api: api)
        await first.value

        #expect(store.urls.count == 11)
    }
}
