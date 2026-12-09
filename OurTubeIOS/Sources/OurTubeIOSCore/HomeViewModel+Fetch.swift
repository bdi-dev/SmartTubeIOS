import Foundation
import InnerTubeKit

// MARK: - HomeViewModel fetch helpers

extension HomeViewModel {

    struct FeedPage: Sendable {
        let videos: [Video]
        let nextPageToken: String?
    }

    /// Fetches the FEshorts feed. `nil` when the request failed.
    static func fetchShortsVideos(api: any InnerTubeAPIProtocol) async -> FeedPage? {
        do {
            let group = try await api.fetchShorts()
            let hasToken = group.nextPageToken != nil
            homeLog.notice("fetchShortsVideos → \(group.videos.count) shorts hasToken=\(hasToken)")
            return FeedPage(videos: group.videos, nextPageToken: group.nextPageToken)
        } catch {
            homeLog.error("fetchShortsVideos failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// The first page of one section. `nil` when the request failed.
    static func fetchVideos(
        type: BrowseSection.SectionType, api: any InnerTubeAPIProtocol
    ) async -> FeedPage? {
        do {
            switch type {
            case .subscriptions:
                let group = try await api.fetchSubscriptions()
                let shortsCount = group.videos.filter { $0.isShort }.count
                homeLog.notice(
                    "fetchVideos subs: total=\(group.videos.count) shorts=\(shortsCount) regular=\(group.videos.count - shortsCount)"
                )
                return FeedPage(
                    videos: Array(group.videos.prefix(InnerTubeClients.maxVideoResults)),
                    nextPageToken: group.nextPageToken)
            case .home:
                let rows = try await api.fetchHomeRows()
                let token = rows.last(where: { $0.nextPageToken != nil })?.nextPageToken
                var seen = Set<String>()
                let deduped = rows.flatMap(\.videos).filter { seen.insert($0.id).inserted }
                let fetchedShortsCount = deduped.filter { $0.isShort }.count
                homeLog.notice(
                    "fetchVideos home: total=\(deduped.count) shorts=\(fetchedShortsCount) regular=\(deduped.count - fetchedShortsCount)"
                )
                if deduped.isEmpty {
                    // Home feed empty (no watch history / feedNudgeRenderer) — fall back to popular
                    let popular = try await api.search(query: "popular")
                    return FeedPage(videos: popular.videos, nextPageToken: popular.nextPageToken)
                }
                return FeedPage(
                    videos: Array(deduped.prefix(InnerTubeClients.maxVideoResults)), nextPageToken: token)
            default:
                return nil
            }
        } catch {
            homeLog.error("HomeViewModel fetch \(String(describing: type)): \(error.localizedDescription)")
            return nil
        }
    }

    static func fetchMoreVideos(
        type: BrowseSection.SectionType, token: String, api: any InnerTubeAPIProtocol
    ) async -> ([Video], String?) {
        do {
            switch type {
            case .subscriptions:
                let group = try await retryWithBackoff(label: "HomeVM.subs") {
                    try await api.fetchSubscriptions(continuationToken: token)
                }
                let shortsCount = group.videos.filter { $0.isShort }.count
                homeLog.notice(
                    "fetchMoreVideos subs: total=\(group.videos.count) shorts=\(shortsCount) regular=\(group.videos.count - shortsCount)"
                )
                return (group.videos, group.nextPageToken)
            case .home:
                let rows = try await retryWithBackoff(label: "HomeVM.home") {
                    try await api.fetchHomeRows(continuationToken: token)
                }
                let nextToken = rows.last(where: { $0.nextPageToken != nil })?.nextPageToken
                // Dedup within the page — YouTube can return the same video ID
                // in multiple shelves of the same continuation response.
                var seen = Set<String>()
                let deduped = rows.flatMap(\.videos).filter { seen.insert($0.id).inserted }
                return (deduped, nextToken)
            default:
                return ([], nil)
            }
        } catch {
            homeLog.error("HomeViewModel loadMore \(String(describing: type)): \(error.localizedDescription)")
            return ([], nil)
        }
    }

    // MARK: Pull to refresh

    /// Cards counted as already looked at: about three screens of the two-column grid.
    static let seenCardCount = 12
    /// A refresh bringing fewer new videos than this reads one more page of recommendations.
    static let minimumNewCards = 8

    /// `recommended` plus its next page, when the first pages hold little that `previous` did not.
    static func toppedUp(
        _ recommended: FeedPage?, with subscriptions: FeedPage?, over previous: [Video],
        api: any InnerTubeAPIProtocol
    ) async -> FeedPage? {
        guard let recommended, let token = recommended.nextPageToken else { return recommended }
        let previousIDs = Set(previous.map(\.id))
        let fetched = recommended.videos + (subscriptions?.videos ?? [])
        let newCount = Set(fetched.filter { !$0.isShort && !previousIDs.contains($0.id) }.map(\.id)).count
        guard newCount < minimumNewCards else { return recommended }
        let (more, nextToken) = await fetchMoreVideos(type: .home, token: token, api: api)
        guard !more.isEmpty else { return recommended }
        var seen = Set(recommended.videos.map(\.id))
        return FeedPage(
            videos: recommended.videos + more.filter { seen.insert($0.id).inserted },
            nextPageToken: nextToken)
    }

    /// `videos` reordered for a pulled refresh: ones `previous` did not have, then the rest of it,
    /// then the ones that were at its top. Each group keeps its order. Without `previous`,
    /// `videos` is returned as it is.
    static func newFirst(_ videos: [Video], after previous: [Video]) -> [Video] {
        guard !previous.isEmpty else { return videos }
        let previousIDs = Set(previous.map(\.id))
        let topIDs = Set(previous.filter { !$0.isShort }.prefix(seenCardCount).map(\.id))
        let new = videos.filter { !previousIDs.contains($0.id) }
        let lower = videos.filter { previousIDs.contains($0.id) && !topIDs.contains($0.id) }
        let top = videos.filter { topIDs.contains($0.id) }
        return new + lower + top
    }
}
