#if !os(tvOS)
import OurTubeIOSCore
import SwiftUI

// MARK: - DownloadButton

/// Icon-only download control with a progress ring. Used on video cards and in the player controls.
///
/// idle: arrow down, queued: clock, downloading: ring (paused: play), merging: spinner,
/// complete: check (runs `onOpenDownloaded` when given), failed: retry. Long-press offers
/// an audio-only download while the video can still be started.
struct DownloadButton: View {
    /// Width and height of the tappable area.
    static let minimumTarget = CGFloat(LibraryRowModel.minimumTarget)
    private static let badgeDiameter: CGFloat = 30
    private static let ringWidth: CGFloat = 2.5

    let video: Video
    /// Called when the button is tapped while the download is complete; `nil` makes it inert.
    var onOpenDownloaded: (() -> Void)?

    @Environment(VideoDownloadService.self) private var downloadService: VideoDownloadService?

    private var state: DownloadButtonState {
        let entry = DownloadStore.shared.entry(for: video.id)
        return DownloadButtonState(
            status: entry?.status, progress: entry?.progress ?? 0, isPaused: entry?.isPaused ?? false)
    }

    var body: some View {
        if let downloadService {
            let state = state
            Button {
                tap(state, service: downloadService)
            } label: {
                icon(for: state)
                    .frame(width: Self.badgeDiameter, height: Self.badgeDiameter)
                    .background(.black.opacity(0.6), in: Circle())
                    .frame(minWidth: Self.minimumTarget, minHeight: Self.minimumTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!state.isInert(hasOpenAction: onOpenDownloaded != nil))
            .contextMenu {
                if state.canStartDownload {
                    Button {
                        downloadService.enqueue(video: video, audioOnly: true)
                    } label: {
                        Label(
                            DownloadActionLabel.audioTitle(for: nil), systemImage: AppSymbol.audioDownload)
                    }
                }
            }
            .accessibilityLabel(state.accessibilityLabel)
            .accessibilityValue(state.accessibilityValue)
            .audioOnlyAction(isAvailable: state.canStartDownload) {
                downloadService.enqueue(video: video, audioOnly: true)
            }
            .accessibilityIdentifier(AccessibilityID.Downloads.downloadButton(video.id))
        }
    }

    private func tap(_ state: DownloadButtonState, service: VideoDownloadService) {
        switch state {
        case .idle: service.enqueue(video: video)
        case .failed: service.retry(videoId: video.id)
        case .downloading(_, let isPaused): if isPaused { service.resume(videoId: video.id) }
        case .complete: onOpenDownloaded?()
        case .queued, .merging: break
        }
    }

    @ViewBuilder private func icon(for state: DownloadButtonState) -> some View {
        switch state {
        case .idle:
            symbol(AppSymbol.download)
        case .queued:
            symbol(AppSymbol.clock)
        case .downloading(let progress, let isPaused):
            ZStack {
                Circle().stroke(.white.opacity(0.3), lineWidth: Self.ringWidth)
                Circle()
                    .trim(from: 0, to: max(progress, 0.02))
                    .stroke(.white, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if isPaused { symbol(AppSymbol.play, font: .system(size: 10, weight: .bold)) }
            }
            .padding(4)
        case .merging:
            ProgressView().controlSize(.small).tint(.white)
        case .complete:
            symbol(AppSymbol.checkmark, color: .green)
        case .failed:
            symbol(AppSymbol.refresh, color: .orange)
        }
    }

    private func symbol(
        _ name: String,
        color: Color = .white,
        font: Font = .system(size: 13, weight: .semibold)
    ) -> some View {
        Image(systemName: name).font(font).foregroundStyle(color)
    }
}

extension View {
    /// VoiceOver counterpart of the long-press "Download Audio Only" menu item.
    @ViewBuilder fileprivate func audioOnlyAction(isAvailable: Bool, perform: @escaping () -> Void) -> some View {
        if isAvailable {
            accessibilityAction(named: Text("Download audio only", bundle: .module), perform)
        } else {
            self
        }
    }
}
#endif
