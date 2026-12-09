import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOS
@testable import OurTubeIOSCore

/// Records the job requests it is given and answers "ready" at once.
private final class RecordingClient: YtDlpServerClient, @unchecked Sendable {
    var requests: [YtDlpJobRequest] = []
    // Reason: protocol witness must stay async.
    // swiftlint:disable:next async_without_await
    func createJob(_ request: YtDlpJobRequest) async throws -> YtDlpJobState {
        requests.append(request)
        return YtDlpJobState(status: "ready")
    }
    // swiftlint:disable:next async_without_await
    func jobState(videoId: String) async throws -> YtDlpJobState { YtDlpJobState(status: "ready") }
    // swiftlint:disable:next async_without_await
    func health() async throws -> YtDlpHealth { YtDlpHealth(ok: true, ytdlpVersion: "x") }
    // swiftlint:disable:next async_without_await
    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        YtDlpLibraryPage(items: [], nextCursor: nil)
    }
    // swiftlint:disable:next async_without_await
    func setKeep(videoId: String, keep: Bool) async throws {}
    // swiftlint:disable:next async_without_await
    func deleteFromServer(videoId: String) async throws {}
    // swiftlint:disable:next async_without_await
    func me() async throws -> YtDlpMe { throw YtDlpServerError(message: "not used") }
    // swiftlint:disable:next async_without_await
    func status() async throws -> YtDlpServerStatus { throw YtDlpServerError(message: "not used") }
}

/// Stands in for the native assembler; never reached by these tests.
private struct NoAssembler: DownloadFetching {
    // swiftlint:disable:next async_without_await
    func resolve(video: Video) async throws -> DownloadPlan { throw DownloadFetchError(message: "unused") }
    // swiftlint:disable:next async_without_await
    func assemble(videoId: String, stagedParts: [DownloadPart: URL]) async throws -> URL {
        throw DownloadFetchError(message: "unused")
    }
}

private let serverBase = URL(string: "https://server.example:8787")!

@Suite("Playlist on the server job")
struct YtDlpPlaylistJobTests {
    private static let video = Video(id: "dQw4w9WgXcQ", title: "T", channelTitle: "C", thumbnailURL: nil, duration: 60)

    @Test("the job body carries the playlist id and title when set")
    func bodyCarriesPlaylist() {
        let request = YtDlpJobRequest(video: Self.video, playlist: PlaylistRef(id: "PLabc_1-2", title: "Mixes"))
        #expect(request.jsonObject["playlistId"] as? String == "PLabc_1-2")
        #expect(request.jsonObject["playlistTitle"] as? String == "Mixes")
    }

    @Test("without a playlist the body has neither key")
    func bodyOmitsPlaylistWhenUnset() {
        let object = YtDlpJobRequest(video: Self.video).jsonObject
        #expect(object["playlistId"] == nil)
        #expect(object["playlistTitle"] == nil)
    }

    @Test("an id the server would reject is dropped, not sent")
    func invalidIdIsDropped() {
        #expect(YtDlpJobRequest(videoId: "x", playlistId: "").playlistId == nil)
        #expect(YtDlpJobRequest(videoId: "x", playlistId: "has space").playlistId == nil)
        #expect(YtDlpJobRequest(videoId: "x", playlistId: String(repeating: "p", count: 65)).playlistId == nil)
        #expect(YtDlpJobRequest(videoId: "x", playlistId: String(repeating: "p", count: 64)).playlistId != nil)
    }

    @Test("an over-long playlist title is clipped to the server's limit")
    func titleIsClipped() {
        let request = YtDlpJobRequest(video: Self.video, playlist: PlaylistRef(id: "PLabc", title: String(repeating: "t", count: 400)))
        #expect(request.playlistTitle?.count == 300)
    }

    @Test("the fetcher sends the playlist on the job it creates")
    func fetcherSendsPlaylist() async throws {
        let client = RecordingClient()
        let fetcher = YtDlpServerFetcher(
            client: client, baseURL: serverBase, token: "tok", assembler: NoAssembler(), pollInterval: 1,
            sleep: { _ in })
        _ = try await fetcher.resolve(
            video: Self.video, audioOnly: false, forceServer: true, maxHeight: nil,
            playlist: PlaylistRef(id: "PLfetch001", title: "From the list"))
        let request = try #require(client.requests.first)
        #expect(request.playlistId == "PLfetch001")
        #expect(request.playlistTitle == "From the list")
    }

    @Test("a library item carries its playlist; an item from an older server has none")
    func libraryItemDecodes() throws {
        let json = """
            {"items":[
              {"videoId":"dQw4w9WgXcQ","title":"T","channelTitle":"C","keep":true,
               "downloadedAt":"2026-11-23T10:00:00Z","playlistId":"PLlib00001","playlistTitle":"Mixes"},
              {"videoId":"aaaaaaaaaaa","title":"Old","channelTitle":"C","keep":false,
               "downloadedAt":"2026-11-22T10:00:00Z"}
            ],"nextCursor":null}
            """
        let page = try JSONDecoder().decode(YtDlpLibraryPage.self, from: Data(json.utf8))
        let first = try #require(page.items.first)
        #expect(first.playlist == PlaylistRef(id: "PLlib00001", title: "Mixes"))
        let old = try #require(page.items.last)
        #expect(old.playlistId == nil)
        #expect(old.playlist == nil)
    }
}
