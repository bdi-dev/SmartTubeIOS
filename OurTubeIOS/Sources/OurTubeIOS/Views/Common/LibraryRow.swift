import OurTubeIOSCore
import SwiftUI

// MARK: - LibraryRow

/// One Downloads row for a device download or a NAS library item.
///
/// VoiceOver sees a single element: the label and value come from `LibraryRowModel`, and the
/// row's actions are exposed as custom actions. The visible buttons stay at least
/// `LibraryRow.minimumTarget` points square.
struct LibraryRow: View {
    /// Smallest allowed width and height of any tappable control in the row.
    static let minimumTarget = CGFloat(LibraryRowModel.minimumTarget)

    let model: LibraryRowModel
    /// Optional secondary line, for example "3.1 MB/s" or "Waiting for Wi-Fi".
    var detail: String?
    /// While the list is in multi-select, the row's own buttons and actions are off.
    var isSelecting = false
    let onAction: (LibraryRowModel.Action) -> Void

    @ScaledMetric(relativeTo: .body) private var thumbnailWidth: CGFloat = 100
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var thumbnailHeight: CGFloat { thumbnailWidth * 9 / 16 }

    var body: some View {
        layout
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.accessibilityLabel)
            // Only a row with a primary action (Play) is a button; NAS-only rows act through their buttons.
            .accessibilityAddTraits(model.availableActions.contains(.play) ? .isButton : [])
            .accessibilityIdentifier(rowIdentifier)
            .rowAction(.play, model: actionModel, perform: onAction)
            .rowAction(.downloadToDevice, model: actionModel, perform: onAction)
            .rowAction(.keep, model: actionModel, perform: onAction)
            .rowAction(.unkeep, model: actionModel, perform: onAction)
            .rowAction(.pause, model: actionModel, perform: onAction)
            .rowAction(.resume, model: actionModel, perform: onAction)
            .rowAction(.retry, model: actionModel, perform: onAction)
            .rowAction(.delete, model: actionModel, perform: onAction)
    }

    /// nil while selecting, which removes the VoiceOver custom actions.
    private var actionModel: LibraryRowModel? { isSelecting ? nil : model }

    private var rowIdentifier: String {
        model.location == .nas
            ? AccessibilityID.Downloads.nasRow(model.videoId)
            : AccessibilityID.Downloads.videoRow(model.videoId)
    }

    @ViewBuilder private var layout: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                thumbnail
                textBlock
                buttons
            }
        } else {
            HStack(spacing: 12) {
                thumbnail
                textBlock
                Spacer(minLength: 0)
                buttons
            }
        }
    }

    // MARK: Pieces

    private var thumbnail: some View {
        AsyncImage(url: model.thumbnailURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                Rectangle().foregroundStyle(.secondary.opacity(0.3))
            }
        }
        .frame(width: thumbnailWidth, height: thumbnailHeight)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottomTrailing) { locationBadge }
    }

    private var locationBadge: some View {
        HStack(spacing: 2) {
            if model.location != .nas { Image(systemName: AppSymbol.onDevice) }
            if model.location != .device { Image(systemName: AppSymbol.onNAS) }
        }
        .font(.caption2)
        .foregroundStyle(.white)
        .padding(3)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
        .padding(3)
        .accessibilityIdentifier(AccessibilityID.Downloads.locationBadge(model.videoId))
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.title)
                .font(.subheadline)
                .lineLimit(2)
            Text(model.channelTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            stateView
            metadata
        }
    }

    @ViewBuilder private var stateView: some View {
        switch model.state {
        case .ready:
            EmptyView()
        case .queued:
            statusText(String(localized: "Queued", bundle: .module))
        case .downloading(let progress, let isPaused):
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .tint(isPaused ? .secondary : .accentColor)
                        .accessibilityIdentifier(AccessibilityID.Downloads.progress(model.videoId))
                    Text("\(LibraryRowModel.percent(progress))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AccessibilityID.Downloads.percent(model.videoId))
                }
                if let detail {
                    Text(detail)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AccessibilityID.Downloads.status(model.videoId))
                }
            }
        case .merging:
            statusText(String(localized: "Merging…", bundle: .module))
        case .failed(let message):
            Text(message ?? String(localized: "Download failed", bundle: .module))
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .accessibilityIdentifier(AccessibilityID.Downloads.status(model.videoId))
        }
    }

    private func statusText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(AccessibilityID.Downloads.status(model.videoId))
    }

    private var metadata: some View {
        HStack(spacing: 8) {
            if model.isAudioOnly {
                HStack(spacing: 3) {
                    Image(systemName: AppSymbol.audioDownload)
                    Text("Audio", bundle: .module)
                }
                .fixedSize()
                .accessibilityIdentifier(AccessibilityID.Downloads.audioBadge(model.videoId))
            }
            if let duration = model.durationSeconds, duration > 0 {
                Text(formatDuration(duration))
            }
            if let size = model.sizeBytes, size > 0 {
                Text(formatByteCount(size))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 0) {
            ForEach(buttonActions, id: \.action) { entry in
                let action = entry.action
                Button {
                    onAction(action)
                } label: {
                    Image(systemName: Self.symbol(for: action))
                        .foregroundStyle(Self.tint(for: action))
                        .frame(minWidth: Self.minimumTarget, minHeight: Self.minimumTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Self.name(for: action))
                .accessibilityIdentifier(entry.identifier)
            }
        }
    }

    /// Play and delete are handled by tapping the row and by swiping; every other action gets
    /// a visible button with its identifier.
    private var buttonActions: [(action: LibraryRowModel.Action, identifier: String)] {
        guard !isSelecting else { return [] }
        return model.availableActions.compactMap { action in
            buttonIdentifier(for: action).map { (action, $0) }
        }
    }

    private func buttonIdentifier(for action: LibraryRowModel.Action) -> String? {
        switch action {
        case .pause: return AccessibilityID.Downloads.pause(model.videoId)
        case .resume: return AccessibilityID.Downloads.resume(model.videoId)
        case .retry: return AccessibilityID.Downloads.retry(model.videoId)
        case .downloadToDevice: return AccessibilityID.Downloads.nasDownload(model.videoId)
        case .keep, .unkeep: return AccessibilityID.Downloads.nasPin(model.videoId)
        case .play, .delete: return nil
        }
    }

    static func symbol(for action: LibraryRowModel.Action) -> String {
        switch action {
        case .play: return AppSymbol.play
        case .downloadToDevice: return AppSymbol.download
        case .keep: return AppSymbol.pinOutline
        case .unkeep: return AppSymbol.pin
        case .delete: return AppSymbol.trash
        case .pause: return AppSymbol.pause
        case .resume: return AppSymbol.play
        case .retry: return AppSymbol.refresh
        }
    }

    private static func tint(for action: LibraryRowModel.Action) -> Color {
        action == .unkeep ? .accentColor : .secondary
    }

    static func name(for action: LibraryRowModel.Action) -> String {
        switch action {
        case .play: return String(localized: "Play", bundle: .module)
        case .downloadToDevice: return String(localized: "Download to device", bundle: .module)
        case .keep: return String(localized: "Keep on NAS", bundle: .module)
        case .unkeep: return String(localized: "Unkeep", bundle: .module)
        case .delete: return String(localized: "Delete", bundle: .module)
        case .pause: return String(localized: "Pause download", bundle: .module)
        case .resume: return String(localized: "Resume download", bundle: .module)
        case .retry: return String(localized: "Retry", bundle: .module)
        }
    }
}

extension View {
    /// Adds a VoiceOver custom action only when the model offers it.
    @ViewBuilder fileprivate func rowAction(
        _ action: LibraryRowModel.Action, model: LibraryRowModel?,
        perform: @escaping (LibraryRowModel.Action) -> Void
    ) -> some View {
        if model?.availableActions.contains(action) == true {
            accessibilityAction(named: Text(LibraryRow.name(for: action))) { perform(action) }
        } else {
            self
        }
    }
}

// MARK: - Previews

#if DEBUG
private let previewModels: [LibraryRowModel] = [
    LibraryRowModel(
        videoId: "a", title: "A fairly long video title that wraps onto two lines", channelTitle: "Channel",
        durationSeconds: 720, sizeBytes: 340_000_000, location: .device),
    LibraryRowModel(
        videoId: "b", title: "Downloading", channelTitle: "Channel", durationSeconds: 300,
        location: .device, state: .downloading(progress: 0.45, isPaused: false)),
    LibraryRowModel(
        videoId: "c", title: "On the NAS", channelTitle: "Channel", durationSeconds: 5_000,
        sizeBytes: 1_200_000_000, isAudioOnly: true, location: .nas, isKeptOnNAS: true),
    LibraryRowModel(
        videoId: "d", title: "Failed", channelTitle: "Channel", location: .device,
        state: .failed(message: "Server error")),
]

private struct LibraryRowPreview: View {
    var body: some View {
        List(previewModels) { item in
            LibraryRow(model: item, detail: "34 MB of 80 MB · 3.1 MB/s") { _ in }
        }
    }
}

#Preview("Default") { LibraryRowPreview() }
#Preview("XXXL") { LibraryRowPreview().dynamicTypeSize(.xxxLarge) }
#Preview("Accessibility 3") { LibraryRowPreview().dynamicTypeSize(.accessibility3) }
#endif
