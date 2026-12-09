import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOS
@testable import OurTubeIOSCore

// MARK: - SectionChipSettingsTests
//
// RSS feeds moved from the Library tab into Home's chip bar (iPhone and iPad only), and the
// History chip follows the watch-history setting. Covers the default chip, the one-time
// migration of a saved chip list, unknown raw values in that list, and the history-off rule.

@MainActor
@Suite("Home chips: RSS migration, unknown values, history off")
struct SectionChipSettingsTests {
    /// RSS is a chip only on the platforms that offer it (iPhone and iPad).
    private var rssOffered: Bool { BrowseSection.allSections.contains { $0.type == .rss } }

    private func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    /// Settings JSON with only the chip list and migration flag set; other keys take defaults.
    private func settingsJSON(sections: String, migrated: Bool?) -> String {
        let flag = migrated.map { ", \"rssChipMigrated\": \($0)" } ?? ""
        return "{ \"enabledSections\": \(sections)\(flag) }"
    }

    // MARK: - Default chip

    @Test("RSS is a default chip directly after Channels where it is offered")
    func defaultChipOrder() {
        let types = BrowseSection.defaultSections.map(\.type)
        if rssOffered {
            let channelsIndex = types.firstIndex(of: .channels)
            #expect(types.firstIndex(of: .rss) == channelsIndex.map { $0 + 1 })
        } else {
            #expect(!types.contains(.rss))
        }
    }

    @Test("Fresh settings enable RSS and are marked as already migrated")
    func freshSettings() {
        let settings = AppSettings()
        #expect(settings.enabledSections.contains(.rss) == rssOffered)
        #expect(settings.rssChipMigrated)
    }

    // MARK: - One-time migration

    @Test("A saved list from before RSS existed gains RSS once")
    func migrationAppendsRSS() throws {
        let settings = try decode(settingsJSON(sections: "[\"home\", \"subscriptions\", \"history\"]", migrated: nil))
        let expected: [BrowseSection.SectionType] =
            rssOffered ? [.home, .subscriptions, .history, .rss] : [.home, .subscriptions, .history]
        #expect(settings.enabledSections == expected)
        #expect(settings.rssChipMigrated)
    }

    @Test("A migrated list that the user trimmed keeps RSS hidden")
    func migrationDoesNotOverrideUserChoice() throws {
        let settings = try decode(settingsJSON(sections: "[\"home\", \"history\"]", migrated: true))
        #expect(settings.enabledSections == [.home, .history])
    }

    @Test("Migration does not add a second RSS when the saved list already has one")
    func migrationDoesNotDuplicate() throws {
        let settings = try decode(settingsJSON(sections: "[\"home\", \"rss\"]", migrated: nil))
        #expect(settings.enabledSections == [.home, .rss])
    }

    @Test("An empty saved list stays empty, so every default chip (RSS included) still shows")
    func emptyListStaysEmpty() throws {
        let settings = try decode(settingsJSON(sections: "[]", migrated: nil))
        #expect(settings.enabledSections.isEmpty)
    }

    @Test("The migrated flag survives a save and reload, so RSS is not appended again")
    func migrationRunsOnce() throws {
        let first = try decode(settingsJSON(sections: "[\"home\", \"history\"]", migrated: nil))
        var edited = first
        edited.enabledSections.removeAll { $0 == .rss }
        let data = try JSONEncoder().encode(edited)
        let reloaded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(reloaded.rssChipMigrated)
        #expect(!reloaded.enabledSections.contains(.rss))
    }

    // MARK: - Unknown raw values

    @Test("An unknown chip value drops only that chip, keeping the rest of the list and settings")
    func unknownChipDropsOnlyItself() throws {
        let json = """
            {
                "playbackSpeed": 1.5,
                "enabledSections": ["home", "someChipFromANewerBuild", "history", "channels"],
                "rssChipMigrated": true
            }
            """
        let settings = try decode(json)
        #expect(settings.enabledSections == [.home, .history, .channels])
        #expect(settings.playbackSpeed == 1.5)
    }

    @Test("An unknown chip value in an unmigrated list still migrates and keeps known chips")
    func unknownChipWithMigration() throws {
        let settings = try decode(settingsJSON(sections: "[\"gone\", \"home\", \"history\"]", migrated: nil))
        let expected: [BrowseSection.SectionType] =
            rssOffered ? [.home, .history, .rss] : [.home, .history]
        #expect(settings.enabledSections == expected)
    }

    @Test("A raw value is stored and read back as the same chip")
    func rssRawValueRoundTrips() throws {
        #expect(BrowseSection.SectionType(rawValue: "rss") == .rss)
        let data = try JSONEncoder().encode([BrowseSection.SectionType.rss])
        #expect(String(data: data, encoding: .utf8) == "[\"rss\"]")
    }

    // MARK: - History off

    @Test("With watch history off, the History chip is hidden")
    func historyOffHidesChip() {
        var settings = AppSettings()
        settings.hideShorts = false
        settings.historyState = .disabled
        let types = HomeView.visibleSections(for: settings).map(\.type)
        #expect(!types.contains(.history))
        #expect(types.contains(.home))
    }

    @Test("With watch history on, the History chip shows")
    func historyOnShowsChip() {
        var settings = AppSettings()
        settings.hideShorts = false
        settings.historyState = .enabled
        let types = HomeView.visibleSections(for: settings).map(\.type)
        #expect(types.contains(.history))
    }

    @Test("History-off hides History from an explicit chip list too")
    func historyOffWithExplicitList() {
        var settings = AppSettings()
        settings.hideShorts = false
        settings.enabledSections = [.home, .history, .playlists]
        settings.historyState = .disabled
        let types = HomeView.visibleSections(for: settings).map(\.type)
        #expect(types == [.home, .playlists])
    }
}
