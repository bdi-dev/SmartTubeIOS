import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

@Suite("SettingsSnapshot and SettingsChangeTracker")
struct SettingsSnapshotTests {
    private func tracker(
        _ stamping: InMemoryStamping = InMemoryStamping(), clock: SyncTestClock = SyncTestClock()
    ) -> SettingsChangeTracker {
        SettingsChangeTracker(stamping: stamping, now: { clock.now })
    }

    @Test("A fresh install produces an empty blob")
    func freshInstall() {
        let blob = tracker().blob(for: AppSettings(), destination: .iCloud)
        #expect(blob.isEmpty)
    }

    @Test("Changing one field stamps exactly that key")
    func oneField() {
        let stamping = InMemoryStamping()
        let clock = SyncTestClock()
        let old = AppSettings()
        var new = old
        new.playbackSpeed = 1.5
        let changed = tracker(stamping, clock: clock).record(old: old, new: new)
        #expect(changed == ["playbackSpeed"])
        #expect(stamping.readStamps() == ["playbackSpeed": SettingsChangeTracker.milliseconds(clock.now)])
    }

    @Test("Changing a dictionary value stamps its key")
    func dictionary() {
        let stamping = InMemoryStamping()
        let old = AppSettings()
        var new = old
        new.blockedChannels = ["UC1": "One"]
        #expect(tracker(stamping).record(old: old, new: new) == ["blockedChannels"])
        var more = new
        more.blockedChannels["UC2"] = "Two"
        #expect(tracker(stamping).record(old: new, new: more) == ["blockedChannels"])
    }

    @Test("A no-op assignment stamps nothing")
    func noOp() {
        let stamping = InMemoryStamping()
        let old = AppSettings()
        var new = old
        new.playbackSpeed = old.playbackSpeed
        #expect(tracker(stamping).record(old: old, new: new).isEmpty)
        #expect(stamping.readStamps().isEmpty)
    }

    @Test("Device-local keys are not stamped")
    func localNotStamped() {
        let stamping = InMemoryStamping()
        let old = AppSettings()
        var new = old
        new.gridColumnsPortrait = 3
        new.settingsPINHash = "abc"
        new.disableAnalytics = true
        #expect(tracker(stamping).record(old: old, new: new).isEmpty)
    }

    @Test("Clearing an optional setting is a change (nil becomes null)")
    func optionalCleared() throws {
        var old = AppSettings()
        old.subtitlesLanguage = "es"
        var new = old
        new.subtitlesLanguage = nil
        let stamping = InMemoryStamping()
        #expect(tracker(stamping).record(old: old, new: new) == ["subtitlesLanguage"])
        let blob = tracker(stamping).blob(for: new, destination: .nas)
        #expect(blob.entries["subtitlesLanguage"]?.value == .null)
    }

    @Test("A stamp never goes backwards when the clock does")
    func monotonic() {
        let stamping = InMemoryStamping(["playbackSpeed": 5_000_000_000_000])
        let old = AppSettings()
        var new = old
        new.playbackSpeed = 2
        tracker(stamping).record(old: old, new: new)
        #expect(stamping.readStamps()["playbackSpeed"] == 5_000_000_000_001)
    }

    @Test("Only stamped keys appear in the blob, with the stored stamp")
    func blobFromStamps() {
        let stamping = InMemoryStamping(["themeName": 42])
        var settings = AppSettings()
        settings.themeName = .dark
        settings.playbackSpeed = 2  // changed but never stamped: not in the blob
        let blob = tracker(stamping).blob(for: settings, destination: .iCloud, device: "dev1")
        #expect(blob.entries == ["themeName": SettingsEntry(value: .string("Dark"), stamp: 42, device: "dev1")])
    }

    @Test("Class I keys are in the iCloud projection and not in the NAS one")
    func iCloudOnly() {
        let stamping = InMemoryStamping(["ytDlpServerURL": 1, "themeName": 2])
        var settings = AppSettings()
        settings.ytDlpServerURL = URL(string: "https://nas.example.com")
        let icloud = tracker(stamping).blob(for: settings, destination: .iCloud)
        let nas = tracker(stamping).blob(for: settings, destination: .nas)
        #expect(Set(icloud.entries.keys) == ["ytDlpServerURL", "themeName"])
        #expect(Set(nas.entries.keys) == ["themeName"])
        #expect(icloud.entries["ytDlpServerURL"]?.value == .string("https://nas.example.com"))
    }

    @Test("Secrets never appear in a blob, even when stamped")
    func secretsAbsent() throws {
        var settings = AppSettings()
        settings.settingsPINHash = "deadbeefcafebabe-secret-hash"
        let everything = Dictionary(uniqueKeysWithValues: AppSettings().allStoredKeys.map { ($0, Int64(1)) })
        for destination in [SettingsSyncDestination.iCloud, .nas] {
            let blob = SettingsSnapshot.blob(settings: settings, stamps: everything, for: destination)
            let text = String(bytes: try SettingsBlobCodec.encode(blob), encoding: .utf8) ?? ""
            #expect(blob.entries["settingsPINHash"] == nil)
            #expect(!text.contains("deadbeef"))
            for key in SettingsSyncPolicy.deviceLocalKeys.union(SettingsSyncPolicy.metadataKeys) {
                #expect(blob.entries[key] == nil, "\(key) leaked")
            }
        }
    }

