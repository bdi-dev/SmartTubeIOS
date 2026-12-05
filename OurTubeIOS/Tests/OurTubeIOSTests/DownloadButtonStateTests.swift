import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("DownloadButtonState")
struct DownloadButtonStateTests {
    @Test("status maps to state")
    func mapping() {
        #expect(DownloadButtonState(status: nil) == .idle)
        #expect(DownloadButtonState(status: .queued) == .queued)
        #expect(DownloadButtonState(status: .merging) == .merging)
        #expect(DownloadButtonState(status: .complete) == .complete)
        #expect(DownloadButtonState(status: .failed) == .failed)
        #expect(
            DownloadButtonState(status: .downloading, progress: 0.4, isPaused: true)
                == .downloading(progress: 0.4, isPaused: true))
    }

    @Test("progress is clamped to 0...1")
    func clamped() {
        #expect(
            DownloadButtonState(status: .downloading, progress: 3) == .downloading(progress: 1, isPaused: false))
        #expect(
            DownloadButtonState(status: .downloading, progress: -1) == .downloading(progress: 0, isPaused: false))
    }

    @Test("progress and pause are ignored outside downloading")
    func ignoredOutsideDownloading() {
        #expect(DownloadButtonState(status: .complete, progress: 0.5, isPaused: true) == .complete)
        #expect(DownloadButtonState(status: .queued, progress: 0.5) == .queued)
    }

    @Test("only idle and failed can start a download")
    func canStart() {
        let all: [DownloadedVideo.Status?] = [nil, .queued, .downloading, .merging, .complete, .failed]
        let startable = all.filter { DownloadButtonState(status: $0).canStartDownload }
        #expect(startable.count == 2)
        #expect(DownloadButtonState(status: nil).canStartDownload)
        #expect(DownloadButtonState(status: .failed).canStartDownload)
    }

    @Test("in-flight states")
    func inFlight() {
        #expect(DownloadButtonState(status: .queued).isInFlight)
        #expect(DownloadButtonState(status: .downloading).isInFlight)
        #expect(DownloadButtonState(status: .merging).isInFlight)
        #expect(!DownloadButtonState(status: .complete).isInFlight)
        #expect(!DownloadButtonState(status: nil).isInFlight)
        #expect(!DownloadButtonState(status: .failed).isInFlight)
    }

    @Test("inert mapping")
    func inert() {
        #expect(!DownloadButtonState.idle.isInert(hasOpenAction: false))
        #expect(!DownloadButtonState.failed.isInert(hasOpenAction: false))
        #expect(DownloadButtonState.queued.isInert(hasOpenAction: true))
        #expect(DownloadButtonState.merging.isInert(hasOpenAction: true))
        #expect(DownloadButtonState.downloading(progress: 0.3, isPaused: false).isInert(hasOpenAction: true))
        #expect(!DownloadButtonState.downloading(progress: 0.3, isPaused: true).isInert(hasOpenAction: false))
        #expect(DownloadButtonState.complete.isInert(hasOpenAction: false))
        #expect(!DownloadButtonState.complete.isInert(hasOpenAction: true))
    }

    @Test("accessibility text")
    func spoken() {
        let downloading = DownloadButtonState(status: .downloading, progress: 0.456)
        #expect(downloading.accessibilityLabel == "Downloading")
        #expect(downloading.accessibilityValue == "46 percent")
        #expect(DownloadButtonState(status: .downloading, isPaused: true).accessibilityLabel == "Download paused")
        #expect(DownloadButtonState(status: nil).accessibilityValue.isEmpty)
        #expect(DownloadButtonState(status: .failed).accessibilityLabel == "Download failed, retry")
    }
}
