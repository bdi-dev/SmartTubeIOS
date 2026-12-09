import Foundation

/// One row of the Downloads list: a single file, or a playlist's files collapsed into one row.
public enum DownloadRow: Sendable, Equatable, Identifiable {
    case file(videoId: String)
    case group(PlaylistGroup)

    public var id: String {
        switch self {
        case .file(let videoId): return "file:\(videoId)"
        case .group(let group): return "playlist:\(group.playlist.id)"
        }
    }
}

/// The files of one playlist that are listed together, in display order.
public struct PlaylistGroup: Sendable, Equatable {
    public let playlist: PlaylistRef
    /// Video ids of the group's files, in the order the list shows them.
    public let videoIds: [String]

    public init(playlist: PlaylistRef, videoIds: [String]) {
        self.playlist = playlist
        self.videoIds = videoIds
    }
}

/// Groups downloads by the playlist they came from. Pure, so it is unit tested without any UI.
public enum DownloadGroups {
    /// Turns an already sorted and filtered list of video ids into rows. A playlist's files become one
    /// group row, placed where its first file sits in `orderedIds`. Under the default date order that is
    /// the position of the group's newest file. Files without a playlist stay as they are, in order.
    /// - Parameter playlistOf: the playlist of a video id, or `nil` when it has none. An empty id counts as none.
    public static func rows(orderedIds: [String], playlistOf: (String) -> PlaylistRef?) -> [DownloadRow] {
        // Members of each playlist, in list order, keyed by playlist id.
        var members: [String: [String]] = [:]
        var playlists: [String: PlaylistRef] = [:]
        for videoId in orderedIds {
            guard let playlist = playlistOf(videoId), !playlist.id.isEmpty else { continue }
            members[playlist.id, default: []].append(videoId)
            playlists[playlist.id] = playlists[playlist.id] ?? playlist
        }
        var rows: [DownloadRow] = []
        var emitted: Set<String> = []
        for videoId in orderedIds {
            guard let playlist = playlistOf(videoId), !playlist.id.isEmpty else {
                rows.append(.file(videoId: videoId))
                continue
            }
            guard emitted.insert(playlist.id).inserted, let group = members[playlist.id], let ref = playlists[playlist.id]
            else { continue }
            rows.append(.group(PlaylistGroup(playlist: ref, videoIds: group)))
        }
        return rows
    }
}
