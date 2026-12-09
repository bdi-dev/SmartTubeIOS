import Foundation
import OurTubeIOSCore
import os

private let ytDlpLog = Logger(subsystem: appSubsystem, category: "YtDlpServer")

// MARK: - Client seam

/// State of a job on the companion server (see tools/ytdlp-server/README.md).
public struct YtDlpJobState: Decodable, Sendable, Equatable {
    public let status: String
    public let progress: Double?
    public let error: String?
    public let fileSize: Int64?

    public init(status: String, progress: Double? = nil, error: String? = nil, fileSize: Int64? = nil) {
        self.status = status
        self.progress = progress
        self.error = error
        self.fileSize = fileSize
    }
}

public struct YtDlpHealth: Decodable, Sendable, Equatable {
    public let ok: Bool
    public let ytdlpVersion: String?
    /// Reported by server API version 2 and later. Absent on older servers, so it is optional.
    public let apiVersion: Int?

    public init(ok: Bool, ytdlpVersion: String?, apiVersion: Int? = nil) {
        self.ok = ok
        self.ytdlpVersion = ytdlpVersion
        self.apiVersion = apiVersion
    }
}

/// One finished download on the server, as listed by `GET /v1/library`.
public struct YtDlpLibraryItem: Decodable, Sendable, Equatable, Identifiable {
    public var id: String { videoId }
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let duration: Double?
    public let thumbnailURL: String?
    /// Changed in place when the user keeps or unkeeps the NAS copy.
    public var keep: Bool
    public let downloadedAt: Date
    public let fileSize: Int64?
    /// The playlist the file was downloaded from. Absent on servers that predate playlist grouping.
    public let playlistId: String?
    public let playlistTitle: String?

    /// The playlist, when the item names one with a non-empty id.
    public var playlist: PlaylistRef? {
        guard let playlistId, !playlistId.isEmpty else { return nil }
        return PlaylistRef(id: playlistId, title: playlistTitle ?? "")
    }

    public init(
        videoId: String, title: String, channelTitle: String, duration: Double?, thumbnailURL: String?,
        keep: Bool, downloadedAt: Date, fileSize: Int64?, playlistId: String? = nil, playlistTitle: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.keep = keep
        self.downloadedAt = downloadedAt
        self.fileSize = fileSize
        self.playlistId = playlistId
        self.playlistTitle = playlistTitle
    }

    private enum CodingKeys: String, CodingKey {
        case videoId, title, channelTitle, duration, thumbnailURL, keep, downloadedAt, fileSize
        case playlistId, playlistTitle
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try container.decode(String.self, forKey: .videoId)
        title = try container.decode(String.self, forKey: .title)
        channelTitle = try container.decode(String.self, forKey: .channelTitle)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        thumbnailURL = try container.decodeIfPresent(String.self, forKey: .thumbnailURL)
        keep = try container.decode(Bool.self, forKey: .keep)
        // The server writes `%Y-%m-%dT%H:%M:%SZ`, which ISO8601DateFormatter's default options read.
        let stamp = try container.decode(String.self, forKey: .downloadedAt)
        guard let date = ISO8601DateFormatter().date(from: stamp) else {
            throw DecodingError.dataCorruptedError(
                forKey: .downloadedAt, in: container, debugDescription: "Unreadable date \(stamp)")
        }
        downloadedAt = date
        fileSize = try container.decodeIfPresent(Int64.self, forKey: .fileSize)
        playlistId = try container.decodeIfPresent(String.self, forKey: .playlistId)
        playlistTitle = try container.decodeIfPresent(String.self, forKey: .playlistTitle)
    }
}

/// One page of `GET /v1/library`. `nextCursor` is nil on the last page.
public struct YtDlpLibraryPage: Decodable, Sendable, Equatable {
    public let items: [YtDlpLibraryItem]
    public let nextCursor: String?

