import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("NAS invite links")
struct NASInviteLinkTests {
    private func link(_ raw: String) throws -> NASInviteLink? {
        NASInviteLink(url: try #require(URL(string: raw)))
    }

    @Test("a well-formed invite yields the server URL and token")
    func parsesInvite() throws {
        let invite = try #require(
            try link("ourtube://nas?url=http%3A%2F%2F100.64.1.2%3A8080&token=abc123"))
        #expect(invite.serverURL == URL(string: "http://100.64.1.2:8080"))
        #expect(invite.token == "abc123")
    }

    @Test("an https server URL with a path is kept as given")
    func keepsHTTPSPath() throws {
        let invite = try #require(
            try link("ourtube://nas?url=https%3A%2F%2Fnas.example.ts.net%2Fytdlp&token=t"))
        #expect(invite.serverURL == URL(string: "https://nas.example.ts.net/ytdlp"))
    }

    @Test("whitespace around the token and URL is trimmed")
    func trimsValues() throws {
        let invite = try #require(
            try link("ourtube://nas?url=%20http%3A%2F%2Fnas.local%20&token=%20tok%0A"))
        #expect(invite.serverURL == URL(string: "http://nas.local"))
        #expect(invite.token == "tok")
    }

    @Test("a missing token is rejected")
    func missingToken() throws {
        #expect(try link("ourtube://nas?url=http%3A%2F%2Fnas.local") == nil)
    }

    @Test("an empty or blank token is rejected")
    func blankToken() throws {
        #expect(try link("ourtube://nas?url=http%3A%2F%2Fnas.local&token=") == nil)
        #expect(try link("ourtube://nas?url=http%3A%2F%2Fnas.local&token=%20%20") == nil)
    }

    @Test("a missing or non-web server URL is rejected")
    func badServerURL() throws {
        #expect(try link("ourtube://nas?token=t") == nil)
        #expect(try link("ourtube://nas?url=ftp%3A%2F%2Fnas.local&token=t") == nil)
        #expect(try link("ourtube://nas?url=javascript%3Aalert(1)&token=t") == nil)
        #expect(try link("ourtube://nas?url=http%3A%2F%2F&token=t") == nil)
    }

    @Test("other ourtube routes and schemes are not invites")
    func otherRoutes() throws {
        #expect(try link("ourtube://video/dQw4w9WgXcQ") == nil)
        #expect(try link("ourtube://watch?v=abc") == nil)
        #expect(try link("https://nas.local/?url=http%3A%2F%2Fnas.local&token=t") == nil)
    }

    @Test("a legacy smarttube:// invite parses exactly like an ourtube:// one")
    func legacySchemeInvite() throws {
        let raw = "nas?url=http%3A%2F%2F100.64.1.2%3A8080&token=abc123"
        let current = try #require(try link("ourtube://" + raw))
        let legacy = try #require(try link("smarttube://" + raw))
        #expect(legacy == current)
        #expect(legacy.serverURL == URL(string: "http://100.64.1.2:8080"))
        #expect(legacy.token == "abc123")
        #expect(try link("SmartTube://" + raw) == current)
    }

    @Test("other schemes are not invites even with the same host and query")
    func foreignSchemeIsNotInvite() throws {
        #expect(try link("othertube://nas?url=http%3A%2F%2Fnas.local&token=t") == nil)
    }

    @Test("accepting with a mode also sets the mode; without one it is kept")
    func acceptWithMode() throws {
        let invite = try #require(
            try link("ourtube://nas?url=http%3A%2F%2Fnas.local%3A8080&token=secret-token"))
        let defaults = try #require(UserDefaults(suiteName: "nas-invite-\(UUID().uuidString)"))
        var settings = AppSettings()
        settings.ytDlpMode = .off
        invite.accept(into: &settings, mode: nil, keychain: InMemoryKeychainStore(), defaults: defaults)
        #expect(settings.ytDlpMode == .off)
        invite.accept(into: &settings, mode: .always, keychain: InMemoryKeychainStore(), defaults: defaults)
        #expect(settings.ytDlpMode == .always)
    }

    @Test("accepting stores the URL and the token in the Keychain, and keeps the yt-dlp mode")
    func acceptSavesTokenAndURL() throws {
        let invite = try #require(
            try link("ourtube://nas?url=http%3A%2F%2Fnas.local%3A8080&token=secret-token"))
        let keychain = InMemoryKeychainStore()
        let defaults = try #require(UserDefaults(suiteName: "nas-invite-\(UUID().uuidString)"))
        var settings = AppSettings()
        settings.ytDlpMode = .off

        invite.accept(into: &settings, keychain: keychain, defaults: defaults)

        #expect(settings.ytDlpServerURL == URL(string: "http://nas.local:8080"))
        #expect(settings.ytDlpMode == .off)
        #expect(
            keychain.get(service: YtDlpServerConfig.keychainService, key: YtDlpServerConfig.keychainKey)
                == "secret-token")
    }
}
