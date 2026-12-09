import Foundation
import Observation
import os

private let browseLog = ViewModelLogger(category: "Browse")

// MARK: - BrowseError

public enum BrowseError: LocalizedError {
    case timeout

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return "The feed took too long to load. Check your connection and try again."
        }
    }
}

// MARK: - BrowseViewModel
//
// Drives the main browse screen.  Mirrors the Android `BrowsePresenter`.

@MainActor
@Observable
public final class BrowseViewModel {

    // MARK: - State

    public private(set) var sections: [BrowseSection] = BrowseSection.defaultSections
    public private(set) var currentSection: BrowseSection = BrowseSection.defaultSections[0]
    public private(set) var videoGroups: [VideoGroup] = []
    /// Populated when the current section is `.channels`; empty for all other sections.
    public private(set) var subscribedChannels: [Channel] = []
    /// How many leading entries of `subscribedChannels` are the frequently watched group
    /// (see `ChannelRanking.split`). Zero when there is no watch history to rank by.
    public private(set) var frequentChannelCount: Int = 0
    /// The frequently watched channels, shown above `otherChannels`.
    public var frequentChannels: ArraySlice<Channel> { subscribedChannels.prefix(frequentChannelCount) }
    /// The channels after the frequent group, in their list order.
    public var otherChannels: ArraySlice<Channel> { subscribedChannels.dropFirst(frequentChannelCount) }
    public private(set) var isLoading: Bool = false
    /// True while a pagination (loadMore) request is in flight. Distinct from `isLoading`,
    /// which covers the initial/refresh fetch. Keeping these separate prevents the preload
    /// cache work that follows the initial fetch from blocking subsequent loadMore calls.
    private var isLoadingMore: Bool = false
    /// The old list stays up during a pull-to-refresh; its next page must not be added to the new one.
    private var isRefreshingInPlace = false
    /// The art each playlist listing supplied, under the covers read from the playlists.
    private var listingArt: [String: URL] = [:]
    public var error: Error?
    /// True when the current section requires authentication and the user is not signed in.
    public private(set) var isAuthRequired: Bool = false
    /// Shorts fetched from FEshorts for the Recommended section.
    /// Always empty for all other sections.
    public private(set) var recommendedShortsVideos: [Video] = []
    /// Timestamp of the last successful content fetch for the current section.
    /// Used to detect stale feeds after the app returns from background.
    public private(set) var loadedAt: Date? = nil
    /// A video to open immediately via deeplink / URL interception.
    /// Cleared by the UI after the player is presented.
    public var deepLinkedVideo: Video?
    /// Called with the Home page's videos after each successful Home load (empty when
    /// signed out). The iOS app uses it to refresh the Home Screen widget (task #353).
    @ObservationIgnored public var onHomeLoaded: (@MainActor ([Video]) -> Void)?

    // MARK: - Dependencies

    private let api: any InnerTubeAPIProtocol
    private let localHistory: LocalWatchHistoryStore
    private let watchLaterMembership: WatchLaterMembershipStore
    private let rankingHistory: FrequentChannelHistoryCache
    private let coverCache: PlaylistCoverCache
    private let now: @Sendable () -> Date
    private var fetchTask: Task<Void, Never>?
    /// Identifies the newest section load. A cancelled load that resumes late must not clear
    /// `isLoading` while its replacement is still in flight.
    private var loadGeneration = 0
    private var enrichTask: Task<Void, Never>?
    /// When `false`, the History section returns empty content rather than fetching from YouTube.
    private var historyEnabled: Bool = true
    /// Counts consecutive pages fetched for the Shorts chip that produced 0 new unique videos
    /// (all results were already in the list). After 3 consecutive empty pages we clear the
    /// nextPageToken so the scroll-trigger sentinel cannot loop forever on a sparse result set.
    private var consecutiveEmptyShortPages: Int = 0
    /// True when the Recommended section fell back to a `/search?q=popular` result
    /// because the unauthenticated `/browse` home feed returned 0 videos.
    /// In this mode, pagination must also go through `/search` (not `/browse`).
    private var recommendedUsesSearchFallback: Bool = false
    /// True when a non-nil auth token has been set via updateAuthToken(_:).
    /// Used to select between the authenticated YouTube endpoints and the local RSS feed path.
    private var hasAuthToken: Bool = false
    /// The token the current content was requested with; an identical token while that load is still in flight is not a reason to restart it.
    private var appliedToken: String?
    private var appliedSession = 0
    private var hideObserverTasks: [Task<Void, Never>] = []

    public init(
        api: any InnerTubeAPIProtocol = InnerTubeAPI(), initialSection: BrowseSection? = nil,
        localHistory: LocalWatchHistoryStore = .shared,
        watchLaterMembership: WatchLaterMembershipStore = .shared,
        rankingHistory: FrequentChannelHistoryCache = .shared,
        coverCache: PlaylistCoverCache = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.localHistory = localHistory
        self.watchLaterMembership = watchLaterMembership
        self.rankingHistory = rankingHistory
        self.coverCache = coverCache
        self.now = now
        self.api = api
        if let initial = initialSection {
            // Ensure the initial section appears in the picker list.
            if !sections.contains(initial) {
                sections = [initial] + sections
            }
            currentSection = initial
        }
        observeFeedHideNotifications()
    }

    // MARK: - Feed hide handling

