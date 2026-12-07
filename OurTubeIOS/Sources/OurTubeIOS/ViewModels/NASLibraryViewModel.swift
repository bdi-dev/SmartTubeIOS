import Foundation
import OurTubeIOSCore
import os

private let nasLog = Logger(subsystem: appSubsystem, category: "NASLibrary")

// MARK: - NASLibraryViewModel

/// The "Available on NAS" list: the yt-dlp server's finished downloads that this device does not
/// hold. Pages load one at a time with the server's keyset cursor, so new downloads do not shift
/// the pages. Only an unconfigured server hides the section.
@MainActor
@Observable
final class NASLibraryViewModel {
    /// Rows requested per page (the server's default).
    static let pageSize = 50
    /// Pages keep loading until this many rows are visible, so a page of rows already on this device
    /// cannot stall paging.
    static let minimumVisibleRows = 20
    /// The first server API version with the library, keep and delete endpoints.
    static let minimumAPIVersion = 2
    /// A reused model reloads quietly when its screen reappears, but not more often than this (seconds),
    /// so quick tab flips do not hammer the server.
    static let quietReloadInterval: TimeInterval = 20
    /// Download states in which this device already holds, or is fetching, a video. Those rows leave
    /// the list so a second tap cannot silently do nothing.
    static let localStatuses: Set<DownloadedVideo.Status> = [.queued, .downloading, .merging, .complete]

    enum Gate: Equatable { case hidden, visible }

    private(set) var gate: Gate
    /// Every row loaded from the server, including ones this device already holds.
    private(set) var items: [YtDlpLibraryItem] = []
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    /// A one-line problem for the section, or nil when there is none.
    private(set) var message: String?
    /// What a batch action could not do. Kept apart from `message`, so a page that loads later does
    /// not erase it; the next action, a refresh or "Dismiss" does.
    private(set) var batchMessage: String?
    /// `true` while a search, filter or sort needs every page.
    private(set) var needsWholeLibrary = false
    /// Counts loads that have ended, so the screen can resume a whole-library load that found
    /// another load running.
    private(set) var finishedLoads = 0
    /// The last page request failed; stops the whole-library load from retrying by itself.
    private var pageFailed = false
    /// The person has seen rows past the first page, so a quiet reload must not shorten the list.
    private var scrolledDeeper = false
    /// Cursors already requested since page 1, so a server that repeats one cannot loop.
    private var requestedCursors: Set<String> = []

    /// nil when no server is configured; the section then stays hidden.
    private let client: (any YtDlpServerClient)?
    private let store: DownloadStore
    /// Set once a page has loaded. Tells "loaded, nothing there" from "not loaded yet".
    private(set) var hasLoadedPage = false
    private var healthPassed = false
    /// Set once the first attempt to check the server and load a page has ended, with or without a
    /// result. Ends the checking state even when the attempt produced nothing to show.
    private var firstAttemptFinished = false
    private var lastLoadedAt: Date?
    private let now: @Sendable () -> Date

    /// How long to wait before the one retry of a failed first health check. A first request to a
    /// LAN server can fail while iOS is still showing the Local Network permission prompt.
    private let gateRetryDelay: Duration

    init(
        client: (any YtDlpServerClient)?, store: DownloadStore, gateRetryDelay: Duration = .seconds(2),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.store = store
        self.gateRetryDelay = gateRetryDelay
        self.now = now
        // Visible as soon as a server is configured: a failed check shows a message with a retry
        // instead of hiding the section.
        self.gate = client == nil ? .hidden : .visible
    }

    var isVisible: Bool { gate == .visible }

    /// `true` until the first attempt to check the server and load a page has ended, whatever its
    /// outcome (or the section has been ruled out). The screen shows a loading state instead of "No
    /// Downloaded Videos" meanwhile, so the empty state does not flash before the NAS rows appear.
    var isChecking: Bool { client != nil && gate != .hidden && !firstAttemptFinished }

    /// The loaded rows that this device does not hold or fetch.
    var available: [YtDlpLibraryItem] {
        let local = Set(store.entries.filter { Self.localStatuses.contains($0.status) }.map(\.videoId))
        return items.filter { !local.contains($0.videoId) }
    }

    // MARK: - Loading

    /// Called when the screen appears. Checks health once, then loads the first page.
    /// A reused model keeps its rows and reloads them quietly, at most once per `quietReloadInterval`.
    func appear() async {
        if isVisible {
            if !hasLoadedPage {
                await reload()
            } else if let last = lastLoadedAt, now().timeIntervalSince(last) >= Self.quietReloadInterval,
                needsWholeLibrary || !scrolledDeeper
            {
                // A quiet reload goes back to page 1, which would shorten the list under a user who has
                // scrolled deeper, so it is skipped then; pull to refresh still reloads. While a query
                // needs the whole library every page is reloaded, so nothing is lost.
                await reload()
            }
        }
        endFirstAttempt()
    }

    /// Reloads page 1, checking health again if it has not yet passed.
    func refresh() async {
        batchMessage = nil
        if isVisible { await reload() }
        endFirstAttempt()
    }

