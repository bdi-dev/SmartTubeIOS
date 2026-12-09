import Foundation
import InnerTubeKit

// MARK: - PlaylistVideoList

/// Every video in a playlist, for downloading the whole of it.
public enum PlaylistVideoList {
    /// Guards against a continuation that never ends.
    static let maxPages = 50

    /// Reads all pages of `playlistId`, without repeats, live streams or videos not yet broadcast.
    public static func all(
        playlistId: String,
        api: any InnerTubeAPIProtocol,
        queueLoader: any QueuedPlaylistLoader = CurrentQueuePlaylistLoader()
    ) async throws -> [Video] {
        var videos: [Video] = []
        if let queued = await queueLoader.loadQueuedVideos(for: playlistId) {
            videos = queued
        } else {
            var token: String?
            var usedTokens: Set<String> = []
            for _ in 0..<maxPages {
                let page = try await api.fetchPlaylistVideos(playlistId: playlistId, continuationToken: token)
                try Task.checkCancellation()
                videos += page.videos
                guard let next = page.nextPageToken, usedTokens.insert(next).inserted else { break }
                token = next
            }
        }
        var seen: Set<String> = []
        return videos.filter {
            !$0.isLive && !$0.isUpcoming && !$0.isPlaylistPlaceholder && seen.insert($0.id).inserted
        }
    }
}