    public init(items: [YtDlpLibraryItem], nextCursor: String?) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// The body of `POST /v1/jobs`. Metadata is sent only when present. `keep` is sent only when set,
/// because the server defaults to `true`. Values the server would reject (over-long text, a
/// non-https thumbnail, a negative duration) are dropped or clipped here, so a job never fails
/// with a 400 over its metadata.
public struct YtDlpJobRequest: Sendable, Equatable {
    public let videoId: String
    public let title: String?
    public let channelTitle: String?
    public let duration: Double?
    public let thumbnailURL: String?
    public let keep: Bool?
    /// Height cap in pixels. Only values the server accepts (144 to 4320) are kept; others are dropped.
    public let maxHeight: Int?
    /// The playlist the video is downloaded from. Only a valid id and a title within the server's limit are kept.
    public let playlistId: String?
    public let playlistTitle: String?
    static let maxHeightRange = 144...4320
    static let playlistIdPattern = #"^[A-Za-z0-9_-]{1,64}$"#
    static let playlistTitleMax = 300

    public init(
        videoId: String, title: String? = nil, channelTitle: String? = nil, duration: Double? = nil,
        thumbnailURL: String? = nil, keep: Bool? = nil, maxHeight: Int? = nil,
        playlistId: String? = nil, playlistTitle: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.keep = keep
        self.maxHeight = maxHeight.flatMap { Self.maxHeightRange.contains($0) ? $0 : nil }
        self.playlistId = playlistId.flatMap { Self.validPlaylistId($0) ? $0 : nil }
        self.playlistTitle = playlistTitle.map { String($0.prefix(Self.playlistTitleMax)) }
    }

    /// Builds the request for a video. Empty metadata (such as the placeholder title used when only
    /// streaming) is omitted rather than sent as an empty string.
    public init(video: Video, keep: Bool? = nil, maxHeight: Int? = nil, playlist: PlaylistRef? = nil) {
        self.init(
            videoId: video.id,
            title: Self.clip(video.title, max: 300),
            channelTitle: Self.clip(video.channelTitle, max: 200),
            duration: video.duration.flatMap { $0 >= 0 && $0.isFinite ? $0 : nil },
            thumbnailURL: video.thumbnailURL.flatMap {
                $0.scheme == "https" && $0.absoluteString.count <= 500 ? $0.absoluteString : nil
            },
            keep: keep, maxHeight: maxHeight,
            playlistId: playlist?.id,
            playlistTitle: playlist.flatMap { Self.clip($0.title, max: Self.playlistTitleMax) })
    }

    /// A playlist id the server accepts: 1 to 64 characters of letters, digits, `_` and `-`.
    static func validPlaylistId(_ id: String) -> Bool {
        id.range(of: playlistIdPattern, options: .regularExpression) != nil
    }

    private static func clip(_ text: String, max: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(max))
    }

    /// The JSON object for the request. Absent optionals are left out, not sent as null.
    var jsonObject: [String: Any] {
        var object: [String: Any] = ["videoId": videoId]
        if let title { object["title"] = title }
        if let channelTitle { object["channelTitle"] = channelTitle }
        if let duration { object["duration"] = duration }
        if let thumbnailURL { object["thumbnailURL"] = thumbnailURL }
        if let keep { object["keep"] = keep }
        if let maxHeight { object["maxHeight"] = maxHeight }
        if let playlistId { object["playlistId"] = playlistId }
        if let playlistTitle { object["playlistTitle"] = playlistTitle }
        return object
    }
}

/// The calls the app makes to the companion server. Tests supply a fake.
public protocol YtDlpServerClient: Sendable {
    func createJob(_ request: YtDlpJobRequest) async throws -> YtDlpJobState
    func jobState(videoId: String) async throws -> YtDlpJobState
    func health() async throws -> YtDlpHealth
    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage
    func setKeep(videoId: String, keep: Bool) async throws
    func deleteFromServer(videoId: String) async throws
    /// The caller's identity (`GET /v1/me`). A 404 means the server is too old to have it.
    func me() async throws -> YtDlpMe
    /// The status page (`GET /v1/status`, API version 5). A 404 means the server is too old.
    func status() async throws -> YtDlpServerStatus
}

