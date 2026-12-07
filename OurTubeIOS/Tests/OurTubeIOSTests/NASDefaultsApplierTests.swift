import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("NASSetupDefaults and NASDefaultsApplier")
struct NASDefaultsApplierTests {
    private func decodeMe(_ json: String) throws -> YtDlpMe {
        try JSONDecoder().decode(YtDlpMe.self, from: Data(json.utf8))
    }

    /// `AppSettings` is not Equatable; compare the fields the applier can touch.
    private static func same(_ lhs: AppSettings, _ rhs: AppSettings) -> Bool {
        lhs.ytDlpMode == rhs.ytDlpMode && lhs.downloadsEnabled == rhs.downloadsEnabled
            && lhs.allowCellularDownloads == rhs.allowCellularDownloads
            && lhs.autoDownloadWatchLater == rhs.autoDownloadWatchLater
            && lhs.autoDownloadOnlyOnWiFi == rhs.autoDownloadOnlyOnWiFi
    }

    // MARK: Decoding

    @Test func meWithoutDefaultsDecodesEmpty() throws {
        let me = try decodeMe(#"{"id":"u1","name":"Sam","role":"user"}"#)
        #expect(me.defaults.isEmpty)
        #expect(me.name == "Sam")
    }

    @Test func meWithDefaultsDecodesAllKeys() throws {
        let me = try decodeMe(
            """
            {"id":"u1","name":"Sam","role":"user","capBytes":5,"defaults":{"ytDlpMode":"always",
            "downloadMaxHeight":720,"downloadsEnabled":false,"allowCellularDownloads":false,
            "autoDownloadWatchLater":true,"autoDownloadOnlyOnWiFi":false,"future":1}}
            """)
        #expect(
            me.defaults
                == NASSetupDefaults(
                    ytDlpMode: .always, downloadMaxHeight: 720, downloadsEnabled: false,
                    allowCellularDownloads: false, autoDownloadWatchLater: true, autoDownloadOnlyOnWiFi: false))
    }

    @Test func badValuesAreDroppedNotFatal() throws {
        let me = try decodeMe(
            #"{"id":"u1","name":"Sam","role":"admin","defaults":{"ytDlpMode":"sometimes","downloadMaxHeight":50,"downloadsEnabled":"yes","autoDownloadWatchLater":true}}"#
        )
        #expect(me.defaults == NASSetupDefaults(autoDownloadWatchLater: true))
        let notObject = try decodeMe(#"{"id":"u1","name":"Sam","role":"admin","defaults":[1]}"#)
        #expect(notObject.defaults.isEmpty)
        let nulls = try decodeMe(#"{"id":"u1","name":"Sam","role":"admin","defaults":{"downloadMaxHeight":null}}"#)
        #expect(nulls.defaults.isEmpty)
    }

    @Test func decodeToleranceForTypeAndRangeEdgeCases() throws {
        func defaults(_ body: String) throws -> NASSetupDefaults {
            let prefix = #"{"id":"u1","name":"Sam","role":"user","defaults":"#
            return try decodeMe(prefix + body + "}").defaults
        }
        #expect(try defaults(#"{"downloadMaxHeight":720.5}"#).downloadMaxHeight == nil)
        #expect(try defaults(#"{"downloadMaxHeight":4321}"#).downloadMaxHeight == nil)
        #expect(try defaults(#"{"downloadMaxHeight":4320}"#).downloadMaxHeight == 4320)
        #expect(try defaults(#"{"downloadMaxHeight":144}"#).downloadMaxHeight == 144)
        #expect(try defaults(#"{"downloadsEnabled":1}"#).downloadsEnabled == nil)
        #expect(try defaults(#"{"ytDlpMode":"always"}"#) == NASSetupDefaults(ytDlpMode: .always))
    }

    @Test func legacyInitStaysSourceCompatible() {
        #expect(YtDlpMe(id: "a", name: "b", role: .user).defaults.isEmpty)
    }

    // MARK: Applier

    private static let allKeys = Set(NASDefaultsApplier.keys)

    @Test func appliedKeysAreReportedInOrder() {
        var settings = AppSettings()
        let defaults = NASSetupDefaults(
            allowCellularDownloads: false, autoDownloadWatchLater: true, autoDownloadOnlyOnWiFi: false)
        let applied = NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: Self.allKeys)
        #expect(applied == ["allowCellularDownloads", "autoDownloadWatchLater", "autoDownloadOnlyOnWiFi"])
        #expect(settings.allowCellularDownloads == false)
        #expect(settings.autoDownloadWatchLater)
        #expect(settings.autoDownloadOnlyOnWiFi == false)
    }

    @Test func emptyDefaultsChangeNothing() {
        var settings = AppSettings()
        #expect(NASDefaultsApplier.apply(NASSetupDefaults(), to: &settings, onlyForKeys: Self.allKeys).isEmpty)
        #expect(Self.same(settings, AppSettings()))
    }

    @Test func valueEqualToCurrentIsNotReported() {
        var settings = AppSettings()
        let defaults = NASSetupDefaults(downloadsEnabled: settings.downloadsEnabled)
        #expect(NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: Self.allKeys).isEmpty)
    }

    // MARK: Applier with stamps (sync path)

    @Test func onlyUnstampedKeysAreApplied() {
        var settings = AppSettings()
        let defaults = NASSetupDefaults(ytDlpMode: .always, autoDownloadWatchLater: true)
        // ytDlpMode is stamped (not in the set), so it stays even though it equals the built-in default.
        let applied = NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: ["autoDownloadWatchLater"])
        #expect(applied == ["autoDownloadWatchLater"])
        #expect(settings.ytDlpMode == .off)
    }

