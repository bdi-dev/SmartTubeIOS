import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

// Playlist cover selection: the newest video of a playlist (its last one, or the first for Liked
// videos), read from fake playlist pages. No network, no sleeps.

private struct CoverFakeError: Error {}

/// Serves playlist pages from memory. The continuation token is the index of the next page.
private actor PlaylistPagesFakeAPI: InnerTubeAPIProtocol {
    /// Pages of every playlist, in order. Each page is a list of video IDs.
    var pages: [[String]]
    var fails = false
    private(set) var playlistRequests = 0

    init(pages: [[String]]) { self.pages = pages }

    func setFails(_ value: Bool) { fails = value }

    func fetchPlaylistVideos(playlistId: String, continuationToken: String?) throws -> VideoGroup {
        playlistRequests += 1
        if fails { throw CoverFakeError() }
        let index = Int(continuationToken ?? "0") ?? 0
        let videos = pages[index].map { Video(id: $0, title: $0, channelTitle: "c") }
        let next = index + 1 < pages.count ? "\(index + 1)" : nil
        return VideoGroup(videos: videos, nextPageToken: next)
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

/// The cover a playlist shows when its newest video is `videoId`: that video's high-quality thumbnail.
private func cover(_ videoId: String) -> PlaylistCover.Result {
    Video(id: videoId, title: "", channelTitle: "").highQualityThumbnailURL.map(PlaylistCover.Result.video) ?? .unknown
}

@Suite("Playlist cover: the newest video")
struct PlaylistCoverTests {

    @Test("A playlist's cover is the last video, across pages")
    func lastVideoAcrossPages() async {
        let api = PlaylistPagesFakeAPI(pages: [["a", "b"], ["c", "d"]])
        let result = await PlaylistCover.load(playlistId: "PLx", api: api)
        #expect(result == cover("d"))
    }

    @Test("Liked videos use the first video, since they list newest first")
    func likedVideosTakeFirst() async {
        let api = PlaylistPagesFakeAPI(pages: [["newest", "older"], ["oldest"]])
        let result = await PlaylistCover.load(playlistId: "LL", api: api)
        #expect(result == cover("newest"))
        #expect(await api.playlistRequests == 1)
    }

    @Test("A playlist with no videos is empty")
    func emptyPlaylist() async {
        let api = PlaylistPagesFakeAPI(pages: [[]])
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .empty)
    }

    @Test("A failed request is unknown, not empty")
    func errorIsUnknown() async {
        let api = PlaylistPagesFakeAPI(pages: [["a"]])
        await api.setFails(true)
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .unknown)
    }

    @Test("A playlist longer than maxPages pages is unknown, since its end was never reached")
    func tooManyPagesIsUnknown() async {
        let pages = (0...PlaylistCover.maxPages).map { ["v\($0)"] }
        let api = PlaylistPagesFakeAPI(pages: pages)
        #expect(await PlaylistCover.load(playlistId: "PLx", api: api) == .unknown)
        #expect(await api.playlistRequests == PlaylistCover.maxPages)
    }
}

@MainActor
@Suite("Playlists section: covers applied to the cards")
struct PlaylistSectionCoverTests {

    @Test("Each playlist card gets its newest video's cover")
    func cardGetsCover() async throws {
        let api = PlaylistPagesFakeAPI(pages: [["a"], ["b", "newest"]])
        let vm = BrowseViewModel(api: api)
        let section = try #require(BrowseSection.allSections.first { $0.type == .playlists })
        vm.reload(section: section)
        await vm.waitForPendingLoad()
        await vm.waitForPlaylistCovers()
        #expect(
            vm.videoGroups.first?.videos.first?.thumbnailURL
                == Video(id: "newest", title: "", channelTitle: "").highQualityThumbnailURL)
    }
}
