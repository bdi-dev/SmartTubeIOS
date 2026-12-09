import Foundation
import Observation
import os

private let downloadStoreLog = Logger(subsystem: appSubsystem, category: "DownloadStore")

// MARK: - DownloadedVideo

/// A record representing a video that has been (or is being) downloaded to the device's local storage.
/// Persisted in `Documents/OurTubeDownloads/manifest.json`.
///
/// The file is referenced by `fileName` relative to the store's downloads directory, never by an
/// absolute URL: the app container path changes across reinstalls/updates.
public struct DownloadedVideo: Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case queued, downloading, merging, complete, failed
    }

    public var id: String { videoId }
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let thumbnailURL: URL?
    public let duration: Double
    public let fileName: String
    public let downloadedAt: Date
    public var status: Status
    public var errorMessage: String?
    /// 0…1. Only meaningful while `status == .downloading`.
    public var progress: Double
    /// `true` for a download that saved only the audio track (smaller; plays as audio).
    public let isAudioOnly: Bool
    /// Preserve the user's source choice when an unstarted request is restored.
    public let forceServer: Bool
    /// Height cap chosen when the download was requested; `nil` leaves it to the server.
    public let maxHeight: Int?
    /// `true` while a running download is suspended by the user. Only meaningful for `.downloading`.
    public var isPaused: Bool
    /// The playlist this download was requested from. `nil` for a single video, and for entries saved
    /// before playlists were recorded.
    public let playlistId: String?
    public let playlistTitle: String?
    /// Live transfer figures for the row (not persisted; zero when unknown or not downloading).
    public var bytesPerSecond: Double = 0
    public var bytesReceived: Int64 = 0
    public var bytesExpected: Int64 = 0

    public init(
        videoId: String,
        title: String,
        channelTitle: String,
        thumbnailURL: URL?,
        duration: Double,
        fileName: String,
        downloadedAt: Date,
        status: Status = .queued,
        errorMessage: String? = nil,
        progress: Double = 0,
        isAudioOnly: Bool = false,
        isPaused: Bool = false,
        forceServer: Bool = false,
        maxHeight: Int? = nil,
        playlistId: String? = nil,
        playlistTitle: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.fileName = fileName
        self.downloadedAt = downloadedAt
        self.status = status
        self.errorMessage = errorMessage
        self.progress = progress
        self.isAudioOnly = isAudioOnly
        self.isPaused = isPaused
        self.forceServer = forceServer
        self.maxHeight = maxHeight
        self.playlistId = playlistId
        self.playlistTitle = playlistTitle
    }

    private enum CodingKeys: String, CodingKey {
        case videoId, title, channelTitle, thumbnailURL, duration, fileName, downloadedAt
        case status, errorMessage, progress, isAudioOnly, isPaused, forceServer, maxHeight
        case playlistId, playlistTitle
        /// Legacy manifests stored an absolute `fileURL` and had no `status`.
        case fileURL
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try container.decode(String.self, forKey: .videoId)
        title = try container.decode(String.self, forKey: .title)
        channelTitle = try container.decode(String.self, forKey: .channelTitle)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        duration = try container.decode(Double.self, forKey: .duration)
        downloadedAt = try container.decode(Date.self, forKey: .downloadedAt)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        isAudioOnly = try container.decodeIfPresent(Bool.self, forKey: .isAudioOnly) ?? false
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        forceServer = try container.decodeIfPresent(Bool.self, forKey: .forceServer) ?? false
        maxHeight = try container.decodeIfPresent(Int.self, forKey: .maxHeight)
        // Manifests written before playlists were recorded have neither key.
        playlistId = try container.decodeIfPresent(String.self, forKey: .playlistId)
        playlistTitle = try container.decodeIfPresent(String.self, forKey: .playlistTitle)
        if let name = try container.decodeIfPresent(String.self, forKey: .fileName) {
            fileName = name
            status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .complete
        } else {
            // Legacy entry: absolute fileURL, implicitly complete.
            let legacy = try container.decode(URL.self, forKey: .fileURL)
            fileName = legacy.lastPathComponent
            status = try container.decodeIfPresent(Status.self, forKey: .status) ?? .complete
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(videoId, forKey: .videoId)
        try container.encode(title, forKey: .title)
        try container.encode(channelTitle, forKey: .channelTitle)
        try container.encodeIfPresent(thumbnailURL, forKey: .thumbnailURL)
        try container.encode(duration, forKey: .duration)
        try container.encode(fileName, forKey: .fileName)
        try container.encode(downloadedAt, forKey: .downloadedAt)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(errorMessage, forKey: .errorMessage)
        try container.encode(progress, forKey: .progress)
        try container.encode(isAudioOnly, forKey: .isAudioOnly)
        try container.encode(isPaused, forKey: .isPaused)
        try container.encode(forceServer, forKey: .forceServer)
        try container.encodeIfPresent(maxHeight, forKey: .maxHeight)
        try container.encodeIfPresent(playlistId, forKey: .playlistId)
        try container.encodeIfPresent(playlistTitle, forKey: .playlistTitle)
    }

    /// The playlist this download belongs to, or `nil` when it has none (an empty id counts as none).
    public var playlist: PlaylistRef? {
        guard let playlistId, !playlistId.isEmpty else { return nil }
        return PlaylistRef(id: playlistId, title: playlistTitle ?? "")
    }

    /// Synthesises a `Video` with `localFileURL` resolved against `directory`, suitable for
    /// `PlaybackViewModel.load(video:)`. Returns `nil` unless the download is complete.
    public func video(in directory: URL) -> Video? {
        guard status == .complete else { return nil }
        var v = Video(
            id: videoId,
            title: title,
            channelTitle: channelTitle,
            thumbnailURL: thumbnailURL,
            duration: duration
        )
        v.localFileURL = directory.appendingPathComponent(fileName)
        return v
    }
}