struct YtDlpServerError: LocalizedError {
    let message: String
    /// The HTTP status, or nil when the server never replied (offline, timeout). Lets callers tell
    /// a 401 from a 404 from a timeout.
    let status: Int?
    /// `true` when the request failed in a way a repeat can fix: no connection yet, a refused
    /// connection, a timeout or a dropped connection. A definite answer (any HTTP status, a bad body)
    /// is never transient.
    let isTransient: Bool

    init(message: String, status: Int? = nil, isTransient: Bool = false) {
        self.message = message
        self.status = status
        self.isTransient = isTransient
    }

    /// The URL errors a repeat of the request can get past.
    static func isTransient(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .cannotConnectToHost, .timedOut, .networkConnectionLost].contains(error.code)
    }

    var errorDescription: String? { message }
}

/// `URLSession`-backed client. The token is sent as a bearer header on every call except `health`.
public struct URLSessionYtDlpServerClient: YtDlpServerClient {
    public let baseURL: URL
    public let token: String
    private let session: URLSession
    private let timeout: TimeInterval

    public init(baseURL: URL, token: String, session: URLSession = Self.defaultSession, timeout: TimeInterval = 30) {
        self.baseURL = baseURL
        // A pasted token often carries a trailing space or newline, which the server rejects.
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
        self.timeout = timeout
    }

    /// Waits for connectivity instead of failing at once, so a VPN that starts on demand (Tailscale)
    /// has time to come up before the first request gives up.
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    /// Failures that mean the request never reached the server, so repeating it is safe. Right after
    /// an on-demand VPN is triggered, the first lookups fail until the tunnel is up.
    private static let notYetReachable: Set<URLError.Code> = [
        .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .cannotConnectToHost,
    ]
    private static let reachRetries = 3
    private static let reachRetryDelay: Duration = .seconds(2)

    private static let defaultNotFound = "The yt-dlp server does not know this video"
    private static let missingFile = "The yt-dlp server does not have this file"

    func request(
        _ path: String, query: [(name: String, value: String)] = [], method: String = "GET",
        authorised: Bool = true
    ) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let prefix = components.path.hasSuffix("/") ? components.path : components.path + "/"
        components.path = prefix + path
        if !query.isEmpty {
            // Encode everything outside the alphanumerics so "+", "/" and "=" in a base64 cursor
            // reach the server intact (a raw "+" would be read back as a space).
            components.percentEncodedQuery = query.map { item in
                "\(item.name)=\(item.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
            }.joined(separator: "&")
        }
        guard let url = components.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if authorised { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return req
    }

