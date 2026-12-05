#if !os(tvOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadActionButton
//
// The single "Download" menu item used by video cards, Shorts cards and the web player's
// overflow menu. Label reflects the video's download status; tapping queues it.

enum DownloadActionLabel {
    static func title(for status: DownloadedVideo.Status?) -> LocalizedStringKey {
        title(for: DownloadButtonState(status: status), idle: "Download")
    }

    static func audioTitle(for status: DownloadedVideo.Status?) -> LocalizedStringKey {
        title(for: DownloadButtonState(status: status), idle: "Download Audio Only")
    }

    static func isEnabled(for status: DownloadedVideo.Status?) -> Bool {
        DownloadButtonState(status: status).canStartDownload
    }

    private static func title(for state: DownloadButtonState, idle: LocalizedStringKey) -> LocalizedStringKey {
        if state == .complete { return "Downloaded" }
        return state.isInFlight ? "Downloading…" : idle
    }
}

struct DownloadActionButton: View {
    let video: Video
    @Environment(VideoDownloadService.self) private var downloadService

    var body: some View {
        let status = downloadService.status(for: video.id)
        Button {
            downloadService.enqueue(video: video)
        } label: {
            Label(DownloadActionLabel.title(for: status), systemImage: AppSymbol.download)
        }
        .disabled(!DownloadActionLabel.isEnabled(for: status))
    }
}

/// Menu item that downloads only the audio track (smaller; for music and talks).
struct DownloadAudioActionButton: View {
    let video: Video
    @Environment(VideoDownloadService.self) private var downloadService

    var body: some View {
        let status = downloadService.status(for: video.id)
        Button {
            downloadService.enqueue(video: video, audioOnly: true)
        } label: {
            Label(DownloadActionLabel.audioTitle(for: status), systemImage: AppSymbol.audioDownload)
        }
        .disabled(!DownloadActionLabel.isEnabled(for: status))
    }
}
#endif
