import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadsView

/// The Downloads tab: videos downloaded to the device via VideoDownloadService, then an
/// "Available on NAS" section. Both use `LibraryRow`. Tapping a finished device row plays the
/// local file (no network required). Swiping a device row asks for confirmation, then removes the
/// MP4 and the DownloadStore record; swiping a NAS row deletes the NAS copy without asking. The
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
    #else
    @State private var selectedVideo: Video?
    #endif

    @State private var deleteConfirmationVideoId: String?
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
        VStack(spacing: 0) {
            if let error = downloadStore.persistenceError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                    Button("Retry library access") {
                        downloadStore.retryPersistence()
                        Task { await downloadService.recoverInterruptedDownloads() }
                    }
                }
                .padding()
            }

            if downloadStore.entries.isEmpty && downloadStore.persistenceError == nil
                && (nasIsChecking || !(nasLibrary?.isVisible ?? false))
            {
                refreshableEmptyState
            } else {
                List {
                    ForEach(downloadStore.entries.sorted { $0.downloadedAt > $1.downloadedAt }) { entry in
                        deviceRow(entry)
                    }
                    .onDelete { indexSet in
                        let sorted = downloadStore.entries.sorted { $0.downloadedAt > $1.downloadedAt }
                        for idx in indexSet {
                            deleteConfirmationVideoId = sorted[idx].videoId
                        }
                    }
                    if let nas = nasLibrary, nas.isVisible {
                        nasSection(nas)
                    }
                    storageSummary
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .refreshable { await refreshNAS() }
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
        .sheet(isPresented: $showNASStatus) { NASStatusSheet() }
        .sheet(isPresented: $showSettings) { DownloadSettingsSheet() }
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

    @ViewBuilder
    private func deviceRow(_ entry: DownloadedVideo) -> some View {
        LibraryRow(
            model: LibraryRowModel(entry: entry, store: downloadStore),
            detail: DownloadTransferDetail.text(for: entry, holdReason: downloadService.holdReason),
            onAction: { handleDeviceAction($0, entry: entry) }
        )
        .contentShape(Rectangle())
        .onTapGesture { handleDeviceAction(.play, entry: entry) }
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

    /// NAS row actions. Play does nothing: the file is not on the device. Delete has no
    /// confirmation (deliberate).
    private func handleNASAction(
        _ action: LibraryRowModel.Action, item: YtDlpLibraryItem, nas: NASLibraryViewModel
    ) {
        switch action {
        case .downloadToDevice:
            downloadService.enqueue(video: Video(libraryItem: item), forceServer: true)
        case .keep, .unkeep:
            Task { await nas.setKeep(videoId: item.videoId, keep: !item.keep) }
        case .delete:
            Task { await nas.deleteFromNAS(videoId: item.videoId) }
        case .play, .pause, .resume, .retry: break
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

    /// "Available on NAS": the server's copies this device does not hold. Row taps do nothing; the
    /// download button at the row's end (or the long-press menu) downloads to the device. Tapping
    /// the pin toggles keep; leading swipe deletes the NAS copy; trailing swipe keeps or unkeeps.
    @ViewBuilder
    private func nasSection(_ nas: NASLibraryViewModel) -> some View {
        Section {
            ForEach(nas.available) { item in
                LibraryRow(
                    model: LibraryRowModel(nasItem: item),
                    onAction: { handleNASAction($0, item: item, nas: nas) }
                )
                .contextMenu {
                    Button {
                        downloadService.enqueue(video: Video(libraryItem: item), forceServer: true)
                    } label: {
                        Label("Download to device", systemImage: AppSymbol.download)
                    }
                    Button {
                        Task { await nas.setKeep(videoId: item.videoId, keep: !item.keep) }
                    } label: {
                        Label(
                            item.keep ? "Unkeep" : "Keep",
                            systemImage: item.keep ? AppSymbol.pinSlash : AppSymbol.pin)
                    }
                    Button(role: .destructive) {
                        Task { await nas.deleteFromNAS(videoId: item.videoId) }
                    } label: {
                        Label("Delete from NAS", systemImage: AppSymbol.trash)
                    }
                }
                .swipeActions(edge: .leading) {
                    Button(role: .destructive) {
                        Task { await nas.deleteFromNAS(videoId: item.videoId) }
                    } label: {
                        Label("Delete from NAS", systemImage: AppSymbol.trash)
                    }
                    .accessibilityIdentifier(AccessibilityID.Downloads.nasDelete(item.videoId))
                }
                .swipeActions(edge: .trailing) {
                    Button {
                        Task { await nas.setKeep(videoId: item.videoId, keep: !item.keep) }
                    } label: {
                        Label(
                            item.keep ? "Unkeep" : "Keep",
                            systemImage: item.keep ? AppSymbol.pinSlash : AppSymbol.pin)
                    }
                    .accessibilityIdentifier(AccessibilityID.Downloads.nasKeep(item.videoId))
                }
                .task(id: item.videoId) { await nas.loadMoreIfNeeded(after: item.videoId) }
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
            HStack {
                Text("Available on NAS")
                    .accessibilityIdentifier(AccessibilityID.Downloads.nasSection)
                if NASStatusTarget.current() != nil {
                    Button {
                        showNASStatus = true
                    } label: {
                        Image(systemName: AppSymbol.info)
                    }
                    .accessibilityLabel("NAS status")
                    .accessibilityIdentifier(AccessibilityID.Downloads.nasStatusButton)
                }
            }
        }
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