    /// Sends the request and returns the body of a 2xx reply. Maps failures to status-carrying errors.
    private func perform(_ req: URLRequest, notFound: String) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            var attempt = 0
            while true {
                do {
                    (data, response) = try await session.data(for: req)
                    break
                } catch let error as URLError
                    where Self.notYetReachable.contains(error.code) && attempt < Self.reachRetries
                {
                    attempt += 1
                    try await Task.sleep(for: Self.reachRetryDelay)
                }
            }
        } catch {
            // Cancellation is not a server failure: callers must be able to tell it apart.
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw YtDlpServerError(
                message: "Could not reach the yt-dlp server: \(error.localizedDescription)",
                isTransient: (error as? URLError).map(YtDlpServerError.isTransient) ?? false)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            return data
        case 401:
            throw YtDlpServerError(message: "The yt-dlp server rejected the token", status: status)
        case 404:
            throw YtDlpServerError(message: notFound, status: status)
        default:
            throw YtDlpServerError(message: "The yt-dlp server returned HTTP \(status)", status: status)
        }
    }

    private func send<T: Decodable>(
        _ req: URLRequest, as: T.Type, notFound: String = defaultNotFound
    ) async throws -> T {
        let data = try await perform(req, notFound: notFound)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw YtDlpServerError(message: "The yt-dlp server sent an unexpected reply", status: nil)
        }
    }

    public func createJob(_ job: YtDlpJobRequest) async throws -> YtDlpJobState {
        var req = try request("v1/jobs", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: job.jsonObject)
        return try await send(req, as: YtDlpJobState.self)
    }

    public func jobState(videoId: String) async throws -> YtDlpJobState {
        try await send(try request("v1/jobs/\(videoId)"), as: YtDlpJobState.self)
    }

    /// The health check uses the short probe timeout: it gates a screen's first load, so an
    /// unreachable server must not hold the spinner for the full request timeout.
    public func health() async throws -> YtDlpHealth {
        var req = try request("v1/health", authorised: false)
        req.timeoutInterval = min(timeout, ConfigurableDownloadFetcher.probeTimeout)
        return try await send(req, as: YtDlpHealth.self)
    }

    public func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        var query: [(name: String, value: String)] = []
        if let cursor { query.append((name: "cursor", value: cursor)) }
        query.append((name: "limit", value: String(limit)))
        return try await send(
            try request("v1/library", query: query), as: YtDlpLibraryPage.self,
            notFound: "The yt-dlp server has no library endpoint (update the server)")
    }

    public func setKeep(videoId: String, keep: Bool) async throws {
        var req = try request("v1/files/\(videoId)/keep", method: "PUT")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["keep": keep])
        _ = try await perform(req, notFound: Self.missingFile)
    }

    public func deleteFromServer(videoId: String) async throws {
        _ = try await perform(try request("v1/files/\(videoId)", method: "DELETE"), notFound: Self.missingFile)
    }

    public func me() async throws -> YtDlpMe {
        try await send(
            try request("v1/me"), as: YtDlpMe.self,
            notFound: "The yt-dlp server has no account endpoint (update the server)")
    }

    public func status() async throws -> YtDlpServerStatus {
        try await send(
            try request("v1/status"), as: YtDlpServerStatus.self,
            notFound: "The yt-dlp server has no status endpoint (update the server)")
    }
}

extension Video {
    /// The video for a NAS library item, so the item can be downloaded to the device.
    public init(libraryItem item: YtDlpLibraryItem) {
        self.init(
            id: item.videoId, title: item.title, channelTitle: item.channelTitle,
            thumbnailURL: item.thumbnailURL.flatMap(URL.init(string:)), duration: item.duration)
    }
}

// MARK: - YtDlpServerFetcher

/// Resolves a download by asking the companion server to fetch the video, waiting until it is
/// ready, and returning a one-part plan that points at the finished file on the server. The bytes
/// then travel through the normal background session; assembly reuses the native fetcher.
public final class YtDlpServerFetcher: DownloadFetching {
    public static let pollInterval: TimeInterval = 2
    /// Give up waiting for the server after this long (a very long video can take a while).
    public static let maxWait: TimeInterval = 30 * 60

    private let client: any YtDlpServerClient
    private let baseURL: URL
    private let token: String
    private let assembler: any DownloadFetching
    private let pollInterval: TimeInterval
    private let maxPolls: Int
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// Sent as `keep` on job creation. nil leaves it out, so the server keeps the file (its default).
    private let keep: Bool?

    public init(
        client: any YtDlpServerClient, baseURL: URL, token: String, assembler: any DownloadFetching,
        keep: Bool? = nil,
        pollInterval: TimeInterval = YtDlpServerFetcher.pollInterval,
        maxWait: TimeInterval = YtDlpServerFetcher.maxWait,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.client = client
        self.baseURL = baseURL
        self.token = token
        self.assembler = assembler
        self.keep = keep
        self.pollInterval = pollInterval
        self.maxPolls = max(1, Int(maxWait / max(pollInterval, 0.001)))
        self.sleep = sleep
    }

