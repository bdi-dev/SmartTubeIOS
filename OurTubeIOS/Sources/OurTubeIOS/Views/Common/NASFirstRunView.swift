import OurTubeIOSCore
import SwiftUI

#if os(iOS)
extension View {
    /// Shows the "Connect to your home server" card above this screen until a server is set up or the
    /// person says "Not now".
    func nasFirstRunCard() -> some View {
        modifier(NASFirstRunModifier())
    }
}

// MARK: - NASFirstRunModifier

/// Owns the invite flow, so its result alert stays up after the card has gone.
private struct NASFirstRunModifier: ViewModifier {
    @Environment(SettingsStore.self) private var settingsStore
    @AppStorage(NASFirstRunPolicy.dismissedKey) private var dismissed = false
    /// Assumed true until checked, so the card never flashes for a person who has a server.
    @State private var configured = true
    @State private var invites = NASInviteController()
    @State private var showDetails = false
    /// The details sheet's invite, handed over once the sheet has closed so the alert can show.
    @State private var entered: NASInviteLink?
    @State private var pasteFailed = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if NASFirstRunPolicy.shouldShow(configured: configured, dismissed: dismissed) {
                    // Scrolls only when the text is too large to fit.
                    ViewThatFits(in: .vertical) {
                        card
                        ScrollView { card }
                    }
                    .background(.background)
                }
            }
            .onAppear(perform: check)
            .onChange(of: settingsStore.settings.ytDlpServerURL) { check() }
            .onChange(of: invites.state) { check() }
            .sheet(isPresented: $showDetails, onDismiss: handOver, content: detailsSheet)
            .nasInviteAlert(invites, settings: settingsStore)
    }

    private func detailsSheet() -> some View {
        NASServerDetailsSheet { entered = $0 }
    }

    private func handOver() {
        if let entered { invites.receive(entered) }
        entered = nil
    }

    private func check() {
        // The UI-test fixture has no server by design; the card would only be in the way.
        configured =
            UITestLaunchConfiguration.smokeFixtureEnabled || YtDlpServerConfig.current().isConfigured
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to your home server", bundle: .module)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(
                "OurTube can save videos on your own computer at home and keep your list there, so downloads are faster and shared with your family. You need the link or the code from whoever runs the server.",
                bundle: .module
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Text("Paste invite link", bundle: .module)
                    .font(.subheadline)
                PasteButton(payloadType: String.self) { strings in
                    // The paste handler is not isolated to the main actor.
                    Task { @MainActor in paste(strings.joined(separator: " ")) }
                }
                .accessibilityLabel(String(localized: "Paste invite link", bundle: .module))
                .accessibilityIdentifier(AccessibilityID.Downloads.firstRunPaste)
            }
            if pasteFailed {
                Text("That is not an OurTube invite link.", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier(AccessibilityID.Downloads.firstRunPasteError)
            }
            Button {
                showDetails = true
            } label: {
                Text("Enter server details", bundle: .module)
                    .frame(minHeight: LibraryRow.minimumTarget)
            }
            .accessibilityIdentifier(AccessibilityID.Downloads.firstRunEnter)
            Button {
                dismissed = true
            } label: {
                Text("Not now", bundle: .module)
                    .frame(minHeight: LibraryRow.minimumTarget)
            }
            .accessibilityIdentifier(AccessibilityID.Downloads.firstRunDismiss)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Downloads.firstRunCard)
    }

    private func paste(_ text: String) {
        let invite = NASFirstRunPolicy.invite(fromPasted: text)
        pasteFailed = invite == nil
        if let invite { invites.receive(invite) }
    }
}

// MARK: - NASServerDetailsSheet

/// Address and token by hand, with "Test connection". "Connect" closes the sheet and asks the same
/// question an invite link does.
private struct NASServerDetailsSheet: View {
    let onConnect: (NASInviteLink) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model = NASFirstRunViewModel()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "Server address", bundle: .module), text: $model.address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier(AccessibilityID.Downloads.firstRunURLField)
                    hint(model.addressHint)
                    SecureField(String(localized: "Code", bundle: .module), text: $model.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier(AccessibilityID.Downloads.firstRunTokenField)
                    hint(model.tokenHint)
                }
                Section {
                    Button {
                        Task { await model.test() }
                    } label: {
                        HStack {
                            Text("Test connection", bundle: .module)
                            if model.isTesting { ProgressView() }
                        }
                    }
                    .disabled(model.isTesting || model.invite == nil)
                    .accessibilityIdentifier(AccessibilityID.Downloads.firstRunTest)
                    if let result = model.result {
                        Text(NASFirstRunViewModel.message(for: result))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier(AccessibilityID.Downloads.firstRunTestResult)
                    }
                }
            }
            .navigationTitle(Text("Server details", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Connect", bundle: .module)) {
                        guard let invite = model.invite else { return }
                        onConnect(invite)
                        dismiss()
                    }
                    .disabled(model.invite == nil)
                    .accessibilityIdentifier(AccessibilityID.Downloads.firstRunConnect)
                }
            }
        }
    }

    @ViewBuilder private func hint(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }
}
#endif
