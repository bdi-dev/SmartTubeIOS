import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadListQuery")
struct DownloadListQueryTests {
    private static func item(
        _ id: String, title: String = "t", channel: String = "c", added: TimeInterval = 0, size: Int64? = nil,
        duration: Double? = nil, onDevice: Bool = true, onNAS: Bool = false, audio: Bool = false,
        kept: Bool = false, status: DownloadListQuery.Item.Status = .ready
    ) -> DownloadListQuery.Item {
        DownloadListQuery.Item(
            videoId: id, title: title, channelTitle: channel, dateAdded: Date(timeIntervalSince1970: added),
            sizeBytes: size, durationSeconds: duration, isOnDevice: onDevice, isOnNAS: onNAS,
            isAudioOnly: audio, isKeptOnNAS: kept, status: status)
    }

    private static let sortable = [
        item("a", title: "banana", channel: "Zed", added: 2, size: 10, duration: 300),
        item("b", title: "Apple", channel: "mid", added: 3, size: 30, duration: 100),
        item("c", title: "cherry", channel: "Alpha", added: 1, size: 20, duration: 200),
    ]

    @Test(
        "each sort key, both directions",
        arguments: [
            (DownloadListQuery.SortKey.dateAdded, ["c", "a", "b"]),
            (.title, ["b", "a", "c"]),
            (.channel, ["c", "b", "a"]),
            (.size, ["a", "c", "b"]),
            (.duration, ["b", "c", "a"]),
        ])
    func sorting(key: DownloadListQuery.SortKey, ascending: [String]) {
        #expect(DownloadListQuery(sort: key, ascending: true).ids(of: Self.sortable) == ascending)
        #expect(DownloadListQuery(sort: key, ascending: false).ids(of: Self.sortable) == ascending.reversed())
    }

    @Test("the default is newest first, and each key starts in its natural direction")
    func defaults() {
        #expect(DownloadListQuery().ids(of: Self.sortable) == ["b", "a", "c"])
        #expect(DownloadListQuery(sort: .title).ascending)
        #expect(DownloadListQuery(sort: .channel).ascending)
        #expect(!DownloadListQuery(sort: .size).ascending)
        #expect(!DownloadListQuery(sort: .duration).ascending)
    }

    @Test("ties break by video id in both directions", arguments: [true, false])
    func ties(ascending: Bool) {
        let items = [Self.item("z"), Self.item("a"), Self.item("m")]
        for key in DownloadListQuery.SortKey.allCases {
            #expect(DownloadListQuery(sort: key, ascending: ascending).ids(of: items) == ["a", "m", "z"])
        }
    }

    @Test("a missing size or duration sorts last in both directions", arguments: [true, false])
    func missingLast(ascending: Bool) {
        let items = [Self.item("none"), Self.item("some", size: 1, duration: 1)]
        #expect(DownloadListQuery(sort: .size, ascending: ascending).ids(of: items) == ["some", "none"])
        #expect(DownloadListQuery(sort: .duration, ascending: ascending).ids(of: items) == ["some", "none"])
    }

    private static let filterable = [
        item("device"),
        item("both", onNAS: true),
        item("nas", onDevice: false, onNAS: true),
        item("kept", onDevice: false, onNAS: true, kept: true),
        item("audio", audio: true),
        item("failed", status: .failed),
        item("busy", status: .inProgress),
    ]

    @Test(
        "each filter",
        arguments: [
            (DownloadListQuery.Filter.all, ["audio", "both", "busy", "device", "failed", "kept", "nas"]),
            (.onDevice, ["audio", "both", "busy", "device", "failed"]),
            (.nasOnly, ["kept", "nas"]),
            (.audioOnly, ["audio"]),
            (.failed, ["failed"]),
            (.inProgress, ["busy"]),
            (.kept, ["kept"]),
        ])
    func filtering(filter: DownloadListQuery.Filter, expected: [String]) {
        #expect(DownloadListQuery(filter: filter).ids(of: Self.filterable) == expected)
    }

    @Test(
        "search matches title or channel, ignoring case, diacritics and surrounding space",
        arguments: [("cafe", ["a"]), ("  CAFÉ ", ["a"]), ("noel", ["b"]), ("zzz", []), ("", ["a", "b"])])
    func search(term: String, expected: [String]) {
        let items = [Self.item("a", title: "Café tour"), Self.item("b", channel: "Noël")]
        #expect(DownloadListQuery(searchText: term).ids(of: items) == expected)
    }

    @Test("narrowing and the need for the whole NAS library")
    func flags() {
        #expect(!DownloadListQuery().isNarrowing)
        #expect(!DownloadListQuery(searchText: "  ").isNarrowing)
        #expect(!DownloadListQuery().needsWholeNASLibrary)
        #expect(DownloadListQuery(searchText: "x").needsWholeNASLibrary)
        #expect(DownloadListQuery(sort: .title).needsWholeNASLibrary)
        #expect(DownloadListQuery(ascending: true).needsWholeNASLibrary)
        #expect(DownloadListQuery(filter: .kept).needsWholeNASLibrary)
        #expect(!DownloadListQuery(filter: .failed, searchText: "x").needsWholeNASLibrary)
    }
}
