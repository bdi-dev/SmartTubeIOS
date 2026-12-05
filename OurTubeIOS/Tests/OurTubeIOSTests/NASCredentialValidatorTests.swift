import Foundation
import Testing

@testable import OurTubeIOSCore

@Suite("NASCredentialValidator")
struct NASCredentialValidatorTests {
    @Test func acceptsUrlsafe43AndHex64() {
        let urlsafe = String(repeating: "aB3_-", count: 8) + "xyz"
        #expect(urlsafe.count == 43)
        #expect(NASCredentialValidator.tokenIssue(urlsafe) == nil)
        #expect(NASCredentialValidator.tokenIssue(String(repeating: "0f", count: 32)) == nil)
    }

    @Test func trimsSurroundingWhitespace() {
        let token = String(repeating: "a", count: 43)
        #expect(NASCredentialValidator.tokenIssue("  \(token)\n") == nil)
        #expect(NASCredentialValidator.normalizedToken("  \(token)\n") == token)
    }

    @Test func rejectsBadTokens() {
        let base = String(repeating: "a", count: 20)
        #expect(NASCredentialValidator.tokenIssue("") == .empty)
        #expect(NASCredentialValidator.tokenIssue("   ") == .empty)
        #expect(NASCredentialValidator.tokenIssue("short") == .tooShort)
        #expect(NASCredentialValidator.tokenIssue(base + " " + base) == .containsWhitespace)
        #expect(NASCredentialValidator.tokenIssue(String(repeating: "a", count: 129)) == .tooLong)
        #expect(NASCredentialValidator.tokenIssue(base + "!") == .invalidCharacters)
        #expect(NASCredentialValidator.tokenIssue(base + "é") == .invalidCharacters)
    }

    @Test func urlValidation() {
        #expect(NASCredentialValidator.urlIssue("http://192.168.1.5:8787") == nil)
        #expect(NASCredentialValidator.urlIssue(" https://nas.tailnet.ts.net ") == nil)
        #expect(NASCredentialValidator.serverURL("https://nas.example")?.host == "nas.example")
        #expect(NASCredentialValidator.urlIssue("") == .empty)
        #expect(NASCredentialValidator.urlIssue("nas.local") == .notHTTP)
        #expect(NASCredentialValidator.urlIssue("ftp://nas.local") == .notHTTP)
        #expect(NASCredentialValidator.urlIssue("http://") == .missingHost)
        #expect(NASCredentialValidator.serverURL("nas.local") == nil)
    }

    @Test func connectionResultIsEquatable() {
        #expect(NASConnectionResult.connected(name: "Sam", version: 6) == .connected(name: "Sam", version: 6))
        #expect(NASConnectionResult.badToken != .notAnOurTubeServer)
    }
}
