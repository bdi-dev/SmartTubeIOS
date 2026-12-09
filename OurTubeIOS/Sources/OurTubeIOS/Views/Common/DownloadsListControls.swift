import OurTubeIOSCore
import SwiftUI

#if os(iOS)
extension View {
    /// Search, the sort and filter menu, the Edit button and the multi-select bar of the Downloads
    /// list. `device` and `nasItems` are the rows currently shown, so a batch action never touches a
    /// row that a search or filter hides.
    func downloadsListControls(
        _ list: DownloadsListModel, device: [DownloadedVideo], nasItems: [YtDlpLibraryItem],
        nas: NASLibraryViewModel?
    ) -> some View {
        modifier(DownloadsListControls(list: list, device: device, nasItems: nasItems, nas: nas))
    }
}

// MARK: - DownloadsListControls

private struct DownloadsListControls: ViewModifier {
    @Bindable var list: DownloadsListModel
    let device: [DownloadedVideo]
    let nasItems: [YtDlpLibraryItem]
    let nas: NASLibraryViewModel?

    @Environment(DownloadStore.self) private var store
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(VideoDownloadService.self) private var downloadService
    /// The batch deletion waiting for its confirmation.
    @State private var confirming: Deletion?

    private struct Deletion: Equatable {
        let videoIds: [String]
        let fromNAS: Bool
    }

    private var selectedDevice: [DownloadedVideo] {
        device.filter { list.selection.contains($0.deviceRowID) }
    }

    private var selectedNAS: [YtDlpLibraryItem] {
        nasItems.filter { list.selection.contains($0.nasRowID) }
    }

    private var plan: DownloadBatchPlan {
        DownloadBatchPlan(
            rows: selectedDevice.map { _ in .device } + selectedNAS.map { .nas(isKept: $0.keep) })
    }

    /// Restarts the whole-library load when the model, the need or a finished load changes. A load in
    /// progress keeps the same key, so it is cancelled only when the need goes or the tab is left.
    private struct LibraryLoadKey: Equatable {
        let model: ObjectIdentifier?
        let isNeeded: Bool
        let finishedLoads: Int
    }

    private var libraryLoadKey: LibraryLoadKey {
        // Group rows count every file of a playlist, so the whole NAS library is needed while they show.
        LibraryLoadKey(
            model: nas.map(ObjectIdentifier.init),
            isNeeded: list.query.needsWholeNASLibrary || list.groupsShown,
            finishedLoads: nas?.finishedLoads ?? 0)
    }

