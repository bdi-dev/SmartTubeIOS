import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

// MARK: - DownloadStore tests
//
// Covers the destinationURL guarantee introduced in task #224:
//   - Percent-encoding produces a bijective mapping (no two distinct videoIds
//     can produce the same filename).
//   - Standard YouTube 11-char IDs pass through unchanged (no encoding needed).
// and the status / relative-path / reconcile behaviour of the personal downloads library.

private func makeTempDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("DownloadStoreTests-\(UUID().uuidString)", isDirectory: true)
}

private func makeEntry(
    _ id: String, status: DownloadedVideo.Status = .queued, fileName: String? = nil
) -> DownloadedVideo {
    DownloadedVideo(
        videoId: id, title: "T", channelTitle: "C", thumbnailURL: nil, duration: 10,
        fileName: fileName ?? "\(id).mp4", downloadedAt: Date(timeIntervalSince1970: 1000),
        status: status)
}

@Suite("DownloadStore – destinationURL")
@MainActor
struct DownloadStoreDestinationURLTests {

    @Test("Standard YouTube IDs are unchanged after percent-encoding")
    func standardYouTubeIdUnchanged() {
        let store = DownloadStore(directory: makeTempDirectory())
        let url = store.destinationURL(for: "dQw4w9WgXcQ")
        #expect(url.lastPathComponent.hasSuffix(".mp4"))
        #expect(url.lastPathComponent.contains("dQw4w9WgXcQ"))
    }

    @Test("Two distinct IDs never produce the same destination URL")
    func distinctIDsProduceDistinctURLs() {
        let store = DownloadStore(directory: makeTempDirectory())
        let url1 = store.destinationURL(for: "abc123")
        let url2 = store.destinationURL(for: "abc-123")
        #expect(url1 != url2, "Distinct video IDs must map to distinct file URLs")
    }

    @Test("destinationURL is deterministic for the same videoId")
    func deterministicURL() {
        let store = DownloadStore(directory: makeTempDirectory())
        #expect(store.destinationURL(for: "testVideo123") == store.destinationURL(for: "testVideo123"))
    }
}

@Suite("DownloadStore – status, paths and reconcile")
@MainActor
struct DownloadStoreLifecycleTests {

    @Test("Old manifest with absolute fileURL and no status decodes as complete")
    func oldManifestDecode() throws {
        let json = """
            [{"videoId":"abc","title":"T","channelTitle":"C","duration":42,
              "fileURL":"file:///old/container/OurTubeDownloads/abc.mp4",
              "downloadedAt":0}]
            """
        let decoded = try JSONDecoder().decode([DownloadedVideo].self, from: Data(json.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].fileName == "abc.mp4")
        #expect(decoded[0].status == .complete)
    }

    @Test("The request options survive a round trip; an old entry decodes without them")
    func requestOptionsDecode() throws {
        let json = """
            {"videoId":"x","title":"T","channelTitle":"C","duration":1,"fileName":"x.mp4",
             "downloadedAt":1000,"status":"queued"}
            """
        let old = try JSONDecoder().decode(DownloadedVideo.self, from: Data(json.utf8))
        #expect(old.maxHeight == nil)
        #expect(old.forceServer == false)

        let entry = DownloadedVideo(
            videoId: "y", title: "T", channelTitle: "C", thumbnailURL: nil, duration: 1, fileName: "y.mp4",
            downloadedAt: Date(timeIntervalSince1970: 1000), forceServer: true, maxHeight: 720)
        let decoded = try JSONDecoder().decode(DownloadedVideo.self, from: JSONEncoder().encode(entry))
        #expect(decoded.maxHeight == 720)
        #expect(decoded.forceServer)
    }

    @Test("Old manifest on disk loads and resolves against the current directory")
    func oldManifestResolvesAgainstCurrentDirectory() throws {
        let dir = makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("abc.mp4"))
        let json = """
            [{"videoId":"abc","title":"T","channelTitle":"C","duration":42,
              "fileURL":"file:///gone/abc.mp4","downloadedAt":0}]
            """
        try Data(json.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        let store = DownloadStore(directory: dir)
        let entry = try #require(store.entry(for: "abc"))
        #expect(entry.status == .complete)
        #expect(store.video(for: entry)?.localFileURL == dir.appendingPathComponent("abc.mp4"))
    }

