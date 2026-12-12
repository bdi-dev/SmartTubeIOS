#if os(iOS)
import SwiftUI
import AVFoundation
import UIKit
import OurTubeIOSCore

// MARK: - MiniPlayerView

/// Compact bar overlaid at the bottom of MainTabView when the player is minimized.
/// Shows a live video thumbnail (the shared PersistentPlayerHostView), title,
/// channel, play/pause button, and a close button.
/// Tapping the bar expands back to full-screen.
struct MiniPlayerView: View {
    /// True inside the tab bar accessory, which is shorter and draws its own background.
    var inAccessory = false
    @Environment(PlayerStateStore.self) private var playerState

    var body: some View {
        HStack(spacing: 8) {
            // Live video thumbnail (same AVPlayerLayer, transplanted here)
            MiniPlayerLayerView(hostView: playerState.playerHostView)
                .frame(width: inAccessory ? 60 : 96, height: inAccessory ? 34 : 54)
                .clipShape(RoundedRectangle(cornerRadius: inAccessory ? 8 : 4, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(playerState.playingVideo?.title ?? "")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("miniPlayer.titleLabel")
                Text(playerState.playingVideo?.channelTitle ?? "")
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                playerState.vm.togglePlayPause()
            } label: {
                Image(systemName: playerState.vm.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.primary)
                    .padding(inAccessory ? 8 : 12)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier("miniPlayer.playPauseButton")

            Button {
                playerState.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(inAccessory ? 8 : 12)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityIdentifier("miniPlayer.closeButton")
        }
        .padding(.leading, inAccessory ? 12 : 4)
        .padding(.trailing, 4)
        .frame(height: inAccessory ? BottomChrome.accessoryPlayerHeight : BottomChrome.miniPlayerHeight)
        .background { if !inAccessory { Rectangle().fill(.regularMaterial) } }
        .contentShape(Rectangle())
        .onTapGesture { playerState.expand() }
        // Ensure child buttons remain individually discoverable by XCTest even though
        // the enclosing HStack carries its own onTapGesture (which can cause SwiftUI
        // to group all children into a single accessibility element).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer.bar")
        .overlay(alignment: .top) {
            if !inAccessory { Divider() }
        }
    }
}

// MARK: - MiniPlayerLayerView

/// UIViewRepresentable that embeds PersistentPlayerHostView as a subview.
/// UIView.addSubview transplants the hostView from the full-screen context
/// automatically — no explicit removeFromSuperview needed.
private struct MiniPlayerLayerView: UIViewRepresentable {
    let hostView: PersistentPlayerHostView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        attach(to: container)
        return container
    }

    private func attach(to container: UIView) {
        hostView.videoGravity = .resizeAspectFill
        hostView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.topAnchor.constraint(equalTo: container.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hostView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // The accessory can rebuild its content (e.g. when the tab bar minimizes); take the view back.
        if hostView.superview !== uiView { attach(to: uiView) }
    }
}
#endif
