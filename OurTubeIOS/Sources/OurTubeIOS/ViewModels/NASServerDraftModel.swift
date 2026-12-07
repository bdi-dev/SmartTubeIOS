import Foundation
import OurTubeIOSCore

// MARK: - NASServerDraftModel

/// What is being typed into the server address and token rows. Typing only changes the drafts (and
/// their hints); nothing is saved or sent until `commit` (Return, leaving the field) or
/// `testConnection`. The token is never logged or put into a message.
@MainActor
@Observable
final class NASServerDraftModel {
    enum Field: Hashable {
        case url
        case token
    }

    typealias MakeClient = @Sendable (_ baseURL: URL, _ token: String) -> any YtDlpServerClient

    var urlText = "" {
        didSet {
            guard urlText != oldValue else { return }
            urlEdited = true
            testResult = nil
        }
    }
    var tokenText = "" {
        didSet {
            guard tokenText != oldValue else { return }
            tokenEdited = true
            testResult = nil
        }
    }
    /// The token in the Keychain, as last read or written here.
    private(set) var savedToken = ""
    private(set) var testResult: NASConnectionResult?
    private(set) var isTesting = false
    let account = NASAccountViewModel()

    /// Only an edited field is ever saved, so a stale draft cannot overwrite what an invite saved.
    private var urlEdited = false
    private var tokenEdited = false

    @ObservationIgnored private let makeClient: MakeClient
    @ObservationIgnored private let keychain: any KeychainStore
    @ObservationIgnored private let userDefaults: UserDefaults

    init(
        makeClient: @escaping MakeClient = { URLSessionYtDlpServerClient(baseURL: $0, token: $1) },
        keychain: any KeychainStore = SystemKeychainStore(),
        defaults: UserDefaults = .standard
    ) {
        self.makeClient = makeClient
        self.keychain = keychain
        self.userDefaults = defaults
    }

    /// Fills the fields from what is saved. A field with an unsaved edit is left alone.
    func load(from store: SettingsStore) {
        savedToken = YtDlpServerConfig.current(defaults: userDefaults, keychain: keychain).token ?? ""
        if !urlEdited {
            urlText = store.settings.ytDlpServerURL?.absoluteString ?? ""
            urlEdited = false
        }
        if !tokenEdited {
            tokenText = savedToken
            tokenEdited = false
        }
    }

    // MARK: Hints

    var urlIssue: NASCredentialValidator.URLIssue? {
        guard urlEdited, let issue = NASCredentialValidator.urlIssue(urlText), issue != .empty else { return nil }
        return issue
    }

    /// Only for a typed token: one that is already saved is not second-guessed.
    var tokenIssue: NASCredentialValidator.TokenIssue? {
        guard tokenEdited, let issue = NASCredentialValidator.tokenIssue(tokenText), issue != .empty else { return nil }
        return issue
    }

    var canTest: Bool {
        guard !isTesting, NASCredentialValidator.serverURL(urlText) != nil else { return false }
        return tokenEdited ? NASCredentialValidator.tokenIssue(tokenText) == nil : !tokenText.isEmpty
    }

    // MARK: Saving

    /// Saves the field if it was edited, is valid (or empty, which clears it) and differs from what is
    /// saved, then asks the server who the token belongs to. Returns that request, nil when nothing
    /// changed; the view ignores it, tests await it.
    @discardableResult
    func commit(_ field: Field, into store: SettingsStore) -> Task<Void, Never>? {
        let changed =
            switch field {
            case .url: saveURL(into: store)
            case .token: saveToken()
            }
        guard changed else { return nil }
        return Task { await self.refreshAccount(store) }
    }

    /// Removes the personal token from the Keychain; the server URL stays, so a new token can be pasted.
    @discardableResult
    func signOut(_ store: SettingsStore) -> Task<Void, Never> {
        tokenText = ""
        saveToken()
        testResult = nil
        return Task { await self.refreshAccount(store) }
    }

    /// Asks who the saved token belongs to on the saved server.
    func refreshAccount(_ store: SettingsStore) async {
        await account.load(client: client(for: store))
    }

    /// Saves both fields, then checks the server and the token.
    func testConnection(into store: SettingsStore) async {
        guard canTest else { return }
        saveURL(into: store)
        saveToken()
        guard let client = client(for: store), let url = store.settings.ytDlpServerURL else { return }
        isTesting = true
        defer { isTesting = false }
        let tested = (urlText, tokenText)
        let result = await account.testConnection(client: client, host: url.host() ?? url.absoluteString)
        // An answer for details that have since been edited says nothing about the new ones.
        if tested == (urlText, tokenText) { testResult = result }
    }

    /// nil when there is no saved URL or token.
    private func client(for store: SettingsStore) -> (any YtDlpServerClient)? {
        guard let url = store.settings.ytDlpServerURL, !savedToken.isEmpty else { return nil }
        return makeClient(url, savedToken)
    }

    @discardableResult
    private func saveURL(into store: SettingsStore) -> Bool {
        guard urlEdited else { return false }
        let url = NASCredentialValidator.serverURL(urlText)
        guard url != nil || NASCredentialValidator.urlIssue(urlText) == .empty else { return false }
        urlEdited = false
        guard url != store.settings.ytDlpServerURL else { return false }
        store.settings.ytDlpServerURL = url
        return true
    }

    @discardableResult
    private func saveToken() -> Bool {
        guard tokenEdited else { return false }
        let issue = NASCredentialValidator.tokenIssue(tokenText)
        guard issue == nil || issue == .empty else { return false }
        tokenEdited = false
        let token = NASCredentialValidator.normalizedToken(tokenText)
        guard token != savedToken else { return false }
        YtDlpServerConfig.saveToken(token, keychain: keychain, defaults: userDefaults)
        savedToken = token
        return true
    }
}