    @Test("finalize marks complete only after the file exists")
    func finalizeCompletesAfterMove() throws {
        let dir = makeTempDirectory()
        let store = DownloadStore(directory: dir)
        let name = store.fileName(for: "vid1")
        store.upsert(makeEntry("vid1", status: .merging, fileName: name))
        #expect(store.entry(for: "vid1")?.status == .merging)

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try Data("video".utf8).write(to: temp)
        #expect(store.finalize(videoId: "vid1", from: temp))

        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        #expect(store.entry(for: "vid1")?.status == .complete)
        #expect(store.video(for: try #require(store.entry(for: "vid1")))?.localFileURL != nil)
    }

    @Test("finalize with a missing temp file fails and never marks complete")
    func finalizeFailureDoesNotComplete() throws {
        let dir = makeTempDirectory()
        let store = DownloadStore(directory: dir)
        store.upsert(makeEntry("vid2", status: .merging))
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).mp4")
        #expect(!store.finalize(videoId: "vid2", from: missing))
        #expect(store.entry(for: "vid2")?.status == .failed)
        #expect(store.video(for: try #require(store.entry(for: "vid2"))) == nil)
    }

    @Test("reconcile marks a complete entry with a missing file as failed")
    func reconcileMissingFile() throws {
        let dir = makeTempDirectory()
        let first = DownloadStore(directory: dir)
        first.upsert(makeEntry("gone", status: .complete))
        let second = DownloadStore(directory: dir)
        #expect(second.entry(for: "gone")?.status == .failed)
    }

    @Test("reconcile leaves in-flight entries and partial files alone")
    func reconcileKeepsInFlightAndPartial() throws {
        let dir = makeTempDirectory()
        let first = DownloadStore(directory: dir)
        for (id, status) in [
            ("q", DownloadedVideo.Status.queued), ("d", .downloading), ("m", .merging),
        ] {
            first.upsert(makeEntry(id, status: status))
        }
        let partial = dir.appendingPathComponent("busy.partial")
        try Data("p".utf8).write(to: partial)
        #expect(FileManager.default.fileExists(atPath: partial.path))

        let second = DownloadStore(directory: dir)
        #expect(second.entry(for: "q")?.status == .queued)
        #expect(second.entry(for: "d")?.status == .downloading)
        #expect(second.entry(for: "m")?.status == .merging)
        #expect(second.entry(for: "d")?.errorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("remove deletes the entry's staging directory")
    func removeDeletesStaging() throws {
        let store = DownloadStore(directory: makeTempDirectory())
        store.upsert(makeEntry("st", status: .downloading))
        let plan = DownloadPlan(parts: [.init(part: .muxed, url: URL(string: "https://x.test/a")!, userAgent: "UA")])
        try store.staging.save(DownloadJob(videoId: "st", plan: plan))
        #expect(FileManager.default.fileExists(atPath: store.staging.directory(for: "st").path))
        store.remove(videoId: "st")
        #expect(!FileManager.default.fileExists(atPath: store.staging.directory(for: "st").path))
    }
}