    /// A cancelled attempt did not finish, so the screen keeps its loading state for the next one.
    private func endFirstAttempt() {
        if !Task.isCancelled { firstAttemptFinished = true }
    }

    /// Called when a row appears. The last visible row loads the next page.
    func loadMoreIfNeeded(after videoId: String) async {
        guard !isLoading, videoId == available.last?.videoId, let cursor = nextCursor else { return }
        isLoading = true
        defer { endLoading() }
        if await fetchPage(cursor: cursor) {
            await fillVisibleRows()
            if items.count > Self.pageSize { scrolledDeeper = true }
        }
    }

    /// Records how far down the person has scrolled. Rows seen while a query rearranges the list
    /// say nothing about that.
    func rowAppeared(_ videoId: String) {
        guard !needsWholeLibrary, !scrolledDeeper,
            let index = items.firstIndex(where: { $0.videoId == videoId }), index >= Self.pageSize
        else { return }
        scrolledDeeper = true
    }

    /// Says whether the screen's search, filter or sort needs every page. Turning it on also allows
    /// a failed page to be tried again.
    func setNeedsWholeLibrary(_ needed: Bool) {
        if needed && !needsWholeLibrary { pageFailed = false }
        needsWholeLibrary = needed
    }

    /// Loads every remaining page while the query needs them. Stops at the first failure (which
    /// leaves the section's message), on cancellation, or when the need goes away.
    func loadAllPages() async {
        // Returns before touching `isLoading` when there is nothing to do, so `finishedLoads` does
        // not change and the screen does not call again.
        guard needsWholeLibrary, !isLoading, !pageFailed, nextCursor != nil else { return }
        isLoading = true
        defer { endLoading() }
        await loadRemainingPages()
    }

    private func loadRemainingPages() async {
        while needsWholeLibrary, !Task.isCancelled, let cursor = nextCursor {
            guard await fetchPage(cursor: cursor) else { return }
        }
    }

