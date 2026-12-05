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
