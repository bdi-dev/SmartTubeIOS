import Foundation
import InnerTubeKit

// MARK: - PlaylistCover
//
// The cover of a playlist card: the video most recently added to it. YouTube gives no date
// added, but new videos are appended to the end of a playlist, so the last video listed is the
// newest. Liked videos (LL) are the exception: they list newest first, so the first one counts.

public enum PlaylistCover {
    /// Playlist pages read before giving up on finding the end of a playlist.
    public static let maxPages = 10
    /// Playlist cards whose covers load at the same time.
    public static let concurrentFetches = 3

    public enum Result: Equatable, Sendable {
        /// The cover image URL of the newest video.
        case video(URL)
        /// The playlist has no videos.
        case empty
        /// The cover could not be found: a request failed, or the playlist is longer than `maxPages`.
        case unknown
    }

    private static let likedVideosPlaylistId = "LL"

    public static func load(playlistId: String, api: any InnerTubeAPIProtocol) async -> Result {
        do {
            if playlistId == likedVideosPlaylistId {
                let page = try await api.fetchPlaylistVideos(playlistId: playlistId, continuationToken: nil)
                return page.videos.first.map(result(for:)) ?? .empty
            }
            var token: String?
            var last: Video?
            for _ in 0..<maxPages {
                try Task.checkCancellation()
                let page = try await api.fetchPlaylistVideos(playlistId: playlistId, continuationToken: token)
                last = page.videos.last ?? last
                guard let next = page.nextPageToken else {
                    return last.map(result(for:)) ?? .empty
                }
                token = next
            }
            return .unknown
        } catch {
            return .unknown
        }
    }

    private static func result(for video: Video) -> Result {
        video.highQualityThumbnailURL.map(Result.video) ?? .unknown
    }
}