    public func resolve(video: Video) async throws -> DownloadPlan {
        try await resolve(video: video, maxHeight: nil, playlist: nil)
    }

    public func resolve(video: Video, audioOnly: Bool, forceServer: Bool, maxHeight: Int?) async throws -> DownloadPlan
    {
        try await resolve(video: video, maxHeight: maxHeight, playlist: nil)
    }

    public func resolve(
        video: Video, audioOnly: Bool, forceServer: Bool, maxHeight: Int?, playlist: PlaylistRef?
    ) async throws -> DownloadPlan {
        try await resolve(video: video, maxHeight: maxHeight, playlist: playlist)
    }

    private func resolve(video: Video, maxHeight: Int?, playlist: PlaylistRef?) async throws -> DownloadPlan {
        let id = video.id
        var state = try await client.createJob(
            YtDlpJobRequest(video: video, keep: keep, maxHeight: maxHeight, playlist: playlist))
        var polls = 0
        while true {
            try Task.checkCancellation()
            switch state.status {
            case "ready":
                return plan(for: id)
            case "failed":
                throw DownloadFetchError(message: state.error ?? "The yt-dlp server could not fetch this video")
            default:
                polls += 1
                if polls > maxPolls {
                    throw DownloadFetchError(message: "The yt-dlp server took too long to prepare this video")
                }
                try await sleep(pollInterval)
                state = try await client.jobState(videoId: id)
            }
        }
    }

    private func plan(for videoId: String) -> DownloadPlan {
        let url = baseURL.appendingPathComponent("v1/files/\(videoId).mp4")
        ytDlpLog.notice("server file ready for \(videoId, privacy: .public)")
        return DownloadPlan(parts: [
            .init(part: .muxed, url: url, userAgent: "OurTube", headers: ["Authorization": "Bearer \(token)"])
        ])
    }

    public func assemble(videoId: String, stagedParts: [DownloadPart: URL]) async throws -> URL {
        try await assembler.assemble(videoId: videoId, stagedParts: stagedParts)
    }

    public func assemble(videoId: String, stagedParts: [DownloadPart: URL], audioOnly: Bool) async throws -> URL {
        try await assembler.assemble(videoId: videoId, stagedParts: stagedParts, audioOnly: audioOnly)
    }
}

// MARK: - Streaming from the server

/// Asks the companion server for a video and returns a stream the player can open directly (the
/// finished file on the server, with the bearer token). Used by "Play from yt-dlp Server" and as
/// the last resort when no plain stream is available. The server fetches and merges the video
/// itself, so this is the route to full quality for videos the app cannot decrypt.
public enum YtDlpServerStream {
    /// Waits for the server to finish the job, which can take a while for long videos.
    public static func resolve(
        videoId: String, config: YtDlpServerConfig,
        client: (any YtDlpServerClient)? = nil,
        pollInterval: TimeInterval = YtDlpServerFetcher.pollInterval,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) async throws -> Video.DirectStream {
        guard let baseURL = config.baseURL, let token = config.token, !token.isEmpty else {
            throw DownloadFetchError(message: "The yt-dlp server is not set up")
        }
        // Streaming is a one-off view, not a download, so the server keeps nothing from it (keep: false).
        let fetcher = YtDlpServerFetcher(
            client: client ?? URLSessionYtDlpServerClient(baseURL: baseURL, token: token),
            baseURL: baseURL, token: token, assembler: UnsupportedAssembler(), keep: false,
            pollInterval: pollInterval, sleep: sleep)
        let plan = try await fetcher.resolve(video: Video(id: videoId, title: "", channelTitle: ""))
        guard let part = plan.parts.first else {
            throw DownloadFetchError(message: "The yt-dlp server returned no file")
        }
        return Video.DirectStream(
            url: part.url, userAgent: part.userAgent, qualityLabel: "yt-dlp", headers: part.headers)
    }

