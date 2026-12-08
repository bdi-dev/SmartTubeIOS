import Foundation

// MARK: - PlaylistCoverCache
//
// The covers already found for playlist cards, kept between launches so a card shows its picture
// at once and is only then checked again. Keyed by account owner, since "WL" and "LL" are the
// same ids for everyone, and emptied on sign-out.

@MainActor
public final class PlaylistCoverCache {
    public static let shared = PlaylistCoverCache(defaults: .standard)

    struct Entry: Codable, Equatable {
        var result: PlaylistCover.Result
        var fetchedAt: Date
    }

    private static let defaultsKey = "playlistCovers"

    private let defaults: UserDefaults?
    private var entries: [String: Entry]
    /// Goes up each time the covers are dropped, so a read started before then is not saved after it.
    private(set) var epoch = 0

    /// `nil` keeps the covers in memory only.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let data = defaults?.data(forKey: Self.defaultsKey)
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func entry(for playlistId: String, owner: String) -> Entry? {
        entries["\(owner)/\(playlistId)"]
    }

    /// A cover that could not be read does not replace one already known; only its time moves on.
    func store(_ result: PlaylistCover.Result, for playlistId: String, owner: String, at date: Date) {
        let key = "\(owner)/\(playlistId)"
        let kept = result == .unknown ? entries[key]?.result ?? result : result
        entries[key] = Entry(result: kept, fetchedAt: date)
        save()
    }

    /// Keeps the pictures but has each one read again the next time it is shown.
    func markStale() {
        for key in entries.keys { entries[key]?.fetchedAt = .distantPast }
        save()
    }

    func removeAll() {
        epoch += 1
        entries = [:]
        save()
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
