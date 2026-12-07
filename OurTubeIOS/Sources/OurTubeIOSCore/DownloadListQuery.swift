import Foundation

/// Sort, filter and search for the Downloads list. Pure, so every combination is unit tested; the
/// screen builds one `Item` per row and shows the rows in the order `ids(of:)` returns.
public struct DownloadListQuery: Sendable, Equatable {
    public enum SortKey: String, Sendable, CaseIterable {
        case dateAdded
        case title
        case channel
        case size
        case duration

        /// The direction a key starts in: newest, largest and longest first; names from A.
        public var defaultAscending: Bool { self == .title || self == .channel }
    }

    public enum Filter: String, Sendable, CaseIterable {
        case all
        case onDevice
        case nasOnly
        case audioOnly
        case failed
        case inProgress
        case kept

        /// `false` for filters no "Available on NAS" row can pass (the server's list does not say
        /// whether a file is audio only, and a NAS copy is never failed or in progress).
        public var canMatchNAS: Bool { self == .all || self == .nasOnly || self == .kept }
    }

    /// What the query needs to know about one row.
    public struct Item: Sendable, Equatable {
        public enum Status: Sendable, Equatable { case ready, inProgress, failed }

        public var videoId: String
        public var title: String
        public var channelTitle: String
        public var dateAdded: Date
        public var sizeBytes: Int64?
        public var durationSeconds: Double?
        public var isOnDevice: Bool
        public var isOnNAS: Bool
        public var isAudioOnly: Bool
        public var isKeptOnNAS: Bool
        public var status: Status

        public init(
            videoId: String, title: String, channelTitle: String, dateAdded: Date, sizeBytes: Int64? = nil,
            durationSeconds: Double? = nil, isOnDevice: Bool = false, isOnNAS: Bool = false,
            isAudioOnly: Bool = false, isKeptOnNAS: Bool = false, status: Status = .ready
        ) {
            self.videoId = videoId
            self.title = title
            self.channelTitle = channelTitle
            self.dateAdded = dateAdded
            self.sizeBytes = sizeBytes
            self.durationSeconds = durationSeconds
            self.isOnDevice = isOnDevice
            self.isOnNAS = isOnNAS
            self.isAudioOnly = isAudioOnly
            self.isKeptOnNAS = isKeptOnNAS
            self.status = status
        }
    }

    public var sort: SortKey
    public var ascending: Bool
    public var filter: Filter
    public var searchText: String

    public init(
        sort: SortKey = .dateAdded, ascending: Bool? = nil, filter: Filter = .all, searchText: String = ""
    ) {
        self.sort = sort
        self.ascending = ascending ?? sort.defaultAscending
        self.filter = filter
        self.searchText = searchText
    }

    private var term: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `true` when rows can be hidden, so an empty list means "no matches", not "nothing here".
    public var isNarrowing: Bool { filter != .all || !term.isEmpty }

    /// `true` when the result is only right with the whole NAS library loaded, not just its first
    /// pages: rows are hidden, or the order differs from the server's newest-first paging.
    public var needsWholeNASLibrary: Bool {
        filter.canMatchNAS && (isNarrowing || sort != .dateAdded || ascending)
    }

    /// The ids of the matching items, in display order. Items without a size or duration go last when
    /// sorting by it, in both directions; ties are broken by video id.
    public func ids(of items: [Item]) -> [String] {
        items.filter(matches).sorted(by: precedes).map(\.videoId)
    }

    private func matches(_ item: Item) -> Bool {
        let passesFilter =
            switch filter {
            case .all: true
            case .onDevice: item.isOnDevice
            case .nasOnly: item.isOnNAS && !item.isOnDevice
            case .audioOnly: item.isAudioOnly
            case .failed: item.status == .failed
            case .inProgress: item.status == .inProgress
            case .kept: item.isKeptOnNAS
            }
        guard passesFilter else { return false }
        guard !term.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return item.title.range(of: term, options: options) != nil
            || item.channelTitle.range(of: term, options: options) != nil
    }

    private func precedes(_ lhs: Item, _ rhs: Item) -> Bool {
        let order: ComparisonResult =
            switch sort {
            case .dateAdded: compare(lhs.dateAdded, rhs.dateAdded)
            case .title: directed(lhs.title.localizedStandardCompare(rhs.title))
            case .channel: directed(lhs.channelTitle.localizedStandardCompare(rhs.channelTitle))
            case .size: compare(lhs.sizeBytes, rhs.sizeBytes)
            case .duration: compare(lhs.durationSeconds, rhs.durationSeconds)
            }
        return order == .orderedSame ? lhs.videoId < rhs.videoId : order == .orderedAscending
    }

    private func directed(_ order: ComparisonResult) -> ComparisonResult {
        guard !ascending else { return order }
        switch order {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }

    private func compare<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return directed(lhs < rhs ? .orderedAscending : .orderedDescending)
    }

    /// Missing values sort last whatever the direction.
    private func compare<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case (let lhs?, let rhs?): return compare(lhs, rhs)
        }
    }
}
