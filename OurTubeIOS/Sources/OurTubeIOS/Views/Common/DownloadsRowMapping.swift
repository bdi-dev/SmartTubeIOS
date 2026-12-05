import Foundation
import OurTubeIOSCore

#if os(iOS)
extension LibraryRowModel {
    /// Row for an "Available on NAS" item.
    init(nasItem item: YtDlpLibraryItem) {
        self.init(
            videoId: item.videoId,
            title: item.title,
            channelTitle: item.channelTitle,
            thumbnailURL: item.thumbnailURL.flatMap(URL.init(string:)),
            durationSeconds: item.duration,
            sizeBytes: item.fileSize,
            location: .nas,
            isKeptOnNAS: item.keep)
    }

    /// Row for a device download. The file size comes from the file on disk, for finished downloads only.
    @MainActor
    init(entry: DownloadedVideo, store: DownloadStore) {
        var size: Int64?
        if entry.status == .complete {
            let attrs = try? FileManager.default.attributesOfItem(atPath: store.fileURL(for: entry).path)
            size = attrs?[.size] as? Int64
        }
        self.init(download: entry, sizeBytes: size)
    }
}

/// The secondary line under a running download's progress bar.
enum DownloadTransferDetail {
    /// "Paused", a hold reason, or "34 MB of 80 MB · 3.1 MB/s" while data is flowing.
    static func text(for entry: DownloadedVideo, holdReason: DownloadHoldReason?) -> String? {
        guard entry.status == .downloading else { return nil }
        if entry.isPaused { return String(localized: "Paused", bundle: .module) }
        switch holdReason {
        case .disabled: return String(localized: "Downloads are off", bundle: .module)
        case .waitingForWiFi: return String(localized: "Waiting for Wi-Fi", bundle: .module)
        case nil: break
        }
        var parts: [String] = []
        if entry.bytesExpected > 0 {
            parts.append("\(formatByteCount(entry.bytesReceived)) of \(formatByteCount(entry.bytesExpected))")
        }
        if entry.bytesPerSecond > 0 {
            parts.append("\(formatByteCount(Int64(entry.bytesPerSecond)))/s")
        }
        return parts.isEmpty ? String(localized: "Starting…", bundle: .module) : parts.joined(separator: " · ")
    }
}
#endif
