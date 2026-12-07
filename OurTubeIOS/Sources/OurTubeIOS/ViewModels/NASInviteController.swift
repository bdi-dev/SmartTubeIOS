import Foundation
import OurTubeIOSCore
import os

private let inviteLog = Logger(subsystem: appSubsystem, category: "NASInvite")

// MARK: - NASInviteChoice

/// What the person picked in the invite alert. "Not now" is `decline()`, which writes nothing.
public enum NASInviteChoice: Equatable, Sendable {
    /// Connect, turn the server on and take the server's suggested settings.
    case setUpEverything
    /// Only sign in: save the address and token, change no other setting.
    case justConnect
}

// MARK: - NASInviteController

/// Holds a `ourtube://nas` invite until the user decides. Nothing is saved on receipt. `accept`
/// first asks the server who the token belongs to; only a server that answers and accepts the token
/// is saved. A server that cannot be reached can still be saved on request (`saveAnyway`), without
/// its defaults. Tokens are never logged or shown.
@MainActor
@Observable
public final class NASInviteController {
    public enum State: Equatable {
        case idle
        /// An invite is waiting for the three-way choice.
        case pending
        case verifying
        /// The server answered but refused the token. Nothing was saved.
        case failed(message: String)
        /// The server did not answer. The invite is kept so it can be saved anyway.
        case unreachable
        /// Saved. `name` is the profile name when the server reports one.
        case done(name: String?)
    }

    public typealias MakeClient = @Sendable (_ baseURL: URL, _ token: String) -> any YtDlpServerClient

    public private(set) var pending: NASInviteLink?
    public private(set) var state: State = .idle

    private let makeClient: MakeClient
    private let keychain: any KeychainStore
    private let userDefaults: UserDefaults
    /// Bumped by every `receive` and `decline`, so a reply for a replaced invite is dropped.
    private var generation = 0

    public init(
        makeClient: @escaping MakeClient = { URLSessionYtDlpServerClient(baseURL: $0, token: $1) },
        keychain: any KeychainStore = SystemKeychainStore(),
        defaults: UserDefaults = .standard
    ) {
        self.makeClient = makeClient
        self.keychain = keychain
        self.userDefaults = defaults
    }

    /// A newer invite replaces whatever was pending or being verified.
    public func receive(_ invite: NASInviteLink) {
        generation += 1
        pending = invite
        state = .pending
    }

    /// "Not now", and dismissing any result. Writes nothing and makes no request.
    public func decline() {
        generation += 1
        pending = nil
        state = .idle
    }

    /// Clears a finished or failed result.
    public func dismissResult() {
        if state == .verifying { return }
        decline()
    }

    /// Starts verifying. The move to `.verifying` happens synchronously, before this returns, so an
    /// alert dismissal that follows the button tap can no longer see `.pending`. Returns the running
    /// task (nil when there is nothing to accept); the alert ignores it, tests await it.
    @discardableResult
    public func beginAccept(choice: NASInviteChoice, into store: SettingsStore) -> Task<Void, Never>? {
        guard let invite = pending, state == .pending else { return nil }
        generation += 1
        let mine = generation
        state = .verifying
        let client = makeClient(invite.serverURL, invite.token)
        return Task { [weak self] in
            let outcome = await Self.verify(client)
            self?.finish(outcome, invite: invite, generation: mine, choice: choice, store: store)
        }
    }

    /// Verifies the invite against the server, then saves it according to `choice`.
    public func accept(choice: NASInviteChoice, into store: SettingsStore) async {
        await beginAccept(choice: choice, into: store)?.value
    }

    private func finish(
        _ outcome: Outcome, invite: NASInviteLink, generation mine: Int, choice: NASInviteChoice,
        store: SettingsStore
    ) {
        guard mine == generation, pending == invite else { return }
        switch outcome {
        case .verified(let me):
            // Before anything is written: another person's stamps must not follow into this profile.
            store.adoptNASOwner(Self.owner(of: invite, profileID: me?.id))
            commit(invite, choice: choice, defaults: me?.defaults, into: store)
            state = .done(name: me?.name)
            pending = nil
        case .badToken:
            inviteLog.notice("invite refused: the server did not accept the token")
            pending = nil
            state = .failed(message: Self.badTokenMessage)
        case .unexpected(let detail):
            inviteLog.notice("invite not verified: \(detail, privacy: .public)")
            pending = nil
            state = .failed(message: Self.unexpectedMessage(detail))
        case .unreachable:
            state = .unreachable
        }
    }

