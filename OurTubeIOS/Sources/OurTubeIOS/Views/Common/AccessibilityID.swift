/// Accessibility identifiers shared by the views and the UI tests.
///
/// UI tests match these strings exactly, so every value must stay byte-identical to the literal it
/// replaces. Add an id here only when a view uses it; reuse an existing id rather than adding a
/// near-duplicate.
enum AccessibilityID {
    enum Home {
        static let subscriptionsChannelFilter = "home.subscriptionsChannelFilter"
    }

    enum Downloads {
        static let enableToggle = "downloads.enableToggle"
        static let cellularToggle = "downloads.cellularToggle"
        static let storageSummary = "downloads.storageSummary"
        static let lowStorageWarning = "downloads.lowStorageWarning"
        static let checking = "downloads.checking"
        static let settingsButton = "downloads.settingsButton"
        static let settingsDone = "downloads.settingsDone"
        static let qualityPicker = "downloads.qualityPicker"

        static func videoRow(_ videoId: String) -> String { "downloads.videoRow.\(videoId)" }
        static func share(_ videoId: String) -> String { "downloads.share.\(videoId)" }
        static func status(_ videoId: String) -> String { "downloads.status.\(videoId)" }
        static func progress(_ videoId: String) -> String { "downloads.progress.\(videoId)" }
        static func percent(_ videoId: String) -> String { "downloads.percent.\(videoId)" }
        static func retry(_ videoId: String) -> String { "downloads.retry.\(videoId)" }
        static func audioBadge(_ videoId: String) -> String { "downloads.audioBadge.\(videoId)" }
        static func downloadButton(_ videoId: String) -> String { "downloads.button.\(videoId)" }
        static func pause(_ videoId: String) -> String { "downloads.pause.\(videoId)" }
        static func resume(_ videoId: String) -> String { "downloads.resume.\(videoId)" }
        static func locationBadge(_ videoId: String) -> String { "downloads.location.\(videoId)" }
        static func playlistGroup(_ playlistId: String, isNAS: Bool) -> String {
            "downloads.playlist.\(isNAS ? "nas" : "device").\(playlistId)"
        }

        static let nasSection = "downloads.nas.section"
        static let nasMessage = "downloads.nas.message"
        static let nasBatchMessage = "downloads.nas.batchMessage"
        static func nasRow(_ videoId: String) -> String { "downloads.nas.row.\(videoId)" }
        static func nasKeep(_ videoId: String) -> String { "downloads.nas.keep.\(videoId)" }
        static func nasDownload(_ videoId: String) -> String { "downloads.nas.download.\(videoId)" }
        static func nasPin(_ videoId: String) -> String { "downloads.nas.pin.\(videoId)" }
        static func nasDelete(_ videoId: String) -> String { "downloads.nas.delete.\(videoId)" }
        static let nasStatusButton = "downloads.nas.statusButton"

        static let sortMenu = "downloads.sortMenu"
        static let noMatches = "downloads.noMatches"
        static let editButton = "downloads.editButton"
        static let batchHint = "downloads.batch.hint"
        static let batchDownload = "downloads.batch.download"
        static let batchKeep = "downloads.batch.keep"
        static let batchUnkeep = "downloads.batch.unkeep"
        static let batchDeleteFromNAS = "downloads.batch.deleteFromNAS"
        static let batchDelete = "downloads.batch.delete"

        static let firstRunCard = "downloads.firstRun.card"
        static let firstRunPaste = "downloads.firstRun.paste"
        static let firstRunEnter = "downloads.firstRun.enter"
        static let firstRunDismiss = "downloads.firstRun.dismiss"
        static let firstRunPasteError = "downloads.firstRun.pasteError"
        static let firstRunURLField = "downloads.firstRun.url"
        static let firstRunTokenField = "downloads.firstRun.token"
        static let firstRunTest = "downloads.firstRun.test"
        static let firstRunTestResult = "downloads.firstRun.testResult"
        static let firstRunConnect = "downloads.firstRun.connect"
    }

