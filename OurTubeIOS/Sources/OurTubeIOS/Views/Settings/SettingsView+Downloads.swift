import OurTubeIOSCore
import SwiftUI

// The Downloads settings section and the yt-dlp server rows, moved out of SettingsView.swift to
// keep that file under the length limit. Pure move; the only change is that members used by the
// section are no longer private.

extension SettingsView {
    // MARK: - Downloads

    #if os(iOS)
    /// Turning alerts on asks for notification permission (reverting the switch if refused) and
    /// schedules background refresh; turning them off cancels it.
    private func applyNewUploadAlerts(_ on: Bool) async {
        guard on else {
            NewUploadNotifier.cancelBackgroundRefresh()
            return
        }
        let granted = await NewUploadNotifier(api: InnerTubeAPI()).enable()
        if granted {
            NewUploadNotifier.scheduleBackgroundRefresh()
        } else {
            store.settings.notifyNewUploads = false
        }
    }
    #endif

    #if !os(tvOS)
    var downloadsSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("Auto-download Watch Later", isOn: $store.settings.autoDownloadWatchLater)
                .accessibilityIdentifier(AccessibilityID.Settings.autoDownloadWatchLaterToggle)
            Toggle("Only on Wi-Fi", isOn: $store.settings.autoDownloadOnlyOnWiFi)
                .disabled(!store.settings.autoDownloadWatchLater)
                .accessibilityIdentifier(AccessibilityID.Settings.autoDownloadWiFiOnlyToggle)
            YtDlpServerSettingsRows(draft: nasDraft, focus: $nasFocus)
            #if os(iOS)
            Toggle("New upload alerts", isOn: $store.settings.notifyNewUploads)
                .accessibilityIdentifier(AccessibilityID.Settings.notifyNewUploadsToggle)
                .onChange(of: store.settings.notifyNewUploads) { _, on in
                    Task { await applyNewUploadAlerts(on) }
                }
            #endif
        } header: {
            Text("Downloads")
        } footer: {
            Text(
                "New Watch Later videos (up to 5 at a time, under 3 hours) are downloaded when you open the app. New upload alerts are local notifications for channels you follow in OurTube and for your signed-in subscriptions. The optional yt-dlp server is your own machine running tools/ytdlp-server; reach it over Tailscale (https is safer). It also fetches videos the app cannot play itself. Downloads are never deleted automatically.",
                bundle: .module
            )
        }
    }
    #endif
}

// MARK: - yt-dlp server rows

#if !os(tvOS)
/// Settings for the optional yt-dlp companion server: when to use it, where it is, its token
/// (kept in the Keychain), and a connection test that also checks the token. Address and token are
/// saved on Return, on leaving the field or by "Test connection", never per keystroke.
private struct YtDlpServerSettingsRows: View {
    @Environment(SettingsStore.self) private var store
    let draft: NASServerDraftModel
    let focus: FocusState<NASServerDraftModel.Field?>.Binding

    var body: some View {
        @Bindable var store = store
        Picker(selection: $store.settings.ytDlpMode) {
            Text("Off", bundle: .module).tag(YtDlpMode.off)
            Text("Fallback", bundle: .module).tag(YtDlpMode.fallback)
            Text("Always", bundle: .module).tag(YtDlpMode.always)
        } label: {
            Text("yt-dlp server", bundle: .module)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.ytDlpModePicker)
        if store.settings.ytDlpMode != .off {
            serverRows
        }
    }

