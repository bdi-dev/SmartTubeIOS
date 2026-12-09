import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadsView

/// The Downloads tab: videos downloaded to the device via VideoDownloadService, then an
/// "Available on NAS" section (`NASLibrarySection`). Both use `LibraryRow`. Tapping a finished device
/// row plays the local file (no network required). Swiping a device row asks for confirmation, then
/// removes the MP4 and the DownloadStore record; swiping a NAS row asks before deleting the NAS
/// copy. Files from one playlist are one group row in each list (`PlaylistGroupRow`), which pushes
/// `PlaylistGroupScreen`. Search, sort, filter and multi-select are in `DownloadsListControls`; the
/// download switches live in `DownloadSettingsSheet`, opened from the toolbar.

struct DownloadsView: View {
    @Environment(DownloadStore.self) private var downloadStore
    @Environment(SettingsStore.self) private var settingsStore

    #if os(iOS)
    @Environment(PlayerRouter.self) private var playerRouter
    @Environment(VideoDownloadService.self) private var downloadService
    @State private var nasLibrary: NASLibraryViewModel?
    /// The server configuration `nasLibrary` was built for.
    @State private var modelIdentity: Int?
    @State private var list = DownloadsListModel()
    /// The playlist group pushed onto the stack, if any.
    @State private var openedGroup: PlaylistGroupRoute?
    /// The group action waiting for confirmation.
    @State private var groupConfirmation: PlaylistGroupConfirmation?
    #else
    @State private var selectedVideo: Video?
    #endif

    @State private var deleteConfirmationVideoId: String?
    @State private var pendingNASDelete: YtDlpLibraryItem?
    @State private var showNASStatus = false
    @State private var showSettings = false

    var body: some View {
        #if os(iOS)
        iOSBody
        #else
        tvOSBody
        #endif
    }

