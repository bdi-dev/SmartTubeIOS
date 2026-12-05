import OurTubeIOSCore
import SwiftUI
import os

private let thumbnailLog = Logger(subsystem: appSubsystem, category: "ThumbnailPrefetcher")

// MARK: - ThumbnailPrefetcher

/// Starts loading the thumbnails just below the visible cards, so they are already in the URL cache
/// when the cards scroll into view. `AsyncImage` only begins a request once its card appears, which
/// leaves a visible gap while scrolling; this closes most of it. The shared URL cache is also made
/// much larger than the system default, which is too small to keep a feed's worth of thumbnails.
@MainActor
final class ThumbnailPrefetcher {
    static let shared = ThumbnailPrefetcher()

    /// How many cards below the one that appeared get their thumbnail fetched.
    static let lookahead = 12
    /// Requests allowed in flight at once, so a fast scroll cannot flood the connection.
    static let maxInFlight = 6
    static let memoryCacheBytes = 64 * 1024 * 1024
    static let diskCacheBytes = 256 * 1024 * 1024
    /// The requested-URL memory is cleared once it reaches this size.
    private static let rememberLimit = 2000

    private let session: URLSession
    private var requested = Set<URL>()
    private var inFlight = 0
    private var pending: [URL] = []

    init() {
        let cache = URLCache(
            memoryCapacity: Self.memoryCacheBytes, diskCapacity: Self.diskCacheBytes, directory: nil)
        // `AsyncImage` loads through `URLSession.shared`, so the shared cache is the one that counts.
        URLCache.shared = cache
        session = .shared
    }

    /// Fetches the thumbnails of the cards following `video` in `videos`.
    func prefetch(after video: Video, in videos: [Video]) {
        guard let index = videos.firstIndex(where: { $0.id == video.id }) else { return }
        let ahead = videos.dropFirst(index + 1).prefix(Self.lookahead)
        for url in ahead.compactMap(\.thumbnailURL) where requested.insert(url).inserted {
            pending.append(url)
        }
        if requested.count > Self.rememberLimit { requested.removeAll() }
        pump()
    }

    private func pump() {
        while inFlight < Self.maxInFlight, !pending.isEmpty {
            let url = pending.removeFirst()
            inFlight += 1
            Task(priority: .utility) { [session] in
                do {
                    _ = try await session.data(from: url)
                } catch {
                    thumbnailLog.debug("prefetch failed: \(error.localizedDescription, privacy: .public)")
                }
                await self.finishedOne()
            }
        }
    }

    private func finishedOne() {
        inFlight -= 1
        pump()
    }
}

extension View {
    /// Prefetches the thumbnails after `video` when this card appears.
    func prefetchesThumbnails(after video: Video, in videos: [Video]) -> some View {
        onAppear { ThumbnailPrefetcher.shared.prefetch(after: video, in: videos) }
    }
}