    @Test("Equal sponsorBlockActions built in different orders give equal values")
    func normalisedPairs() {
        var first = AppSettings()
        var second = AppSettings()
        first.sponsorBlockActions = [:]
        second.sponsorBlockActions = [:]
        for category in SponsorSegment.Category.allCases { first.sponsorBlockActions[category] = .skip }
        for category in SponsorSegment.Category.allCases.reversed() { second.sponsorBlockActions[category] = .skip }
        #expect(SettingsSnapshot.values(of: first)["sponsorBlockActions"] == SettingsSnapshot.values(of: second)["sponsorBlockActions"])
    }

    // MARK: Apply

    private func entry(_ value: JSONValue, _ stamp: Int64 = 100) -> SettingsEntry {
        SettingsEntry(value: value, stamp: stamp)
    }

    @Test("Apply overlays only the winning keys")
    func applyOverlays() {
        var settings = AppSettings()
        settings.themeName = .light
        let result = SettingsSnapshot.apply(
            entries: ["playbackSpeed": entry(.number(1.75)), "hideShorts": entry(.bool(true))], to: settings)
        #expect(result.settings.playbackSpeed == 1.75)
        #expect(result.settings.hideShorts)
        #expect(result.settings.themeName == .light)
        #expect(result.appliedKeys == ["hideShorts", "playbackSpeed"])
    }

    @Test("A wrong-typed remote value is rejected without resetting that or any other key")
    func badValueRejected() {
        var settings = AppSettings()
        settings.playbackSpeed = 1.5
        settings.themeName = .dark
        let result = SettingsSnapshot.apply(
            entries: [
                "playbackSpeed": entry(.string("fast")),
                "themeName": entry(.string("Neon")),  // unknown enum case from a newer version
                "hideShorts": entry(.bool(true)),
            ], to: settings)
        #expect(result.rejectedKeys == ["playbackSpeed", "themeName"])
        #expect(result.appliedKeys == ["hideShorts"])
        #expect(result.settings.playbackSpeed == 1.5)
        #expect(result.settings.themeName == .dark)
    }

    @Test("Device-local, metadata and unknown keys in a remote blob are ignored")
    func localIgnored() {
        var settings = AppSettings()
        settings.settingsPINHash = "mine"
        let result = SettingsSnapshot.apply(
            entries: [
                "settingsPINHash": entry(.string("theirs")), "gridColumnsPortrait": entry(.number(3)),
                "settingsVersion": entry(.number(99)), "futureKey": entry(.bool(true)),
            ], to: settings)
        #expect(result.appliedKeys.isEmpty)
        #expect(result.ignoredKeys == ["futureKey", "gridColumnsPortrait", "settingsPINHash", "settingsVersion"])
        #expect(result.settings.settingsPINHash == "mine")
    }

    @Test("A null entry clears an optional setting")
    func nullClears() {
        var settings = AppSettings()
        settings.subtitlesLanguage = "fr"
        let result = SettingsSnapshot.apply(entries: ["subtitlesLanguage": entry(.null)], to: settings)
        #expect(result.settings.subtitlesLanguage == nil)
        #expect(result.appliedKeys == ["subtitlesLanguage"])
    }

    @Test("Enum-keyed dictionaries and URLs round trip through apply")
    func complexValues() throws {
        var source = AppSettings()
        source.sponsorBlockActions = [.sponsor: .skip, .intro: .showToast]
        source.blockedChannels = ["UC1": "One"]
        source.ytDlpServerURL = URL(string: "https://nas.example.com:8443")
        let values = SettingsSnapshot.values(of: source)
        let entries = values.mapValues { SettingsEntry(value: $0, stamp: 1) }
        let result = SettingsSnapshot.apply(entries: entries, to: AppSettings())
        #expect(result.rejectedKeys.isEmpty)
        #expect(result.settings.sponsorBlockActions == source.sponsorBlockActions)
        #expect(result.settings.blockedChannels == source.blockedChannels)
        #expect(result.settings.ytDlpServerURL == source.ytDlpServerURL)
    }

    @Test("Applying a remote entry stores the remote stamp, not now")
    func remoteStampStored() {
        let stamping = InMemoryStamping(["themeName": 7])
        let clock = SyncTestClock()
        let result = tracker(stamping, clock: clock).applyRemote(
            entries: ["playbackSpeed": entry(.number(2), 123), "hideShorts": entry(.string("bad"), 999)],
            to: AppSettings())
        #expect(result.appliedKeys == ["playbackSpeed"])
        #expect(stamping.readStamps() == ["themeName": 7, "playbackSpeed": 123])
    }
}

extension AppSettings {
    /// Every stored property label (equal to its JSON key).
    fileprivate var allStoredKeys: [String] { Mirror(reflecting: self).children.compactMap(\.label) }
}
