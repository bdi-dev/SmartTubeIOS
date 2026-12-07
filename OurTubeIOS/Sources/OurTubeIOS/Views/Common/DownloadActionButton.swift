#if !os(tvOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadActionButton
//
// The "Download" menu item used by video cards, Shorts cards and the web player's overflow menu.
// Label reflects the video's download status; tapping queues it with the default quality.
// `DownloadQualityMenu` sits next to it for a per-video choice.

enum DownloadActionLabel {
    static func title(for status: DownloadedVideo.Status?) -> LocalizedStringKey {
        let state = DownloadButtonState(status: status)
        if state == .complete { return "Downloaded" }
        return state.isInFlight ? "Downloading…" : "Download"
    }

    static func isEnabled(for status: DownloadedVideo.Status?) -> Bool {
        DownloadButtonState(status: status).canStartDownload
    }
}

struct DownloadActionButton: View {
    let video: Video
    /// Set on the button itself, so a neighbouring `DownloadQualityMenu` cannot inherit it.
    var accessibilityID = ""
    @Environment(VideoDownloadService.self) private var downloadService

    var body: some View {
        let status = downloadService.status(for: video.id)
        Button {
            downloadService.enqueue(video: video)
        } label: {
            Label(DownloadActionLabel.title(for: status), systemImage: AppSymbol.download)
        }
        .disabled(!DownloadActionLabel.isEnabled(for: status))
        .accessibilityIdentifier(accessibilityID)
    }
}

/// "Download…" submenu: one download at a chosen quality instead of the default.
struct DownloadQualityMenu: View {
    let video: Video
    @Environment(VideoDownloadService.self) private var downloadService

    var body: some View {
        Menu {
            DownloadQualityChoices(video: video, service: downloadService)
        } label: {
            Label {
                Text("Download…", bundle: .module)
            } icon: {
                Image(systemName: AppSymbol.download)
            }
        }
        .disabled(!DownloadActionLabel.isEnabled(for: downloadService.status(for: video.id)))
    }
}

/// One menu button per quality. Takes the service because menu content may not see the environment.
struct DownloadQualityChoices: View {
    let video: Video
    let service: VideoDownloadService

    var body: some View {
        ForEach(DownloadQuality.allCases, id: \.self) { quality in
            Button(quality.localizedName) {
                service.enqueue(video: video, quality: quality)
            }
        }
    }
}

extension DownloadQuality {
    /// `displayName` looked up in the app's string catalog.
    var localizedName: String {
        String(localized: String.LocalizationValue(displayName), bundle: .module)
    }
}
#endif
