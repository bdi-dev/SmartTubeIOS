import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

/// Lets a test hold a request open until it decides to release it. Opening first is fine.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume()
    }
}

/// Scripted `/v1/me` and `/v1/library` replies; counts calls. Everything else is unused.
private final class InviteFakeClient: YtDlpServerClient, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let meReply: Result<YtDlpMe, Error>
    let libraryReply: Result<YtDlpLibraryPage, Error>
    let gate: Gate?

    init(
        gate: Gate? = nil,
        me: Result<YtDlpMe, Error>,
        library: Result<YtDlpLibraryPage, Error> = .success(YtDlpLibraryPage(items: [], nextCursor: nil))
    ) {
        self.meReply = me
        self.libraryReply = library
        self.gate = gate
    }

    var callCount: Int { lock.withLock { calls } }
    private func hit() { lock.withLock { calls += 1 } }

    func me() async throws -> YtDlpMe {
        hit()
        await gate?.wait()
        return try meReply.get()
    }
    // swiftlint:disable:next async_without_await
    func library(cursor: String?, limit: Int) async throws -> YtDlpLibraryPage {
        hit()
        return try libraryReply.get()
    }
    // swiftlint:disable:next async_without_await
    func status() async throws -> YtDlpServerStatus { throw YtDlpServerError(message: "unused") }
    // swiftlint:disable:next async_without_await
    func createJob(_ request: YtDlpJobRequest) async throws -> YtDlpJobState {
        throw YtDlpServerError(message: "unused")
    }
    // swiftlint:disable:next async_without_await
    func jobState(videoId: String) async throws -> YtDlpJobState { throw YtDlpServerError(message: "unused") }
    // swiftlint:disable:next async_without_await
    func health() async throws -> YtDlpHealth { YtDlpHealth(ok: true, ytdlpVersion: nil) }
    // swiftlint:disable:next async_without_await
    func setKeep(videoId: String, keep: Bool) async throws {}
    // swiftlint:disable:next async_without_await
    func deleteFromServer(videoId: String) async throws {}
}

@Suite("NAS invite controller")
@MainActor
struct NASInviteControllerTests {
    private let secret = "tok-0123456789abcdef-secret"

    private struct Rig {
        let controller: NASInviteController
        let store: SettingsStore
        let keychain: InMemoryKeychainStore
    }

    private func invite(_ host: String = "nas.local") throws -> NASInviteLink {
        let raw = "ourtube://nas?url=http%3A%2F%2F\(host)%3A8080&token=\(secret)"
        let url = try #require(URL(string: raw))
        return try #require(NASInviteLink(url: url))
    }

    private func rig(_ client: InviteFakeClient) throws -> Rig {
        let keychain = InMemoryKeychainStore()
        let defaults = try #require(UserDefaults(suiteName: "nas-invite-ctl-\(UUID().uuidString)"))
        let controller = NASInviteController(
            makeClient: { _, _ in client }, keychain: keychain, defaults: defaults)
        return Rig(controller: controller, store: SettingsStore(ephemeral: true), keychain: keychain)
    }

    private func savedToken(_ rig: Rig) -> String? {
        rig.keychain.get(service: YtDlpServerConfig.keychainService, key: YtDlpServerConfig.keychainKey)
    }

    private func me(_ defaults: NASSetupDefaults = NASSetupDefaults()) -> Result<YtDlpMe, Error> {
        .success(YtDlpMe(id: "u1", name: "Sam", role: .user, defaults: defaults))
    }

    @Test("set up everything with defaults applies mode and defaults and stores the token")
    func setUpEverything() async throws {
        let defaults = NASSetupDefaults(
            ytDlpMode: .fallback, downloadMaxHeight: 720, downloadsEnabled: true, allowCellularDownloads: true)
        let rig = try rig(InviteFakeClient(me: me(defaults)))
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)

