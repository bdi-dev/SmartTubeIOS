import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

// Playlist cover selection: the newest available video of a playlist (its last one, or the first for
// Liked and Watch Later), read from fake playlist pages, and the in-memory cover cache on the
// Playlists section. No network, no sleeps.

private struct CoverFakeError: Error {}

/// Serves the same playlist pages for every playlist. The continuation token is the next page's index.
private actor PlaylistPagesFakeAPI: InnerTubeAPIProtocol {
    let pages: [[Video]]
    var fails = false
    private(set) var requestsByPlaylist: [String: Int] = [:]

    init(pages: [[Video]]) { self.pages = pages }

    func setFails(_ value: Bool) { fails = value }

    func requestCount(for playlistId: String) -> Int { requestsByPlaylist[playlistId, default: 0] }

    func fetchPlaylistVideos(playlistId: String, continuationToken: String?) throws -> VideoGroup {
        requestsByPlaylist[playlistId, default: 0] += 1
        if fails { throw CoverFakeError() }
        let index = Int(continuationToken ?? "0") ?? 0
        let next = index + 1 < pages.count ? "\(index + 1)" : nil
        return VideoGroup(videos: pages[index], nextPageToken: next)
    }

    // MARK: Unused by these tests

    func setAuthToken(_ token: String?) {}
    func setSAPISID(_ value: String?) {}
    func fetchHome(continuationToken: String?) throws -> VideoGroup { throw CoverFakeError() }
    func fetchHomeRows(continuationToken: String?) throws -> [VideoGroup] { throw CoverFakeError() }
    func fetchSubscriptions(continuationToken: String?) throws -> VideoGroup { throw CoverFakeError() }
    func fetchHistory(continuationToken: String?) throws -> VideoGroup { throw CoverFakeError() }
    func fetchShorts() throws -> VideoGroup { throw CoverFakeError() }
    func fetchShortsMore(continuationToken: String) throws -> VideoGroup { throw CoverFakeError() }
    func fetchMusic() throws -> VideoGroup { throw CoverFakeError() }
    func fetchGaming() throws -> VideoGroup { throw CoverFakeError() }
    func fetchNews() throws -> VideoGroup { throw CoverFakeError() }
    func fetchLive() throws -> VideoGroup { throw CoverFakeError() }
    func fetchSports() throws -> VideoGroup { throw CoverFakeError() }
    func fetchUserPlaylists() throws -> [PlaylistInfo] {
        [PlaylistInfo(id: "PLcovers", title: "Covers", videoCount: 3)]
    }
    func fetchSubscribedChannels() throws -> [Channel] { throw CoverFakeError() }
    func fetchChannelThumbnailURL(channelId: String) throws -> URL? { nil }
    func fetchChannel(channelId: String) throws -> (channel: Channel, videos: VideoGroup) {
        throw CoverFakeError()
    }
    func fetchChannelVideos(channelId: String, continuationToken: String?) throws -> VideoGroup {
        throw CoverFakeError()
    }
    func search(query: String, continuationToken: String?, filter: SearchFilter) throws -> VideoGroup {
        throw CoverFakeError()
    }
    func fetchSearchSuggestions(query: String) throws -> [String] { throw CoverFakeError() }
    func addToWatchLater(videoId: String) throws -> String? { throw CoverFakeError() }
    func removeFromWatchLater(setVideoId: String) throws { throw CoverFakeError() }
    func addToPlaylist(playlistId: String, videoId: String) throws { throw CoverFakeError() }
    func removeFromPlaylist(playlistId: String, setVideoId: String) throws { throw CoverFakeError() }
    func sendFeedback(token: String) throws { throw CoverFakeError() }
    func sendFeedbackForVideo(videoId: String, iconType: String) throws { throw CoverFakeError() }
}

