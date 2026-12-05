import Foundation

/// Display model for one Downloads row, built from a device download or a NAS library item.
///
/// Foundation-only so the spoken label can be unit tested; `LibraryRow` (app target) renders it.
public struct LibraryRowModel: Sendable, Equatable, Identifiable {
    /// Where the video's file lives.
    public enum Location: Sendable, Equatable {
        case device
        case nas
        case deviceAndNAS
    }

    /// Progress state of the device copy. NAS-only items are always `.ready`.
    public enum State: Sendable, Equatable {
        case ready
        case queued
        case downloading(progress: Double, isPaused: Bool)
        case merging
        case failed(message: String?)
    }

    /// Actions a row can offer, exposed as VoiceOver custom actions and visible buttons.
    public enum Action: Sendable, Equatable, CaseIterable {
        case play
        case downloadToDevice
        case keep
        case unkeep
        case delete
        case pause
        case resume
        case retry
    }

    /// Minimum width and height, in points, of every tappable control in the row.
    public static let minimumTarget: Double = 44

    public var id: String { videoId }
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let thumbnailURL: URL?
    public let durationSeconds: Double?
    public let sizeBytes: Int64?
    public let isAudioOnly: Bool
    public let location: Location
    public let state: State
    /// `true` when the NAS copy is pinned so the server will not clean it up.
    public let isKeptOnNAS: Bool

    public init(
        videoId: String,
        title: String,
        channelTitle: String,
        thumbnailURL: URL? = nil,
        durationSeconds: Double? = nil,
        sizeBytes: Int64? = nil,
        isAudioOnly: Bool = false,
        location: Location,
        state: State = .ready,
        isKeptOnNAS: Bool = false
    ) {
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.thumbnailURL = thumbnailURL
        self.durationSeconds = durationSeconds
        self.sizeBytes = sizeBytes
        self.isAudioOnly = isAudioOnly
        self.location = location
        self.state = state
        self.isKeptOnNAS = isKeptOnNAS
    }

    /// Row for a device download. `sizeBytes` is the file size on disk when known.
    public init(download: DownloadedVideo, sizeBytes: Int64? = nil) {
        let state: State
        switch download.status {
        case .complete: state = .ready
        case .queued: state = .queued
        case .downloading: state = .downloading(progress: download.progress, isPaused: download.isPaused)
        case .merging: state = .merging
        case .failed: state = .failed(message: download.errorMessage)
        }
        self.init(
            videoId: download.videoId,
            title: download.title,
            channelTitle: download.channelTitle,
            thumbnailURL: download.thumbnailURL,
            durationSeconds: download.duration > 0 ? download.duration : nil,
            sizeBytes: sizeBytes,
            isAudioOnly: download.isAudioOnly,
            location: .device,
            state: state)
    }

    // MARK: - Spoken text

    /// "Title, channel, duration, size, status": one VoiceOver label for the whole row.
    public var accessibilityLabel: String {
        var parts = [title, channelTitle]
        if let durationSeconds, durationSeconds > 0, let spoken = Self.spokenDuration(durationSeconds) {
            parts.append(spoken)
        }
        if let sizeBytes, sizeBytes > 0 { parts.append(formatByteCount(sizeBytes)) }
        if isAudioOnly { parts.append("audio only") }
        if let status = statusText { parts.append(status) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Extra state VoiceOver reads after the label; empty when there is nothing to add.
    public var accessibilityValue: String {
        isKeptOnNAS ? "Kept on NAS" : ""
    }

    private var statusText: String? {
        switch state {
        case .ready:
            return isKeptOnNAS ? "kept on NAS" : nil
        case .queued:
            return "queued"
        case .downloading(let progress, let isPaused):
            let percent = Self.percent(progress)
            return isPaused ? "paused at \(percent) percent" : "downloading, \(percent) percent"
        case .merging:
            return "merging"
        case .failed(let message):
            guard let message, !message.isEmpty else { return "failed" }
            return "failed: \(message)"
        }
    }

    // MARK: - Actions

    /// The actions that make sense for this row's current state, in display order.
    public var availableActions: [Action] {
        switch state {
        case .queued, .merging:
            return [.delete]
        case .downloading(_, let isPaused):
            return [isPaused ? .resume : .pause, .delete]
        case .failed:
            return [.retry, .delete]
        case .ready:
            var actions: [Action] = [.play]
            switch location {
            case .device:
                break
            case .nas:
                actions.append(.downloadToDevice)
                actions.append(isKeptOnNAS ? .unkeep : .keep)
            case .deviceAndNAS:
                actions.append(isKeptOnNAS ? .unkeep : .keep)
            }
            actions.append(.delete)
            return actions
        }
    }

    // MARK: - Helpers

    public static func percent(_ progress: Double) -> Int {
        Int((min(max(progress, 0), 1) * 100).rounded())
    }

    private static func spokenDuration(_ seconds: Double) -> String? {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute] : [.second])
        formatter.maximumUnitCount = 2
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: seconds.rounded())
    }
}