    @ViewBuilder
    private var serverRows: some View {
        @Bindable var draft = draft
        TextField(text: $draft.urlText) {
            Text("Server URL", bundle: .module)
        }
        #if os(iOS)
        .keyboardType(.URL)
        .textInputAutocapitalization(.never)
        #endif
        .autocorrectionDisabled()
        .focused(focus, equals: .url)
        .onSubmit { draft.commit(.url, into: store) }
        .accessibilityIdentifier(AccessibilityID.Settings.ytDlpURLField)
        if let issue = draft.urlIssue {
            hint(Self.hint(for: issue), id: AccessibilityID.Settings.ytDlpURLHint)
        }
        SecureField(text: $draft.tokenText) {
            Text("Token", bundle: .module)
        }
        .autocorrectionDisabled()
        .focused(focus, equals: .token)
        .onSubmit { draft.commit(.token, into: store) }
        .accessibilityIdentifier(AccessibilityID.Settings.ytDlpTokenField)
        if let issue = draft.tokenIssue {
            hint(Self.hint(for: issue), id: AccessibilityID.Settings.ytDlpTokenHint)
        }
        Button {
            Task { await draft.testConnection(into: store) }
        } label: {
            HStack {
                Text("Test connection", bundle: .module)
                if draft.isTesting { ProgressView() }
            }
        }
        .disabled(!draft.canTest)
        .accessibilityIdentifier(AccessibilityID.Settings.ytDlpTestButton)
        if let result = draft.testResult {
            Text(result.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Settings.ytDlpTestResult)
        } else {
            accountRow
        }
        if let target = NASStatusTarget(baseURL: store.settings.ytDlpServerURL, token: draft.savedToken) {
            NavigationLink {
                NASStatusView(client: target.client, host: target.host)
            } label: {
                Text("NAS status", bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.nasStatusLink)
        }
        if !draft.savedToken.isEmpty {
            Button(role: .destructive) {
                draft.signOut(store)
            } label: {
                Text("Sign Out", bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.ytDlpSignOutButton)
        }
    }

    private func hint(_ text: String, id: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.red)
            .accessibilityIdentifier(id)
    }

    private static func hint(for issue: NASCredentialValidator.URLIssue) -> String {
        switch issue {
        case .empty, .notHTTP:
            String(localized: "The address must start with http:// or https://", bundle: .module)
        case .missingHost:
            String(localized: "The address is missing the server name", bundle: .module)
        }
    }

    private static func hint(for issue: NASCredentialValidator.TokenIssue) -> String {
        switch issue {
        case .empty, .tooShort:
            String(localized: "The token is too short. Copy all of it.", bundle: .module)
        case .containsWhitespace:
            String(localized: "The token cannot contain spaces", bundle: .module)
        case .tooLong:
            String(localized: "The token is too long", bundle: .module)
        case .invalidCharacters:
            String(localized: "The token can only contain letters, numbers, - and _", bundle: .module)
        }
    }

    /// Only the states that say something: a server too old for `/v1/me` shows nothing.
    @ViewBuilder
    private var accountRow: some View {
        switch draft.account.state {
        case .signedIn(let name, _):
            Text("Signed in as \(name)", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Settings.ytDlpAccountRow)
        case .rejected:
            Text("Token revoked or wrong", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier(AccessibilityID.Settings.ytDlpAccountRow)
        case .unreachable:
            Text("NAS unreachable", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Settings.ytDlpAccountRow)
        case .idle, .unsupported:
            EmptyView()
        }
    }
}

// MARK: - Field lifecycle

/// Loading and committing for the server fields, attached to the Settings form: unlike a row, it
/// stays put while the list scrolls.
struct NASServerFieldCommits: ViewModifier {
    let draft: NASServerDraftModel
    let focus: NASServerDraftModel.Field?
    let store: SettingsStore
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: store.settings.ytDlpMode == .off) {
                draft.load(from: store)
                if store.settings.ytDlpMode != .off { await draft.refreshAccount(store) }
            }
            // An invite accepted while this screen is open changes the token, the address or both.
            .task {
                let changes = NotificationCenter.default.notifications(named: YtDlpServerConfig.tokenDidChange)
                    .map { _ in () }
                for await _ in changes { draft.reloadIfSavedChanged(store) }
            }
            .onChange(of: store.settings.ytDlpServerURL) { draft.reloadIfSavedChanged(store) }
            .onChange(of: focus) { previous, _ in
                if let previous { draft.commit(previous, into: store) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { draft.commitAll(into: store) }
            }
            .onDisappear { draft.commitAll(into: store) }
    }
}
#endif
