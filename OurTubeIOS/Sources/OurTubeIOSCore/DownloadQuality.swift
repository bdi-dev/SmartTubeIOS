import Foundation

/// Quality choice for a download. `auto` leaves the cap to the server default.
public enum DownloadQuality: String, Codable, CaseIterable, Sendable {
    case auto
    case p1080
    case p720
    case audioOnly

    /// Pixel-height cap sent to the server; `nil` means no explicit cap.
    public var maxHeight: Int? {
        switch self {
        case .auto, .audioOnly: return nil
        case .p1080: return 1080
        case .p720: return 720
        }
    }

    public var isAudioOnly: Bool { self == .audioOnly }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .audioOnly: return "Audio only"
        }
    }
}

/// What one download request asks for, as `VideoDownloadService` stores it on the entry.
public struct DownloadOptions: Equatable, Sendable {
    public let audioOnly: Bool
    public let maxHeight: Int?

    public init(audioOnly: Bool, maxHeight: Int?) {
        self.audioOnly = audioOnly
        self.maxHeight = maxHeight
    }

    /// The options for a quality choice. `audioOnly: true` wins over the quality.
    public init(quality: DownloadQuality, audioOnly: Bool = false) {
        let audio = audioOnly || quality.isAudioOnly
        self.init(audioOnly: audio, maxHeight: audio ? nil : quality.maxHeight)
    }
}
