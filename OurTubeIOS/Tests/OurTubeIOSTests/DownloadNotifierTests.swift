import Foundation
import Testing
import os

@testable import OurTubeIOS

private final class FakePoster: DownloadNotifying, @unchecked Sendable {
    private struct State {
        var requests = 0
        var posted: [DownloadNotification] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var requests: Int { state.withLock { $0.requests } }
    var posted: [DownloadNotification] { state.withLock { $0.posted } }

    // Reason: protocol witness must stay async.
    // swiftlint:disable:next async_without_await
    func requestAuthorization() async { state.withLock { $0.requests += 1 } }
    // Reason: protocol witness must stay async.
    // swiftlint:disable:next async_without_await
    func post(_ notification: DownloadNotification) async { state.withLock { $0.posted.append(notification) } }
}

@Suite("DownloadNotifier")
@MainActor
struct DownloadNotifierTests {

    @Test("Nothing is posted while the app is active")
    func silentWhenActive() async {
        let poster = FakePoster()
        let notifier = DownloadNotifier(poster: poster, appIsActive: { true })
        await notifier.handle(.completed(videoId: "a", title: "A video"))
        #expect(poster.posted.isEmpty)
    }

    @Test("A completed download in the background is announced by title")
    func completedInBackground() async {
        let poster = FakePoster()
        let notifier = DownloadNotifier(poster: poster, appIsActive: { false })
        await notifier.handle(.completed(videoId: "a", title: "A video"))
        #expect(poster.posted.map(\.title) == ["A video saved"])
        #expect(poster.posted.first?.videoId == "a")
    }

    @Test("A failed download names the video and carries the message")
    func failedInBackground() async {
        let poster = FakePoster()
        let notifier = DownloadNotifier(poster: poster, appIsActive: { false })
        await notifier.handle(.failed(videoId: "a", title: "A video", message: "No space"))
        #expect(poster.posted == [DownloadNotification(videoId: "a", title: "Failed: A video", body: "No space")])
    }

    @Test("Permission is requested once")
    func permissionOnce() async {
        let poster = FakePoster()
        let notifier = DownloadNotifier(poster: poster, appIsActive: { true })
        await notifier.requestPermissionOnce()
        await notifier.requestPermissionOnce()
        #expect(poster.requests == 1)
    }
}