    private func observeFeedHideNotifications() {
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideVideoFromFeed) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.removeVideo(id: videoId)
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .watchLaterDidChange) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.applyWatchLaterChange(videoId: videoId, added: note.userInfo?["added"] as? Bool ?? false)
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideChannelFromFeed) {
                    guard let self, let channelId = note.userInfo?["channelId"] as? String else { continue }
                    self.removeChannel(id: channelId)
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .activeChannelDidChange) {
                    guard let self else { continue }
                    self.invalidatePlaylistCovers()
                    guard self.hasAuthToken else { continue }
                    self.loadContent(refresh: true, source: "channelSwitch")
                }
            })
    }

    public func removeVideo(id: String) {
        for i in videoGroups.indices {
            videoGroups[i].videos.removeAll { $0.id == id }
        }
    }

    /// Keeps an open Watch Later section in step with adds/removes made in this app, instead
    /// of waiting for a refresh (and YouTube's index) — #157.
    func applyWatchLaterChange(videoId: String, added: Bool) {
        guard currentSection.type == .watchLater else { return }
        if !added {
            removeVideo(id: videoId)
            return
        }
        guard let video = watchLaterMembership.savedVideo(videoId),
            !videoGroups.contains(where: { $0.videos.contains { $0.id == videoId } })
        else { return }
        if videoGroups.isEmpty {
            videoGroups = [VideoGroup(title: BrowseSection.SectionType.watchLater.defaultTitle, videos: [video])]
        } else {
            videoGroups[0].videos.insert(video, at: 0)
        }
    }

    public func removeChannel(id: String) {
        for i in videoGroups.indices {
            videoGroups[i].videos.removeAll { $0.channelId == id }
        }
    }

    // MARK: - Section selection

    public func select(section: BrowseSection) {
        guard section != currentSection else {
            browseLog.notice("select: already on section \(section.title) — ignored")
            return
        }
        let fromTitle = currentSection.title
        browseLog.notice("select: switching to \(section.title) from \(fromTitle)")
        currentSection = section
        loadContent(for: section, refresh: true, source: "select")
    }

    /// Reloads the given section unconditionally, bypassing the same-section guard in `select`.
    /// Use this to retry a failed/empty fetch or to recover from an observation gap.
    public func reload(section: BrowseSection) {
        browseLog.notice("reload: forcing refresh of \(section.title)")
        currentSection = section
        loadContent(for: section, refresh: true, source: "reload")
    }

    /// Rebuilds the visible sections list from settings.
    /// Call this when AppSettings.enabledSections changes.
    public func configureSections(_ enabledTypes: [BrowseSection.SectionType]) {
        let allSections = BrowseSection.allSections
        let ordered = enabledTypes.compactMap { type in allSections.first { $0.type == type } }
        sections = ordered.isEmpty ? BrowseSection.defaultSections : ordered
        // If current section is no longer in the list, switch to first
        if !sections.contains(currentSection), let first = sections.first {
            currentSection = first
        }
    }

    // MARK: - Loading

    public func loadContent(for section: BrowseSection? = nil, refresh: Bool = false, source: String = "unknown") {
        let target = section ?? currentSection
        let chCount = subscribedChannels.count
        let vCount = videoGroups.flatMap(\.videos).count
        let loading = isLoading
        browseLog.notice(
            "loadContent source=\(source) section=\(target.title) refresh=\(refresh) channels=\(chCount) videos=\(vCount) loading=\(loading)"
        )
        if refresh {
            videoGroups = []
            subscribedChannels = []
            frequentChannelCount = 0
            recommendedShortsVideos = []
            loadedAt = nil
            consecutiveEmptyShortPages = 0
            enrichTask?.cancel()
            enrichTask = nil
        }
        // UI-testing synchronous inject: when `--uitesting-inject-recommended-ids=<ids>`
        // is present and the target section is `.recommended`, populate videoGroups
        // immediately on the main actor without an async fetch. This avoids race
        // conditions between the Task scheduling / cancellation and the view update.
        if target.type == .recommended,
            let arg = ProcessInfo.processInfo.arguments.first(where: {
                $0.hasPrefix("--uitesting-inject-recommended-ids=")
            })
        {
            let raw = String(arg.dropFirst("--uitesting-inject-recommended-ids=".count))
            let ids = raw.split(separator: ",").map(String.init).filter { !$0.isEmpty }
            if !ids.isEmpty {
                isAuthRequired = false
                recommendedUsesSearchFallback = false
                isLoading = false
                // Use .row layout (eager HStack inside ScrollView(.horizontal)) so all cards
                // are always rendered in the accessibility tree on iOS 26. LazyVGrid (.grid)
                // uses lazy rendering and its items do not appear in the XCTest accessibility tree.
                // Create 5 rows so the vertical scroll view has enough content for scroll-position
                // tests to swipe and move rows off-screen.
                videoGroups = (0..<5).map { rowIdx in
                    let rowVideos = ids.enumerated().map { i, id in
                        Video(
                            id: rowIdx == 0 ? id : "\(id)-\(rowIdx)",
                            title: id, channelTitle: "Test Channel")
                    }
                    return VideoGroup(
                        title: rowIdx == 0 ? "Recommended" : nil,
                        videos: rowVideos, layout: .row)
                }
                browseLog.notice("UI-testing inject: populated \(ids.count) recommended videos synchronously")
                return
            }
        }
        fetchTask?.cancel()
        coverTask?.cancel()
        isRefreshingInPlace = false
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true  // synchronous, so an immediate duplicate trigger sees a load in flight
        fetchTask = Task { await fetchSection(target, generation: generation) }
    }

    /// Pull-to-refresh: what is on screen stays until the new content is ready, then is replaced once.
    /// Returns when done, so the refresh spinner lasts as long as the load.
    public func refresh() async {
        loadContent(source: "pullToRefresh")
        isRefreshingInPlace = true
        consecutiveEmptyShortPages = 0
        await fetchTask?.value
    }

    public func loadMoreIfNeeded(lastVideo: Video) {
        // Use `contains` instead of `==` on the raw last video: when "Hide Shorts" is on,
        // the caller's last visible video may not be the raw last video (the raw last video
        // might be a Short that was filtered out). The user has reached the end of filtered
        // content as long as their last visible video appears anywhere in the last raw group.
        guard let lastGroup = videoGroups.last,
            lastGroup.videos.contains(where: { $0.id == lastVideo.id }),
            lastGroup.nextPageToken != nil,
            !isLoadingMore,
            !isRefreshingInPlace
        else {
            let hasToken = videoGroups.last?.nextPageToken != nil
            let lastVideoInGroup = videoGroups.last?.videos.contains(where: { $0.id == lastVideo.id }) == true
            browseLog.notice(
                "loadMore skipped: section=\(currentSection.title) isLoading=\(isLoading) isLoadingMore=\(isLoadingMore) hasToken=\(hasToken) lastVideoMatch=\(lastVideoInGroup)"
            )
            return
        }
        browseLog.notice(
            "loadMore triggered: section=\(currentSection.title) currentCount=\(videoGroups.first?.videos.count ?? 0)")
        isLoadingMore = true  // synchronous guard — prevents duplicate pagination tasks before the Task body runs
        fetchTask = Task { await fetchNextPage(for: currentSection) }
    }

    /// Refreshes the current section's feed if the last successful fetch was more than
    /// `threshold` seconds ago (default 15 min). No-op while a fetch is already in flight.
    public func refreshIfStale(threshold: TimeInterval = BrowseViewModel.feedStaleAfter) {
        guard !isLoading else { return }
        let age = loadedAt.map { now().timeIntervalSince($0) } ?? .infinity
        guard age > threshold else { return }
        let ageDesc = age.isFinite ? "\(Int(age))s" : "never loaded"
        browseLog.notice(
            "refreshIfStale: age=\(ageDesc) > threshold=\(Int(threshold))s — refreshing \(currentSection.title)")
        loadContent(refresh: true, source: "refreshIfStale")
    }

    /// Update whether history is enabled. If currently on the history section, reloads it.
    public func updateHistoryEnabled(_ enabled: Bool) {
        guard historyEnabled != enabled else { return }
        historyEnabled = enabled
        if currentSection.type == .history {
            loadContent(refresh: true, source: "updateHistoryEnabled")
        }
    }

    // MARK: - Auth

    /// Triggers a content reload when auth state changes.
    /// Sets the token on the API first so that the fetch always runs authenticated.
    ///
    /// `session` changes at each sign-in, so a renewed token for the same sign-in keeps what is shown.
    public func updateAuthToken(_ token: String?, session: Int = 0) async {
        let sameSession = token != nil && appliedToken != nil && session == appliedSession
        let wasAuthenticated = hasAuthToken
        // The Home screen publishes its token again every time it reappears.
        let unchanged = sameSession && (isLoading ? token == appliedToken : hasFreshContent)
        // Covers belong to the account that loaded them: a sign-out or account change drops them. The
        // first token after a launch keeps those saved last time.
        if !sameSession, appliedToken != nil { coverCache.removeAll() }
        appliedSession = session
        hasAuthToken = token != nil
        appliedToken = token
        await api.setAuthToken(token)
        // The app publishes the same token from several places at launch; reloading for each one
        // cancelled the first in-flight fetch (e.g. the first Channels request). Reloading what is
        // already on screen emptied the list and lost the scroll position.
        if unchanged { return }
        if token != nil {
            // Signed in — reload everything
            loadContent(refresh: true, source: "updateAuthToken")
        } else if wasAuthenticated {
            // Never let one account's watch history rank the next account's channels.
            await rankingHistory.reset()
            // Signed out — reload auth-gated sections to show local content instead
            let authSections: Set<BrowseSection.SectionType> = [.subscriptions, .channels]
            if authSections.contains(currentSection.type) {
                loadContent(refresh: true, source: "updateAuthToken.signOut")
            }
        }
    }

    /// How long a loaded section is shown as it is before it counts as stale.
    public static let feedStaleAfter: TimeInterval = 15 * 60

    /// Whether the current section already shows a recent load. History never counts, so a video
    /// just watched appears on return; neither does an empty result, so a failed load is retried.
    private var hasFreshContent: Bool {
        guard currentSection.type != .history,
            videoGroups.contains(where: { !$0.videos.isEmpty }) || !subscribedChannels.isEmpty,
            let loadedAt
        else { return false }
        return now().timeIntervalSince(loadedAt) < Self.feedStaleAfter
    }

    // MARK: - Private fetching

    private static var fetchTimeoutSeconds: TimeInterval {
        ProcessInfo.processInfo.arguments.contains("--uitesting-extended-fetch-timeout") ? 60 : 20
    }

    private func fetchSection(_ section: BrowseSection, generation: Int) async {
        // `isLoading` is set by loadContent before this task starts; only the newest load clears it.
        defer {
            if generation == loadGeneration {
                isLoading = false
                isRefreshingInPlace = false
            }
        }
        browseLog.notice("Fetching section: \(section.title) (\(String(describing: section.type)))")
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.fetchSectionBody(section) }
                group.addTask {
                    try await Task.sleep(for: .seconds(Self.fetchTimeoutSeconds))
                    throw BrowseError.timeout
                }
                try await group.next()
                group.cancelAll()
            }
        } catch {
            if !Task.isCancelled {
                let authSections: Set<BrowseSection.SectionType> = [.subscriptions, .history, .playlists, .channels]
                if let apiErr = error as? APIError,
                    case .httpError(let code) = apiErr,
                    (code == 401 || code == 403),
                    authSections.contains(section.type)
                {
                    isAuthRequired = true
                    browseLog.notice("Auth required for \(section.title) (HTTP \(code))")
                } else {
                    isAuthRequired = false
                    if case BrowseError.timeout = error {
                        browseLog.error("⏱ \(section.title) timed out after \(Int(Self.fetchTimeoutSeconds))s")
                    } else {
                        browseLog.error("❌ \(section.title) error: \(String(describing: error))")
                    }
                    self.error = error
                }
            }
        }
    }

    private func fetchSectionBody(_ section: BrowseSection) async throws {
        switch section.type {

        case .home:
            let rows = try await api.fetchHomeRows()
            if !Task.isCancelled {
                if rows.flatMap({ $0.videos }).isEmpty {
                    isAuthRequired = true
                    let popular = try await api.search(query: "popular")
                    var deduped = popular
                    deduped.videos = deduplicated(popular.videos)
                    videoGroups = [deduped]
                } else {
                    isAuthRequired = false
                    // Dedup within each row — YouTube can return the same video ID
                    // in multiple shelves of the initial home response.
                    var seen = Set<String>()
                    let dedupedRows = rows.map { row -> VideoGroup in
                        var copy = row
                        copy.videos = row.videos.filter { seen.insert($0.id).inserted }
                        return copy
                    }.filter { !$0.videos.isEmpty }
                    videoGroups = dedupedRows
                }
                // Signed out, Home shows a sign-in prompt over a "popular" search fallback;
                // the widget gets nothing (and clears) rather than those search results.
                onHomeLoaded?(isAuthRequired ? [] : videoGroups.flatMap(\.videos))
            }

        case .recommended:
            // UI-testing injection: bypass the network fetch when
            // `--uitesting-inject-recommended-ids=<id1,id2,...>` is present.
            // Allows Recommended chip tests to run on unauthenticated parallel
            // simulator clones without auth or visitor-session dependency.
            if let arg = ProcessInfo.processInfo.arguments.first(where: {
                $0.hasPrefix("--uitesting-inject-recommended-ids=")
            }) {
                let raw = String(arg.dropFirst("--uitesting-inject-recommended-ids=".count))
                let ids = raw.split(separator: ",").map(String.init).filter { !$0.isEmpty }
                guard !ids.isEmpty, !Task.isCancelled else { break }
                let videos = ids.map { Video(id: $0, title: $0, channelTitle: "Test Channel") }
                isAuthRequired = false
                recommendedUsesSearchFallback = false
                videoGroups = [VideoGroup(title: "Recommended", videos: videos)]
                break
            }
            let group = try await api.fetchHome()
            // Fetch Shorts in parallel: dedicated search + subs feed.
            // FEshorts browseId is deprecated (HTTP 400). The subs TV-browse
            // (tileRenderer, ustreamerConfig "GgIIBQ==") is the most reliable
            // source of many Shorts — mirrors HomeViewModel.homeShortsVideos.
            async let shortsFetch: VideoGroup? = try? api.fetchShorts()
            async let subsFetch: VideoGroup? = try? api.fetchSubscriptions()
            let (shortsGroup, subsGroup) = await (shortsFetch, subsFetch)
            if !Task.isCancelled {
                let searchShorts = shortsGroup?.videos ?? []
                let subsShorts = (subsGroup?.videos ?? []).filter { $0.isShort }
                let homeShorts = group.videos.filter { $0.isShort }
                var seen = Set<String>()
                recommendedShortsVideos = (searchShorts + subsShorts + homeShorts)
                    .filter { seen.insert($0.id).inserted }
                browseLog.notice(
                    "Recommended: \(recommendedShortsVideos.count) shorts (search=\(searchShorts.count) subs=\(subsShorts.count) home=\(homeShorts.count))"
                )
                if group.videos.isEmpty {
                    isAuthRequired = true
                    recommendedUsesSearchFallback = true
                    let popular = try await api.search(query: "popular")
                    browseLog.notice(
                        "Recommended: home feed empty, using search fallback (nextToken=\(popular.nextPageToken != nil))"
                    )
                    var deduped = popular
                    deduped.videos = deduplicated(popular.videos)
                    videoGroups = [deduped]
                } else {
                    isAuthRequired = false
                    recommendedUsesSearchFallback = false
                    var deduped = group
                    deduped.videos = deduplicated(group.videos)
                    videoGroups = [deduped]
                }
            }

        case .subscriptions:
            if hasAuthToken {
                let group = try await api.fetchSubscriptions()
                if !Task.isCancelled {
                    isAuthRequired = group.videos.isEmpty
                    var deduped = group
                    deduped.videos = deduplicated(group.videos)
                        .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
                    videoGroups = deduped.videos.isEmpty ? [] : [deduped]
                }
            } else {
                let videos = await LocalSubscriptionFeedService.shared.fetchFeed(api: api)
                if !Task.isCancelled {
                    isAuthRequired = false
                    let deduped = deduplicated(videos)
                        .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
                    videoGroups = deduped.isEmpty ? [] : [VideoGroup(title: "Subscriptions", videos: deduped)]
                }
            }

        case .history:
            guard historyEnabled else {
                if !Task.isCancelled {
                    videoGroups = []
                    isAuthRequired = false
                }
                return
            }
            // #150: YouTube doesn't reliably credit watches to the account for device-code
            // sign-in, so the app keeps its own on-device history and shows it first, followed by whatever the account
            // history returns (best-effort — signed-out/failed fetches just yield local).
            let local = localHistory.videos
            let remote: VideoGroup? = try? await api.fetchHistory()
            if !Task.isCancelled {
                let localIds = Set(local.map(\.id))
                // A pull-to-refresh that cannot reach the account history keeps the entries shown.
                let shown = isRefreshingInPlace ? videoGroups.flatMap(\.videos) : []
                var group = remote ?? VideoGroup(title: "History", videos: shown)
                group.videos = local + group.videos.filter { !localIds.contains($0.id) }
                isAuthRequired = group.videos.isEmpty
                videoGroups = group.videos.isEmpty ? [] : [group]
            }

        case .playlists:
            coverOwner = await api.historyOwnerKey
            let playlists = try await api.fetchUserPlaylists()
            if !Task.isCancelled {
                isAuthRequired = playlists.isEmpty
                // Convert PlaylistInfo list into a VideoGroup of placeholder videos
                var videos = playlists.map { pl -> Video in
                    Video(
                        id: pl.id, title: pl.title, channelTitle: pl.videoCount.map { "\($0) videos" } ?? "",
                        thumbnailURL: pl.thumbnailURL, playlistId: pl.id)
                }
                let uncached = applyKnownCovers(to: &videos)
                videoGroups = videos.isEmpty ? [] : [VideoGroup(title: "Playlists", videos: videos)]
                coverTask?.cancel()
                if !uncached.isEmpty {
                    let generation = loadGeneration
                    coverTask = Task { await self.loadPlaylistCovers(ids: uncached, generation: generation) }
                }
            }

        case .channels:
            if hasAuthToken {
                print("[CHANDIAG] vm .channels fetch begin")  // CHANDIAG (temporary)
                let channels: [Channel]
                do {
                    channels = try await api.fetchSubscribedChannels()
                } catch {
                    // CHANDIAG (temporary)
                    print(
                        "[CHANDIAG] vm fetchSubscribedChannels THREW \(type(of: error)) cancelled=\(Task.isCancelled)")
                    throw error
                }
                print(
                    "[CHANDIAG] vm fetched=\(channels.count) isCancelled=\(Task.isCancelled) uniqueIds=\(Set(channels.map(\.id)).count)"
                )  // CHANDIAG (temporary)
                browseLog.notice("channels fetch complete: \(channels.count) channels, isCancelled=\(Task.isCancelled)")
                if !Task.isCancelled {
                    isAuthRequired = channels.isEmpty
                    subscribedChannels = channels
                    frequentChannelCount = 0
                    rankTask?.cancel()
                    rankTask = Task { await self.promoteFrequentChannels() }
                    print("[CHANDIAG] vm subscribedChannels set=\(subscribedChannels.count)")  // CHANDIAG (temporary)
                    videoGroups = []
                    let chCount = subscribedChannels.count
                    let authReq = isAuthRequired
                    browseLog.notice("channels state set: subscribedChannels=\(chCount) isAuthRequired=\(authReq)")
                    // Background-enrich avatars — the guide/params approaches yield no thumbnails;
                    // fetch each channel's About tab concurrently to get the avatar URL.
                    if !channels.isEmpty {
                        enrichTask?.cancel()
                        enrichTask = Task { await self.enrichChannelAvatars() }
                    }
                }
            } else {
                let localChannels = await LocalSubscriptionStore.shared.allChannelsSortedBySubscriptionDate()
                browseLog.notice(
                    "channels (local): \(localChannels.count) followed channels sorted by subscription date, isCancelled=\(Task.isCancelled)"
                )
                if !Task.isCancelled {
                    isAuthRequired = false
                    subscribedChannels = localChannels.map { $0.toChannel() }
                    frequentChannelCount = 0
                    videoGroups = []
                }
            }

        case .shorts:
            let group = try await api.fetchShorts()
            if !Task.isCancelled { videoGroups = group.videos.isEmpty ? [] : [group] }

        case .music:
            let group = try await api.fetchMusic()
            if !Task.isCancelled { videoGroups = [group] }

        case .gaming:
            let group = try await api.fetchGaming()
            if !Task.isCancelled { videoGroups = [group] }

        case .news:
            let group = try await api.fetchNews()
            if !Task.isCancelled { videoGroups = [group] }

        case .live:
            let group = try await api.fetchLive()
            if !Task.isCancelled { videoGroups = [group] }

        case .sports:
            let group = try await api.fetchSports()
            if !Task.isCancelled { videoGroups = [group] }

        case .watchLater:
            // #125: direct "Watch Later" home tab, easier access than Library > Playlists >
            // Watch Later. Stamps playlistId = "WL" on each video (parsePlaylistVideoRenderer
            // doesn't set it) so VideoCardView's Remove/Move-to-Playlist actions work here too
            // (VideoCardView falls back to video.playlistId when its explicit currentPlaylistId
            // parameter isn't passed — this section renders through the generic BrowseView
            // grid, which doesn't thread section context per-card).
            if !hasAuthToken {
                if !Task.isCancelled {
                    isAuthRequired = true
                    videoGroups = []
                }
            } else {
                var group = try await api.fetchPlaylistVideos(playlistId: "WL", continuationToken: nil)
                // #157: a video just added via this app can be momentarily missing here —
                // YouTube's own playlist index doesn't always reflect an add immediately, so even
                // an explicit pull-to-refresh right after saving can race it. One short delayed
                // re-fetch covers that window. Only *recent* saves count: the persisted membership
                // set is never pruned and only this first page is compared, so using it would add
                // a delay + second fetch to every load for anyone with an old or deep entry.
                let justSaved = watchLaterMembership.recentlySaved(within: 120)
                let fetchedIds = Set(group.videos.map(\.id))
                if !justSaved.isEmpty, !justSaved.isSubset(of: fetchedIds), !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if !Task.isCancelled {
                        group = try await api.fetchPlaylistVideos(playlistId: "WL", continuationToken: nil)
                    }
                }
                if !Task.isCancelled {
                    isAuthRequired = false
                    var stamped = group
                    stamped.videos = group.videos.map { video -> Video in
                        var video = video
                        video.playlistId = "WL"
                        return video
                    }
                    // Saves YouTube still hasn't indexed after the retry are shown on top from
                    // what this app saved, so they don't seem lost until a later refresh.
                    let present = Set(stamped.videos.map(\.id))
                    let missing = watchLaterMembership.recentlySavedVideos(within: 15 * 60)
                        .filter { !present.contains($0.id) }
                    stamped.videos.insert(contentsOf: missing, at: 0)
                    videoGroups = stamped.videos.isEmpty ? [] : [stamped]
                }
            }

        case .settings, .rss:
            // RSS feeds render their own view in HomeView and never load through this view model.
            break
        }
        if !Task.isCancelled { loadedAt = now() }
    }

    private func fetchNextPage(for section: BrowseSection, autoChainDepth: Int = 0) async {
        guard let token = videoGroups.last?.nextPageToken else {
            browseLog.notice("fetchNextPage: no token for section=\(section.title) — skipping")
            return
        }
        browseLog.notice("fetchNextPage start: section=\(section.title) token=\(token.prefix(20))…")
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            switch section.type {
            case .home:
                let newRows = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchHomeRows(continuationToken: token)
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    // Deduplicate new rows against all videos already in the feed.
                    // YouTube continuation responses occasionally re-include videos
                    // from earlier pages, causing blank cells in the grid.
                    let existingIds = Set(videoGroups.flatMap(\.videos).map(\.id))
                    var seenInPage = existingIds
                    let filteredRows = newRows.map { row -> VideoGroup in
                        var copy = row
                        copy.videos = row.videos.filter { seenInPage.insert($0.id).inserted }
                        return copy
                    }.filter { !$0.videos.isEmpty }
                    let count = filteredRows.flatMap(\.videos).count
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(count) nextToken=\(newRows.last?.nextPageToken != nil)"
                    )
                    videoGroups.append(contentsOf: filteredRows)
                }
            case .recommended:
                if recommendedUsesSearchFallback {
                    browseLog.notice("fetchNextPage: Recommended using search fallback path")
                    let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                        try await api.search(query: "popular", continuationToken: token, filter: .default)
                    }
                    if Task.isCancelled {
                        browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                    } else {
                        browseLog.notice(
                            "fetchNextPage success (search fallback): section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                        )
                        mergeIntoFirstGroup(group)
                    }
                } else {
                    let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                        try await api.fetchHome(continuationToken: token)
                    }
                    if Task.isCancelled {
                        browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                    } else {
                        browseLog.notice(
                            "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                        )
                        mergeIntoFirstGroup(group)
                    }
                }
            case .subscriptions:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchSubscriptions(continuationToken: token)
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    // Append new videos at the bottom without re-sorting. Re-sorting the
                    // already-rendered feed after every page reorders visible rows mid-scroll,
                    // which is jarring. The initial load (loadContent) sorts once before
                    // anything is on screen; subsequent pages are simply appended in the
                    // order the API returns them.
                    mergeIntoFirstGroup(group)
                }
            case .history:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchHistory(continuationToken: token)
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                    // Auto-chain: when every video on this page is a Short, the view's
                    // .onAppear sentinel won't re-fire (the visible filtered list doesn't
                    // grow). Immediately fetch the next page so history keeps loading.
                    if autoChainDepth < 5,
                        group.videos.allSatisfy(\.isShort),
                        group.nextPageToken != nil
                    {
                        browseLog.notice(
                            "fetchNextPage auto-chain (all-Shorts page): section=\(section.title) depth=\(autoChainDepth)"
                        )
                        await fetchNextPage(for: section, autoChainDepth: autoChainDepth + 1)
                    }
                }
            case .channels:
                break  // channel list doesn't paginate via videoGroups
            case .shorts:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchShortsMore(continuationToken: token)
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    let before = videoGroups.first?.videos.count ?? 0
                    mergeIntoFirstGroup(group)
                    let after = videoGroups.first?.videos.count ?? 0
                    let added = after - before
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(added) nextToken=\(group.nextPageToken != nil)"
                    )
                    if added == 0 {
                        consecutiveEmptyShortPages += 1
                        browseLog.notice("fetchNextPage: Shorts empty page #\(consecutiveEmptyShortPages)")
                        if consecutiveEmptyShortPages >= 3 {
                            // API is cycling through already-seen or empty results.
                            // Clear the token so the scroll-trigger sentinel stops looping.
                            browseLog.notice(
                                "fetchNextPage: clearing Shorts token after \(consecutiveEmptyShortPages) consecutive empty pages"
                            )
                            videoGroups[0].nextPageToken = nil
                            consecutiveEmptyShortPages = 0
                        }
                    } else {
                        consecutiveEmptyShortPages = 0
                    }
                }
            case .music:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchMusic()
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                }
            case .gaming:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchGaming()
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                }
            case .news:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchNews()
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                }
            case .live:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchLive()
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                }
            case .sports:
                let group = try await retryWithBackoff(label: "BrowseVM[\(section.title)]") {
                    try await api.fetchSports()
                }
                if Task.isCancelled {
                    browseLog.notice("fetchNextPage cancelled: section=\(section.title)")
                } else {
                    browseLog.notice(
                        "fetchNextPage success: section=\(section.title) newVideos=\(group.videos.count) nextToken=\(group.nextPageToken != nil)"
                    )
                    mergeIntoFirstGroup(group)
                }
            default:
                break
            }
        } catch {
            if !Task.isCancelled {
                browseLog.error("fetchNextPage failed: section=\(section.title) error=\(String(describing: error))")
                self.error = error
            }
        }
    }

    /// Appends `group.videos` into `videoGroups[0]` and updates its pagination token.
    /// Falls back to inserting `group` as a new group if none exist yet.
    private func mergeIntoFirstGroup(_ group: VideoGroup) {
        if videoGroups.isEmpty {
            videoGroups.append(group)
        } else {
            // Use a growing set so duplicate IDs within group.videos itself
            // (same video appearing twice in one page) are also caught.
            var seenIds = Set(videoGroups[0].videos.map(\.id))
            let newVideos = group.videos.filter { seenIds.insert($0.id).inserted }
            videoGroups[0].videos.append(contentsOf: newVideos)
            videoGroups[0].nextPageToken = group.nextPageToken
        }
    }

    /// Returns `videos` with duplicate IDs removed, preserving first-occurrence order.
    private func deduplicated(_ videos: [Video]) -> [Video] {
        var seen = Set<String>()
        return videos.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Frequent channels first

    private var rankTask: Task<Void, Never>?

    /// Pages of YouTube history read to rank channels (about 15 videos each).
    private static let rankingHistoryPages = 6

    /// Moves the channels the viewer watches most and most recently to the top of the list.
    /// YouTube's own history (several pages, so web and other-device viewing counts) leads;
    /// videos watched only in this app and not yet in that history follow.
    /// Ranks the Channels list by watch history. Fresh cache: rank with no network. Stale
    /// cache: rank from it at once, then refresh and re-rank only if the frequent group changed.
    /// Empty cache: read history first (the list is unranked until then, as before).
    private func promoteFrequentChannels() async {
        let base = subscribedChannels
        let owner = await api.historyOwnerKey
        let cached = await rankingHistory.snapshot(ownerKey: owner)
        if !cached.watches.isEmpty {
            applyFrequentRanking(base: base, remote: cached.watches)
            guard cached.stale else { return }
        }
        let fetched = await fetchRankingHistory()
        guard !Task.isCancelled, !subscribedChannels.isEmpty else { return }
        if !fetched.isEmpty { await rankingHistory.store(fetched, ownerKey: owner) }
        // A failed refresh keeps the cached signal rather than dropping it.
        applyFrequentRanking(base: base, remote: fetched.isEmpty ? cached.watches : fetched)
    }

    /// Reads up to `rankingHistoryPages` pages of History, stopping early on error.
    private func fetchRankingHistory() async -> [HistoryChannelWatch] {
        var remote: [HistoryChannelWatch] = []
        var token: String?
        for _ in 0..<Self.rankingHistoryPages {
            guard !Task.isCancelled, let page = try? await api.fetchHistory(continuationToken: token) else { break }
            remote.append(
                contentsOf: page.videos.map {
                    HistoryChannelWatch(videoId: $0.id, channelId: $0.channelId, channelTitle: $0.channelTitle)
                })
            token = page.nextPageToken
            if token == nil { break }
        }
        return remote
    }

    /// Ranks `base` by `remote` history plus this device's local plays. Skips the update when
    /// the frequent group is unchanged, so the list does not reshuffle on a no-op refresh.
    private func applyFrequentRanking(base: [Channel], remote: [HistoryChannelWatch]) {
        let remoteIds = Set(remote.map(\.videoId))
        let localOnly = LocalWatchHistoryStore.shared.entries.map(\.video).filter { !remoteIds.contains($0.id) }
        let watched: [(channelId: String?, channelTitle: String)] =
            remote.map { ($0.channelId, $0.channelTitle) } + localOnly.map { ($0.channelId, $0.channelTitle) }

        // History tiles do not always carry a channel id, so fall back to the channel name.
        let ids = Set(base.map(\.id))
        var idByTitle: [String: String] = [:]
        for c in base where !c.title.isEmpty { idByTitle[c.title.lowercased()] = c.id }
        let channelIds: [String] = watched.compactMap { w in
            if let id = w.channelId, ids.contains(id) { return id }
            return idByTitle[w.channelTitle.lowercased()]
        }
        print(
            "[CHANDIAG] ranking remote=\(remote.count) localOnly=\(localOnly.count) resolved=\(channelIds.count) withChannelId=\(watched.filter { $0.channelId != nil }.count)"
        )  // CHANDIAG (temporary)

        let split = ChannelRanking.split(base, watchedChannelIds: channelIds)
        let currentFrequent = subscribedChannels.prefix(frequentChannelCount).map(\.id)
        guard split.frequent.map(\.id) != currentFrequent else { return }
        // Avatars may have been patched in meanwhile; keep them.
        let latest = Dictionary(uniqueKeysWithValues: subscribedChannels.map { ($0.id, $0) })
        subscribedChannels = (split.frequent + split.rest).map { latest[$0.id] ?? $0 }
        frequentChannelCount = split.frequent.count
    }

    /// Waits for the most recently started section load to finish.
    func waitForPendingLoad() async {
        await fetchTask?.value
    }

    /// Waits for the Channels load and its ranking (including any background refresh).
    func waitForFrequentRanking() async {
        await fetchTask?.value
        await rankTask?.value
    }

    /// Waits for the playlist covers started by the most recent Playlists load.
    func waitForPlaylistCovers() async {
        await coverTask?.value
    }

    // MARK: - Playlist covers

    private var coverTask: Task<Void, Never>?

    /// How long a playlist cover is reused before it is read again.
    static let playlistCoverLifetime: TimeInterval = 15 * 60

    /// Whose covers the list on screen uses.
    private var coverOwner = "primary"

    /// Has every cover read again on the next Playlists load, keeping the pictures until then. Call it
    /// on an explicit user refresh; automatic reloads keep the cache.
    public func invalidatePlaylistCovers() {
        coverCache.markStale()
    }

    /// Puts the covers already known on a new listing and returns the playlists still to be read.
    /// Covers read recently are applied at once, and a card already on screen keeps its art while its
    /// cover is read again, so a reload does not flash back to the listing's art.
    private func applyKnownCovers(to videos: inout [Video]) -> [String] {
        listingArt = [:]
        let shown = videoGroups.flatMap(\.videos).filter(\.isPlaylistPlaceholder)
        var uncached: [String] = []
        for index in videos.indices where videos[index].isPlaylistPlaceholder {
            let id = videos[index].id
            listingArt[id] = videos[index].thumbnailURL
            let entry = coverCache.entry(for: id, owner: coverOwner)
            if entry == nil || entry?.result == .unknown, let card = shown.first(where: { $0.id == id }) {
                videos[index].thumbnailURL = card.thumbnailURL
            }
            if let entry { Self.apply(entry.result, to: &videos[index]) }
            // An old cover is shown while it is read again.
            if entry.map({ now().timeIntervalSince($0.fetchedAt) >= Self.playlistCoverLifetime }) ?? true {
                uncached.append(id)
            }
        }
        return uncached
    }

    /// Loads the covers of `ids`, at most `PlaylistCover.concurrentFetches` at a time.
    /// Results that arrive after the section changed are dropped (`generation` no longer matches).
    private func loadPlaylistCovers(ids: [String], generation: Int) async {
        let api = self.api
        let epoch = coverCache.epoch
        await withTaskGroup(of: (String, PlaylistCover.Result).self) { group in
            var pending = ids.makeIterator()
            for _ in 0..<PlaylistCover.concurrentFetches {
                guard let id = pending.next() else { break }
                _ = group.addTaskUnlessCancelled {
                    let result = await PlaylistCover.load(playlistId: id, api: api)
                    return (id, result)
                }
            }
            for await (id, result) in group {
                // Signed out or switched account since these were asked for: neither save nor show them.
                guard epoch == coverCache.epoch else { continue }
                cachePlaylistCover(playlistId: id, result: result, generation: generation)
                applyPlaylistCover(playlistId: id, result: result, generation: generation)
                if let next = pending.next() {
                    _ = group.addTaskUnlessCancelled {
                        let result = await PlaylistCover.load(playlistId: next, api: api)
                        return (next, result)
                    }
                }
            }
        }
    }

    /// Caches a result from a load that was not cancelled and is still the current one.
    private func cachePlaylistCover(playlistId: String, result: PlaylistCover.Result, generation: Int) {
        guard !Task.isCancelled, generation == loadGeneration else { return }
        coverCache.store(result, for: playlistId, owner: coverOwner, at: now())
    }

    private func applyPlaylistCover(playlistId: String, result: PlaylistCover.Result, generation: Int) {
        guard generation == loadGeneration, !Task.isCancelled, currentSection.type == .playlists,
            let groupIndex = videoGroups.firstIndex(where: { group in
                group.videos.contains { $0.id == playlistId && $0.isPlaylistPlaceholder }
            }),
            let videoIndex = videoGroups[groupIndex].videos.firstIndex(where: { $0.id == playlistId })
        else { return }
        guard result != .unknown else { return }
        videoGroups[groupIndex].videos[videoIndex].thumbnailURL = listingArt[playlistId]
        Self.apply(result, to: &videoGroups[groupIndex].videos[videoIndex])
    }

    /// Sets a playlist card's art from a cover result: `.unknown` leaves the card as it is, and
    /// `.empty` clears the art unless it is a video thumbnail the playlist listing supplied.
    private static func apply(_ result: PlaylistCover.Result, to video: inout Video) {
        switch result {
        case .video(let url):
            video.thumbnailURL = url
        case .empty:
            if video.thumbnailURL?.path.contains("/vi/") == true { return }
            video.thumbnailURL = nil
        case .unknown:
            return
        }
    }

    // MARK: - Channel avatar enrichment

    /// Concurrently fetches the avatar thumbnail URL for each subscribed channel and
    /// patches it into `subscribedChannels` as results arrive.
    ///
    /// The TV subscription feed only returns video tiles (no channel avatars), so we
    /// fetch each channel's About tab to get the avatar URL. Requests are fired
    /// concurrently. The task is cancelled automatically when the user leaves the
    /// Channels section (enrichTask?.cancel() in loadContent).
    private func enrichChannelAvatars() async {
        let snapshot = subscribedChannels
        guard !snapshot.isEmpty else { return }
        let missing = snapshot.filter { $0.thumbnailURL == nil }
        guard !missing.isEmpty else { return }
        browseLog.notice("enrichChannelAvatars: fetching avatars for \(missing.count) channels")

        let apiRef = api

        await withTaskGroup(of: (String, URL?).self) { group in
            for channel in missing {
                guard !Task.isCancelled else { break }
                let channelId = channel.id
                group.addTask {
                    let url = try? await apiRef.fetchChannelThumbnailURL(channelId: channelId)
                    return (channelId, url)
                }
            }
            for await (channelId, thumbURL) in group {
                guard !Task.isCancelled else { break }
                guard let thumbURL,
                    let idx = self.subscribedChannels.firstIndex(where: { $0.id == channelId })
                else { continue }
                self.subscribedChannels[idx].thumbnailURL = thumbURL
            }
        }

        let finalCount = self.subscribedChannels.filter { $0.thumbnailURL != nil }.count
        let total = self.subscribedChannels.count
        print(
            "[CHANDIAG] vm after enrichment total=\(total) withAvatar=\(finalCount) snapshot=\(snapshot.count) cancelled=\(Task.isCancelled)"
        )  // CHANDIAG (temporary)
        browseLog.notice("enrichChannelAvatars done: \(finalCount)/\(total) have avatars")
    }
}