    /// Never assembles: streaming plays the server's finished file as is.
    private struct UnsupportedAssembler: DownloadFetching {
        // Reason: protocol witness must stay async
        // swiftlint:disable:next async_without_await
        func resolve(video: Video) async throws -> DownloadPlan {
            throw DownloadFetchError(message: "Not supported")
        }
        // Reason: protocol witness must stay async
        // swiftlint:disable:next async_without_await
        func assemble(videoId: String, stagedParts: [DownloadPart: URL]) async throws -> URL {
            throw DownloadFetchError(message: "Not supported")
        }
    }
}

/// Stands in for the server fetcher when no server is configured. Every call fails with the
/// "not set up" message. Callers check `isConfigured` first, so this only guards the default closure.
/// The methods are not `async` because they never suspend, which keeps the protocol witnesses simple.
struct UnconfiguredServerFetcher: DownloadFetching {
    private static let message = "The yt-dlp server is not set up (Settings > Downloads)"

    func resolve(video: Video) throws -> DownloadPlan {
        throw DownloadFetchError(message: Self.message)
    }

    func assemble(videoId: String, stagedParts: [DownloadPart: URL]) throws -> URL {
        throw DownloadFetchError(message: Self.message)
    }

    func assemble(videoId: String, stagedParts: [DownloadPart: URL], audioOnly: Bool) throws -> URL {
        throw DownloadFetchError(message: Self.message)
    }
}

// MARK: - ConfigurableDownloadFetcher

/// Chooses, per download, between the app's own extractor and the companion server according to
/// the current settings (`YtDlpMode`). With the default `.off` it behaves exactly like the native
/// fetcher. Read at call time, so changing the setting needs no restart.
public final class ConfigurableDownloadFetcher: DownloadFetching {
    private let native: any DownloadFetching
    private let config: @Sendable () -> YtDlpServerConfig
    private let makeServer: @Sendable (YtDlpServerConfig) -> any DownloadFetching
    private let makeProbe: @Sendable (YtDlpServerConfig) throws -> any YtDlpServerClient

    /// How long the fallback check waits for the server before extracting natively.
    public static let probeTimeout: TimeInterval = 5

    public init(
        native: any DownloadFetching,
        config: @escaping @Sendable () -> YtDlpServerConfig = { YtDlpServerConfig.current() },
        makeServer: (@Sendable (YtDlpServerConfig) -> any DownloadFetching)? = nil,
        makeProbe: (@Sendable (YtDlpServerConfig) throws -> any YtDlpServerClient)? = nil
    ) {
        self.native = native
        self.config = config
        self.makeServer =
            makeServer ?? { (cfg: YtDlpServerConfig) -> any DownloadFetching in
                guard let baseURL = cfg.baseURL, let token = cfg.token else {
                    return UnconfiguredServerFetcher()
                }
                return YtDlpServerFetcher(
                    client: URLSessionYtDlpServerClient(baseURL: baseURL, token: token),
                    baseURL: baseURL, token: token, assembler: native)
            }
        self.makeProbe =
            makeProbe ?? { (cfg: YtDlpServerConfig) throws -> any YtDlpServerClient in
                guard let baseURL = cfg.baseURL, let token = cfg.token else {
                    throw DownloadFetchError(message: "The yt-dlp server is not set up (Settings > Downloads)")
                }
                return URLSessionYtDlpServerClient(
                    baseURL: baseURL, token: token, timeout: ConfigurableDownloadFetcher.probeTimeout)
            }
    }

    /// Asks whether the server already holds a finished file for this video. Uses `jobState`, never
    /// `createJob` (which would start a run). Every failure, including a 404 and a timeout, means
    /// "not there", so the native extractor runs as before. A 401 is logged. Only cancellation escapes.
    private func serverHasReadyFile(videoId: String, _ cfg: YtDlpServerConfig) async throws -> Bool {
        do {
            return try await makeProbe(cfg).jobState(videoId: videoId).status == "ready"
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let serverError = error as? YtDlpServerError, serverError.status == 401 {
                ytDlpLog.notice("yt-dlp server rejected the token during the NAS check; extracting natively")
            } else {
                ytDlpLog.debug("yt-dlp server has no ready file for \(videoId, privacy: .public); extracting natively")
            }
            return false
        }
    }