    #if os(iOS)
    private var iOSBody: some View {
        let device = list.visibleDevice(downloadStore.entries, store: downloadStore)
        let nasItems = list.visibleNAS(nasLibrary?.available ?? [])
        let devicePlaylists = Dictionary(
            device.compactMap { entry in entry.playlist.map { (entry.videoId, $0) } }, uniquingKeysWith: { first, _ in first })
        let nasPlaylists = Dictionary(
            nasItems.compactMap { item in item.playlist.map { (item.videoId, $0) } }, uniquingKeysWith: { first, _ in first })
        let deviceRows = list.rows(orderedIds: device.map(\.videoId)) { devicePlaylists[$0] }
        let nasRows = list.rows(orderedIds: nasItems.map(\.videoId)) { nasPlaylists[$0] }
        return Group {
            if downloadStore.entries.isEmpty && downloadStore.persistenceError == nil
                && (nasIsChecking || !(nasLibrary?.isVisible ?? false))
            {
                refreshableEmptyState
            } else {
                libraryList(device: device, deviceRows: deviceRows, nasItems: nasItems, nasRows: nasRows)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = downloadStore.persistenceError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                    Button("Retry library access") {
                        downloadStore.retryPersistence()
                        Task { await downloadService.recoverInterruptedDownloads() }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.bar)
            }
        }
        .task(id: serverIdentity) {
            // The model is kept while the configuration is unchanged, so returning to this tab does not
            // blank the list; it only retries a section that has not loaded.
            if modelIdentity == serverIdentity, let nas = nasLibrary {
                await nas.appear()
            } else {
                await rebuildNAS()
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: AppSymbol.settings)
                }
                .accessibilityLabel("Download settings")
                .accessibilityIdentifier(AccessibilityID.Downloads.settingsButton)
            }
        }
        .downloadsListControls(list, device: device, nasItems: nasItems, nas: nasLibrary)
        .nasFirstRunCard()
        .navigationDestination(item: $openedGroup) { route in
            PlaylistGroupScreen(route: route, list: list, nas: nasLibrary)
        }
        .sheet(isPresented: $showNASStatus) { NASStatusSheet() }
        .sheet(isPresented: $showSettings) { DownloadSettingsSheet() }
        .nasDeleteConfirmation($pendingNASDelete, nas: nasLibrary)
        .deviceDeleteConfirmation($deleteConfirmationVideoId)
        .playlistGroupConfirmation($groupConfirmation) { performGroupAction($0) }
    }

    private func libraryList(
        device: [DownloadedVideo], deviceRows: [DownloadRow], nasItems: [YtDlpLibraryItem], nasRows: [DownloadRow]
    ) -> some View {
        @Bindable var list = list
        let devicesByID = Dictionary(device.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
        return List(selection: $list.selection) {
            ForEach(deviceRows) { row in
                deviceRowView(row, devicesByID: devicesByID)
            }
            .onDelete { indexSet in
                // Only single files are swiped away here; a group is deleted through its own swipe action.
                for idx in indexSet {
                    if case .file(let videoId) = deviceRows[idx] {
                        deleteConfirmationVideoId = videoId
                    }
                }
            }
            .deleteDisabled(list.isSelecting)
            if let nas = nasLibrary, showsNASSection(nas, items: nasItems) {
                NASLibrarySection(
                    nas: nas, items: nasItems, rows: nasRows, isSelecting: list.isSelecting,
                    showStatus: $showNASStatus, pendingDelete: $pendingNASDelete
                ) { group, action in
                    handleGroup(action, group: group, source: .nas)
                }
            }
            if showsNoMatches(device: device, nasItems: nasItems) {
                Text("No matches", bundle: .module)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier(AccessibilityID.Downloads.noMatches)
            }
            storageSummary
                .frame(maxWidth: .infinity, alignment: .center)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(list.isSelecting ? .active : .inactive))
        .refreshable { await refreshNAS() }
    }

    @ViewBuilder
    private func deviceRowView(_ row: DownloadRow, devicesByID: [String: DownloadedVideo]) -> some View {
        switch row {
        case .file(let videoId):
            if let entry = devicesByID[videoId] {
                DeviceDownloadRow(entry: entry, isSelecting: list.isSelecting) {
                    deleteConfirmationVideoId = videoId
                }
                .tag(DownloadRowID.device(videoId))
            }
        case .group(let group):
            let files = group.videoIds.compactMap { devicesByID[$0] }
            PlaylistGroupRow(
                playlist: group.playlist, source: .device, count: group.videoIds.count,
                sizeBytes: files.reduce(0) { $0 + completedSize($1) },
                thumbnailURL: files.first?.thumbnailURL,
                inProgressCount: files.filter { [.queued, .downloading, .merging].contains($0.status) }.count,
                failedCount: files.filter { $0.status == .failed }.count
            ) { action in
                handleGroup(action, group: group, source: .device)
            }
            .deleteDisabled(true)
        }
    }

    /// Acts on a group row. Opening pushes its screen; deleting and downloading always ask first.
    private func handleGroup(_ action: PlaylistGroupAction, group: PlaylistGroup, source: PlaylistGroupSource) {
        switch action {
        case .open:
            openedGroup = PlaylistGroupRoute(playlist: group.playlist, source: source)
        case .delete:
            if source == .device {
                groupConfirmation = PlaylistGroupConfirmation(
                    kind: .deleteFromDevice, playlist: group.playlist, videoIds: group.videoIds, nasItems: [],
                    cancelsDownloads: group.videoIds.contains {
                        [.queued, .downloading, .merging].contains(downloadStore.entry(for: $0)?.status)
                    })
            } else {
                let items = nasItemsFor(group)
                groupConfirmation = PlaylistGroupConfirmation(
                    kind: .deleteFromNAS, playlist: group.playlist, videoIds: items.map(\.videoId), nasItems: items)
            }
        case .downloadAll:
            groupConfirmation = PlaylistGroupConfirmation(
                kind: .downloadToDevice, playlist: group.playlist, videoIds: [], nasItems: nasItemsFor(group))
        }
    }

    private func performGroupAction(_ confirmation: PlaylistGroupConfirmation) {
        switch confirmation.kind {
        case .deleteFromDevice:
            for videoId in confirmation.videoIds {
                downloadService.cancel(videoId: videoId)
                downloadStore.remove(videoId: videoId)
            }
        case .deleteFromNAS:
            let ids = confirmation.videoIds
            Task { await nasLibrary?.deleteFromNAS(videoIds: ids) }
        case .downloadToDevice:
            NASDeviceDownload.run(confirmation.nasItems, quality: settingsStore.settings.downloadQuality) {
                downloadService.enqueue(video: $0, forceServer: $2, quality: $1, playlist: $3)
            }
        }
    }

    /// The NAS files of a group, in the order the list shows them.
    private func nasItemsFor(_ group: PlaylistGroup) -> [YtDlpLibraryItem] {
        let items = list.visibleNAS(nasLibrary?.available ?? [])
        let byID = Dictionary(items.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
        return group.videoIds.compactMap { byID[$0] }
    }

    /// The size of a finished download's file on disk, or 0.
    private func completedSize(_ entry: DownloadedVideo) -> Int64 {
        guard entry.status == .complete else { return 0 }
        let attributes = try? FileManager.default.attributesOfItem(atPath: downloadStore.fileURL(for: entry).path)
        return attributes?[.size] as? Int64 ?? 0
    }

    /// A search or filter that leaves no NAS row hides the section, unless it still has something to
    /// say (loading, or a problem).
    private func showsNASSection(_ nas: NASLibraryViewModel, items: [YtDlpLibraryItem]) -> Bool {
        guard nas.isVisible, list.filter.canMatchNAS else { return false }
        return !list.query.isNarrowing || !items.isEmpty || nas.isLoading || nas.message != nil
            || nas.batchMessage != nil
    }

    private func showsNoMatches(device: [DownloadedVideo], nasItems: [YtDlpLibraryItem]) -> Bool {
        guard list.query.isNarrowing, device.isEmpty, nasItems.isEmpty else { return false }
        // Not while NAS pages that could still match are on their way.
        guard let nas = nasLibrary, nas.isVisible, list.filter.canMatchNAS, nas.message == nil else { return true }
        return nas.hasLoadedPage && !nas.isLoading && nas.nextCursor == nil
    }

    /// Changes whenever the server URL or token does (the token only as a hash, so it is not kept
    /// in view state), so `.task(id:)` rebuilds the NAS model.
    private var serverIdentity: Int {
        var hasher = Hasher()
        let cfg = YtDlpServerConfig.current()
        hasher.combine(cfg.baseURL)
        hasher.combine(cfg.token)
        hasher.combine(settingsStore.settings.ytDlpMode)
        return hasher.finalize()
    }

    /// A new model per server configuration: the old one holds a client for the old URL and token,
    /// and its rows must not stay actionable against the wrong server.
    private func rebuildNAS() async {
        modelIdentity = serverIdentity
        nasLibrary = Self.makeNASLibrary(store: downloadStore)
        await nasLibrary?.appear()
    }

    /// Pull to refresh. A configuration that changed since the model was built rebuilds it, so a
    /// server set up while this screen was open is picked up without leaving the tab.
    /// Runs unstructured, so the view change this refresh causes (empty state to list) cannot cancel it.
    private func refreshNAS() async {
        let model = nasLibrary
        let changed = modelIdentity != serverIdentity
        await Task { @MainActor in
            if changed {
                await rebuildNAS()
            } else {
                await model?.refresh()
            }
        }.value
    }

    /// `true` while a configured server has not yet answered, so the screen shows a loading state
    /// instead of flashing "No Downloaded Videos" before the NAS rows arrive.
    private var nasIsChecking: Bool {
        guard let nas = nasLibrary else { return YtDlpServerConfig.current().isConfigured }
        return nas.isChecking
    }

    private var checkingState: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(Text("Checking for NAS downloads", bundle: .module))
            .accessibilityIdentifier(AccessibilityID.Downloads.checking)
    }

    /// The empty or checking state inside one scroll view, so pull-to-refresh can retry a server that
    /// did not answer and the view hosting `.refreshable` is not swapped while a refresh runs.
    private var refreshableEmptyState: some View {
        ScrollView {
            Group {
                if nasIsChecking { checkingState } else { emptyState }
            }
            .containerRelativeFrame(.vertical)
        }
        .refreshable { await refreshNAS() }
    }

    /// The server is consulted only when a URL and token are set; otherwise the section stays hidden.
    private static func makeNASLibrary(store: DownloadStore) -> NASLibraryViewModel {
        let cfg = YtDlpServerConfig.current()
        var client: (any YtDlpServerClient)?
        if cfg.isConfigured, let baseURL = cfg.baseURL, let token = cfg.token {
            client = URLSessionYtDlpServerClient(baseURL: baseURL, token: token)
        }
        return NASLibraryViewModel(client: client, store: store)
    }

    /// "2.6 GB used · 45 GB free", turning orange with a note when space is low. Informational only:
    /// the app never deletes downloads by itself.
    private var storageSummary: some View {
        let used = downloadStore.totalBytes()
        let free = DownloadStore.availableBytes(at: downloadStore.downloadsDirectory)
        let low = downloadStore.isLowOnDisk()
        return VStack(alignment: .center, spacing: 2) {
            Text(DownloadsCopy.storageSummary(usedBytes: used, freeBytes: free))
                .font(.caption)
                .foregroundStyle(low ? Color.orange : Color.secondary)
                .accessibilityIdentifier(AccessibilityID.Downloads.storageSummary)
            if low {
                Text("Low storage — new downloads may fail")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier(AccessibilityID.Downloads.lowStorageWarning)
            }
        }
    }
    #else
    private var tvOSBody: some View {
        emptyState
    }
    #endif

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.to.line.circle")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("No Downloaded Videos")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Download a video from the player to watch it offline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.emptyState")
    }
}
