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
    @ObservationIgnored private var savedURL: URL?
    @ObservationIgnored private var isLoaded = false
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

    /// Fills the fields from what is saved, the first time and whenever the saved address or token
    /// changed elsewhere (an accepted invite). Such a change wins over anything half typed, so old
    /// details are never tested or saved over new ones. Returns `true` for a change elsewhere.
    @discardableResult
    func load(from store: SettingsStore) -> Bool {
        let token = YtDlpServerConfig.current(defaults: userDefaults, keychain: keychain).token ?? ""
        let url = store.settings.ytDlpServerURL
        guard !isLoaded || token != savedToken || url != savedURL else { return false }
        let changedElsewhere = isLoaded
        isLoaded = true
        savedToken = token
        savedURL = url
        urlText = url?.absoluteString ?? ""
        tokenText = token
        urlEdited = false
        tokenEdited = false
        testResult = nil
        return changedElsewhere
    }

    /// `load`, then asks the server again if the details changed. Returns that request.
    @discardableResult
    func reloadIfSavedChanged(_ store: SettingsStore) -> Task<Void, Never>? {
        load(from: store) ? Task { await self.refreshAccount(store) } : nil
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
        if let reloaded = reloadIfSavedChanged(store) { return reloaded }
        let changed =
            switch field {
            case .url: saveURL(into: store)
            case .token: saveToken()
            }
        return changed ? Task { await self.refreshAccount(store) } : nil
    }

    /// `commit` for both fields with one account request, for leaving the screen or the app.
    @discardableResult
    func commitAll(into store: SettingsStore) -> Task<Void, Never>? {
        if let reloaded = reloadIfSavedChanged(store) { return reloaded }
        let urlChanged = saveURL(into: store)
        let tokenChanged = saveToken()
        return urlChanged || tokenChanged ? Task { await self.refreshAccount(store) } : nil
    }

    /// Removes the personal token from the Keychain; the server URL stays, so a new token can be pasted.
    @discardableResult
    func signOut(_ store: SettingsStore) -> Task<Void, Never> {
        load(from: store)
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
        load(from: store)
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
        savedURL = url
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