    public func resolve(video: Video) async throws -> DownloadPlan {
        try await resolve(video: video, audioOnly: false)
    }

    public func resolve(video: Video, audioOnly: Bool, forceServer: Bool) async throws -> DownloadPlan {
        try await resolve(video: video, audioOnly: audioOnly, forceServer: forceServer, maxHeight: nil)
    }

    public func resolve(video: Video, audioOnly: Bool, forceServer: Bool, maxHeight: Int?) async throws -> DownloadPlan
    {
        try await resolve(
            video: video, audioOnly: audioOnly, forceServer: forceServer, maxHeight: maxHeight, playlist: nil)
    }

    public func resolve(
        video: Video, audioOnly: Bool, forceServer: Bool, maxHeight: Int?, playlist: PlaylistRef?
    ) async throws -> DownloadPlan {
        guard forceServer else {
            return try await resolve(video: video, audioOnly: audioOnly, maxHeight: maxHeight, playlist: playlist)
        }
        // The NAS list download: the file is known to be on the server, so skip the mode and the check.
        let cfg = config()
        guard cfg.isConfigured else {
            throw DownloadFetchError(message: "The yt-dlp server is not set up (Settings > Downloads)")
        }
        return try await makeServer(cfg).resolve(
            video: video, audioOnly: audioOnly, forceServer: true, maxHeight: maxHeight, playlist: playlist)
    }

    public func resolve(video: Video, audioOnly: Bool) async throws -> DownloadPlan {
        try await resolve(video: video, audioOnly: audioOnly, maxHeight: nil, playlist: nil)
    }

    private func resolve(
        video: Video, audioOnly: Bool, maxHeight: Int?, playlist: PlaylistRef?
    ) async throws -> DownloadPlan {
        let cfg = config()
        switch cfg.mode {
        case .off:
            return try await native.resolve(video: video, audioOnly: audioOnly)
        case .always:
            guard cfg.isConfigured else {
                throw DownloadFetchError(message: "The yt-dlp server is not set up (Settings > Downloads)")
            }
            return try await makeServer(cfg).resolve(
                video: video, audioOnly: audioOnly, forceServer: true, maxHeight: maxHeight, playlist: playlist)
        case .fallback:
            // Server first when it is set up. Audio-only is skipped: the server returns a full MP4.
            if cfg.isConfigured, !audioOnly, try await serverHasReadyFile(videoId: video.id, cfg) {
                return try await makeServer(cfg).resolve(
                    video: video, audioOnly: audioOnly, forceServer: true, maxHeight: maxHeight, playlist: playlist)
            }
            do {
                return try await native.resolve(video: video, audioOnly: audioOnly)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard cfg.isConfigured else { throw error }
                ytDlpLog.notice(
                    "native extractor failed, trying the yt-dlp server: \(error.localizedDescription, privacy: .public)"
                )
                return try await makeServer(cfg).resolve(
                    video: video, audioOnly: audioOnly, forceServer: true, maxHeight: maxHeight, playlist: playlist)
            }
        }
    }

    // Both routes finish with the same passthrough remux, so assembly is always native.
    public func assemble(videoId: String, stagedParts: [DownloadPart: URL]) async throws -> URL {
        try await native.assemble(videoId: videoId, stagedParts: stagedParts)
    }

    public func assemble(videoId: String, stagedParts: [DownloadPart: URL], audioOnly: Bool) async throws -> URL {
        try await native.assemble(videoId: videoId, stagedParts: stagedParts, audioOnly: audioOnly)
    }
}
