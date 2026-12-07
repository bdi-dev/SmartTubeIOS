import OurTubeIOSCore
import SwiftUI

#if os(iOS)
extension View {
    /// Lifts a bar pinned to the bottom of a tab above what `MainTabView` draws over that edge: the
    /// mini player and the offline banner.
    func aboveBottomChrome() -> some View {
        modifier(BottomChromeInset())
    }
}

// MARK: - BottomChromeInset

/// The same transparent placeholder `MainTabView` reserves. Its own inset sits outside the tab's
/// `NavigationStack`, so a bar pinned inside the tab has to make the room itself.
private struct BottomChromeInset: ViewModifier {
    /// These match the heights in `MainTabView` and `MiniPlayerView`.
    private static let miniPlayerHeight: CGFloat = 62
    private static let offlineBannerHeight: CGFloat = 32

    @Environment(PlayerStateStore.self) private var playerState
    @Environment(TOSPlayerStateStore.self) private var tosState

    private var height: CGFloat {
        var height: CGFloat = 0
        if playerState.presentation == .miniPlayer || tosState.presentation == .miniPlayer {
            height += Self.miniPlayerHeight
        }
        if ConnectivityMonitor.shared.isOnline == false { height += Self.offlineBannerHeight }
        return height
    }

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            Color.clear
                .frame(height: height)
                .allowsHitTesting(false)
        }
    }
}
#endif
