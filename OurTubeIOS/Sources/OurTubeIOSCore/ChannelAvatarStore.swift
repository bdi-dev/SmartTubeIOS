import Foundation
import InnerTubeKit
import Observation

// MARK: - ChannelAvatarStore

/// Channel picture addresses, looked up once and kept between launches. Video tiles carry none, so
/// each channel is asked for its own.
@MainActor
@Observable
public final class ChannelAvatarStore {
    public static let shared = ChannelAvatarStore(defaults: .standard)

    static let defaultsKey = "channelAvatarURLs"
    private static let concurrentLookups = 4

    public private(set) var urls: [String: URL] = [:]
    /// Channels being looked up, or already answered this launch.
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults?

    /// - Parameter defaults: where the addresses are kept; `nil` keeps them in memory only.
    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        let stored = defaults?.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        urls = stored.compactMapValues(URL.init(string:))
    }

    /// Looks up the channels in `channelIds` that have no picture yet, a few at a time. The work
    /// belongs to the store: cancelling the caller does not drop lookups another caller counts on.
    public func resolve(_ channelIds: [String], api: any InnerTubeAPIProtocol) async {
        let missing = channelIds.filter { urls[$0] == nil && !requested.contains($0) }
        requested.formUnion(missing)
        queue += missing
        if worker == nil, !queue.isEmpty {
            worker = Task { await self.drainQueue(api: api) }
        }
        await worker?.value
    }

    private func drainQueue(api: any InnerTubeAPIProtocol) async {
        while !queue.isEmpty {
            let batch = queue.prefix(Self.concurrentLookups)
            queue.removeFirst(batch.count)
            await withTaskGroup(of: (String, Result<URL?, any Error>).self) { group in
                for id in batch {
                    group.addTask {
                        do {
                            return (id, .success(try await api.fetchChannelThumbnailURL(channelId: id)))
                        } catch {
                            return (id, .failure(error))
                        }
                    }
                }
                for await (id, result) in group {
                    switch result {
                    case .success(let url): urls[id] = url
                    case .failure: requested.remove(id)  // Ask again next time.
                    }
                }
            }
            defaults?.set(urls.mapValues(\.absoluteString), forKey: Self.defaultsKey)
        }
        worker = nil
    }
}
