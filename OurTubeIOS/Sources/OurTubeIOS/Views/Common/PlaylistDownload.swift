#if !os(tvOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - Playlist download
//
// A playlist card's id is a playlist, not a video, so downloading it means reading its videos,
// confirming how many there are, and queueing each one.

/// The download badge on a playlist card. Spins while the playlist is being read.
struct PlaylistDownloadButton: View {
    let playlist: Video
    @Binding var isRequested: Bool

    @Environment(VideoDownloadService.self) private var downloadService: VideoDownloadService?

    var body: some View {
        if downloadService != nil {
            Button {
                isRequested = true
            } label: {
                Group {
                    if isRequested {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: AppSymbol.download)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: DownloadButton.badgeDiameter, height: DownloadButton.badgeDiameter)
                .background(.black.opacity(0.6), in: Circle())
                .frame(minWidth: DownloadButton.minimumTarget, minHeight: DownloadButton.minimumTarget)
                .contentShape(Rectangle())
            }
            // Stays enabled while reading: disabled, the tap would fall through and open the playlist.
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Download Playlist", bundle: .module))
            .accessibilityIdentifier(AccessibilityID.Downloads.downloadButton(playlist.id))
        }
    }
}

private struct PlaylistDownloadPrompt: ViewModifier {
    let playlist: Video
    @Binding var isRequested: Bool

    @Environment(\.innerTubeAPI) private var api
    @Environment(VideoDownloadService.self) private var downloadService: VideoDownloadService?
    @State private var found: [Video] = []
    @State private var isConfirming = false

    private var question: String {
        found.count == 1
            ? String(localized: "Download 1 video?", bundle: .module)
            : String(localized: "Download \(found.count) videos?", bundle: .module)
    }

    func body(content: Content) -> some View {
        content
            .task(id: isRequested) {
                guard isRequested else { return }
                await readPlaylist()
            }
            .alert(question, isPresented: $isConfirming) {
                Button {
                    let ref = PlaylistRef(id: playlist.id, title: playlist.title)
                    for video in found { downloadService?.enqueue(video: video, playlist: ref) }
                } label: {
                    Text("Download", bundle: .module)
                }
                Button(role: .cancel) {
                } label: {
                    Text("Cancel", bundle: .module)
                }
            } message: {
                Text(playlist.title)
            }
    }

    private func readPlaylist() async {
        guard let downloadService, !downloadService.reportIfDownloadsOff() else {
            isRequested = false
            return
        }
        do {
            let videos = try await PlaylistVideoList.all(playlistId: playlist.id, api: api)
            guard !Task.isCancelled else { return }
            found = videos.filter {
                DownloadActionLabel.isEnabled(for: downloadService.status(for: $0.id))
            }
            if videos.isEmpty {
                show(String(localized: "No videos to download", bundle: .module))
            } else if found.isEmpty {
                show(String(localized: "Already downloaded or queued", bundle: .module))
            } else {
                isConfirming = true
            }
        } catch {
            // Cancelled when the card scrolls away; it starts again if it comes back.
            guard !Task.isCancelled else { return }
            show(String(localized: "Couldn’t read the playlist", bundle: .module))
        }
        isRequested = false
    }

    private func show(_ message: String) {
        ToastCenter.shared.show(title: playlist.title, message: message)
    }
}

extension View {
    /// Reads `playlist` when `isRequested` turns on, then asks before downloading its videos.
    func playlistDownload(of playlist: Video, isRequested: Binding<Bool>) -> some View {
        modifier(PlaylistDownloadPrompt(playlist: playlist, isRequested: isRequested))
    }
}
#endif
