import Foundation

/// What the icon-only download button shows for one video. Pure mapping from the store entry.
public enum DownloadButtonState: Sendable, Equatable {
    case idle
    case queued
    case downloading(progress: Double, isPaused: Bool)
    case merging
    case complete
    case failed

    /// - Parameters:
    ///   - status: the entry's status, or `nil` when the video was never queued.
    ///   - progress: 0...1; clamped.
    ///   - isPaused: the user paused a running download.
    public init(status: DownloadedVideo.Status?, progress: Double = 0, isPaused: Bool = false) {
        switch status {
        case nil: self = .idle
        case .queued: self = .queued
        case .downloading: self = .downloading(progress: min(max(progress, 0), 1), isPaused: isPaused)
        case .merging: self = .merging
        case .complete: self = .complete
        case .failed: self = .failed
        }
    }

    /// `true` when tapping the button should start (or restart) a download.
    public var canStartDownload: Bool {
        self == .idle || self == .failed
    }

    /// `true` while the video is queued, downloading or merging.
    public var isInFlight: Bool {
        switch self {
        case .queued, .downloading, .merging: return true
        case .idle, .complete, .failed: return false
        }
    }

    /// `true` when tapping does nothing and no menu is offered, so the button must not take
    /// touches away from the card behind it.
    /// - Parameter hasOpenAction: whether a completed download can be opened from the button.
    public func isInert(hasOpenAction: Bool) -> Bool {
        switch self {
        case .idle, .failed: return false
        case .downloading(_, let isPaused): return !isPaused
        case .complete: return !hasOpenAction
        case .queued, .merging: return true
        }
    }

    /// Spoken name of the button for this state.
    public var accessibilityLabel: String {
        switch self {
        case .idle: return "Download"
        case .queued: return "Download queued"
        case .downloading(_, let isPaused): return isPaused ? "Download paused" : "Downloading"
        case .merging: return "Finishing download"
        case .complete: return "Downloaded"
        case .failed: return "Download failed, retry"
        }
    }

    /// Spoken progress while downloading ("45 percent"); empty otherwise.
    public var accessibilityValue: String {
        guard case .downloading(let progress, _) = self else { return "" }
        return "\(Int((progress * 100).rounded())) percent"
    }
}