@Suite("DownloadStore persistence failures")
@MainActor
struct DownloadStorePersistenceTests {
    private let failure = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)

    @Test("Corrupt manifests and media are preserved until the manifest is repaired")
    func corruptManifest() throws {
        let dir = makeTempDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = dir.appendingPathComponent("manifest.json")
        let original = Data("corrupt".utf8)
        try original.write(to: manifest)
        let media = dir.appendingPathComponent("existing.mp4")
        try Data("media".utf8).write(to: media)
        let store = DownloadStore(directory: dir)
        #expect(!store.manifestReadable)
        #expect(store.persistenceError != nil)
        #expect(!store.upsert(makeEntry("new")))
        store.retryPersistence()
        #expect(try Data(contentsOf: manifest) == original)
        #expect(try Data(contentsOf: media) == Data("media".utf8))
        try JSONEncoder().encode([makeEntry("existing", status: .complete)]).write(to: manifest)
        store.retryPersistence()
        #expect(store.manifestReadable)
        #expect(store.persistenceError == nil)
        #expect(store.entry(for: "existing")?.status == .complete)
    }

    @Test("Read failures do not replace the original manifest")
    func readFailure() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing"))
        let manifest = dir.appendingPathComponent("manifest.json")
        let bytes = try Data(contentsOf: manifest)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.read = { _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.manifestReadable)
        #expect(store.persistenceError != nil)
        #expect(!store.upsert(makeEntry("new")))
        #expect(try Data(contentsOf: manifest) == bytes)
    }

    @Test("A missing-file read error cannot overwrite a manifest that still exists")
    func falseMissingError() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing"))
        let manifest = dir.appendingPathComponent("manifest.json")
        let bytes = try Data(contentsOf: manifest)
        var operations = DownloadStore.FileOperations()
        operations.read = { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError) }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.manifestReadable)
        #expect(!store.upsert(makeEntry("new")))
        #expect(try Data(contentsOf: manifest) == bytes)
    }

    @Test("A failed write leaves the previous manifest and entry intact across relaunch")
    func writeFailure() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing"))
        let manifest = dir.appendingPathComponent("manifest.json")
        let bytes = try Data(contentsOf: manifest)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.write = { _, _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.upsert(makeEntry("new")))
        #expect(store.persistenceError != nil)
        #expect(store.entry(for: "new") == nil)
        #expect(try Data(contentsOf: manifest) == bytes)
        #expect(DownloadStore(directory: dir).entry(for: "existing") != nil)
    }

    @Test("A failed deletion retains the record and file across relaunch")
    func deleteFailure() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("media".utf8).write(to: dir.appendingPathComponent("existing.mp4"))
        original.upsert(makeEntry("existing", status: .complete))
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.remove = { _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.remove(videoId: "existing"))
        #expect(store.persistenceError != nil)
        #expect(store.entry(for: "existing") != nil)
        #expect(DownloadStore(directory: dir).entry(for: "existing")?.status == .complete)
    }

    @Test("A failed completion write keeps the finished file and old manifest")
    func completionWriteFailure() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing", status: .merging))
        let manifest = dir.appendingPathComponent("manifest.json")
        let bytes = try Data(contentsOf: manifest)
        let source = dir.appendingPathComponent("finished.tmp")
        try Data("media".utf8).write(to: source)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.write = { _, _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.finalize(videoId: "existing", from: source))
        #expect(store.persistenceError != nil)
        #expect(store.entry(for: "existing")?.status == .complete)
        #expect(try Data(contentsOf: manifest) == bytes)
        #expect(try Data(contentsOf: dir.appendingPathComponent("existing.mp4")) == Data("media".utf8))
        let failingRelaunch = DownloadStore(directory: dir, fileOperations: operations)
        #expect(failingRelaunch.entry(for: "existing")?.status == .complete)
        #expect(failingRelaunch.persistenceError != nil)
        #expect(try Data(contentsOf: manifest) == bytes)
        let relaunched = DownloadStore(directory: dir)
        #expect(relaunched.persistenceError == nil)
        #expect(relaunched.entry(for: "existing")?.status == .complete)
        #expect(DownloadStore(directory: dir).entry(for: "existing")?.status == .complete)
    }

    @Test("An interrupted final move is completed from its durable receipt")
    func interruptedFinalMove() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing", status: .merging))
        let source = dir.appendingPathComponent("finished.tmp")
        try Data("media".utf8).write(to: source)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.moveFinal = { _, _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.finalize(videoId: "existing", from: source))
        #expect(store.persistenceError != nil)
        let relaunched = DownloadStore(directory: dir)
        #expect(relaunched.entry(for: "existing")?.status == .complete)
        #expect(try Data(contentsOf: dir.appendingPathComponent("existing.mp4")) == Data("media".utf8))
    }

    @Test("A failed receipt write preserves the staged job for a later retry")
    func failedReceiptWrite() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing", status: .merging))
        let plan = DownloadPlan(parts: [
            .init(part: .muxed, url: URL(string: "https://x.test/video")!, userAgent: "UA")
        ])
        try original.staging.save(DownloadJob(videoId: "existing", plan: plan))
        try Data("staged".utf8).write(to: original.staging.stagedFile(videoId: "existing", part: .muxed))
        let source = dir.appendingPathComponent("finished.tmp")
        try Data("media".utf8).write(to: source)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.writeReceipt = { _, _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.finalize(videoId: "existing", from: source))
        #expect(store.persistenceError != nil)
        let relaunched = DownloadStore(directory: dir)
        #expect(relaunched.entry(for: "existing")?.status == .merging)
        #expect(relaunched.staging.load(videoId: "existing")?.isComplete == true)
        let partial = try #require(
            FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "partial" })
        #expect(try Data(contentsOf: partial) == Data("media".utf8))
    }

    @Test("A conflicting file is never mistaken for a finalized download")
    func conflictingFinalFile() throws {
        let dir = makeTempDirectory()
        let original = DownloadStore(directory: dir)
        original.upsert(makeEntry("existing", status: .merging))
        let source = dir.appendingPathComponent("finished.tmp")
        try Data("new".utf8).write(to: source)
        var operations = DownloadStore.FileOperations()
        let failure = failure
        operations.moveFinal = { _, _ in throw failure }
        let store = DownloadStore(directory: dir, fileOperations: operations)
        #expect(!store.finalize(videoId: "existing", from: source))
        let destination = dir.appendingPathComponent("existing.mp4")
        try Data("old".utf8).write(to: destination)
        let relaunched = DownloadStore(directory: dir)
        #expect(relaunched.persistenceError != nil)
        #expect(relaunched.entry(for: "existing")?.status == .merging)
        #expect(try Data(contentsOf: destination) == Data("old".utf8))
        let partial = try #require(
            FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "partial" })
        #expect(try Data(contentsOf: partial) == Data("new".utf8))
        relaunched.retryPersistence()
        #expect(relaunched.persistenceError != nil)
    }

    @Test("Finalization never replaces an existing media file")
    func finalizePreservesExistingMedia() throws {
        let dir = makeTempDirectory()
        let store = DownloadStore(directory: dir)
        store.upsert(makeEntry("existing", status: .merging))
        let destination = dir.appendingPathComponent("existing.mp4")
        try Data("old".utf8).write(to: destination)
        let source = dir.appendingPathComponent("finished.tmp")
        try Data("new".utf8).write(to: source)
        #expect(!store.finalize(videoId: "existing", from: source))
        #expect(try Data(contentsOf: destination) == Data("old".utf8))
        let partial = try #require(
            FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "partial" })
        #expect(try Data(contentsOf: partial) == Data("new".utf8))
    }
}

