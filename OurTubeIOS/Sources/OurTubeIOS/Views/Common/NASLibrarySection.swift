import OurTubeIOSCore
import SwiftUI

#if os(iOS)
// MARK: - NASLibrarySection

/// "Available on NAS": the server's copies this device does not hold. Row taps do nothing; the
/// download button at the row's end (or the long-press menu) downloads to the device. Tapping
/// the pin toggles keep; leading swipe asks to delete the NAS copy (the Downloads screen shows
/// the confirmation); trailing swipe keeps or unkeeps.
struct NASLibrarySection: View {
    let nas: NASLibraryViewModel
    /// The rows to show: `nas.available`, sorted and filtered.
    let items: [YtDlpLibraryItem]
    let isSelecting: Bool
    @Binding var showStatus: Bool
    /// The NAS copy waiting for the user to confirm its deletion.
    @Binding var pendingDelete: YtDlpLibraryItem?

    @Environment(VideoDownloadService.self) private var downloadService
    @Environment(SettingsStore.self) private var settingsStore

    var body: some View {
        Section {
            ForEach(items, id: \.nasRowID) { item in
                row(item)
            }
            if let batchMessage = nas.batchMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(batchMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier(AccessibilityID.Downloads.nasBatchMessage)
                    Button(String(localized: "Dismiss", bundle: .module)) { nas.dismissBatchMessage() }
                        .buttonStyle(.borderless)
                }
            }
            if let message = nas.message {
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier(AccessibilityID.Downloads.nasMessage)
                    Button("Retry") { Task { await nas.refresh() } }
                        .accessibilityLabel("Retry NAS library")
                        .disabled(nas.isLoading)
                }
            } else if nas.hasLoadedPage && nas.available.isEmpty && !nas.isLoading {
                Text("No videos available on NAS")
                    .foregroundStyle(.secondary)
            }
            if nas.isLoading || (!nas.hasLoadedPage && nas.message == nil) {
                ProgressView("Loading NAS library")
            }
        } header: {
            header
        }
    }

    private func row(_ item: YtDlpLibraryItem) -> some View {
        LibraryRow(
            model: LibraryRowModel(nasItem: item),
            isSelecting: isSelecting,
            onAction: { handle($0, item: item) }
        )
        .contextMenu {
            Button {
                handle(.downloadToDevice, item: item)
            } label: {
                Label("Download to device", systemImage: AppSymbol.download)
            }
            keepButton(item)
            deleteButton(item)
        }
        .swipeActions(edge: .leading) {
            deleteButton(item)
                .accessibilityIdentifier(AccessibilityID.Downloads.nasDelete(item.videoId))
        }
        .swipeActions(edge: .trailing) {
            keepButton(item)
                .accessibilityIdentifier(AccessibilityID.Downloads.nasKeep(item.videoId))
        }
        .task(id: item.videoId) {
            nas.rowAppeared(item.videoId)
            // The last row shown asks for the next page, whatever order the rows are shown in.
            if item.videoId == items.last?.videoId, let last = nas.available.last?.videoId {
                await nas.loadMoreIfNeeded(after: last)
            }
        }
    }

    private func keepButton(_ item: YtDlpLibraryItem) -> some View {
        Button {
            handle(item.keep ? .unkeep : .keep, item: item)
        } label: {
            Label(item.keep ? "Unkeep" : "Keep", systemImage: item.keep ? AppSymbol.pinSlash : AppSymbol.pin)
        }
    }

    private func deleteButton(_ item: YtDlpLibraryItem) -> some View {
        // No destructive role: it would slide the row away before the deletion is confirmed.
        Button {
            handle(.delete, item: item)
        } label: {
            Label("Delete from NAS", systemImage: AppSymbol.trash)
        }
        .tint(.red)
    }

    /// Play does nothing: the file is not on the device.
    private func handle(_ action: LibraryRowModel.Action, item: YtDlpLibraryItem) {
        switch action {
        case .downloadToDevice:
            NASDeviceDownload.run([item], quality: settingsStore.settings.downloadQuality) {
                downloadService.enqueue(video: $0, forceServer: $2, quality: $1)
            }
        case .keep, .unkeep:
            Task { await nas.setKeep(videoId: item.videoId, keep: !item.keep) }
        case .delete:
            pendingDelete = item
        case .play, .pause, .resume, .retry: break
        }
    }

    private var header: some View {
        HStack {
            Text("Available on NAS")
                .accessibilityIdentifier(AccessibilityID.Downloads.nasSection)
            if NASStatusTarget.current() != nil {
                Button {
                    showStatus = true
                } label: {
                    Image(systemName: AppSymbol.info)
                }
                .accessibilityLabel("NAS status")
                .accessibilityIdentifier(AccessibilityID.Downloads.nasStatusButton)
            }
        }
    }
}

extension View {
    /// Asks before one NAS copy is deleted.
    func nasDeleteConfirmation(_ item: Binding<YtDlpLibraryItem?>, nas: NASLibraryViewModel?) -> some View {
        alert(
            Text("Delete from NAS", bundle: .module),
            isPresented: Binding(
                get: { item.wrappedValue != nil },
                set: { if !$0 { item.wrappedValue = nil } }
            ),
            presenting: item.wrappedValue
        ) { pending in
            Button("Delete", role: .destructive) {
                Task { await nas?.deleteFromNAS(videoId: pending.videoId) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("“\(pending.title)” will be deleted from the NAS.", bundle: .module)
        }
    }
}
#endif
