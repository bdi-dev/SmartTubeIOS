import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

/// Counts Keychain writes on top of the in-memory store.
private final class CountingKeychain: KeychainStore, @unchecked Sendable {
    private let base = InMemoryKeychainStore()
    private let lock = NSLock()
    private var count = 0

    var writes: Int { lock.withLock { count } }
    func get(service: String, key: String) -> String? { base.get(service: service, key: key) }
    func set(service: String, key: String, value: String?) {
        lock.withLock { count += 1 }
        base.set(service: service, key: key, value: value)
    }
    func delete(service: String, key: String) {
        lock.withLock { count += 1 }
        base.delete(service: service, key: key)
    }
}

private final class UsedDetails: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var details: [String] { lock.withLock { list } }
    func record(_ url: URL, _ token: String) {
        lock.withLock { list.append("\(url.absoluteString) \(token)") }
    }
}

@Suite("NAS server draft fields")
@MainActor
struct NASServerDraftModelTests {
    private let token = String(repeating: "a1B2-_", count: 4)
    private let address = "http://nas.local:8791"

    private struct Rig {
        let model: NASServerDraftModel
        let store: SettingsStore
        let keychain: CountingKeychain
        let client: ProbeFakeClient
        let defaults: UserDefaults
    }

    private func rig() throws -> Rig {
        let suite = "NASServerDraftModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let keychain = CountingKeychain()
        let client = ProbeFakeClient()
        let model = NASServerDraftModel(makeClient: { _, _ in client }, keychain: keychain, defaults: defaults)
        let store = SettingsStore(ephemeral: true)
        model.load(from: store)
        return Rig(model: model, store: store, keychain: keychain, client: client, defaults: defaults)
    }

    private func type(_ text: String, into set: (String) -> Void) {
        for end in 1...text.count { set(String(text.prefix(end))) }
    }

    @Test("typing 20 or more characters saves nothing and calls nothing")
    func typingDoesNothing() throws {
        let rig = try rig()
        type(address) { rig.model.urlText = $0 }
        type(token) { rig.model.tokenText = $0 }
        #expect(rig.keychain.writes == 0)
        #expect(rig.client.calls == [])
        #expect(rig.store.settings.ytDlpServerURL == nil)
    }

    @Test("Return commits once: one Keychain write and one account request")
    func commitOnce() async throws {
        let rig = try rig()
        rig.model.urlText = address
        await rig.model.commit(.url, into: rig.store)?.value
        #expect(rig.store.settings.ytDlpServerURL?.absoluteString == address)
        #expect(rig.client.calls == [])  // no token yet

        rig.model.tokenText = "  \(token)\n"
        await rig.model.commit(.token, into: rig.store)?.value
        #expect(rig.model.commit(.token, into: rig.store) == nil)  // focus loss after Return
        #expect(rig.keychain.writes == 1)
        #expect(rig.keychain.get(service: YtDlpServerConfig.keychainService, key: "token") == token)
        #expect(rig.client.calls == ["me"])
    }

    @Test("a token with a space gets a hint and is not saved")
    func spaceRejected() throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.tokenText = "abcdefghij klmnopqrstu"
        #expect(rig.model.tokenIssue == .containsWhitespace)
        #expect(rig.model.canTest == false)
        #expect(rig.model.commit(.token, into: rig.store) == nil)
        #expect(rig.keychain.writes == 0)
    }

    @Test("an invalid address gets a hint and keeps the saved one")
    func invalidURLKept() throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.commit(.url, into: rig.store)
        rig.model.urlText = "nas.local"
        #expect(rig.model.urlIssue == .notHTTP)
        #expect(rig.model.commit(.url, into: rig.store) == nil)
        #expect(rig.store.settings.ytDlpServerURL?.absoluteString == address)
    }

    @Test("details saved elsewhere replace the drafts instead of being overwritten")
    func inviteWhileOpen() async throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.tokenText = token
        await rig.model.commitAll(into: rig.store)?.value
        // Half typed over the old token when an invite for the same server is accepted.
        rig.model.tokenText = token + "typed"
        let invited = String(repeating: "z9", count: 12)
        YtDlpServerConfig.saveToken(invited, keychain: rig.keychain, defaults: rig.defaults)
        let writes = rig.keychain.writes

        await rig.model.commit(.token, into: rig.store)?.value

        #expect(rig.model.tokenText == invited)
        #expect(rig.model.savedToken == invited)
        #expect(rig.keychain.writes == writes)
    }

    @Test("Test connection after an invite tests the new address and token")
    func testAfterInvite() async throws {
        let suite = "NASServerDraftModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let keychain = InMemoryKeychainStore()
        let used = UsedDetails()
        let model = NASServerDraftModel(
            makeClient: { url, token in
                used.record(url, token)
                return ProbeFakeClient()
            }, keychain: keychain, defaults: defaults)
        let store = SettingsStore(ephemeral: true)
        store.settings.ytDlpServerURL = URL(string: address)
        YtDlpServerConfig.saveToken(token, keychain: keychain, defaults: defaults)
        model.load(from: store)

        let invited = String(repeating: "z9", count: 12)
        YtDlpServerConfig.saveToken(invited, keychain: keychain, defaults: defaults)
        store.settings.ytDlpServerURL = URL(string: "http://other.local:8791")
        await model.testConnection(into: store)

        #expect(used.details == ["http://other.local:8791 \(invited)"])
        #expect(model.urlText == "http://other.local:8791")
        #expect(store.settings.ytDlpServerURL?.host() == "other.local")
    }

    @Test("leaving saves both fields with one account request")
    func commitAll() async throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.tokenText = token
        await rig.model.commitAll(into: rig.store)?.value
        #expect(rig.model.commitAll(into: rig.store) == nil)
        #expect(rig.client.calls == ["me"])
        #expect(rig.keychain.writes == 1)
    }

    @Test("Test connection saves the drafts and asks health then me once")
    func testConnectionCommits() async throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.tokenText = token
        await rig.model.testConnection(into: rig.store)
        #expect(rig.model.testResult == .connected(name: "Sam", version: 6))
        #expect(rig.client.calls == ["health", "me"])
        #expect(rig.keychain.writes == 1)
        rig.model.tokenText = token + "x"
        #expect(rig.model.testResult == nil)
    }

    @Test("signing out removes the token and keeps the address")
    func signOut() async throws {
        let rig = try rig()
        rig.model.urlText = address
        rig.model.tokenText = token
        await rig.model.testConnection(into: rig.store)
        await rig.model.signOut(rig.store).value
        #expect(rig.model.savedToken.isEmpty)
        #expect(rig.keychain.get(service: YtDlpServerConfig.keychainService, key: "token") == nil)
        #expect(rig.store.settings.ytDlpServerURL?.absoluteString == address)
        #expect(rig.model.account.state == .idle)
    }
}
