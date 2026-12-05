import Foundation

/// The admin-chosen starting settings for one profile, from `GET /v1/me` (`defaults`, server API 6).
///
/// Every field is optional: a missing key means "no suggestion". Decoding is tolerant. Unknown keys
/// are ignored, and a known key with the wrong type or an out-of-range value is dropped instead of
/// failing the whole identity response. Never carries secrets.
public struct NASSetupDefaults: Decodable, Sendable, Equatable {
    public static let heightRange = 144...4320

    public var ytDlpMode: YtDlpMode?
    /// Maximum download height in pixels (144...4320); `nil` means no preference.
    public var downloadMaxHeight: Int?
    public var downloadsEnabled: Bool?
    public var allowCellularDownloads: Bool?
    public var autoDownloadWatchLater: Bool?
    public var autoDownloadOnlyOnWiFi: Bool?

    public init(
        ytDlpMode: YtDlpMode? = nil,
        downloadMaxHeight: Int? = nil,
        downloadsEnabled: Bool? = nil,
        allowCellularDownloads: Bool? = nil,
        autoDownloadWatchLater: Bool? = nil,
        autoDownloadOnlyOnWiFi: Bool? = nil
    ) {
        self.ytDlpMode = ytDlpMode
        self.downloadMaxHeight = downloadMaxHeight
        self.downloadsEnabled = downloadsEnabled
        self.allowCellularDownloads = allowCellularDownloads
        self.autoDownloadWatchLater = autoDownloadWatchLater
        self.autoDownloadOnlyOnWiFi = autoDownloadOnlyOnWiFi
    }

    private enum CodingKeys: String, CodingKey {
        case ytDlpMode, downloadMaxHeight, downloadsEnabled, allowCellularDownloads
        case autoDownloadWatchLater, autoDownloadOnlyOnWiFi
    }

    public init(from decoder: any Decoder) throws {
        guard let box = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        ytDlpMode = Self.value(String.self, box, .ytDlpMode).flatMap { YtDlpMode(rawValue: $0) }
        downloadMaxHeight = Self.value(Int.self, box, .downloadMaxHeight)
            .flatMap { Self.heightRange.contains($0) ? $0 : nil }
        downloadsEnabled = Self.value(Bool.self, box, .downloadsEnabled)
        allowCellularDownloads = Self.value(Bool.self, box, .allowCellularDownloads)
        autoDownloadWatchLater = Self.value(Bool.self, box, .autoDownloadWatchLater)
        autoDownloadOnlyOnWiFi = Self.value(Bool.self, box, .autoDownloadOnlyOnWiFi)
    }

    /// The value for `key`, or nil when absent, null or of the wrong type.
    private static func value<T: Decodable>(
        _ type: T.Type, _ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> T? {
        (try? container.decodeIfPresent(type, forKey: key)) ?? nil
    }

    public var isEmpty: Bool { self == NASSetupDefaults() }
}