        #expect(rig.controller.state == .done(name: "Sam"))
        #expect(rig.controller.pending == nil)
        #expect(rig.store.settings.ytDlpServerURL == URL(string: "http://nas.local:8080"))
        #expect(rig.store.settings.ytDlpMode == .fallback)
        #expect(rig.store.settings.downloadsEnabled == true)
        #expect(rig.store.settings.allowCellularDownloads == true)
        #expect(rig.store.settings.downloadQuality == .p720)
        #expect(savedToken(rig) == secret)
    }

    @Test("set up everything against a server without defaults only turns the mode on")
    func setUpEverythingWithoutDefaults() async throws {
        let rig = try rig(InviteFakeClient(me: me()))
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)
        #expect(rig.store.settings.ytDlpMode == .always)
        #expect(rig.store.settings.downloadQuality == .auto)
    }

    @Test("just connect changes neither the mode nor the defaults")
    func justConnect() async throws {
        let defaults = NASSetupDefaults(ytDlpMode: .always, downloadMaxHeight: 720, downloadsEnabled: true)
        let rig = try rig(InviteFakeClient(me: me(defaults)))
        let before = rig.store.settings
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .justConnect, into: rig.store)

        #expect(rig.store.settings.ytDlpMode == before.ytDlpMode)
        #expect(rig.store.settings.downloadsEnabled == before.downloadsEnabled)
        #expect(rig.store.settings.downloadQuality == before.downloadQuality)
        #expect(rig.store.settings.ytDlpServerURL == URL(string: "http://nas.local:8080"))
        #expect(savedToken(rig) == secret)
    }

    @Test("not now writes nothing and makes no request")
    func notNow() throws {
        let client = InviteFakeClient(me: me())
        let rig = try rig(client)
        let before = rig.store.settings
        rig.controller.receive(try invite())
        rig.controller.decline()

        #expect(rig.controller.state == .idle)
        #expect(rig.controller.pending == nil)
        #expect(client.callCount == 0)
        #expect(rig.store.settings.ytDlpServerURL == before.ytDlpServerURL)
        #expect(savedToken(rig) == nil)
    }

    @Test("a 401 saves nothing")
    func badToken() async throws {
        let client = InviteFakeClient(me: .failure(YtDlpServerError(message: "no", status: 401)))
        let rig = try rig(client)
        let before = rig.store.settings
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)

        #expect(rig.controller.state == .failed(message: NASInviteController.badTokenMessage))
        #expect(rig.store.settings.ytDlpServerURL == before.ytDlpServerURL)
        #expect(rig.store.settings.ytDlpMode == before.ytDlpMode)
        #expect(savedToken(rig) == nil)
    }

    @Test("an older server without /v1/me is verified through the library")
    func olderServer() async throws {
        let client = InviteFakeClient(me: .failure(YtDlpServerError(message: "nf", status: 404)))
        let rig = try rig(client)
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)
        #expect(rig.controller.state == .done(name: nil))
        #expect(rig.store.settings.ytDlpMode == .always)
        #expect(savedToken(rig) == secret)
    }

    @Test("unreachable then Save anyway commits without defaults")
    func unreachableSaveAnyway() async throws {
        let client = InviteFakeClient(me: .failure(YtDlpServerError(message: "down", isTransient: true)))
        let rig = try rig(client)
        let before = rig.store.settings
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)

        #expect(rig.controller.state == .unreachable)
        #expect(savedToken(rig) == nil)
        rig.controller.saveAnyway(into: rig.store)

        #expect(rig.controller.state == .done(name: nil))
        #expect(rig.store.settings.ytDlpServerURL == URL(string: "http://nas.local:8080"))
        #expect(rig.store.settings.ytDlpMode == before.ytDlpMode)
        #expect(savedToken(rig) == secret)
    }

    @Test("a second invite while one is pending replaces it")
    func secondInviteReplaces() async throws {
        let rig = try rig(InviteFakeClient(me: me()))
        rig.controller.receive(try invite("first.local"))
        rig.controller.receive(try invite("second.local"))
        #expect(rig.controller.pending?.serverURL.host() == "second.local")
        await rig.controller.accept(choice: .justConnect, into: rig.store)
        #expect(rig.store.settings.ytDlpServerURL?.host() == "second.local")
    }

    @Test("the token never appears in the alert strings")
    func tokenNotInMessages() throws {
        let link = try invite()
        #expect(!NASInviteController.confirmMessage(for: link).contains(secret))
        #expect(!NASInviteController.unreachableMessage(for: link).contains(secret))
        #expect(!NASInviteController.badTokenMessage.contains(secret))
    }

    @Test("the confirmation says settings will be changed to the server's values")
    func confirmWording() throws {
        #expect(
            NASInviteController.confirmMessage(for: try invite())
                .contains("changes your settings to the server's values"))
    }

    // MARK: - Alert button sequence, races and error mapping

    @Test("beginAccept moves to verifying at once, and the alert's dismissal callback cannot undo it")
    func buttonThenDismissal() async throws {
        let rig = try rig(InviteFakeClient(me: me()))
        rig.controller.receive(try invite())
        // What the alert does: the button action, then SwiftUI sets the binding to false.
        let task = rig.controller.beginAccept(choice: .justConnect, into: rig.store)
        #expect(rig.controller.state == .verifying)
        NASInviteAlertText.setChoosing(false, controller: rig.controller)
        #expect(rig.controller.pending != nil)
        await task?.value
        #expect(rig.controller.state == .done(name: "Sam"))
        #expect(savedToken(rig) == secret)
        // The result alert is dismissed by its button, not by the binding closing.
        NASInviteAlertText.setReporting(false, controller: rig.controller)
        #expect(rig.controller.state == .done(name: "Sam"))
    }

    @Test("Save anyway leaves the Connected result showing after the binding callback")
    func saveAnywayResultSurvives() async throws {
        let rig = try rig(InviteFakeClient(me: .failure(YtDlpServerError(message: "x", isTransient: true))))
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .justConnect, into: rig.store)
        rig.controller.saveAnyway(into: rig.store)
        NASInviteAlertText.setReporting(false, controller: rig.controller)
        #expect(rig.controller.state == .done(name: nil))
    }

    @Test("a second invite received while verifying wins; the first reply is dropped")
    func receiveWhileVerifying() async throws {
        let gate = Gate()
        let rig = try rig(InviteFakeClient(gate: gate, me: me()))
        rig.controller.receive(try invite("first.local"))
        let task = rig.controller.beginAccept(choice: .setUpEverything, into: rig.store)
        rig.controller.receive(try invite("second.local"))
        gate.open()
        await task?.value
        #expect(rig.controller.state == .pending)
        #expect(rig.controller.pending?.serverURL.host() == "second.local")
        #expect(rig.store.settings.ytDlpServerURL == nil)
        #expect(savedToken(rig) == nil)
    }

    @Test("404 on /v1/me then a 401 on the library saves nothing")
    func olderServerBadToken() async throws {
        let client = InviteFakeClient(
            me: .failure(YtDlpServerError(message: "nf", status: 404)),
            library: .failure(YtDlpServerError(message: "no", status: 401)))
        let rig = try rig(client)
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)
        #expect(rig.controller.state == .failed(message: NASInviteController.badTokenMessage))
        #expect(savedToken(rig) == nil)
        #expect(rig.store.settings.ytDlpServerURL == nil)
    }

    @Test("404 on /v1/me then an unreachable library is unreachable")
    func olderServerUnreachable() async throws {
        let client = InviteFakeClient(
            me: .failure(YtDlpServerError(message: "nf", status: 404)),
            library: .failure(YtDlpServerError(message: "Could not reach the yt-dlp server: offline")))
        let rig = try rig(client)
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .justConnect, into: rig.store)
        #expect(rig.controller.state == .unreachable)
        #expect(savedToken(rig) == nil)
    }

    @Test("403, 500 and unreadable replies fail with their own message and offer no Save anyway")
    func unexpectedAnswers() async throws {
        let errors = [
            YtDlpServerError(message: "forbidden", status: 403),
            YtDlpServerError(message: "boom", status: 500),
            YtDlpServerError(message: "The yt-dlp server sent an unexpected reply", status: nil),
        ]
        for error in errors {
            let rig = try rig(InviteFakeClient(me: .failure(error)))
            rig.controller.receive(try invite())
            await rig.controller.accept(choice: .setUpEverything, into: rig.store)
            guard case .failed(let message) = rig.controller.state else {
                Issue.record("expected failed for \(error.message), got \(rig.controller.state)")
                continue
            }
            #expect(message != NASInviteController.badTokenMessage)
            #expect(rig.controller.pending == nil)
            rig.controller.saveAnyway(into: rig.store)
            #expect(savedToken(rig) == nil)
        }
    }

    @Test("a quality the person already changed is kept")
    func customisedQualityKept() async throws {
        let rig = try rig(InviteFakeClient(me: me(NASSetupDefaults(downloadMaxHeight: 720))))
        var settings = rig.store.settings
        settings.downloadQuality = .p1080
        rig.store.settings = settings
        rig.controller.receive(try invite())
        await rig.controller.accept(choice: .setUpEverything, into: rig.store)
        #expect(rig.store.settings.downloadQuality == .p1080)
    }

    @Test("server heights map to the nearest lower quality")
    func heightMapping() async throws {
        for (height, expected) in [(900, DownloadQuality.p720), (2160, .p1080), (1080, .p1080)] {
            let rig = try rig(InviteFakeClient(me: me(NASSetupDefaults(downloadMaxHeight: height))))
            rig.controller.receive(try invite())
            await rig.controller.accept(choice: .setUpEverything, into: rig.store)
            #expect(rig.store.settings.downloadQuality == expected)
        }
    }

    @Test("Save anyway is ignored once a different invite has replaced the unreachable one")
    func saveAnywayAfterReplacement() async throws {
        let rig = try rig(InviteFakeClient(me: .failure(YtDlpServerError(message: "x", isTransient: true))))
        rig.controller.receive(try invite("first.local"))
        await rig.controller.accept(choice: .justConnect, into: rig.store)
        #expect(rig.controller.state == .unreachable)
        rig.controller.receive(try invite("second.local"))
        rig.controller.saveAnyway(into: rig.store)
        #expect(rig.controller.state == .pending)
        #expect(savedToken(rig) == nil)
        #expect(rig.store.settings.ytDlpServerURL == nil)
    }
}