@Suite("Download job records")
struct DownloadJobTests {

    @Test("Transfer IDs round-trip through taskDescription")
    func transferIDRoundTrip() {
        for part in DownloadPart.allCases {
            let id = DownloadTransferID(videoId: "a-B_c1:2", part: part)
            #expect(DownloadTransferID(taskDescription: id.taskDescription) == id)
        }
        #expect(DownloadTransferID(taskDescription: nil) == nil)
        #expect(DownloadTransferID(taskDescription: "bogus:abc") == nil)
        #expect(DownloadTransferID(taskDescription: "muxed:") == nil)
    }

    @Test("A job is complete only when every expected part is done")
    func completeness() {
        let plan = DownloadPlan(parts: [
            .init(part: .video, url: URL(string: "https://x.test/v")!, userAgent: "UA"),
            .init(part: .audio, url: URL(string: "https://x.test/a")!, userAgent: "UA"),
        ])
        var job = DownloadJob(videoId: "v", plan: plan)
        #expect(job.needsMerge)
        #expect(!job.isComplete)
        job.donePartNames.insert(.video)
        #expect(!job.isComplete)
        job.donePartNames.insert(.audio)
        #expect(job.isComplete)
    }

    @Test("Loading a job reconciles done parts with the files that exist")
    func loadReconcilesWithFiles() throws {
        let staging = DownloadStaging(root: makeTempDirectory().appendingPathComponent("Staging"))
        let plan = DownloadPlan(parts: [
            .init(part: .video, url: URL(string: "https://x.test/v")!, userAgent: "UA"),
            .init(part: .audio, url: URL(string: "https://x.test/a")!, userAgent: "UA"),
        ])
        try staging.save(DownloadJob(videoId: "v", plan: plan))
        #expect(staging.load(videoId: "v")?.donePartNames == [])
        try Data("x".utf8).write(to: staging.stagedFile(videoId: "v", part: .audio))
        #expect(staging.load(videoId: "v")?.donePartNames == [.audio])
        staging.remove(videoId: "v")
        #expect(staging.load(videoId: "v") == nil)
    }
}
