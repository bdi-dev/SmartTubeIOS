import Foundation

/// Where a setting may travel.
public enum SettingsSyncClass: String, Sendable, CaseIterable {
    /// Synced to iCloud and the NAS.
    case synced
    /// iCloud only: needed before the NAS can be reached, or personal to the Apple ID.
    case iCloudOnly
    /// Device-local; never leaves the device.
    case deviceLocal
    /// Metadata (the settings version); never synced.
    case metadata
}

/// A place a settings blob is stored.
public enum SettingsSyncDestination: Sendable {
    case iCloud
    case nas
}

/// The catalogue that classifies every `AppSettings` key. `SettingsSyncPolicyTests` fails when a
/// stored property of `AppSettings` has no entry here, so the table cannot rot.
public enum SettingsSyncPolicy {
    /// Keys synced to iCloud and the NAS (`downloadQuality` is added by the downloads plan, D1).
    public static let syncedKeys: Set<String> = [
        "preferredQuality", "playbackSpeed", "autoplayEnabled", "subtitlesLanguage",
        "backgroundPlaybackEnabled", "landscapeAlwaysPlay", "pipEnabled", "miniPlayerEnabled",
        "seekBackSeconds", "seekForwardSeconds", "controlsHideTimeout", "videoGravityMode",
        "loopEnabled", "shuffleEnabled", "queueShuffleEnabled", "defaultSection",
        "compactThumbnails", "highResThumbnails", "hideWatchedVideos", "hideWatchedThreshold",
        "hideShorts", "hideLiveShorts", "hideVideoPremieres", "themeName", "accentColor",
        "enabledSections", "historyState", "sponsorBlockEnabled", "sponsorBlockActions",
        "sponsorBlockMinSegmentDuration", "sponsorBlockExcludedChannels", "blockedChannels",
        "preferredAudioLanguage", "preferredCaptionLanguage", "deArrowEnabled", "audioOnlyMode",
        "preferH264", "autoDownloadWatchLater", "autoDownloadOnlyOnWiFi", "downloadsEnabled",
        "allowCellularDownloads", "ytDlpMode", "useTOSPlayerOnIOS", "downloadQuality",
    ]

    /// Keys synced to iCloud only (the NAS URL cannot be stored on the NAS it points to).
    public static let iCloudOnlyKeys: Set<String> = ["ytDlpServerURL", "poTokenServiceURL"]

    /// Keys that never leave the device.
    public static let deviceLocalKeys: Set<String> = [
        "settingsPINHash", "disableLiquidGlass", "disableAnalytics", "perDeviceRecommendationsEnabled",
        "gridColumnsPortrait", "gridColumnsLandscape", "iCloudSyncEnabled", "notifyNewUploads",
        "useTOSPlayerOnMac", "useMPVPlayerOnTV", "useSidebarHome", "rssChipMigrated",
    ]

    /// Metadata keys, never synced.
    public static let metadataKeys: Set<String> = ["settingsVersion"]

    /// Every key the policy knows.
    public static var allKnownKeys: Set<String> {
        syncedKeys.union(iCloudOnlyKeys).union(deviceLocalKeys).union(metadataKeys)
    }

    /// Keys that carry stamps and entries (synced or iCloud only).
    public static var trackedKeys: Set<String> { syncedKeys.union(iCloudOnlyKeys) }

    /// Keys dropped from an upload, in this order, when the blob is over the size cap.
    public static let droppableOnOverflow: [String] = ["sponsorBlockExcludedChannels", "blockedChannels"]

    /// The class of a key, or `nil` for a key this app version does not know.
    public static func classification(of key: String) -> SettingsSyncClass? {
        if syncedKeys.contains(key) { return .synced }
        if iCloudOnlyKeys.contains(key) { return .iCloudOnly }
        if deviceLocalKeys.contains(key) { return .deviceLocal }
        if metadataKeys.contains(key) { return .metadata }
        return nil
    }

    /// Whether an entry for `key` may be written to, or accepted from, `destination`.
    /// Unknown keys (a newer app version) pass through so they round-trip; known local keys never do.
    public static func allows(_ key: String, in destination: SettingsSyncDestination) -> Bool {
        switch (classification(of: key), destination) {
        case (.synced, _), (nil, _), (.iCloudOnly, .iCloud): return true
        case (.iCloudOnly, .nas), (.deviceLocal, _), (.metadata, _): return false
        }
    }

    /// `blob` reduced to what `destination` may carry.
    public static func projection(of blob: SettingsBlob, for destination: SettingsSyncDestination) -> SettingsBlob {
        var result = blob
        result.entries = blob.entries.filter { allows($0.key, in: destination) }
        return result
    }
}
