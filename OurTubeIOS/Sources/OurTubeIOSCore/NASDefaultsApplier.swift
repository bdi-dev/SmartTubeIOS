import Foundation

/// Applies the NAS admin's per-profile defaults (`GET /v1/me` -> `defaults`) to the app settings.
///
/// Two ways to decide whether a setting may be touched:
/// - `onlyForKeys` given (settings sync): only keys in that set (tracked keys with no stamp) are applied,
///   so a customised or restored key is never overwritten.
/// - `onlyForKeys` nil (invite "Set up everything", before sync has stamps): a key is applied only when
///   its current value equals the built-in default (`isCustomised` is false).
///
/// Never carries secrets and never touches the server address or token.
public enum NASDefaultsApplier {
    // TODO(#5): plan task D1 (AppSettings.downloadQuality) has not landed; another plan owns AppSettings.swift.
    // Once it lands, pass a hook that sets it from nearestHeight(_:in:).
    /// Hook for `downloadMaxHeight` -> the download quality setting. Returns true when it changed the
    /// settings. Until the download-quality setting exists the height is ignored.
    public typealias QualityHook = @Sendable (_ maxHeight: Int, _ settings: inout AppSettings) -> Bool

    /// Settings keys this applier can set, as named in the sync policy.
    public static let keys: [String] = [
        "ytDlpMode", "downloadsEnabled", "allowCellularDownloads", "autoDownloadWatchLater",
        "autoDownloadOnlyOnWiFi", "downloadQuality",
    ]

    /// The largest height in `available` that is at most `height`; the smallest one when `height` is
    /// below all of them; nil when `available` is empty. (Seam for the D1 quality mapping.)
    public static func nearestHeight(_ height: Int, in available: [Int]) -> Int? {
        let sorted = available.sorted()
        guard let smallest = sorted.first else { return nil }
        return sorted.last(where: { $0 <= height }) ?? smallest
    }

    /// True when `key` no longer holds its built-in default value. The one place the settings-sync plan
    /// (S9) replaces with "has a stamp".
    public static func isCustomised(_ key: String, in settings: AppSettings) -> Bool {
        let base = AppSettings()
        switch key {
        case "ytDlpMode": return settings.ytDlpMode != base.ytDlpMode
        case "downloadsEnabled": return settings.downloadsEnabled != base.downloadsEnabled
        case "allowCellularDownloads": return settings.allowCellularDownloads != base.allowCellularDownloads
        case "autoDownloadWatchLater": return settings.autoDownloadWatchLater != base.autoDownloadWatchLater
        case "autoDownloadOnlyOnWiFi": return settings.autoDownloadOnlyOnWiFi != base.autoDownloadOnlyOnWiFi
        default: return true
        }
    }

    /// Applies `defaults` to `settings` and returns the names of the keys that changed (in `keys` order).
    @discardableResult
    public static func apply(
        _ defaults: NASSetupDefaults,
        to settings: inout AppSettings,
        onlyForKeys unstampedKeys: Set<String>? = nil,
        quality: QualityHook? = nil
    ) -> [String] {
        let snapshot = settings
        func allowed(_ key: String) -> Bool {
            if let unstampedKeys { return unstampedKeys.contains(key) }
            return !isCustomised(key, in: snapshot)
        }
        var applied: [String] = []

        if let mode = defaults.ytDlpMode, allowed("ytDlpMode"), settings.ytDlpMode != mode {
            settings.ytDlpMode = mode
            applied.append("ytDlpMode")
        }
        if let value = defaults.downloadsEnabled, allowed("downloadsEnabled"), settings.downloadsEnabled != value {
            settings.downloadsEnabled = value
            applied.append("downloadsEnabled")
        }
        if let value = defaults.allowCellularDownloads, allowed("allowCellularDownloads"),
            settings.allowCellularDownloads != value
        {
            settings.allowCellularDownloads = value
            applied.append("allowCellularDownloads")
        }
        if let value = defaults.autoDownloadWatchLater, allowed("autoDownloadWatchLater"),
            settings.autoDownloadWatchLater != value
        {
            settings.autoDownloadWatchLater = value
            applied.append("autoDownloadWatchLater")
        }
        if let value = defaults.autoDownloadOnlyOnWiFi, allowed("autoDownloadOnlyOnWiFi"),
            settings.autoDownloadOnlyOnWiFi != value
        {
            settings.autoDownloadOnlyOnWiFi = value
            applied.append("autoDownloadOnlyOnWiFi")
        }
        // Without a stamp set (invite path) the hook itself checks that the quality is still `.auto`, because
        // `isCustomised` cannot see `downloadQuality` until D1 lands; with a stamp set, the set decides.
        let qualityAllowed = unstampedKeys == nil || allowed("downloadQuality")
        if let height = defaults.downloadMaxHeight, let quality, qualityAllowed, quality(height, &settings) {
            applied.append("downloadQuality")
        }
        return applied
    }
}

/// Adapter the settings-sync coordinator calls after a successful pull. Fetches this profile's defaults
/// (nil when offline, unsupported or none) and applies them to the keys that have no stamp.
public struct NASServerDefaultsApplier: SettingsServerDefaultsApplying {
    public typealias Fetch = @Sendable () async -> NASSetupDefaults?
    public typealias Mutate = @MainActor @Sendable (_ change: (inout AppSettings) -> Void) -> Void

    private let fetch: Fetch
    private let mutate: Mutate
    private let quality: NASDefaultsApplier.QualityHook?

    public init(fetch: @escaping Fetch, mutate: @escaping Mutate, quality: NASDefaultsApplier.QualityHook? = nil) {
        self.fetch = fetch
        self.mutate = mutate
        self.quality = quality
    }

    public func applyServerDefaults(onlyForKeys unstampedKeys: Set<String>) async {
        guard let defaults = await fetch(), !defaults.isEmpty else { return }
        let quality = quality
        await mutate { settings in
            NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: unstampedKeys, quality: quality)
        }
    }
}
