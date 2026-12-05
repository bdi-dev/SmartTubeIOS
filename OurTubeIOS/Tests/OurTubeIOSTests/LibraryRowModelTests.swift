import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("LibraryRowModel")
struct LibraryRowModelTests {
    private func model(
        duration: Double? = 720,
        size: Int64? = 340_000_000,
        audioOnly: Bool = false,
        location: LibraryRowModel.Location = .device,
        state: LibraryRowModel.State = .ready,
        kept: Bool = false
    ) -> LibraryRowModel {
        LibraryRowModel(
            videoId: "abc", title: "Title", channelTitle: "Channel", durationSeconds: duration,
            sizeBytes: size, isAudioOnly: audioOnly, location: location, state: state, isKeptOnNAS: kept)
    }

    @Test("complete device item")
    func completeLabel() {
        #expect(model().accessibilityLabel == "Title, Channel, 12 minutes, 340 MB")
    }

    @Test("in-progress item includes percent")
    func progressLabel() {
        let label = model(size: nil, state: .downloading(progress: 0.45, isPaused: false)).accessibilityLabel
        #expect(label == "Title, Channel, 12 minutes, downloading, 45 percent")
        let paused = model(size: nil, state: .downloading(progress: 0.45, isPaused: true)).accessibilityLabel
        #expect(paused.hasSuffix("paused at 45 percent"))
    }

    @Test("NAS kept item says kept on NAS")
    func keptLabel() {
        let item = model(location: .nas, kept: true)
        #expect(item.accessibilityLabel == "Title, Channel, 12 minutes, 340 MB, kept on NAS")
        #expect(item.accessibilityValue == "Kept on NAS")
        #expect(model(location: .nas).accessibilityValue.isEmpty)
    }

    @Test("missing duration or size is omitted without stray commas")
    func missingParts() {
        #expect(model(duration: nil, size: nil).accessibilityLabel == "Title, Channel")
        #expect(model(duration: 0, size: 0).accessibilityLabel == "Title, Channel")
        #expect(model(size: nil).accessibilityLabel == "Title, Channel, 12 minutes")
    }

    @Test("empty channel title leaves no stray comma")
    func emptyChannel() {
        let item = LibraryRowModel(videoId: "a", title: "T", channelTitle: "", location: .device)
        #expect(item.accessibilityLabel == "T")
    }

    @Test("audio only is spoken")
    func audioOnly() {
        #expect(model(audioOnly: true).accessibilityLabel == "Title, Channel, 12 minutes, 340 MB, audio only")
    }

    @Test("failed item includes the error")
    func failed() {
        let withMessage = model(size: nil, state: .failed(message: "Server error")).accessibilityLabel
        #expect(withMessage.hasSuffix("failed: Server error"))
        #expect(model(size: nil, state: .failed(message: nil)).accessibilityLabel.hasSuffix(", failed"))
        #expect(model(size: nil, state: .failed(message: "")).accessibilityLabel.hasSuffix(", failed"))
    }

    @Test("queued and merging are spoken")
    func queuedMerging() {
        #expect(model(size: nil, state: .queued).accessibilityLabel.hasSuffix("queued"))
        #expect(model(size: nil, state: .merging).accessibilityLabel.hasSuffix("merging"))
    }

    @Test("durations speak hours, minutes and seconds")
    func durations() {
        #expect(model(duration: 30, size: nil).accessibilityLabel == "Title, Channel, 30 seconds")
        #expect(model(duration: 3_900, size: nil).accessibilityLabel == "Title, Channel, 1 hour, 5 minutes")
    }

    @Test("progress is clamped")
    func clamp() {
        #expect(LibraryRowModel.percent(1.7) == 100)
        #expect(LibraryRowModel.percent(-0.2) == 0)
    }

    @Test("every tappable control is at least 44 points")
    func minimumTarget() {
        #expect(LibraryRowModel.minimumTarget == 44)
    }

    @Test("available actions by state and location")
    func actions() {
        #expect(model().availableActions == [.play, .delete])
        #expect(model(location: .nas).availableActions == [.play, .downloadToDevice, .keep, .delete])
        #expect(model(location: .nas, kept: true).availableActions == [.play, .downloadToDevice, .unkeep, .delete])
        #expect(model(location: .deviceAndNAS).availableActions == [.play, .keep, .delete])
        #expect(model(state: .downloading(progress: 0.1, isPaused: false)).availableActions == [.pause, .delete])
        #expect(model(state: .downloading(progress: 0.1, isPaused: true)).availableActions == [.resume, .delete])
        #expect(model(state: .failed(message: nil)).availableActions == [.retry, .delete])
        #expect(model(state: .queued).availableActions == [.delete])
    }

    @Test("built from a DownloadedVideo")
    func fromDownload() {
        var entry = DownloadedVideo(
            videoId: "v1", title: "T", channelTitle: "C", thumbnailURL: nil, duration: 0,
            fileName: "v1.mp4", downloadedAt: Date(timeIntervalSince1970: 0), status: .downloading,
            progress: 0.5, isAudioOnly: true)
        entry.isPaused = true
        let item = LibraryRowModel(download: entry, sizeBytes: 10)
        #expect(item.location == .device)
        #expect(item.durationSeconds == nil)
        #expect(item.isAudioOnly)
        #expect(item.state == .downloading(progress: 0.5, isPaused: true))
        #expect(item.id == "v1")
    }
}