    func body(content: Content) -> some View {
        content
            .searchable(
                text: $list.searchText, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Title or channel", bundle: .module)
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if list.isSelecting || !device.isEmpty || !nasItems.isEmpty {
                        editButton
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { sortMenu }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if list.isSelecting {
                    batchBar.aboveBottomChrome()
                }
            }
            .task(id: libraryLoadKey) {
                nas?.setNeedsWholeLibrary(libraryLoadKey.isNeeded)
                await nas?.loadAllPages()
            }
            .alert(
                alertTitle,
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                presenting: confirming
            ) { deletion in
                Button(String(localized: "Delete", bundle: .module), role: .destructive) { delete(deletion) }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { deletion in
                Text(alertMessage(deletion))
            }
    }

    // MARK: Toolbar

    private var editButton: some View {
        Button {
            withAnimation { list.isSelecting.toggle() }
        } label: {
            Text(
                list.isSelecting
                    ? String(localized: "Done", bundle: .module) : String(localized: "Edit", bundle: .module))
        }
        .accessibilityIdentifier(AccessibilityID.Downloads.editButton)
    }

    private var sortMenu: some View {
        Menu {
            Picker(String(localized: "Sort by", bundle: .module), selection: $list.sort) {
                ForEach(DownloadListQuery.SortKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(String(localized: "Order", bundle: .module), selection: $list.ascending) {
                Text("Ascending", bundle: .module).tag(true)
                Text("Descending", bundle: .module).tag(false)
            }
            Picker(String(localized: "Show", bundle: .module), selection: $list.filter) {
                ForEach(DownloadListQuery.Filter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            Image(systemName: list.filter == .all ? AppSymbol.sortFilter : AppSymbol.sortFilterActive)
        }
        .accessibilityLabel(String(localized: "Sort and filter", bundle: .module))
        .accessibilityIdentifier(AccessibilityID.Downloads.sortMenu)
    }

    // MARK: Batch bar

    private var batchBar: some View {
        VStack(spacing: 4) {
            if plan.actions.isEmpty {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: LibraryRow.minimumTarget)
                    .accessibilityIdentifier(AccessibilityID.Downloads.batchHint)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(plan.actions, id: \.self) { batchButton($0) }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var hint: String {
        plan.isMixed
            ? String(localized: "Select only videos on this device, or only videos on the NAS.", bundle: .module)
            : String(localized: "Select videos", bundle: .module)
    }

    private func batchButton(_ action: DownloadBatchPlan.Action) -> some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            perform(action)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: action.symbol)
                Text(action.title)
                    .font(.caption2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: LibraryRow.minimumTarget)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(action.identifier)
    }

    // MARK: Actions

    private func perform(_ action: DownloadBatchPlan.Action) {
        let nasIds = selectedNAS.map(\.videoId)
        switch action {
        case .deleteFromDevice:
            confirming = Deletion(videoIds: selectedDevice.map(\.videoId), fromNAS: false)
        case .deleteFromNAS:
            confirming = Deletion(videoIds: nasIds, fromNAS: true)
        case .downloadToDevice:
            NASDeviceDownload.run(selectedNAS, quality: settingsStore.settings.downloadQuality) {
                downloadService.enqueue(video: $0, forceServer: $2, quality: $1, playlist: $3)
            }
            finish()
        case .keep, .unkeep:
            Task { await nas?.setKeep(videoIds: nasIds, keep: action == .keep) }
            finish()
        }
    }

    private func delete(_ deletion: Deletion) {
        if deletion.fromNAS {
            Task { await nas?.deleteFromNAS(videoIds: deletion.videoIds) }
        } else {
            for videoId in deletion.videoIds {
                downloadService.cancel(videoId: videoId)
                store.remove(videoId: videoId)
            }
        }
        finish()
    }

    private func finish() {
        withAnimation { list.isSelecting = false }
    }

    // MARK: Alert wording

    private var alertTitle: String {
        confirming?.fromNAS == true
            ? String(localized: "Delete from NAS", bundle: .module)
            : String(localized: "Delete Downloads", bundle: .module)
    }

    private func alertMessage(_ deletion: Deletion) -> String {
        let count = deletion.videoIds.count
        return deletion.fromNAS
            ? String(localized: "\(count) videos will be deleted from the NAS.", bundle: .module)
            : String(
                localized:
                    "\(count) videos will be removed from this device. Copies on your NAS stay.",
                bundle: .module)
    }
}

// MARK: - Names

extension DownloadListQuery.SortKey {
    fileprivate var title: String {
        switch self {
        case .dateAdded: return String(localized: "Date added", bundle: .module)
        case .title: return String(localized: "Title", bundle: .module)
        case .channel: return String(localized: "Channel", bundle: .module)
        case .size: return String(localized: "Size", bundle: .module)
        case .duration: return String(localized: "Duration", bundle: .module)
        }
    }
}

extension DownloadListQuery.Filter {
    fileprivate var title: String {
        switch self {
        case .all: return String(localized: "All", bundle: .module)
        case .onDevice: return String(localized: "On this device", bundle: .module)
        case .nasOnly: return String(localized: "On the NAS only", bundle: .module)
        case .audioOnly: return String(localized: "Audio only", bundle: .module)
        case .failed: return String(localized: "Failed", bundle: .module)
        case .inProgress: return String(localized: "In progress", bundle: .module)
        case .kept: return String(localized: "Kept on NAS", bundle: .module)
        }
    }
}

extension DownloadBatchPlan.Action {
    fileprivate var title: String {
        switch self {
        case .downloadToDevice: return String(localized: "Download to device", bundle: .module)
        case .keep: return String(localized: "Keep on NAS", bundle: .module)
        case .unkeep: return String(localized: "Unkeep", bundle: .module)
        case .deleteFromNAS: return String(localized: "Delete from NAS", bundle: .module)
        case .deleteFromDevice: return String(localized: "Delete", bundle: .module)
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .downloadToDevice: return AppSymbol.download
        case .keep: return AppSymbol.pin
        case .unkeep: return AppSymbol.pinSlash
        case .deleteFromNAS, .deleteFromDevice: return AppSymbol.trash
        }
    }

    fileprivate var identifier: String {
        switch self {
        case .downloadToDevice: return AccessibilityID.Downloads.batchDownload
        case .keep: return AccessibilityID.Downloads.batchKeep
        case .unkeep: return AccessibilityID.Downloads.batchUnkeep
        case .deleteFromNAS: return AccessibilityID.Downloads.batchDeleteFromNAS
        case .deleteFromDevice: return AccessibilityID.Downloads.batchDelete
        }
    }

    fileprivate var isDestructive: Bool { self == .deleteFromNAS || self == .deleteFromDevice }
}
#endif
