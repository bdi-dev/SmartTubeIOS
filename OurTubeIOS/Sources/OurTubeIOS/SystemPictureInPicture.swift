#if os(iOS)
import AVKit
import Observation
import OSLog
import UIKit

private let pipLog = Logger(subsystem: "com.bdi.ourtube.app", category: "PictureInPicture")

/// Owns the one `AVPictureInPictureController` for the app's persistent player layer, so the system
/// floating window outlives the full-screen player that started it.
@MainActor
@Observable
final class SystemPictureInPicture: NSObject {
    private(set) var isActive = false
    /// Nil until playback has started once, or where the device has no Picture in Picture.
    private(set) var controller: AVPictureInPictureController?

    @ObservationIgnored private var isStartRequested = false
    /// Run when a requested start succeeds or fails.
    @ObservationIgnored var onRequestedStart: ((Bool) -> Void)?
    @ObservationIgnored var onStart: (() -> Void)?
    /// The user tapped the window's "back to app" button.
    @ObservationIgnored var onRestore: (() -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?

    func prepare(layer: AVPlayerLayer, ignoringSupportCheck: Bool) {
        guard controller == nil, layer.player != nil,
            ignoringSupportCheck || AVPictureInPictureController.isPictureInPictureSupported()
        else { return }
        controller = AVPictureInPictureController(playerLayer: layer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        controller?.delegate = self
    }

    /// Asks the system for the floating window. False when it cannot start now.
    func requestStart() -> Bool {
        guard let controller, controller.isPictureInPicturePossible, !controller.isPictureInPictureActive else {
            return false
        }
        isStartRequested = true
        controller.startPictureInPicture()
        return true
    }

    func stop() {
        isStartRequested = false
        controller?.stopPictureInPicture()
    }

    private func finishRequest(started: Bool) {
        guard isStartRequested else { return }
        isStartRequested = false
        onRequestedStart?(started)
    }
}

// MARK: - AVPictureInPictureControllerDelegate

// AVKit calls these on the main thread.
extension SystemPictureInPicture: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        onStart?()
        finishRequest(started: true)
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error
    ) {
        pipLog.error("[PiP] failed to start: \(error.localizedDescription)")
        finishRequest(started: false)
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        onRestore?()
        completionHandler(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
        onStop?()
    }
}
#endif