// MARK: - DownloadStore

/// Persistent in-app registry of downloaded videos.
///
/// Downloaded MP4s are stored under `Documents/OurTubeDownloads/<videoId>.mp4`.
/// A JSON manifest (`manifest.json` in the same directory) records metadata for
/// each download so the `DownloadsView` can display title, thumbnail, and duration
/// without opening each MP4.
///
/// `VideoDownloadService` calls `upsert(_:)`, `setProgress`, `setStatus` and `finalize`.
/// `DownloadsView` calls `remove(videoId:)` when the user swipes to delete.
/// `PlaybackViewModel+Loading` reads `Video.localFileURL` (populated by
/// `video(for:)`) to skip the network fetch entirely.
@Observable
@MainActor
public final class DownloadStore {
    public static let shared = DownloadStore()

    public private(set) var entries: [DownloadedVideo] = []
    public private(set) var persistenceError: String?
    public private(set) var manifestReadable = true

    struct FileOperations {
        var read: (URL) throws -> Data = { try Data(contentsOf: $0) }
        var write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
        var writeReceipt: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
        var moveFinal: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
        var remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    }

    /// Written before the final rename; file identity distinguishes our media from a conflicting file.
    private struct FinalizationReceipt: Codable {
        let fileName: String
        let partialName: String
        let fileNumber: UInt64
        let systemNumber: UInt64
    }

    @ObservationIgnored private let fileOperations: FileOperations

    public let downloadsDirectory: URL

    private var manifestURL: URL {
        downloadsDirectory.appendingPathComponent("manifest.json")
    }

