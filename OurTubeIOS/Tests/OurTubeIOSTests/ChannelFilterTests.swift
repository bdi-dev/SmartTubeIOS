import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

@Suite("Channel filter")
struct ChannelFilterTests {

    private let channels = [
        Channel(id: "1", title: "Apple Tech"),
        Channel(id: "2", title: "Banana Stand"),
        Channel(id: "3", title: "Crème Brûlée Kitchen"),
        Channel(id: "4", title: "Tech Talks Daily"),
    ]

    private func ids(_ query: String) -> [String] {
        ChannelFilter.matching(channels, query: query).map(\.id)
    }

    @Test func blankQueryReturnsInputUnchanged() {
        #expect(ids("") == ["1", "2", "3", "4"])
    }

    @Test func whitespaceOnlyQueryReturnsInputUnchanged() {
        #expect(ids("   \t ") == ["1", "2", "3", "4"])
    }

    @Test func matchIsCaseInsensitive() {
        #expect(ids("tECH") == ["1", "4"])
    }

    @Test func matchIsAccentInsensitive() {
        #expect(ids("creme") == ["3"])
        #expect(ids("BRULEE") == ["3"])
    }

    @Test func everyWordMustMatchInAnyOrder() {
        #expect(ids("tech apple") == ["1"])
        #expect(ids("apple tech") == ["1"])
        #expect(ids("talks tech") == ["4"])
    }

    @Test func noMatchGivesEmpty() {
        #expect(ids("zebra").isEmpty)
    }

    @Test func orderIsPreserved() {
        #expect(ids("t") == ["1", "2", "3", "4"])
    }
}
