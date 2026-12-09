import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadGroups")
struct DownloadGroupsTests {
    private static let mixes = PlaylistRef(id: "PLmixes", title: "Mixes")
    private static let trips = PlaylistRef(id: "PLtrips", title: "Trips")

    /// A playlist lookup over a fixed table of video id to playlist.
    private static func lookup(_ table: [String: PlaylistRef]) -> (String) -> PlaylistRef? {
        { table[$0] }
    }

    @Test("A playlist's files collapse into one group row at the position of its first file")
    func groupSitsAtItsFirstFile() {
        let rows = DownloadGroups.rows(
            orderedIds: ["a", "b", "c", "d"],
            playlistOf: Self.lookup(["a": Self.mixes, "c": Self.mixes, "d": Self.mixes]))
        #expect(
            rows == [
                .group(PlaylistGroup(playlist: Self.mixes, videoIds: ["a", "c", "d"])),
                .file(videoId: "b"),
            ])
    }

    @Test("Group order follows the order of the ids, so the newest file decides the place")
    func groupOrderFollowsTheIds() {
        // Newest first: the trip's newest file is first, so its group leads.
        let rows = DownloadGroups.rows(
            orderedIds: ["t1", "m1", "t2", "m2"],
            playlistOf: Self.lookup(["t1": Self.trips, "t2": Self.trips, "m1": Self.mixes, "m2": Self.mixes]))
        #expect(
            rows == [
                .group(PlaylistGroup(playlist: Self.trips, videoIds: ["t1", "t2"])),
                .group(PlaylistGroup(playlist: Self.mixes, videoIds: ["m1", "m2"])),
            ])
    }

    @Test("Ungrouped files and groups interleave by the same order")
    func mixedGroupedAndUngrouped() {
        let rows = DownloadGroups.rows(
            orderedIds: ["single1", "m1", "single2", "m2"],
            playlistOf: Self.lookup(["m1": Self.mixes, "m2": Self.mixes]))
        #expect(
            rows == [
                .file(videoId: "single1"),
                .group(PlaylistGroup(playlist: Self.mixes, videoIds: ["m1", "m2"])),
                .file(videoId: "single2"),
            ])
    }

    @Test("A group of one video is still a group row")
    func oneVideoGroup() {
        let rows = DownloadGroups.rows(
            orderedIds: ["only"], playlistOf: Self.lookup(["only": Self.mixes]))
        #expect(rows == [.group(PlaylistGroup(playlist: Self.mixes, videoIds: ["only"]))])
    }

    @Test("An empty playlist id is no playlist: the file stays a single row")
    func emptyPlaylistIdIsUngrouped() {
        let empty = PlaylistRef(id: "", title: "Nothing")
        let rows = DownloadGroups.rows(
            orderedIds: ["a", "b"], playlistOf: Self.lookup(["a": empty, "b": empty]))
        #expect(rows == [.file(videoId: "a"), .file(videoId: "b")])
    }

    @Test("No files in, no rows out; files without a playlist keep their order")
    func emptyAndPlainLists() {
        #expect(DownloadGroups.rows(orderedIds: [], playlistOf: { _ in nil }).isEmpty)
        #expect(
            DownloadGroups.rows(orderedIds: ["b", "a"], playlistOf: { _ in nil })
                == [.file(videoId: "b"), .file(videoId: "a")])
    }

    @Test("Each row has a stable identity: the file's id or the playlist's id")
    func rowIdentity() {
        #expect(DownloadRow.file(videoId: "v").id == "file:v")
        #expect(DownloadRow.group(PlaylistGroup(playlist: Self.mixes, videoIds: ["v"])).id == "playlist:PLmixes")
    }
}