    @Test func unstampedKeyIsAppliedEvenIfValueDiffersFromBuiltInDefault() {
        var settings = AppSettings()
        settings.ytDlpMode = .fallback
        let applied = NASDefaultsApplier.apply(
            NASSetupDefaults(ytDlpMode: .always), to: &settings, onlyForKeys: ["ytDlpMode"])
        #expect(applied == ["ytDlpMode"])
        #expect(settings.ytDlpMode == .always)
    }

    @Test func emptyUnstampedSetAppliesNothing() {
        var settings = AppSettings()
        let applied = NASDefaultsApplier.apply(
            NASSetupDefaults(ytDlpMode: .always, downloadsEnabled: false), to: &settings, onlyForKeys: [])
        #expect(applied.isEmpty)
        #expect(Self.same(settings, AppSettings()))
    }

    // MARK: Quality

    @Test func nearestHeightMapsToLowerCase() {
        let available = [360, 480, 720, 1080]
        #expect(NASDefaultsApplier.nearestHeight(720, in: available) == 720)
        #expect(NASDefaultsApplier.nearestHeight(900, in: available) == 720)
        #expect(NASDefaultsApplier.nearestHeight(144, in: available) == 360)
        #expect(NASDefaultsApplier.nearestHeight(4320, in: available) == 1080)
        #expect(NASDefaultsApplier.nearestHeight(720, in: []) == nil)
    }

    @Test func heightBecomesTheQualityOnlyWhenTheKeyIsUnstamped() {
        let defaults = NASSetupDefaults(downloadMaxHeight: 900)
        var settings = AppSettings()
        #expect(NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: []).isEmpty)
        #expect(settings.downloadQuality == .auto)
        #expect(
            NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: ["downloadQuality"]) == ["downloadQuality"])
        #expect(settings.downloadQuality == .p720)
    }

    // MARK: Sync adapter

    @MainActor
    final class Box {
        var settings = AppSettings()
    }

    @MainActor
    @Test func adapterAppliesFetchedDefaultsToUnstampedKeysOnly() async {
        let box = Box()
        let applier = NASServerDefaultsApplier(
            fetch: { NASSetupDefaults(ytDlpMode: .always, autoDownloadWatchLater: true) },
            mutate: { change in change(&box.settings) })
        await applier.applyServerDefaults(onlyForKeys: ["ytDlpMode"])
        #expect(box.settings.ytDlpMode == .always)
        #expect(box.settings.autoDownloadWatchLater == false)
    }

    @MainActor
    @Test func adapterDoesNothingWhenNoDefaults() async {
        let box = Box()
        let applier = NASServerDefaultsApplier(fetch: { nil }, mutate: { change in change(&box.settings) })
        await applier.applyServerDefaults(onlyForKeys: ["ytDlpMode"])
        #expect(Self.same(box.settings, AppSettings()))
    }
}