    /// `Documents/OurTubeDownloads`. Nonisolated so the background `URLSession` delegate can
    /// compute the staging directory without hopping to the main actor.
    nonisolated public static var defaultDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OurTubeDownloads")
    }

    private convenience init() {
        if ProcessInfo.processInfo.arguments.contains(DownloadTuning.resetLaunchArgument) {
            try? FileManager.default.removeItem(at: Self.defaultDirectory)
        }
        self.init(directory: Self.defaultDirectory)
    }

    /// Where finished background transfers and per-video job records wait for post-processing.
    public var staging: DownloadStaging {
        DownloadStaging(root: downloadsDirectory.appendingPathComponent("Staging", isDirectory: true))
    }

    /// Creates a store rooted at `directory` (tests inject a temp directory).
    public convenience init(directory: URL) {
        self.init(directory: directory, fileOperations: FileOperations())
    }

    init(directory: URL, fileOperations: FileOperations) {
        downloadsDirectory = directory
        self.fileOperations = fileOperations
        loadManifest()
        if manifestReadable { reconcile() }
    }

    // MARK: - Public API

    /// The on-disk file name for a downloaded video.
    /// Percent-encodes the `videoId` to guarantee a 1-to-1 mapping between any
    /// video ID and its filename — avoids the theoretical collision that could
    /// occur when two IDs differ only in special characters stripped by a
    /// character-filter approach.
    public func fileName(for videoId: String) -> String {
        let encoded = videoId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? videoId
        return "\(encoded).mp4"
    }

    /// The on-disk destination for a downloaded video.
    public func destinationURL(for videoId: String) -> URL {
        downloadsDirectory.appendingPathComponent(fileName(for: videoId))
    }

    /// Resolves an entry's file against the current downloads directory.
    public func fileURL(for entry: DownloadedVideo) -> URL {
        downloadsDirectory.appendingPathComponent(entry.fileName)
    }

    /// A playable `Video` for `entry`, or `nil` unless the download is complete.
    public func video(for entry: DownloadedVideo) -> Video? {
        entry.video(in: downloadsDirectory)
    }

    public func entry(for videoId: String) -> DownloadedVideo? {
        entries.first { $0.videoId == videoId }
    }

    /// Adds or replaces a download record and persists the manifest.
    @discardableResult
    public func upsert(_ entry: DownloadedVideo) -> Bool {
        guard manifestReadable else { return false }
        let previous = entries
        if let index = entries.firstIndex(where: { $0.videoId == entry.videoId }) {
            if entry.status == .queued {
                entries.remove(at: index)
                entries.append(entry)
            } else {
                entries[index] = entry
            }
        } else {
            entries.append(entry)
        }
        guard saveManifest() else {
            entries = previous
            return false
        }
        return true
    }

    /// Updates in-flight progress (0…1). Not persisted: progress is meaningless across launches.
    public func setProgress(videoId: String, progress: Double) {
        guard let index = entries.firstIndex(where: { $0.videoId == videoId }) else { return }
        entries[index].progress = min(max(progress, 0), 1)
    }

    /// Updates the live transfer figures shown on the row. Not persisted.
    public func setTransferStats(videoId: String, bytesPerSecond: Double, received: Int64, expected: Int64) {
        guard let index = entries.firstIndex(where: { $0.videoId == videoId }) else { return }
        entries[index].bytesPerSecond = bytesPerSecond
        entries[index].bytesReceived = received
        entries[index].bytesExpected = expected
    }

    /// Marks a running download as paused/resumed by the user and persists it.
    public func setPaused(videoId: String, _ paused: Bool) {
        guard manifestReadable, let index = entries.firstIndex(where: { $0.videoId == videoId }),
            entries[index].status == .downloading
        else { return }
        let previous = entries[index]
        entries[index].isPaused = paused
        if paused { entries[index].bytesPerSecond = 0 }
        if !saveManifest() { entries[index] = previous }
    }

    @discardableResult
    public func setStatus(videoId: String, status: DownloadedVideo.Status, error: String? = nil) -> Bool {
        guard manifestReadable, let index = entries.firstIndex(where: { $0.videoId == videoId }) else { return false }
        let previous = entries[index]
        entries[index].status = status
        entries[index].errorMessage = error
        if status != .downloading {
            entries[index].isPaused = false
            entries[index].bytesPerSecond = 0
        }
        if status == .complete { entries[index].progress = 1 }
        guard saveManifest() else {
            entries[index] = previous
            return false
        }
        return true
    }

    /// Moves a finished temp file into the downloads directory and marks the entry complete.
    /// The status flips to `.complete` only after the final file is in place.
    /// Returns `false` on failure, preserving the media and recovery receipt where possible.
    @discardableResult
    public func finalize(videoId: String, from tempURL: URL) -> Bool {
        guard let entry = entry(for: videoId) else { return false }
        let fm = FileManager.default
        let finalURL = downloadsDirectory.appendingPathComponent(entry.fileName)
        let partialURL = downloadsDirectory.appendingPathComponent("\(UUID().uuidString).partial")
        var preservingFinalization = false
        do {
            try ensureDirectory()
            try fm.moveItem(at: tempURL, to: partialURL)
            if fm.fileExists(atPath: finalURL.path) {
                throw CocoaError(.fileWriteFileExists)
            }
            preservingFinalization = true
            let receiptURL = finalizationReceiptURL(videoId: videoId)
            try fm.createDirectory(at: receiptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard try fileIdentity(at: receiptURL) == nil,
                let identity = try fileIdentity(at: partialURL)
            else { throw CocoaError(.fileWriteFileExists) }
            let receipt = FinalizationReceipt(
                fileName: entry.fileName, partialName: partialURL.lastPathComponent,
                fileNumber: identity.fileNumber, systemNumber: identity.systemNumber)
            try fileOperations.writeReceipt(JSONEncoder().encode(receipt), receiptURL)
            try fileOperations.moveFinal(partialURL, finalURL)
        } catch {
            downloadStoreLog.error(
                "finalize failed for \(videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            if preservingFinalization {
                report(error, action: "finish the download")
            } else {
                setStatus(videoId: videoId, status: .failed, error: error.localizedDescription)
            }
            return false
        }
        guard let index = entries.firstIndex(where: { $0.videoId == videoId }) else { return false }
        entries[index].status = .complete
        entries[index].errorMessage = nil
        entries[index].isPaused = false
        entries[index].bytesPerSecond = 0
        entries[index].progress = 1
        return saveManifest()
    }

    /// Deletes the MP4 file and removes the record from the manifest.
    @discardableResult
    public func remove(videoId: String) -> Bool {
        guard manifestReadable, let entry = entry(for: videoId) else { return false }
        do {
            try removeIfPresent(fileURL(for: entry))
            try removeIfPresent(staging.directory(for: videoId))
        } catch {
            report(error, action: "delete the download")
            return false
        }
        let previous = entries
        entries.removeAll { $0.videoId == videoId }
        guard saveManifest() else {
            entries = previous
            return false
        }
        return true
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileOperations.remove(url)
        } catch {
            let nsError = error as NSError
            guard nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError else {
                throw error
            }
        }
    }

    // MARK: - Reconcile

    /// Repairs state left over from a previous launch without deleting recoverable media.
    /// Queued / downloading / merging entries are deliberately left alone: with a background
    /// `URLSession` they may still be running or fully staged. `VideoDownloadService` decides
    /// their fate after asking the session for its live tasks.
    func reconcile(persist: Bool = true) {
        let fm = FileManager.default
        var changed = false
        for index in entries.indices {
            switch entries[index].status {
            case .complete:
                let path = downloadsDirectory.appendingPathComponent(entries[index].fileName).path
                if !fm.fileExists(atPath: path) {
                    entries[index].status = .failed
                    entries[index].errorMessage = "File missing"
                    changed = true
                }
            case .queued, .downloading, .merging:
                do {
                    if try recoverFinalizedFile(for: entries[index]) {
                        entries[index].status = .complete
                        entries[index].errorMessage = nil
                        entries[index].isPaused = false
                        entries[index].progress = 1
                        changed = true
                    }
                } catch {
                    report(error, action: "recover the download library")
                    return
                }
            case .failed:
                break
            }
        }
        if changed && persist { saveManifest() }
    }

    private func finalizationReceiptURL(videoId: String) -> URL {
        staging.directory(for: videoId).appendingPathComponent("finalization.json")
    }

    private func fileIdentity(at url: URL) throws -> (fileNumber: UInt64, systemNumber: UInt64)? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError { return nil }
            throw error
        }
        guard let file = attributes[.systemFileNumber] as? NSNumber,
            let system = attributes[.systemNumber] as? NSNumber
        else { throw CocoaError(.fileReadUnknown) }
        return (file.uint64Value, system.uint64Value)
    }

    private func recoverFinalizedFile(for entry: DownloadedVideo) throws -> Bool {
        let receiptURL = finalizationReceiptURL(videoId: entry.videoId)
        guard try fileIdentity(at: receiptURL) != nil else { return false }
        let receipt = try JSONDecoder().decode(FinalizationReceipt.self, from: Data(contentsOf: receiptURL))
        guard receipt.fileName == entry.fileName,
            receipt.partialName == URL(fileURLWithPath: receipt.partialName).lastPathComponent
        else { throw CocoaError(.fileReadCorruptFile) }
        let partial = downloadsDirectory.appendingPathComponent(receipt.partialName)
        let final = fileURL(for: entry)
        func matches(_ identity: (fileNumber: UInt64, systemNumber: UInt64)?) -> Bool {
            identity?.fileNumber == receipt.fileNumber && identity?.systemNumber == receipt.systemNumber
        }
        if matches(try fileIdentity(at: final)) { return true }
        guard try fileIdentity(at: final) == nil, matches(try fileIdentity(at: partial)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try fileOperations.moveFinal(partial, final)
        return true
    }

    // MARK: - Persistence

    private func loadManifest(allowMissing: Bool = true) {
        do {
            let data = try fileOperations.read(manifestURL)
            entries = try JSONDecoder().decode([DownloadedVideo].self, from: data)
            manifestReadable = true
            persistenceError = nil
        } catch {
            let nsError = error as NSError
            if allowMissing && nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: manifestURL.path)
                } catch {
                    let attributesError = error as NSError
                    if attributesError.domain == NSCocoaErrorDomain
                        && attributesError.code == NSFileReadNoSuchFileError
                    {
                        manifestReadable = true
                        persistenceError = nil
                        return
                    }
                }
            }
            manifestReadable = false
            report(error, action: "read the download library")
            persistenceError =
                "Could not read the download library: \(error.localizedDescription). "
                + "Restore manifest.json from a backup in \(downloadsDirectory.path), then retry. "
                + "Existing media files have been left in that folder."
        }
    }

    @discardableResult
    private func saveManifest() -> Bool {
        guard manifestReadable else { return false }
        do {
            try ensureDirectory()
            let data = try JSONEncoder().encode(entries)
            try fileOperations.write(data, manifestURL)
            persistenceError = nil
            return true
        } catch {
            report(error, action: "save the download library")
            return false
        }
    }

    /// Retry after restoring access to the manifest; the original is never replaced on read failure.
    public func retryPersistence() {
        if !manifestReadable {
            loadManifest(allowMissing: false)
        }
        guard manifestReadable else { return }
        persistenceError = nil
        reconcile(persist: false)
        if persistenceError == nil { _ = saveManifest() }
    }

    private func report(_ error: Error, action: String) {
        downloadStoreLog.error("Could not \(action, privacy: .public): \(error.localizedDescription, privacy: .public)")
        persistenceError =
            "Could not \(action): \(error.localizedDescription). Check device storage and try again. "
            + "Existing files are kept where possible; check the Downloads folder before removing anything."
    }

    /// Creates the downloads directory and excludes it from iCloud/device backup.
    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        var dir = downloadsDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }
}
