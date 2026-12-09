import OurTubeIOSCore
import SwiftUI

#if os(iOS)
// MARK: - NASLibrarySection

/// "Available on NAS": the server's copies this device does not hold. Row taps do nothing; the
/// download button at the row's end (or the long-press menu) downloads to the device. Tapping
/// the pin toggles keep; leading swipe asks to delete the NAS copy (the Downloads screen shows
/// the confirmation); trailing swipe keeps or unkeeps. A playlist's copies are one group row
/// (`PlaylistGroupRow`); its actions are reported to the Downloads screen.
struct NASLibrarySection: View {
    let nas: NASLibraryViewModel
    /// The files to show, sorted and filtered. Looked up by id when a group row needs its files.
    let items: [YtDlpLibraryItem]
    /// `items` as list rows: one row per file, or one group row per playlist.
    let rows: [DownloadRow]
    let isSelecting: Bool
    @Binding var showStatus: Bool
    /// The NAS copy waiting for the user to confirm its deletion.
    @Binding var pendingDelete: YtDlpLibraryItem?
    /// A group row's action (open, delete, download all). The Downloads screen handles it.
    let onGroupAction: (PlaylistGroup, PlaylistGroupAction) -> Void

    var body: some View {
        Section {
            ForEach(rows) { row in
                switch row {
                case .file(let videoId):
                    if let item = items.first(where: { $0.videoId == videoId }) {
                        fileRow(item)
                    }
                case .group(let group):
                    groupRow(group)
                }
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

    private func fileRow(_ item: YtDlpLibraryItem) -> some View {
        NASItemRow(item: item, nas: nas, isSelecting: isSelecting) {
            pendingDelete = item
        }
        .tag(DownloadRowID.nas(item.videoId))
        .task(id: item.videoId) {
            nas.rowAppeared(item.videoId)
            // The last row shown asks for the next page, whatever order the rows are shown in.
            if item.videoId == items.last?.videoId, let last = nas.available.last?.videoId {
                await nas.loadMoreIfNeeded(after: last)
            }
        }
    }

    private func groupRow(_ group: PlaylistGroup) -> some View {
        let files = group.videoIds.compactMap { id in items.first { $0.videoId == id } }
        return PlaylistGroupRow(
            playlist: group.playlist, source: .nas, count: files.count,
            sizeBytes: files.reduce(0) { $0 + ($1.fileSize ?? 0) },
            thumbnailURL: files.first?.thumbnailURL.flatMap(URL.init(string:))
        ) { action in
            onGroupAction(group, action)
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
