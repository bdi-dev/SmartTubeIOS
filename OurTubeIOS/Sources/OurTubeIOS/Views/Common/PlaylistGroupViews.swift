#if os(iOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - Playlist groups in the Downloads list
//
// Files downloaded from one playlist are listed as one group row, in the device list and in the
// "Available on NAS" section separately. Tapping a group pushes `PlaylistGroupScreen`, which lists its
// files with the same rows as ungrouped files. Group swipe actions always ask first.

/// Where a group's files live: on the device, or only on the NAS.
enum PlaylistGroupSource: Hashable {
    case device
    case nas
}

/// What a group row asks the Downloads screen to do.
enum PlaylistGroupAction {
    case open
    case delete
    case downloadAll
}

extension PlaylistRef {
    /// The title, or "Playlist" when the server did not record one.
    var displayTitle: String {
        title.isEmpty ? String(localized: "Playlist", bundle: .module) : title
    }
}

/// A pushed group screen: which playlist, and which list's files to show.
struct PlaylistGroupRoute: Hashable {
    let playlist: PlaylistRef
    let source: PlaylistGroupSource
}

/// A group action waiting for the user to confirm it.
struct PlaylistGroupConfirmation {
    enum Kind {
        case deleteFromDevice
        case deleteFromNAS
        case downloadToDevice
    }

    let kind: Kind
    let playlist: PlaylistRef
    /// The device copies to remove (`deleteFromDevice`).
    let videoIds: [String]
    /// The NAS copies to act on (`deleteFromNAS` uses their ids; `downloadToDevice` needs the items).
    let nasItems: [YtDlpLibraryItem]
    /// `true` when removing the group also cancels downloads that are still running.
    var cancelsDownloads = false

    var count: Int { kind == .deleteFromDevice ? videoIds.count : nasItems.count }

    var title: String {
        switch kind {
        case .deleteFromDevice, .deleteFromNAS:
            return count == 1
                ? String(localized: "Delete 1 video?", bundle: .module)
                : String(localized: "Delete \(count) videos?", bundle: .module)
        case .downloadToDevice:
            return count == 1
                ? String(localized: "Download 1 video?", bundle: .module)
                : String(localized: "Download \(count) videos?", bundle: .module)
        }
    }

    var message: String {
        switch kind {
        case .deleteFromDevice:
            let removed = String(
                localized:
                    "\(count) videos will be removed from this device. Copies on your NAS stay.",
                bundle: .module)
            guard cancelsDownloads else { return removed }
            return removed + " " + String(localized: "Downloads still running are cancelled.", bundle: .module)
        case .deleteFromNAS:
            return String(localized: "\(count) videos will be deleted from the NAS.", bundle: .module)
        case .downloadToDevice:
            return String(localized: "Each video downloads to this device at your download quality.", bundle: .module)
        }
    }

    var buttonTitle: String {
        switch kind {
        case .deleteFromDevice, .deleteFromNAS: return String(localized: "Delete", bundle: .module)
        case .downloadToDevice: return String(localized: "Download", bundle: .module)
        }
    }
}

extension View {
    /// Asks before a group action runs. `perform` runs only after the user confirms.
    func playlistGroupConfirmation(
        _ confirmation: Binding<PlaylistGroupConfirmation?>, perform: @escaping (PlaylistGroupConfirmation) -> Void
    ) -> some View {
        modifier(PlaylistGroupConfirmationModifier(confirmation: confirmation, perform: perform))
    }
}

private struct PlaylistGroupConfirmationModifier: ViewModifier {
    @Binding var confirmation: PlaylistGroupConfirmation?
    let perform: (PlaylistGroupConfirmation) -> Void

    func body(content: Content) -> some View {
        content.alert(
            confirmation?.title ?? "",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ),
            presenting: confirmation
        ) { pending in
            Button(pending.buttonTitle, role: pending.kind == .downloadToDevice ? nil : .destructive) {
                perform(pending)
                confirmation = nil
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                confirmation = nil
            }
        } message: { pending in
            Text(pending.message)
        }
    }
}

// MARK: - PlaylistGroupRow

