import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadsView

/// The Downloads tab: videos downloaded to the device via VideoDownloadService, then an
/// "Available on NAS" section (`NASLibrarySection`). Both use `LibraryRow`. Tapping a finished device
/// row plays the local file (no network required). Swiping a device row asks for confirmation, then
/// removes the MP4 and the DownloadStore record; swiping a NAS row deletes the NAS copy without
/// asking. Search, sort, filter and multi-select are in `DownloadsListControls`; the download
/// switches live in `DownloadSettingsSheet`, opened from the toolbar.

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
        return Group {
            if downloadStore.entries.isEmpty && downloadStore.persistenceError == nil
                && (nasIsChecking || !(nasLibrary?.isVisible ?? false))
            {
                refreshableEmptyState
            } else {
                libraryList(device: device, nasItems: nasItems)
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
        .sheet(isPresented: $showNASStatus) { NASStatusSheet() }
        .sheet(isPresented: $showSettings) { DownloadSettingsSheet() }
        .nasDeleteConfirmation($pendingNASDelete, nas: nasLibrary)
        .alert(
            "Delete Download",
            isPresented: Binding(
                get: { deleteConfirmationVideoId != nil },
                set: { if !$0 { deleteConfirmationVideoId = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let vid = deleteConfirmationVideoId {
                    downloadService.cancel(videoId: vid)
                    downloadStore.remove(videoId: vid)
                }
                deleteConfirmationVideoId = nil
            }
            Button("Cancel", role: .cancel) {
                deleteConfirmationVideoId = nil
            }
        } message: {
            Text(String(localized: String.LocalizationValue(DownloadsCopy.deleteAlertMessage), bundle: .module))
        }
    }

    private func libraryList(device: [DownloadedVideo], nasItems: [YtDlpLibraryItem]) -> some View {
        @Bindable var list = list
        return List(selection: $list.selection) {
            ForEach(device, id: \.deviceRowID) { entry in
                deviceRow(entry)
            }
            .onDelete { indexSet in
                for idx in indexSet {
                    deleteConfirmationVideoId = device[idx].videoId
                }
            }
            .deleteDisabled(list.isSelecting)
            if let nas = nasLibrary, showsNASSection(nas, items: nasItems) {
                NASLibrarySection(
                    nas: nas, items: nasItems, isSelecting: list.isSelecting, showStatus: $showNASStatus,
                    pendingDelete: $pendingNASDelete)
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

    private func deviceRow(_ entry: DownloadedVideo) -> some View {
        LibraryRow(
            model: LibraryRowModel(entry: entry, store: downloadStore),
            detail: DownloadTransferDetail.text(for: entry, holdReason: downloadService.holdReason),
            isSelecting: list.isSelecting,
            onAction: { handleDeviceAction($0, entry: entry) }
        )
        .contentShape(Rectangle())
        // Off while selecting, so a tap selects the row instead of playing it.
        .gesture(
            TapGesture().onEnded { handleDeviceAction(.play, entry: entry) },
            including: list.isSelecting ? .subviews : .all
        )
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

    private func handleDeviceAction(_ action: LibraryRowModel.Action, entry: DownloadedVideo) {
        switch action {
        case .play:
            if entry.status == .complete, let video = downloadStore.video(for: entry) {
                playerRouter.openLocal(video: video)
            }
        case .pause: downloadService.pause(videoId: entry.videoId)
        case .resume: downloadService.resume(videoId: entry.videoId)
        case .retry: downloadService.retry(videoId: entry.videoId)
        case .delete: deleteConfirmationVideoId = entry.videoId
        case .downloadToDevice, .keep, .unkeep: break
        }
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
