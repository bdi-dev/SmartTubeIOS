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

    // MARK: Applier without stamps (built-in default predicate)

    @Test func modeAppliedOnlyWhenOff() {
        var off = AppSettings()
        #expect(NASDefaultsApplier.apply(NASSetupDefaults(ytDlpMode: .always), to: &off) == ["ytDlpMode"])
        #expect(off.ytDlpMode == .always)

        var fallback = AppSettings()
        fallback.ytDlpMode = .fallback
        #expect(NASDefaultsApplier.apply(NASSetupDefaults(ytDlpMode: .always), to: &fallback).isEmpty)
        #expect(fallback.ytDlpMode == .fallback)
    }

    @Test func customisedKeysAreSkippedAndAppliedKeysReported() {
        var settings = AppSettings()
        settings.allowCellularDownloads = false  // differs from the built-in default (true)
        let defaults = NASSetupDefaults(
            allowCellularDownloads: true, autoDownloadWatchLater: true, autoDownloadOnlyOnWiFi: false)
        let applied = NASDefaultsApplier.apply(defaults, to: &settings)
        #expect(applied == ["autoDownloadWatchLater", "autoDownloadOnlyOnWiFi"])
        #expect(settings.allowCellularDownloads == false)
        #expect(settings.autoDownloadWatchLater)
        #expect(settings.autoDownloadOnlyOnWiFi == false)
    }

    @Test func emptyDefaultsChangeNothing() {
        var settings = AppSettings()
        #expect(NASDefaultsApplier.apply(NASSetupDefaults(), to: &settings).isEmpty)
        #expect(Self.same(settings, AppSettings()))
    }

    @Test func valueEqualToCurrentIsNotReported() {
        var settings = AppSettings()
        #expect(
            NASDefaultsApplier.apply(NASSetupDefaults(downloadsEnabled: settings.downloadsEnabled), to: &settings)
                .isEmpty)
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

    // MARK: Quality seam (TODO until downloadQuality exists)

    @Test func heightWithoutHookIsIgnored() {
        var settings = AppSettings()
        #expect(NASDefaultsApplier.apply(NASSetupDefaults(downloadMaxHeight: 720), to: &settings).isEmpty)
    }

    @Test func nearestHeightMapsToLowerCase() {
        let available = [360, 480, 720, 1080]
        #expect(NASDefaultsApplier.nearestHeight(720, in: available) == 720)
        #expect(NASDefaultsApplier.nearestHeight(900, in: available) == 720)
        #expect(NASDefaultsApplier.nearestHeight(144, in: available) == 360)
        #expect(NASDefaultsApplier.nearestHeight(4320, in: available) == 1080)
        #expect(NASDefaultsApplier.nearestHeight(720, in: []) == nil)
    }

    @Test func qualityHookRunsOnlyWhenKeyAllowed() {
        let hook: NASDefaultsApplier.QualityHook = { _, _ in true }
        var settings = AppSettings()
        let defaults = NASSetupDefaults(downloadMaxHeight: 720)
        #expect(NASDefaultsApplier.apply(defaults, to: &settings, quality: hook) == ["downloadQuality"])
        #expect(NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: [], quality: hook).isEmpty)
        #expect(
            NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: ["downloadQuality"], quality: hook)
                == ["downloadQuality"])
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
