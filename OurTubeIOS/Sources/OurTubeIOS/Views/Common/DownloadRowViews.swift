#if os(iOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - Single-file rows
//
// The rows for one downloaded file, shared by the Downloads list and a playlist's detail screen, so a
// file behaves the same wherever it is listed.

/// A file on the device. Tapping it plays the file; swipe and long-press actions come from `LibraryRow`.
struct DeviceDownloadRow: View {
    let entry: DownloadedVideo
    var isSelecting = false
    /// Asks the screen to confirm the deletion. The row never deletes by itself.
    let onDelete: () -> Void

    @Environment(DownloadStore.self) private var downloadStore
    @Environment(VideoDownloadService.self) private var downloadService
    @Environment(PlayerRouter.self) private var playerRouter

    var body: some View {
        LibraryRow(
            model: LibraryRowModel(entry: entry, store: downloadStore),
            detail: DownloadTransferDetail.text(for: entry, holdReason: downloadService.holdReason),
            isSelecting: isSelecting,
            onAction: handle
        )
        .contentShape(Rectangle())
        // Off while selecting, so a tap selects the row instead of playing it.
        .gesture(
            TapGesture().onEnded { handle(.play) },
            including: isSelecting ? .subviews : .all
        )
        // A button, not `onDelete`: nothing leaves the list until the user confirms, so the row must not
        // animate away (the list would then disagree with its data and UIKit aborts).
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelecting {
                Button {
                    handle(.delete)
                } label: {
                    Label("Delete", systemImage: AppSymbol.trash)
                }
                .tint(.red)
            }
        }
        .contextMenu {
            if entry.status == .complete {
                ShareLink(
                    item: DownloadExportItem(
                        source: downloadStore.fileURL(for: entry),
                        fileName: DownloadExport.fileName(for: entry),
                        isAudioOnly: entry.isAudioOnly),
                    preview: SharePreview(entry.title)
                ) {
                    Label("Share / Save to Files", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier(AccessibilityID.Downloads.share(entry.videoId))
            }
        }
    }

    private func handle(_ action: LibraryRowModel.Action) {
        switch action {
        case .play:
            if entry.status == .complete, let video = downloadStore.video(for: entry) {
                playerRouter.openLocal(video: video)
            }
        case .pause: downloadService.pause(videoId: entry.videoId)
        case .resume: downloadService.resume(videoId: entry.videoId)
        case .retry: downloadService.retry(videoId: entry.videoId)
        case .delete: onDelete()
        case .downloadToDevice, .keep, .unkeep: break
        }
    }
}

/// A file on the NAS only. Tapping does nothing; the download button, pin and swipes act on the copy.
struct NASItemRow: View {
    let item: YtDlpLibraryItem
    let nas: NASLibraryViewModel
    var isSelecting = false
    /// Asks the screen to confirm the deletion of the NAS copy.
    let onDelete: () -> Void

    @Environment(VideoDownloadService.self) private var downloadService
    @Environment(SettingsStore.self) private var settingsStore

    var body: some View {
        LibraryRow(
            model: LibraryRowModel(nasItem: item),
            isSelecting: isSelecting,
            onAction: handle
        )
        .contextMenu {
            Button {
                handle(.downloadToDevice)
            } label: {
                Label("Download to device", systemImage: AppSymbol.download)
            }
            keepButton
            deleteButton
        }
        .swipeActions(edge: .leading) {
            deleteButton
                .accessibilityIdentifier(AccessibilityID.Downloads.nasDelete(item.videoId))
        }
        .swipeActions(edge: .trailing) {
            keepButton
                .accessibilityIdentifier(AccessibilityID.Downloads.nasKeep(item.videoId))
        }
    }

    private var keepButton: some View {
        Button {
            handle(item.keep ? .unkeep : .keep)
        } label: {
            Label(item.keep ? "Unkeep" : "Keep", systemImage: item.keep ? AppSymbol.pinSlash : AppSymbol.pin)
        }
    }

    private var deleteButton: some View {
        // No destructive role: it would slide the row away before the deletion is confirmed.
        Button {
            handle(.delete)
        } label: {
            Label("Delete from NAS", systemImage: AppSymbol.trash)
        }
        .tint(.red)
    }

    /// Play does nothing: the file is not on the device.
    private func handle(_ action: LibraryRowModel.Action) {
        switch action {
        case .downloadToDevice:
            NASDeviceDownload.run([item], quality: settingsStore.settings.downloadQuality) {
                downloadService.enqueue(video: $0, forceServer: $2, quality: $1, playlist: $3)
            }
        case .keep, .unkeep:
            Task { await nas.setKeep(videoId: item.videoId, keep: !item.keep) }
        case .delete:
            onDelete()
        case .play, .pause, .resume, .retry: break
        }
    }
}

extension View {
    /// Asks before one download is removed from this device. The copy on the NAS, if any, stays.
    func deviceDeleteConfirmation(_ videoId: Binding<String?>) -> some View {
        modifier(DeviceDeleteConfirmation(videoId: videoId))
    }
}

private struct DeviceDeleteConfirmation: ViewModifier {
    @Binding var videoId: String?

    @Environment(DownloadStore.self) private var downloadStore
    @Environment(VideoDownloadService.self) private var downloadService

    func body(content: Content) -> some View {
        content.alert(
            "Delete Download",
            isPresented: Binding(
                get: { videoId != nil },
                set: { if !$0 { videoId = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let id = videoId {
                    downloadService.cancel(videoId: id)
                    downloadStore.remove(videoId: id)
                }
                videoId = nil
            }
            Button("Cancel", role: .cancel) {
                videoId = nil
            }
        } message: {
            Text(String(localized: String.LocalizationValue(DownloadsCopy.deleteAlertMessage), bundle: .module))
        }
    }
}
#endif
