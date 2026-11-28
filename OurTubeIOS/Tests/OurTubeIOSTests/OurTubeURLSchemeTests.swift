import Foundation
import Testing

@testable import InnerTubeKit
@testable import OurTubeIOSCore

// MARK: - OurTubeURLSchemeTests (#84)

@Suite("OurTubeURLScheme.videoID(from:)")
struct OurTubeURLSchemeTests {

    @Test("ourtube://video/VIDEO_ID extracts the video ID")
    func videoPathForm() throws {
        let url = try #require(URL(string: "ourtube://video/dQw4w9WgXcQ"))
        #expect(OurTubeURLScheme.videoID(from: url) == "dQw4w9WgXcQ")
    }

    @Test("ourtube://watch?v=VIDEO_ID extracts the video ID")
    func watchQueryForm() throws {
        let url = try #require(URL(string: "ourtube://watch?v=dQw4w9WgXcQ"))
        #expect(OurTubeURLScheme.videoID(from: url) == "dQw4w9WgXcQ")
    }

    @Test("ourtube://watch?v=VIDEO_ID with extra query params still extracts the video ID")
    func watchQueryFormWithExtraParams() throws {
        let url = try #require(URL(string: "ourtube://watch?list=PL123&v=dQw4w9WgXcQ&t=30"))
        #expect(OurTubeURLScheme.videoID(from: url) == "dQw4w9WgXcQ")
    }

    @Test("a non-ourtube scheme returns nil")
    func wrongSchemeReturnsNil() throws {
        let url = try #require(URL(string: "https://video/dQw4w9WgXcQ"))
        #expect(OurTubeURLScheme.videoID(from: url) == nil)
    }

    @Test("an unrecognized host returns nil")
    func unrecognizedHostReturnsNil() throws {
        let url = try #require(URL(string: "ourtube://channel/UC123"))
        #expect(OurTubeURLScheme.videoID(from: url) == nil)
    }

    @Test("ourtube://watch with no v= query param returns nil")
    func watchWithoutVideoIDReturnsNil() throws {
        let url = try #require(URL(string: "ourtube://watch?list=PL123"))
        #expect(OurTubeURLScheme.videoID(from: url) == nil)
    }

    @Test("ourtube://video/ with an empty path returns nil")
    func emptyVideoPathReturnsNil() throws {
        let url = try #require(URL(string: "ourtube://video/"))
        #expect(OurTubeURLScheme.videoID(from: url) == nil)
    }
}

// MARK: - OurTubeRouteTests (App Intents, Spotlight)

@Suite("OurTubeRoute")
struct OurTubeRouteTests {

    @Test(
        "every route survives a round trip through its URL",
        arguments: [
            OurTubeRoute.video(id: "dQw4w9WgXcQ"),
            .search(query: "lofi hip hop & chill"),
            .section(.watchLater),
            .section(.subscriptions),
            .playWatchLater,
            .continueWatching,
            .channel(id: "UC_x5XG1OV2P6uZZ5FSM9Ttw"),
        ])
    func roundTrip(_ route: OurTubeRoute) {
        #expect(OurTubeRoute(url: route.url) == route)
    }

    @Test("existing video links still parse as video routes")
    func legacyVideoLinks() throws {
        #expect(OurTubeRoute(url: try #require(URL(string: "ourtube://watch?v=abc123"))) == .video(id: "abc123"))
        #expect(OurTubeRoute(url: try #require(URL(string: "ourtube://video/abc123"))) == .video(id: "abc123"))
    }

    @Test(
        "the legacy smarttube:// scheme still routes like ourtube://",
        arguments: [
            ("smarttube://video/abc123", OurTubeRoute.video(id: "abc123")),
            ("smarttube://watch?v=abc123", .video(id: "abc123")),
            ("smarttube://search?q=lofi", .search(query: "lofi")),
            ("smarttube://section/watchLater", .section(.watchLater)),
            ("smarttube://play/watchlater", .playWatchLater),
            ("smarttube://play/continue", .continueWatching),
            ("smarttube://channel/UC123", .channel(id: "UC123")),
        ])
    func legacySchemeRoutes(_ string: String, _ expected: OurTubeRoute) throws {
        #expect(OurTubeRoute(url: try #require(URL(string: string))) == expected)
    }

    @Test("share-extension hand-off links parse under both schemes, and new links use ourtube")
    func shareHandOffBothSchemes() throws {
        for scheme in ["ourtube", "smarttube"] {
            let url = try #require(URL(string: "\(scheme)://video/dQw4w9WgXcQ"))
            #expect(OurTubeURLScheme.isAppScheme(url))
            #expect(OurTubeURLScheme.videoID(from: url) == "dQw4w9WgXcQ")
        }
        #expect(OurTubeRoute.video(id: "abc").url.scheme == "ourtube")
        #expect(OurTubeURLScheme.isAppScheme(try #require(URL(string: "https://example.com"))) == false)
    }

    @Test(
        "malformed or unknown links are rejected",
        arguments: [
            "ourtube://search", "ourtube://search?q=%20%20", "ourtube://section/nope",
            "ourtube://play/somethingelse", "ourtube://channel", "ourtube://unknown/x",
            "https://www.youtube.com/watch?v=abc123",
        ])
    func rejectsBadLinks(_ string: String) throws {
        #expect(OurTubeRoute(url: try #require(URL(string: string))) == nil)
    }
}