    enum Settings {
        static let useTOSPlayerOnIOSToggle = "settings.useTOSPlayerOnIOSToggle"
        static let iCloudSyncToggle = "settings.iCloudSyncToggle"
        static let sponsorBlockToggle = "settings.sponsorBlockToggle"
        static let sponsorBlockExcludedChannels = "settings.sponsorBlockExcludedChannels"
        static func sponsorBlockAction(_ category: String) -> String { "settings.sponsorBlock.\(category)" }
        static let iCloudUnavailableNote = "settings.iCloudUnavailableNote"
        static let autoDownloadWatchLaterToggle = "settings.autoDownloadWatchLaterToggle"
        static let autoDownloadWiFiOnlyToggle = "settings.autoDownloadWiFiOnlyToggle"
        static let notifyNewUploadsToggle = "settings.notifyNewUploadsToggle"
        static let ytDlpModePicker = "settings.ytDlpModePicker"
        static let ytDlpURLField = "settings.ytDlpURLField"
        static let ytDlpTokenField = "settings.ytDlpTokenField"
        static let ytDlpURLHint = "settings.ytDlpURLHint"
        static let ytDlpTokenHint = "settings.ytDlpTokenHint"
        static let ytDlpTestButton = "settings.ytDlpTestButton"
        static let ytDlpTestResult = "settings.ytDlpTestResult"
        static let ytDlpAccountRow = "settings.ytDlpAccountRow"
        static let ytDlpSignOutButton = "settings.ytDlpSignOutButton"
        static let nasStatusLink = "settings.nasStatusLink"
        static let nasStatusList = "settings.nasStatusList"
        static let nasStatusRefreshButton = "settings.nasStatusRefreshButton"
        static let nasStatusMessage = "settings.nasStatusMessage"
        static let resetAllButton = "settings.resetAllButton"
        static let resetAllConfirmButton = "settings.resetAllConfirmButton"
        static let settingsSyncToggle = "settings.settingsSyncToggle"
        static let settingsSyncCloudStatus = "settings.settingsSyncCloudStatus"
        static let settingsSyncNASStatus = "settings.settingsSyncNASStatus"
        static let settingsSyncNowButton = "settings.settingsSyncNowButton"
        static let settingsSyncResetButton = "settings.settingsSyncResetButton"
        static let settingsSyncCloudTakeover = "settings.settingsSyncCloudTakeover"
        static func settingsSyncPending(_ key: String) -> String { "settings.settingsSyncPending.\(key)" }
        static func settingsSyncAccept(_ key: String) -> String { "settings.settingsSyncAccept.\(key)" }
        static func settingsSyncDecline(_ key: String) -> String { "settings.settingsSyncDecline.\(key)" }
    }

    enum VideoCard {
        static let playWebButton = "video.card.playWebButton"
        static let playNativeButton = "video.card.playNativeButton"
        static let playStreamButton = "video.card.playStreamButton"
        static let playServerButton = "video.card.playServerButton"
        static let playInMenu = "video.card.playInMenu"
        static let downloadedBadge = "video.card.downloadedBadge"
    }

    enum ChannelList {
        static let searchField = "channels.searchField"
        static let clearSearch = "channels.clearSearch"
    }

    enum Root {
        static let offlineBanner = "offline.banner"
    }

    enum Toast {
        static let message = "toast.message"
    }

    enum Player {
        static let openWebPlayerButton = "player.openWebPlayerButton"
        static let moreMenuPlayWebButton = "player.moreMenu.playWebButton"
        static let moreMenuPlayStreamButton = "player.moreMenu.playStreamButton"
        static let moreMenuPlayServerButton = "player.moreMenu.playServerButton"
    }

    enum TOSPlayer {
        static let moreMenuDownloadRow = "tosPlayer.moreMenu.downloadRow"
        static let moreMenuPlayNativeRow = "tosPlayer.moreMenu.playNativeRow"
        static let moreMenuPlayStreamRow = "tosPlayer.moreMenu.playStreamRow"
        static let moreMenuPlayServerRow = "tosPlayer.moreMenu.playServerRow"
    }
}