/// One playlist on a Downloads list: the first file's art, the title, the file count and total size.
/// Tapping it opens the group. Swipes delete the group (always confirmed) and, for NAS groups, download
/// every file to the device.
struct PlaylistGroupRow: View {
    let playlist: PlaylistRef
    let source: PlaylistGroupSource
    let count: Int
    let sizeBytes: Int64
    let thumbnailURL: URL?
    /// Files still queued or downloading, and files that failed (device groups only).
    var inProgressCount = 0
    var failedCount = 0
    let onAction: (PlaylistGroupAction) -> Void

    private static let thumbnailWidth: CGFloat = 100

    var body: some View {
        Button {
            onAction(.open)
        } label: {
            HStack(spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.displayTitle)
                        .font(.subheadline)
                        .lineLimit(2)
                    Text(detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(playlist.displayTitle), \(detailText)"))
        .accessibilityIdentifier(AccessibilityID.Downloads.playlistGroup(playlist.id, isNAS: source == .nas))
        .swipeActions(edge: .trailing) {
            Button {
                onAction(.delete)
            } label: {
                Label(
                    source == .nas
                        ? String(localized: "Delete from NAS", bundle: .module)
                        : String(localized: "Delete", bundle: .module),
                    systemImage: AppSymbol.trash)
            }
            .tint(.red)
        }
        .swipeActions(edge: .leading) {
            if source == .nas {
                Button {
                    onAction(.downloadAll)
                } label: {
                    Label(String(localized: "Download all to device", bundle: .module), systemImage: AppSymbol.download)
                }
                .tint(.accentColor)
            }
        }
    }

    private var detailText: String {
        let countText =
            count == 1
            ? String(localized: "1 video", bundle: .module)
            : String(localized: "\(count) videos", bundle: .module)
        var parts = [countText]
        if sizeBytes > 0 { parts.append(formatByteCount(sizeBytes)) }
        if inProgressCount > 0 { parts.append(String(localized: "\(inProgressCount) downloading", bundle: .module)) }
        if failedCount > 0 { parts.append(String(localized: "\(failedCount) failed", bundle: .module)) }
        return parts.joined(separator: " · ")
    }

    private var thumbnail: some View {
        AsyncImage(url: thumbnailURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                Rectangle().foregroundStyle(.secondary.opacity(0.3))
            }
        }
        .frame(width: Self.thumbnailWidth, height: Self.thumbnailWidth * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: AppSymbol.playlistMarker)
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(3)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .padding(3)
        }
    }
}

// MARK: - PlaylistGroupScreen

/// The files of one playlist group, pushed from the Downloads list. The rows are the ordinary file rows
/// and their actions are unchanged. The list is read live, so a deleted file leaves it at once, and the
/// screen goes back when its last file is gone.
struct PlaylistGroupScreen: View {
    let route: PlaylistGroupRoute
    @Bindable var list: DownloadsListModel
    let nas: NASLibraryViewModel?

    @Environment(DownloadStore.self) private var downloadStore
    @Environment(\.dismiss) private var dismiss
    @State private var deleteVideoId: String?
    @State private var pendingNASDelete: YtDlpLibraryItem?

    var body: some View {
        let deviceFiles = route.source == .device ? deviceMembers : []
        let nasFiles = route.source == .nas ? nasMembers : []
        let count = route.source == .device ? deviceFiles.count : nasFiles.count
        List {
            if route.source == .device {
                ForEach(deviceFiles, id: \.videoId) { entry in
                    DeviceDownloadRow(entry: entry) { deleteVideoId = entry.videoId }
                }
            } else if let nas {
                ForEach(nasFiles, id: \.videoId) { item in
                    NASItemRow(item: item, nas: nas) { pendingNASDelete = item }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(route.playlist.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: count == 0) { _, isEmpty in
            if isEmpty { dismiss() }
        }
        .deviceDeleteConfirmation($deleteVideoId)
        .nasDeleteConfirmation($pendingNASDelete, nas: nas)
    }

    /// This playlist's device files, in the list's order.
    private var deviceMembers: [DownloadedVideo] {
        list.visibleDevice(downloadStore.entries, store: downloadStore)
            .filter { $0.playlist?.id == route.playlist.id }
    }

    /// This playlist's NAS files, in the list's order.
    private var nasMembers: [YtDlpLibraryItem] {
        guard let nas else { return [] }
        return list.visibleNAS(nas.available).filter { $0.playlist?.id == route.playlist.id }
    }
}
#endif
