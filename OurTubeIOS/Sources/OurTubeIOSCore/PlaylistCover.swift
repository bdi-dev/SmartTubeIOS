import Foundation
import InnerTubeKit

// MARK: - PlaylistCover
//
// The cover of a playlist card: the video most recently added to it. YouTube gives no date
// added, but new videos are appended to the end of a playlist, so the last video listed is the
// newest. Liked videos (LL) and Watch Later (WL) are the exception: they list newest first, so
// the first one counts. Unavailable entries (deleted, private, no thumbnail) are skipped.

public enum PlaylistCover {
    /// Playlist pages read before giving up on finding the end of a playlist.
    public static let maxPages = 10
    /// Playlist cards whose covers load at the same time.
    public static let concurrentFetches = 3

    public enum Result: Codable, Equatable, Sendable {
        /// The cover image URL of the newest video.
        case video(URL)
        /// The playlist has no videos.
        case empty
        /// The cover could not be found: a request failed, the playlist is longer than `maxPages`,
        /// or it has videos but none of them is available.
        case unknown
    }

    /// Playlists that list their newest video first: one page, first available video.
    private static let newestFirstPlaylistIds: Set<String> = ["LL", "WL"]
    /// Titles YouTube gives entries it can no longer show.
    private static let unavailableTitles: Set<String> = [
        "[Deleted video]", "[Private video]", "Deleted video", "Private video",
    ]

    public static func load(playlistId: String, api: any InnerTubeAPIProtocol) async -> Result {
        let newestFirst = newestFirstPlaylistIds.contains(playlistId)
        var token: String?
        var newest: Video?
        var sawVideo = false
        do {
            for _ in 0..<(newestFirst ? 1 : maxPages) {
                try Task.checkCancellation()
                let page = try await api.fetchPlaylistVideos(playlistId: playlistId, continuationToken: token)
                sawVideo = sawVideo || !page.videos.isEmpty
                let available = page.videos.filter(isAvailable)
                newest = newestFirst ? (newest ?? available.first) : (available.last ?? newest)
                if newestFirst || page.nextPageToken == nil {
                    return outcome(newest: newest, sawVideo: sawVideo)
                }
                token = page.nextPageToken
            }
            return .unknown
        } catch {
            return .unknown
        }
    }

    private static func isAvailable(_ video: Video) -> Bool {
        guard let thumbnail = video.thumbnailURL, !thumbnail.absoluteString.contains("no_thumbnail") else {
            return false
        }
        return !unavailableTitles.contains(video.title)
    }

    private static func outcome(newest: Video?, sawVideo: Bool) -> Result {
        if let newest {
            return video(for: newest)
        }
        return sawVideo ? .unknown : .empty
    }

    private static func video(for video: Video) -> Result {
        video.highQualityThumbnailURL.map(Result.video) ?? .unknown
    }
}
