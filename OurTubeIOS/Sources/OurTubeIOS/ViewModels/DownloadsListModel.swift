import Foundation
import OurTubeIOSCore

// MARK: - DownloadsListModel

/// Sort, filter, search and multi-selection state of the Downloads screen. The sort and filter are
/// remembered on this device; the search text and the selection are not.
@MainActor
@Observable
final class DownloadsListModel {
    static let sortKey = "ourtube_downloads_sort"
    static let ascendingKey = "ourtube_downloads_sort_ascending"
    static let filterKey = "ourtube_downloads_filter"

    var sort: DownloadListQuery.SortKey {
        didSet {
            guard sort != oldValue else { return }
            defaults.set(sort.rawValue, forKey: Self.sortKey)
            // A newly chosen key starts in its natural direction.
            ascending = sort.defaultAscending
        }
    }
    var ascending: Bool {
        didSet { defaults.set(ascending, forKey: Self.ascendingKey) }
    }
    var filter: DownloadListQuery.Filter {
        didSet { defaults.set(filter.rawValue, forKey: Self.filterKey) }
    }
    var searchText = ""

    var isSelecting = false {
        didSet { if !isSelecting { selection = [] } }
    }
    var selection: Set<DownloadRowID> = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let sort = defaults.string(forKey: Self.sortKey).flatMap(DownloadListQuery.SortKey.init) ?? .dateAdded
        self.sort = sort
        self.ascending = defaults.object(forKey: Self.ascendingKey) as? Bool ?? sort.defaultAscending
        self.filter = defaults.string(forKey: Self.filterKey).flatMap(DownloadListQuery.Filter.init) ?? .all
    }

    var query: DownloadListQuery {
        DownloadListQuery(sort: sort, ascending: ascending, filter: filter, searchText: searchText)
    }

    /// Playlist files are collapsed into group rows only while browsing: a search or filter lists the
    /// matching files one by one, and so does multi-select, which acts on single rows.
    var groupsShown: Bool { !query.isNarrowing && !isSelecting }

    /// The rows for an ordered list of ids: one group row per playlist when groups are shown, else one
    /// row per file.
    func rows(orderedIds: [String], playlistOf: (String) -> PlaylistRef?) -> [DownloadRow] {
        guard groupsShown else { return orderedIds.map { .file(videoId: $0) } }
        return DownloadGroups.rows(orderedIds: orderedIds, playlistOf: playlistOf)
    }

    /// The device downloads to show, in order. File sizes are read from disk only when sorting by size.
    func visibleDevice(_ entries: [DownloadedVideo], store: DownloadStore) -> [DownloadedVideo] {
        let needsSize = sort == .size
        let items = entries.map { entry in
            DownloadListQuery.Item(
                videoId: entry.videoId, title: entry.title, channelTitle: entry.channelTitle,
                dateAdded: entry.downloadedAt,
                sizeBytes: needsSize && entry.status == .complete ? Self.fileSize(of: entry, in: store) : nil,
                durationSeconds: entry.duration > 0 ? entry.duration : nil,
                isOnDevice: true, isAudioOnly: entry.isAudioOnly, status: Self.status(of: entry))
        }
        return Self.ordered(entries, ids: query.ids(of: items), id: \.videoId)
    }

    /// The NAS rows to show, in order.
    func visibleNAS(_ library: [YtDlpLibraryItem]) -> [YtDlpLibraryItem] {
        let items = library.map { item in
            DownloadListQuery.Item(
                videoId: item.videoId, title: item.title, channelTitle: item.channelTitle,
                dateAdded: item.downloadedAt, sizeBytes: item.fileSize, durationSeconds: item.duration,
                isOnNAS: true, isKeptOnNAS: item.keep)
        }
        return Self.ordered(library, ids: query.ids(of: items), id: \.videoId)
    }

    private static func ordered<Element>(
        _ elements: [Element], ids: [String], id: KeyPath<Element, String>
    ) -> [Element] {
        let byID = Dictionary(elements.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    private static func status(of entry: DownloadedVideo) -> DownloadListQuery.Item.Status {
        switch entry.status {
        case .complete: return .ready
        case .queued, .downloading, .merging: return .inProgress
        case .failed: return .failed
        }
    }

    private static func fileSize(of entry: DownloadedVideo, in store: DownloadStore) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: store.fileURL(for: entry).path)
        return attributes?[.size] as? Int64
    }
}

// MARK: - Row identity

extension DownloadedVideo {
    var deviceRowID: DownloadRowID { .device(videoId) }
}

extension YtDlpLibraryItem {
    var nasRowID: DownloadRowID { .nas(videoId) }
}

// MARK: - NASDeviceDownload

/// "Download to device" for one or several NAS rows: one request each, in the order shown, from the
/// server, at the default download quality (audio only, or capped at its height).
enum NASDeviceDownload {
    static func run(
        _ items: [YtDlpLibraryItem], quality: DownloadQuality,
        enqueue: (_ video: Video, _ quality: DownloadQuality, _ forceServer: Bool, _ playlist: PlaylistRef?) -> Void
    ) {
        for item in items {
            enqueue(Video(libraryItem: item), quality, true, item.playlist)
        }
    }
}