    private func endLoading() {
        isLoading = false
        finishedLoads += 1
    }

    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { endLoading() }
        if !healthPassed {
            guard await checkHealth() else { return }
        }
        // Rows already shown for a query are replaced in one go, not cut back to page 1 first.
        if needsWholeLibrary && hasLoadedPage {
            await replaceAllPages()
            return
        }
        guard await fetchPage(cursor: nil) else { return }
        if needsWholeLibrary {
            await loadRemainingPages()
        } else {
            await fillVisibleRows()
        }
    }

    /// Fetches from page 1 to the end and swaps the rows once. A failure or cancellation keeps the
    /// rows already shown.
    private func replaceAllPages() async {
        var rows: [YtDlpLibraryItem] = []
        var cursor: String?
        requestedCursors = []
        repeat {
            guard let page = await requestPage(cursor: cursor) else { return }
            rows.append(contentsOf: page.items)
            cursor = page.nextCursor
        } while cursor != nil && needsWholeLibrary && !Task.isCancelled
        guard !Task.isCancelled else { return }
        items = rows
        nextCursor = cursor
        lastLoadedAt = now()
        scrolledDeeper = false
    }

    /// Keeps loading pages while too few rows are visible.
    private func fillVisibleRows() async {
        while available.count < Self.minimumVisibleRows, let cursor = nextCursor {
            guard await fetchPage(cursor: cursor) else { return }
        }
    }

    /// Loads one page. A first page replaces the rows; a later page appends. Returns false when the
    /// page did not load. A failure keeps the rows already shown.
    private func fetchPage(cursor: String?) async -> Bool {
        if cursor == nil { requestedCursors = [] }
        guard let page = await requestPage(cursor: cursor) else { return false }
        if cursor == nil {
            items = page.items
            lastLoadedAt = now()
            scrolledDeeper = false
        } else {
            items.append(contentsOf: page.items)
        }
        nextCursor = page.nextCursor
        return true
    }

    /// Asks the server for one page and records the outcome in `message`. nil when it failed or was
    /// cancelled. A `nextCursor` already requested is dropped, which ends the paging.
    private func requestPage(cursor: String?) async -> YtDlpLibraryPage? {
        guard let client else { return nil }
        do {
            let page = try await client.library(cursor: cursor, limit: Self.pageSize)
            hasLoadedPage = true
            pageFailed = false
            message = nil
            if let cursor { requestedCursors.insert(cursor) }
            guard let next = page.nextCursor, requestedCursors.contains(next) else { return page }
            nasLog.notice("NAS library repeated a cursor; stopping there")
            return YtDlpLibraryPage(items: page.items, nextCursor: nil)
        } catch  where Self.isCancellation(error) {
            return nil
        } catch {
            nasLog.notice("NAS library page failed: \(error.localizedDescription, privacy: .public)")
            pageFailed = true
            // The server is up but the token is not: show why, instead of hiding or leaving stale rows.
            if Self.isUnauthorized(error) {
                items = []
                nextCursor = nil
            }
            message = Self.message(for: error)
            return nil
        }
    }

    /// Checks the server's health, retrying once after a transient network failure. A failure sets
    /// the section's message. A cancelled check sets none and leaves the state as it was.
    private func checkHealth() async -> Bool {
        guard let client else { return false }
        for attempt in 0..<2 {
            do {
                let health = try await client.health()
                guard health.ok else {
                    message = String(localized: "NAS unreachable", bundle: .module)
                    return false
                }
                guard (health.apiVersion ?? 0) >= Self.minimumAPIVersion else {
                    message = String(localized: "NAS server version is incompatible", bundle: .module)
                    return false
                }
                healthPassed = true
                message = nil
                return true
            } catch  where Self.isCancellation(error) {
                return false
            } catch {
                guard attempt == 0, Self.isTransient(error) else {
                    message = Self.message(for: error)
                    return false
                }
                do { try await Task.sleep(for: gateRetryDelay) } catch { return false }
            }
        }
        return false
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Failures a repeat can fix: the connection is not up yet, refused, timed out or dropped.
    private static func isTransient(_ error: Error) -> Bool {
        if let serverError = error as? YtDlpServerError { return serverError.isTransient }
        if let urlError = error as? URLError { return YtDlpServerError.isTransient(urlError) }
        return false
    }

    // MARK: - Actions

    /// Keeps or unkeeps the NAS copy. The row changes only after the server confirms.
    func setKeep(videoId: String, keep: Bool) async {
        guard let client else { return }
        batchMessage = nil
        do {
            try await client.setKeep(videoId: videoId, keep: keep)
            if let index = items.firstIndex(where: { $0.videoId == videoId }) {
                items[index].keep = keep
            }
            message = nil
        } catch  where Self.isCancellation(error) {
            return
        } catch {
            message = Self.message(for: error)
        }
    }

    /// Deletes the NAS copy. A 409 means the server is still downloading it, so the row stays.
    func deleteFromNAS(videoId: String) async {
        guard let client else { return }
        batchMessage = nil
        do {
            try await client.deleteFromServer(videoId: videoId)
            items.removeAll { $0.videoId == videoId }
            message = nil
        } catch  where Self.isCancellation(error) {
            return
        } catch let error as YtDlpServerError where error.status == 409 {
            message = String(localized: "Still downloading on the NAS", bundle: .module)
        } catch {
            message = Self.message(for: error)
        }
    }

    // MARK: - Batch actions

    /// Keeps or unkeeps several NAS copies, one request each. A failure does not stop the others;
    /// `batchMessage` then says how many failed and why.
    func setKeep(videoIds: [String], keep: Bool) async {
        guard let client else { return }
        batchMessage = nil
        let failures = await forEach(videoIds) { videoId in
            try await client.setKeep(videoId: videoId, keep: keep)
            if let index = items.firstIndex(where: { $0.videoId == videoId }) {
                items[index].keep = keep
            }
        }
        guard let failures else { return }
        let (failed, total) = (failures.count, videoIds.count)
        batchMessage = failures.first.map { reason in
            keep
                ? String(localized: "Could not keep \(failed) of \(total): \(reason)", bundle: .module)
                : String(localized: "Could not unkeep \(failed) of \(total): \(reason)", bundle: .module)
        }
    }

    /// Deletes several NAS copies, one request each. Only the rows the server deleted leave the list;
    /// one it is still downloading (409) stays.
    func deleteFromNAS(videoIds: [String]) async {
        guard let client else { return }
        batchMessage = nil
        let failures = await forEach(videoIds) { videoId in
            try await client.deleteFromServer(videoId: videoId)
            items.removeAll { $0.videoId == videoId }
        }
        guard let failures else { return }
        let (failed, total) = (failures.count, videoIds.count)
        batchMessage = failures.first.map { reason in
            String(localized: "Could not delete \(failed) of \(total): \(reason)", bundle: .module)
        }
    }

    /// Runs `action` for each id in turn, collecting the reason for every failure. nil when the batch
    /// was cancelled, so no message is written.
    private func forEach(
        _ videoIds: [String], _ action: (String) async throws -> Void
    ) async -> [String]? {
        var failures: [String] = []
        for videoId in videoIds {
            do {
                try await action(videoId)
            } catch  where Self.isCancellation(error) {
                return nil
            } catch let error as YtDlpServerError where error.status == 409 {
                failures.append(String(localized: "Still downloading on the NAS", bundle: .module))
            } catch {
                failures.append(Self.message(for: error))
            }
        }
        return failures
    }

    func dismissBatchMessage() {
        batchMessage = nil
    }

    private static func isUnauthorized(_ error: Error) -> Bool {
        (error as? YtDlpServerError)?.status == 401
    }

    private static func message(for error: Error) -> String {
        if isUnauthorized(error) {
            return String(localized: "Token revoked or wrong", bundle: .module)
        }
        if let serverError = error as? YtDlpServerError {
            guard serverError.status != nil else {
                return String(localized: "NAS unreachable", bundle: .module)
            }
            return serverError.message
        }
        return error.localizedDescription
    }
}
