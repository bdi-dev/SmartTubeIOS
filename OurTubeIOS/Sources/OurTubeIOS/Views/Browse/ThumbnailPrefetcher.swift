import OurTubeIOSCore
import SwiftUI
import os

private let thumbnailLog = Logger(subsystem: appSubsystem, category: "ThumbnailPrefetcher")

// MARK: - ThumbnailPrefetcher

/// Starts loading the thumbnails just below the visible cards, so they are already in the URL cache
/// when the cards scroll into view. `AsyncImage` only begins a request once its card appears, which
/// leaves a visible gap while scrolling; this closes most of it.
///
/// Newest requests go first (the card that just appeared is closest to what the user sees), failed
/// URLs may be requested again, and the dedicated session refuses constrained (Low Data Mode) paths.
@MainActor
final class ThumbnailPrefetcher {
    static let shared = ThumbnailPrefetcher(session: makeSession())

    /// How many cards below the one that appeared get their thumbnail fetched.
    static let lookahead = 12
    /// Requests allowed in flight at once, so a fast scroll cannot flood the connection.
    static let maxInFlight = 6
    /// Queued URLs kept; the oldest are dropped first, as the user has scrolled past them.
    static let maxPending = 60
    static let memoryCacheBytes = 64 * 1024 * 1024
    static let diskCacheBytes = 256 * 1024 * 1024
    /// The requested-URL memory is cleared once it reaches this size.
    private static let rememberLimit = 2000

    private static var cacheConfigured = false

    /// Raises the shared URL cache, which is far too small by default to keep a feed's worth of
    /// thumbnails. `AsyncImage` loads through `URLSession.shared`, so this is the cache that counts.
    /// Call once early at app start; later calls do nothing.
    static func configureSharedCache() {
        guard !cacheConfigured else { return }
        cacheConfigured = true
        URLCache.shared = URLCache(
            memoryCapacity: memoryCacheBytes, diskCapacity: diskCacheBytes, directory: nil)
    }

    /// A session that shares `URLCache.shared` with `AsyncImage` but stays off constrained paths.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache.shared
        configuration.allowsConstrainedNetworkAccess = false
        return URLSession(configuration: configuration)
    }

    /// The card width, in pixels, that grid cards were last laid out at. The prefetcher cannot see it
    /// otherwise, and it decides which thumbnail rung a card on an iPad loads.
    var gridCardPixelWidth: CGFloat = Video.hqPixelWidth

    /// A URL that failed is not tried again for this long, so an offline feed does not re-request
    /// every neighbouring thumbnail each time a card appears.
    static let failureBackoff: TimeInterval = 30

    private let session: URLSession
    private let now: @Sendable () -> Date
    private var failedAt: [URL: Date] = [:]
    private var inFlightURLs = Set<URL>()
    private var requested = Set<URL>()
    private var inFlight = 0
    /// Used as a stack: the last entry is fetched first.
    private var pending: [URL] = []

    init(session: URLSession, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.now = now
    }

    /// Queued URLs that have not started yet.
    var pendingCount: Int { pending.count }

    /// The card width, in pixels, that the prefetched URLs are chosen for.
    func requiredPixelWidth(compact: Bool, displayScale: CGFloat) -> CGFloat {
        compact ? VideoCardView.compactThumbnailWidth * displayScale : gridCardPixelWidth
    }

    /// Fetches the thumbnails of the cards following `video` in `videos`.
    func prefetch(
        after video: Video, in videos: [Video], highResEnabled: Bool, deArrowEnabled: Bool,
        requiredPixelWidth width: CGFloat
    ) {
        guard let index = videos.firstIndex(where: { $0.id == video.id }) else { return }
        let urls = videos.dropFirst(index + 1).prefix(Self.lookahead).compactMap {
            $0.thumbnailSelection(
                highResEnabled: highResEnabled, deArrowEnabled: deArrowEnabled, requiredPixelWidth: width
            ).firstURL
        }
        enqueue(urls)
    }

    /// Queues `urls`, nearest first, ahead of anything queued earlier.
    func enqueue(_ urls: [URL]) {
        let current = now()
        for url in urls.reversed() where !isBackingOff(url, at: current) && requested.insert(url).inserted {
            pending.append(url)
        }
        if pending.count > Self.maxPending {
            // Dropped URLs are forgotten too, so a later appearance can queue them again.
            for dropped in pending.prefix(pending.count - Self.maxPending) { requested.remove(dropped) }
            pending.removeFirst(pending.count - Self.maxPending)
        }
        if requested.count > Self.rememberLimit { requested = inFlightURLs.union(pending) }
        pump()
    }

    private func isBackingOff(_ url: URL, at date: Date) -> Bool {
        guard let failed = failedAt[url] else { return false }
        if date.timeIntervalSince(failed) >= Self.failureBackoff {
            failedAt[url] = nil
            return false
        }
        return true
    }

    private func pump() {
        while inFlight < Self.maxInFlight, let url = pending.popLast() {
            inFlight += 1
            inFlightURLs.insert(url)
            Task(priority: .utility) { [session] in
                var succeeded = true
                do {
                    _ = try await session.data(from: url)
                } catch {
                    succeeded = false
                    thumbnailLog.debug("prefetch failed: \(error.localizedDescription, privacy: .public)")
                }
                self.finished(url, succeeded: succeeded)
            }
        }
    }

    private func finished(_ url: URL, succeeded: Bool) {
        // A failed URL may be asked for again, but only after the backoff.
        if succeeded {
            failedAt[url] = nil
        } else {
            requested.remove(url)
            failedAt[url] = now()
        }
        inFlightURLs.remove(url)
        inFlight -= 1
        pump()
        if inFlight == 0 && pending.isEmpty {
            idleWaiters.forEach { $0.resume() }
            idleWaiters = []
        }
    }

    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once nothing is queued or in flight.
    func waitUntilIdle() async {
        guard inFlight > 0 || !pending.isEmpty else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }
}

/// Prefetches the thumbnails after `video` when its card appears. A modifier, so it can read the
/// settings that decide which URL each card will use.
private struct PrefetchesThumbnails: ViewModifier {
    let video: Video
    let videos: [Video]
    let compact: Bool
    @Environment(SettingsStore.self) private var store
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content.onAppear {
            let prefetcher = ThumbnailPrefetcher.shared
            prefetcher.prefetch(
                after: video, in: videos, highResEnabled: store.settings.highResThumbnails,
                deArrowEnabled: store.settings.deArrowEnabled,
                requiredPixelWidth: prefetcher.requiredPixelWidth(compact: compact, displayScale: displayScale))
        }
    }
}

extension View {
    func prefetchesThumbnails(after video: Video, in videos: [Video], compact: Bool) -> some View {
        modifier(PrefetchesThumbnails(video: video, videos: videos, compact: compact))
    }
}

extension View {
    /// Tells the prefetcher the pixel width grid cards are laid out at.
    func recordsGridCardWidth(_ pixels: CGFloat) -> some View {
        onAppear { ThumbnailPrefetcher.shared.gridCardPixelWidth = pixels }
    }
}