/// A video with a thumbnail, as the playlist parser gives it.
private func video(_ id: String, title: String = "Video") -> Video {
    Video(
        id: id, title: title, channelTitle: "c",
        thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"))
}

/// The same video without a thumbnail (an unavailable entry).
private func withoutThumbnail(_ id: String) -> Video {
    var video = video(id)
    video.thumbnailURL = nil
    return video
}

/// The high-quality thumbnail a cover for `videoId` uses.
private func coverURL(_ videoId: String) -> URL? {
    Video(id: videoId, title: "", channelTitle: "").highQualityThumbnailURL
}

/// The cover result for `videoId`.
private func cover(_ videoId: String) -> PlaylistCover.Result {
    coverURL(videoId).map(PlaylistCover.Result.video) ?? .unknown
}

@Suite("Playlist cover: the newest available video")
struct PlaylistCoverTests {

    @Test("A playlist's cover is the last video, across pages")
    func lastVideoAcrossPages() async {
        let api = PlaylistPagesFakeAPI(pages: [[video("a"), video("b")], [video("c"), video("d")]])
        let result = await PlaylistCover.load(playlistId: "PLx", api: api)
        #expect(result == cover("d"))
    }

    @Test("Liked videos use the first video, since they list newest first")
    func likedVideosTakeFirst() async {
        let api = PlaylistPagesFakeAPI(pages: [[video("newest"), video("older")], [video("oldest")]])
        let result = await PlaylistCover.load(playlistId: "LL", api: api)
        #expect(result == cover("newest"))
        #expect(await api.requestCount(for: "LL") == 1)
    }

    @Test("Watch Later also lists newest first: one page, the first video")
    func watchLaterTakesFirst() async {
        let api = PlaylistPagesFakeAPI(pages: [[video("newest"), video("older")], [video("oldest")]])
        let result = await PlaylistCover.load(playlistId: "WL", api: api)
        #expect(result == cover("newest"))
        #expect(await api.requestCount(for: "WL") == 1)
    }

    @Test("A playlist with no videos is empty")
    func emptyPlaylist() async {
        let api = PlaylistPagesFakeAPI(pages: [[]])
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .empty)
    }

    @Test("A failed request is unknown, not empty")
    func errorIsUnknown() async {
        let api = PlaylistPagesFakeAPI(pages: [[video("a")]])
        await api.setFails(true)
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .unknown)
    }

    @Test("A playlist longer than maxPages pages is unknown, since its end was never reached")
    func tooManyPagesIsUnknown() async {
        let pages = (0...PlaylistCover.maxPages).map { [video("v\($0)")] }
        let api = PlaylistPagesFakeAPI(pages: pages)
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .unknown)
        #expect(await api.requestCount(for: "PLx") == PlaylistCover.maxPages)
    }

    @Test("Deleted, private and thumbnail-less entries are skipped, not chosen as the cover")
    func unavailableEntriesSkipped() async {
        let api = PlaylistPagesFakeAPI(pages: [
            [video("ok1")],
            [
                video("ok2"), video("gone", title: "[Deleted video]"), withoutThumbnail("nothumb"),
                video("hidden", title: "Private video"),
            ],
        ])
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == cover("ok2"))
    }

    @Test("Watch Later skips unavailable entries at the top too")
    func unavailableEntriesSkippedForWatchLater() async {
        let api = PlaylistPagesFakeAPI(pages: [[video("gone", title: "Deleted video"), video("ok1")]])
        #expect(await PlaylistCover.load(playlistId: "WL", api: api) == cover("ok1"))
    }

    @Test("Videos that are all unavailable are unknown, not empty")
    func allUnavailableIsUnknown() async {
        let api = PlaylistPagesFakeAPI(pages: [
            [
                video("gone", title: "[Private video]"), withoutThumbnail("nothumb"),
            ]
        ])
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .unknown)
    }
}

/// Settable clock for the cover cache: `now` is read by the view model, moved by the tests.
private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

@MainActor
@Suite("Playlists section: covers applied and cached")
struct PlaylistSectionCoverTests {
    /// Newest video of the single playlist is "newest"; the playlist spans two pages.
    private static let pages: [[Video]] = [[video("a")], [video("b"), video("newest")]]

    /// Loads the Playlists section and waits for its covers.
    private func loadPlaylists(_ vm: BrowseViewModel) async throws {
        let section = try #require(BrowseSection.allSections.first { $0.type == .playlists })
        vm.reload(section: section)
        await vm.waitForPendingLoad()
        await vm.waitForPlaylistCovers()
    }

    private func makeViewModel(
        api: PlaylistPagesFakeAPI, clock: TestClock
    ) -> BrowseViewModel {
        BrowseViewModel(api: api, now: { clock.now })
    }

    @Test("Each playlist card gets its newest video's cover")
    func cardGetsCover() async throws {
        let api = PlaylistPagesFakeAPI(pages: Self.pages)
        let vm = makeViewModel(api: api, clock: TestClock())
        try await loadPlaylists(vm)
        #expect(vm.videoGroups.first?.videos.first?.thumbnailURL == coverURL("newest"))
    }

    @Test("A reload within the lifetime applies the cached cover without fetching the playlist again")
    func cacheHitDoesNotRefetch() async throws {
        let api = PlaylistPagesFakeAPI(pages: Self.pages)
        let vm = makeViewModel(api: api, clock: TestClock())
        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == 2)

        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == 2)
        #expect(vm.videoGroups.first?.videos.first?.thumbnailURL == coverURL("newest"))
    }

    @Test("A cover is read again once the lifetime has passed, and not before")
    func expiryRefetches() async throws {
        let api = PlaylistPagesFakeAPI(pages: Self.pages)
        let clock = TestClock()
        let vm = makeViewModel(api: api, clock: clock)
        try await loadPlaylists(vm)

        clock.now = clock.now.addingTimeInterval(BrowseViewModel.playlistCoverLifetime - 1)
        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == 2)

        clock.now = clock.now.addingTimeInterval(1)
        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == 4)
    }

    @Test("Invalidating the covers makes the next load read them again")
    func invalidateRefetches() async throws {
        let api = PlaylistPagesFakeAPI(pages: Self.pages)
        let vm = makeViewModel(api: api, clock: TestClock())
        try await loadPlaylists(vm)

        vm.invalidatePlaylistCovers()
        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == 4)
    }

    @Test("An unknown cover is cached too, so it is not retried within the lifetime")
    func unknownIsCached() async throws {
        let api = PlaylistPagesFakeAPI(pages: Self.pages)
        await api.setFails(true)
        let vm = makeViewModel(api: api, clock: TestClock())
        try await loadPlaylists(vm)
        let afterFirstLoad = await api.requestCount(for: "PLcovers")
        #expect(afterFirstLoad == 1)

        try await loadPlaylists(vm)
        #expect(await api.requestCount(for: "PLcovers") == afterFirstLoad)
    }
}
