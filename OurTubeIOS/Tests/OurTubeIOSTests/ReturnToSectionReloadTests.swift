import Foundation
import Testing
import os

@testable import InnerTubeKit
@testable import OurTubeIOSCore

// The Home screen publishes its auth token again every time it reappears. That must not reload a
// section that is already showing recent content. No network, no sleeps.

@MainActor
@Suite("Returning to a Home section")
struct ReturnToSectionReloadTests {
    private let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSinceReferenceDate: 0))

    private func loaded(_ type: BrowseSection.SectionType, api: MockInnerTubeAPI) async -> BrowseViewModel {
        let clock = clock
        let section = BrowseSection(type: type)
        let vm = BrowseViewModel(api: api, initialSection: section, now: { clock.withLock { $0 } })
        await vm.updateAuthToken("token")
        await vm.waitForPendingLoad()
        api.calls = []
        return vm
    }

    private func mock() -> MockInnerTubeAPI {
        let api = MockInnerTubeAPI()
        let videos = [Video(id: "a", title: "A", channelTitle: "c")]
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: videos)
        api.historyResult = VideoGroup(title: "History", videos: videos)
        return api
    }

    private func reappear(_ vm: BrowseViewModel, token: String = "token", session: Int = 0) async {
        await vm.updateAuthToken(token, session: session)
        await vm.waitForPendingLoad()
    }

    /// The recorded calls that read content (setting the token is recorded too).
    private func fetches(_ api: MockInnerTubeAPI) -> [MockInnerTubeAPI.Call] {
        api.calls.filter { $0.method.hasPrefix("fetch") }
    }

    @Test("Recent content is kept")
    func keepsRecentContent() async {
        let api = mock()
        let vm = await loaded(.subscriptions, api: api)
        await reappear(vm)
        #expect(fetches(api).isEmpty)
        #expect(!vm.videoGroups.isEmpty)
    }

    @Test("Stale content is reloaded")
    func reloadsStaleContent() async {
        let api = mock()
        let vm = await loaded(.subscriptions, api: api)
        let age = BrowseViewModel.feedStaleAfter
        clock.withLock { $0 += age }
        await reappear(vm)
        #expect(!fetches(api).isEmpty)
    }

    @Test("A renewed token keeps content")
    func keepsContentOnTokenRenewal() async {
        let api = mock()
        let vm = await loaded(.subscriptions, api: api)
        await reappear(vm, token: "renewed")
        #expect(fetches(api).isEmpty)
    }

    @Test("A new sign-in reloads")
    func reloadsOnNewSignIn() async {
        let api = mock()
        let vm = await loaded(.subscriptions, api: api)
        await reappear(vm, token: "other", session: 1)
        #expect(!fetches(api).isEmpty)
    }

    @Test("An empty group is retried")
    func retriesEmptyGroup() async {
        let api = MockInnerTubeAPI()
        let vm = await loaded(.music, api: api)
        await reappear(vm)
        #expect(!fetches(api).isEmpty)
    }

    @Test("An empty result is retried")
    func retriesEmptyResult() async {
        let api = MockInnerTubeAPI()
        let vm = await loaded(.subscriptions, api: api)
        await reappear(vm)
        #expect(!fetches(api).isEmpty)
    }

    @Test("History always reloads")
    func reloadsHistory() async {
        let api = mock()
        let vm = await loaded(.history, api: api)
        await reappear(vm)
        #expect(!fetches(api).isEmpty)
    }
}