    /// After `.unreachable`: saves the address and token as for "just connect". The server's defaults
    /// are not known, so none are applied and no mode is changed.
    public func saveAnyway(into store: SettingsStore) {
        guard let invite = pending, state == .unreachable else { return }
        commit(invite, choice: .justConnect, defaults: nil, into: store)
        pending = nil
        state = .done(name: nil)
    }

    // MARK: Messages (never contain the token)

    public static let badTokenMessage =
        "The server did not accept this invite's token. It may have been revoked. "
        + "Ask the person who runs the server for a new invite. Nothing was changed."

    public static func unexpectedMessage(_ detail: String) -> String {
        "The server answered, but not the way an OurTube server should (\(detail)). Nothing was changed. "
            + "Check the address with the person who runs the server."
    }

    public static func confirmMessage(for invite: NASInviteLink) -> String {
        let host = invite.serverURL.host() ?? invite.serverURL.absoluteString
        return "Connect to the NAS server at \(host)? Your personal token will be stored in this device's Keychain.\n\n"
            + "Set up everything also changes your settings to the server's values: it turns the NAS server on "
            + "and applies the download settings the server suggests for you. "
            + "Settings you already changed yourself are kept.\n\n"
            + "Just connect only signs in and applies none of the server's suggestions.\n\n"
            + "Either way, settings you synced to this server before come back."
    }

    public static func unreachableMessage(for invite: NASInviteLink) -> String {
        let host = invite.serverURL.host() ?? invite.serverURL.absoluteString
        return "Could not reach \(host) to check the invite. You can save it anyway and check the connection later "
            + "in Settings. The server's suggested settings are not applied in that case."
    }

    // MARK: Private

    private enum Outcome {
        case verified(YtDlpMe?)
        case badToken
        case unreachable
        /// The server answered with something other than success or a refused token (403, 5xx, bad body).
        case unexpected(String)
    }

    /// Only "never got an answer" counts as unreachable; any HTTP answer or unreadable body does not.
    private static func classify(_ error: Error) -> Outcome {
        if let error = error as? YtDlpServerError {
            if error.status == 401 { return .badToken }
            if error.status == nil, error.isTransient || error.message.hasPrefix("Could not reach") {
                return .unreachable
            }
            return .unexpected(error.status.map { "HTTP \($0)" } ?? "unreadable reply")
        }
        return error is URLError ? .unreachable : .unexpected("unknown error")
    }

    /// `/v1/me` first. A server older than that (404) is checked with a one-item library request.
    private static func verify(_ client: any YtDlpServerClient) async -> Outcome {
        do {
            return .verified(try await client.me())
        } catch let error as YtDlpServerError where error.status == 404 {
            do {
                _ = try await client.library(cursor: nil, limit: 1)
                return .verified(nil)
            } catch {
                return classify(error)
            }
        } catch {
            return classify(error)
        }
    }

    private static func owner(of invite: NASInviteLink, profileID: String?) -> SettingsOwner {
        let url = invite.serverURL
        let identity =
            profileID.map { SettingsOwner.profileIdentity(url: url, profileID: $0) }
            ?? SettingsOwner.tokenIdentity(url: url, token: invite.token)
        return SettingsOwner(
            identity: identity, fingerprint: SettingsOwner.fingerprint(url: url, token: invite.token))
    }

    private func commit(
        _ invite: NASInviteLink, choice: NASInviteChoice, defaults: NASSetupDefaults?, into store: SettingsStore
    ) {
        var settings = store.settings
        invite.accept(into: &settings, keychain: keychain, defaults: userDefaults)
        // The address is the person's own choice, so it is saved (and stamped) like a typed one.
        store.settings = settings
        let setUpEverything = choice == .setUpEverything
        if setUpEverything {
            var applied: [String] = []
            store.applyServerDefaults { settings, unstampedKeys in
                applied = NASDefaultsApplier.apply(
                    defaults ?? NASSetupDefaults(), to: &settings, onlyForKeys: unstampedKeys)
                // A server without suggestions (or none for the mode) still gets turned on.
                if settings.ytDlpMode == .off, unstampedKeys.contains("ytDlpMode") { settings.ytDlpMode = .always }
            }
            // Still off: the person had turned it off themselves, and has now asked for it again.
            if store.settings.ytDlpMode == .off { store.settings.ytDlpMode = .always }
            inviteLog.notice("invite accepted, applied \(applied.joined(separator: ","), privacy: .public)")
        }
        store.nasDidSignIn(turnServerOn: setUpEverything)
    }
}
