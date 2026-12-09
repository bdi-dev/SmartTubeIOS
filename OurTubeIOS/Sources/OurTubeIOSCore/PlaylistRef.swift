import Foundation

/// The playlist a download was requested from, from a playlist card's "Download" action. Kept on the
/// download so the Downloads tab can group the videos that came from the same playlist.
public struct PlaylistRef: Sendable, Equatable, Hashable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}
