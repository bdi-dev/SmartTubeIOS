import Foundation

/// Applies the NAS admin's per-profile defaults (`GET /v1/me` -> `defaults`) to the app settings.
///
/// A setting may be touched only while it has no change stamp (see `SettingsChangeTracker`): a key the
/// person changed, or one restored by settings sync, is never overwritten. Defaults are not the person's
/// own choice, so the caller must write the result without stamping it.
///
/// Never carries secrets and never touches the server address or token.
public enum NASDefaultsApplier {
    /// Settings keys this applier can set, as named in the sync policy.
    public static let keys: [String] = [
        "ytDlpMode", "downloadsEnabled", "allowCellularDownloads", "autoDownloadWatchLater",
        "autoDownloadOnlyOnWiFi", "downloadQuality",
    ]

    /// The largest height in `available` that is at most `height`; the smallest one when `height` is
    /// below all of them; nil when `available` is empty.
    public static func nearestHeight(_ height: Int, in available: [Int]) -> Int? {
        let sorted = available.sorted()
        guard let smallest = sorted.first else { return nil }
        return sorted.last(where: { $0 <= height }) ?? smallest
    }

    /// The download quality for the server's `downloadMaxHeight`.
    static func quality(forMaxHeight height: Int) -> DownloadQuality? {
        let nearest = nearestHeight(height, in: DownloadQuality.allCases.compactMap(\.maxHeight))
        return nearest.flatMap { cap in DownloadQuality.allCases.first { $0.maxHeight == cap } }
    }

    /// Applies `defaults` to the keys in `unstampedKeys` and returns the names of the keys that changed
    /// (in `keys` order).
    @discardableResult
    public static func apply(
        _ defaults: NASSetupDefaults,
        to settings: inout AppSettings,
        onlyForKeys unstampedKeys: Set<String>
    ) -> [String] {
        var applied: [String] = []
        func set<Value: Equatable>(_ key: String, _ path: WritableKeyPath<AppSettings, Value>, _ value: Value?) {
            guard let value, unstampedKeys.contains(key), settings[keyPath: path] != value else { return }
            settings[keyPath: path] = value
            applied.append(key)
        }
        set("ytDlpMode", \.ytDlpMode, defaults.ytDlpMode)
        set("downloadsEnabled", \.downloadsEnabled, defaults.downloadsEnabled)
        set("allowCellularDownloads", \.allowCellularDownloads, defaults.allowCellularDownloads)
        set("autoDownloadWatchLater", \.autoDownloadWatchLater, defaults.autoDownloadWatchLater)
        set("autoDownloadOnlyOnWiFi", \.autoDownloadOnlyOnWiFi, defaults.autoDownloadOnlyOnWiFi)
        set("downloadQuality", \.downloadQuality, defaults.downloadMaxHeight.flatMap(quality(forMaxHeight:)))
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

    public init(fetch: @escaping Fetch, mutate: @escaping Mutate) {
        self.fetch = fetch
        self.mutate = mutate
    }

    public func applyServerDefaults(onlyForKeys unstampedKeys: Set<String>) async {
        guard let defaults = await fetch(), !defaults.isEmpty else { return }
        await mutate { settings in
            NASDefaultsApplier.apply(defaults, to: &settings, onlyForKeys: unstampedKeys)
        }
    }
}
