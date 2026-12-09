import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

@MainActor
@Suite("DownloadsListModel")
struct DownloadsListModelTests {
    private static func defaults() throws -> UserDefaults {
        let name = "DownloadsListModelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("sort, direction and filter survive a relaunch; search text does not")
    func persistence() throws {
        let defaults = try Self.defaults()
        let first = DownloadsListModel(defaults: defaults)
        first.sort = .size
        first.ascending = true
        first.filter = .failed
        first.searchText = "cats"

        let second = DownloadsListModel(defaults: defaults)

        #expect(second.sort == .size)
        #expect(second.ascending)
        #expect(second.filter == .failed)
        #expect(second.searchText.isEmpty)
    }

    @Test("a newly chosen sort key starts in its natural direction")
    func newKeyDirection() throws {
        let model = DownloadsListModel(defaults: try Self.defaults())
        model.sort = .title
        #expect(model.ascending)
        model.sort = .duration
        #expect(!model.ascending)
    }

    @Test("leaving selection mode clears the selection")
    func selectionCleared() throws {
        let model = DownloadsListModel(defaults: try Self.defaults())
        model.isSelecting = true
        model.selection = [.nas("a")]
        model.isSelecting = false
        #expect(model.selection.isEmpty)
    }

    @Test("device and NAS rows come back sorted and filtered")
    func visibleRows() throws {
        let model = DownloadsListModel(defaults: try Self.defaults())
        model.sort = .title
        let store = nasMakeStore([("b", .complete), ("a", .failed)])

        #expect(model.visibleDevice(store.entries, store: store).map(\.videoId) == ["a", "b"])
        model.filter = .failed
        #expect(model.visibleDevice(store.entries, store: store).map(\.videoId) == ["a"])
        #expect(model.visibleNAS([nasItem("n")]).isEmpty)
        model.filter = .kept
        let nas = [nasItem("m"), nasItem("k", keep: true)]
        #expect(model.visibleNAS(nas).map(\.videoId) == ["k"])
    }

    @Test(
        "batch download asks the server for each row in order, with the default quality",
        arguments: DownloadQuality.allCases)
    func batchDownload(quality: DownloadQuality) {
        var ids: [String] = []
        var qualities: [DownloadQuality] = []
        var forced: [Bool] = []
        var playlists: [PlaylistRef?] = []

        NASDeviceDownload.run([nasItem("c"), nasItem("a"), nasItem("b")], quality: quality) {
            ids.append($0.id)
            qualities.append($1)
            forced.append($2)
            playlists.append($3)
        }

        #expect(ids == ["c", "a", "b"])
        #expect(qualities == Array(repeating: quality, count: 3))
        #expect(forced == Array(repeating: true, count: 3))
        #expect(playlists == Array(repeating: nil, count: 3))
    }
}
