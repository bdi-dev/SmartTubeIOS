#if DEBUG && os(iOS)
import Foundation
import OurTubeIOSCore
import os

private let smokeFixtureLog = Logger(subsystem: appSubsystem, category: "SmokeFixture")

/// Deterministic inputs for the UI smoke tests. This is not a process-wide network firewall.
public enum SmokeFixture {
    public static let isEnabled = UITestLaunchConfiguration.smokeFixtureEnabled
    public static let videoID = "smoke-local-video"
    public static let title = "Smoke fixture video"
    public static let api = SmokeFixtureAPI()
    public static var mediaURL: URL {
        DownloadStore.defaultDirectory.appendingPathComponent("SmokeFixture/smoke.wav")
    }

    @MainActor
    public static func makeDownloadStore() -> DownloadStore {
        let directory = DownloadStore.defaultDirectory.appendingPathComponent("SmokeFixture", isDirectory: true)
        let store = DownloadStore(directory: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = mediaURL
            try waveData().write(to: file, options: .atomic)
            store.upsert(
                DownloadedVideo(
                    videoId: videoID, title: title, channelTitle: "Fixture channel", thumbnailURL: nil,
                    duration: 60, fileName: file.lastPathComponent, downloadedAt: Date(timeIntervalSince1970: 0),
                    status: .complete))
        } catch {
            smokeFixtureLog.error("Could not create fixture media: \(error.localizedDescription)")
        }
        return store
    }

    @MainActor
    public static func makeDownloadService(api: InnerTubeAPI, store: DownloadStore) -> VideoDownloadService {
        VideoDownloadService(
            api: api, store: store, fetcher: SmokeFixtureFetcher(),
            transfer: SmokeFixtureTransfer(store: store), liveActivitiesEnabled: false, autoRecover: false)
    }

    private static func waveData() -> Data {
        let sampleCount: UInt32 = 8_000 * 60
        var data = Data("RIFF".utf8)
        func append(_ value: UInt32) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        func appendShort(_ value: UInt16) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        append(36 + sampleCount * 2)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        appendShort(1)
        appendShort(1)
        append(8_000)
        append(16_000)
        appendShort(2)
        appendShort(16)
        data.append(contentsOf: "data".utf8)
        append(sampleCount * 2)
        data.append(Data(repeating: 0, count: Int(sampleCount * 2)))
        return data
    }
}

public actor SmokeFixtureAPI: InnerTubeAPIProtocol {
    private var empty: VideoGroup { VideoGroup(title: "", videos: []) }

    public func setAuthToken(_ token: String?) {}
    public func setSAPISID(_ value: String?) {}
    public func fetchHome(continuationToken: String?) -> VideoGroup { empty }
    public func fetchHomeRows(continuationToken: String?) -> [VideoGroup] { [] }
    public func fetchSubscriptions(continuationToken: String?) -> VideoGroup { empty }
    public func fetchHistory(continuationToken: String?) -> VideoGroup { empty }
    public func fetchShorts() -> VideoGroup { empty }
    public func fetchShortsMore(continuationToken: String) -> VideoGroup { empty }
    public func fetchMusic() -> VideoGroup { empty }
    public func fetchGaming() -> VideoGroup { empty }
    public func fetchNews() -> VideoGroup { empty }
    public func fetchLive() -> VideoGroup { empty }
    public func fetchSports() -> VideoGroup { empty }
    public func fetchUserPlaylists() -> [PlaylistInfo] { [] }
    public func fetchSubscribedChannels() -> [Channel] { [] }
    public func fetchChannelThumbnailURL(channelId: String) -> URL? { nil }
    public func fetchChannel(channelId: String) -> (channel: Channel, videos: VideoGroup) {
        (Channel(id: channelId, title: "Fixture channel"), empty)
    }
    public func fetchChannelVideos(channelId: String, continuationToken: String?) -> VideoGroup { empty }
    public func search(query: String, continuationToken: String?, filter: SearchFilter) -> VideoGroup {
        guard query == "fixture", continuationToken == nil else { return empty }
        return VideoGroup(
            title: "Search",
            videos: [Video(id: SmokeFixture.videoID, title: SmokeFixture.title, channelTitle: "Fixture channel")])
    }
    public func fetchSearchSuggestions(query: String) -> [String] { [] }
    public func fetchPlaylistVideos(playlistId: String, continuationToken: String?) -> VideoGroup { empty }
    public func addToWatchLater(videoId: String) -> String? { nil }
    public func removeFromWatchLater(setVideoId: String) {}
    public func addToPlaylist(playlistId: String, videoId: String) {}
    public func removeFromPlaylist(playlistId: String, setVideoId: String) {}
    public func sendFeedback(token: String) {}
    public func sendFeedbackForVideo(videoId: String, iconType: String) {}
}

public struct SmokeFixtureTransfer: BackgroundTransferring {
    public let staging: DownloadStaging
    public var events: AsyncStream<BackgroundTransferEvent> {
        AsyncStream { $0.finish() }
    }
    @MainActor public init(store: DownloadStore) { staging = store.staging }
    public func start(_ id: DownloadTransferID, url: URL, userAgent: String, headers: [String: String]) {}
    // Protocol witnesses are async in the real transfer implementation.
    // swiftlint:disable:next async_without_await
    public func liveTransfers() async -> Set<DownloadTransferID> { [] }
    // swiftlint:disable:next async_without_await
    public func cancel(videoId: String) async {}
    // swiftlint:disable:next async_without_await
    public func pause(videoId: String) async {}
    // swiftlint:disable:next async_without_await
    public func resume(videoId: String) async {}
    public func backgroundEventsDidFinish() {}
}

public struct SmokeFixtureFetcher: DownloadFetching {
    public init() {}
    // Protocol witnesses are async in the real download fetcher.
    // swiftlint:disable:next async_without_await
    public func resolve(video: Video) async throws -> DownloadPlan {
        throw URLError(.notConnectedToInternet)
    }
    // swiftlint:disable:next async_without_await
    public func assemble(videoId: String, stagedParts: [DownloadPart: URL]) async throws -> URL {
        throw URLError(.notConnectedToInternet)
    }
}
#endif
