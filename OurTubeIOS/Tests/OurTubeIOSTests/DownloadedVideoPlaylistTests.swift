import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadedVideo playlist fields")
struct DownloadedVideoPlaylistTests {
    /// A manifest entry as builds before playlists were recorded wrote it: no playlist keys at all.
    private static let oldEntryJSON = """
        {
          "videoId": "abcDEF12345",
          "title": "Old",
          "channelTitle": "Channel",
          "duration": 61,
          "fileName": "abcDEF12345.mp4",
          "downloadedAt": 700000000,
          "status": "complete",
          "progress": 1,
          "isAudioOnly": false,
          "isPaused": false,
          "forceServer": false
        }
        """

    @Test("An entry saved before playlists existed decodes with no playlist")
    func oldFormatDecodes() throws {
        let entry = try JSONDecoder().decode(DownloadedVideo.self, from: Data(Self.oldEntryJSON.utf8))
        #expect(entry.videoId == "abcDEF12345")
        #expect(entry.status == .complete)
        #expect(entry.playlistId == nil)
        #expect(entry.playlistTitle == nil)
        #expect(entry.playlist == nil)
    }

    @Test("An old manifest array still decodes alongside a new entry")
    func oldManifestSurvivesAnUpgrade() throws {
        let newEntry = DownloadedVideo(
            videoId: "NEWvideo001", title: "New", channelTitle: "C", thumbnailURL: nil, duration: 5,
            fileName: "NEWvideo001.mp4", downloadedAt: Date(timeIntervalSince1970: 1), status: .complete,
            playlistId: "PLlist00001", playlistTitle: "Mixes")
        let manifest = try JSONEncoder().encode([newEntry])
        let oldArray = "[\(Self.oldEntryJSON)]"
        let fromOld = try JSONDecoder().decode([DownloadedVideo].self, from: Data(oldArray.utf8))
        let fromNew = try JSONDecoder().decode([DownloadedVideo].self, from: manifest)
        #expect(fromOld.map(\.videoId) == ["abcDEF12345"])
        #expect(fromNew.first?.playlist == PlaylistRef(id: "PLlist00001", title: "Mixes"))
    }

    @Test("The playlist survives a round trip and is written only when set")
    func roundTrip() throws {
        let entry = DownloadedVideo(
            videoId: "RTvideo00001", title: "T", channelTitle: "C", thumbnailURL: nil, duration: 1,
            fileName: "RTvideo00001.mp4", downloadedAt: Date(timeIntervalSince1970: 2),
            playlistId: "PLround0001", playlistTitle: "Round")
        let decoded = try JSONDecoder().decode(DownloadedVideo.self, from: JSONEncoder().encode(entry))
        #expect(decoded.playlist == PlaylistRef(id: "PLround0001", title: "Round"))

        let plain = DownloadedVideo(
            videoId: "PLAINvideo1", title: "P", channelTitle: "C", thumbnailURL: nil, duration: 1,
            fileName: "PLAINvideo1.mp4", downloadedAt: Date(timeIntervalSince1970: 3))
        let data = try JSONEncoder().encode(plain)
        let json = String(bytes: data, encoding: .utf8) ?? ""
        #expect(!json.contains("playlistId"))
    }

    @Test("An empty playlist id counts as no playlist")
    func emptyIdIsNoPlaylist() {
        let entry = DownloadedVideo(
            videoId: "EMPTYid0001", title: "E", channelTitle: "C", thumbnailURL: nil, duration: 1,
            fileName: "EMPTYid0001.mp4", downloadedAt: Date(), playlistId: "", playlistTitle: "Ignored")
        #expect(entry.playlist == nil)
    }
}
