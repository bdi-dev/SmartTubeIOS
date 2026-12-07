import OurTubeIOSCore
import SwiftUI

// The "Settings sync" section, and the hooks that keep the sync running.

// MARK: - Lifecycle

/// Starts settings sync with the app's first screen and syncs again on return to the foreground.
struct SettingsSyncLifecycle: ViewModifier {
    @Environment(SettingsStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { store.startSync() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { store.syncOnForeground() }
            }
    }
}

// MARK: - SettingsSyncSection

struct SettingsSyncSection: View {
    @Environment(SettingsStore.self) private var store
    @State private var confirmingReset = false
    @State private var confirmingCloudTakeover = false

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle(isOn: $store.isSyncEnabled) {
                Text("Sync settings", bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncToggle)
            if store.isSyncEnabled, let sync = store.sync {
                rows(for: sync)
            }
        } header: {
            Text("Settings sync", bundle: .module)
        } footer: {
            Text(
                "Keeps your app settings when you reinstall or add a device; the newest change wins. Sign-ins, the server token and the PIN stay on this device. This is separate from Sync to iCloud, which covers subscriptions, feeds, watch positions and the queue.",
                bundle: .module
            )
        }
    }

    @ViewBuilder
    private func rows(for sync: SettingsSyncCoordinator) -> some View {
        status(SettingsSyncText.cloud(sync.cloudStatus), id: AccessibilityID.Settings.settingsSyncCloudStatus)
        #if os(tvOS)
        // Apple TV has no way to sign in to a NAS, so "sign in to sync" would lead nowhere.
        if sync.remoteStatus != .off {
            status(SettingsSyncText.nas(sync.remoteStatus), id: AccessibilityID.Settings.settingsSyncNASStatus)
        }
        #else
        status(SettingsSyncText.nas(sync.remoteStatus), id: AccessibilityID.Settings.settingsSyncNASStatus)
        #endif
        if sync.cloudStatus == .unavailable(SettingsSyncCoordinator.foreignCloudMessage) {
            cloudTakeover(sync)
        }
        ForEach(sync.pendingConfirmation, id: \.self) { key in
            replacementRows(for: key, sync: sync)
        }
        Button {
            // Also asks a server that was too old before, in case it has been updated since.
            Task { await sync.remoteSignedIn() }
        } label: {
            Text("Sync now", bundle: .module)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncNowButton)
        if SettingsSyncText.canReset(sync.remoteStatus) {
            Button(role: .destructive) {
                confirmingReset = true
            } label: {
                Text("Reset NAS copy", bundle: .module)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncResetButton)
            .confirmationDialog(
                Text("Delete the settings stored on the NAS?", bundle: .module),
                isPresented: $confirmingReset, titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    Task { await sync.resetRemoteCopy() }
                } label: {
                    Text("Reset NAS copy", bundle: .module)
                }
            } message: {
                Text(
                    "Settings on this device do not change. They are uploaded again at the next sync.",
                    bundle: .module)
            }
        }
    }

    private func cloudTakeover(_ sync: SettingsSyncCoordinator) -> some View {
        Button(role: .destructive) {
            confirmingCloudTakeover = true
        } label: {
            Text("Use iCloud for this profile", bundle: .module)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncCloudTakeover)
        .confirmationDialog(
            Text("Replace the settings stored in iCloud?", bundle: .module),
            isPresented: $confirmingCloudTakeover, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await sync.replaceForeignCloudCopy() }
            } label: {
                Text("Use iCloud for this profile", bundle: .module)
            }
        } message: {
            Text(
                "The iCloud copy of the other profile is replaced with the settings on this device.",
                bundle: .module)
        }
    }

    private func status(_ text: String, id: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier(id)
    }

    /// A server address from iCloud never replaces a different one without being asked: the token
    /// kept on this device would be sent there.
    @ViewBuilder
    private func replacementRows(for key: String, sync: SettingsSyncCoordinator) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(SettingsSyncText.replacementTitle(for: key))
            if let address = sync.pendingAddress(for: key) {
                Text(verbatim: address)  // verbatim: a server address, never translated
                    .font(.footnote.monospaced())
            } else {
                Text("No address: it was removed on another device.", bundle: .module)
                    .font(.footnote)
            }
            if key == SettingsSyncText.nasAddressKey {
                Text("Your server token is sent to this address, so only accept one you recognise.", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncPending(key))
        Button {
            sync.confirmReplacing(keys: [key])
        } label: {
            Text("Use the iCloud address", bundle: .module)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncAccept(key))
        Button {
            sync.declineReplacing(keys: [key])
        } label: {
            Text("Keep this device's address", bundle: .module)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.settingsSyncDecline(key))
    }
}

// MARK: - ResetAllSettingsButton

/// "Reset All Settings" asks first, and says whether the other devices are affected.
struct ResetAllSettingsButton: View {
    @Environment(SettingsStore.self) private var store
    @State private var confirming = false

    var body: some View {
        Button("Reset All Settings", role: .destructive) { confirming = true }
            .accessibilityIdentifier(AccessibilityID.Settings.resetAllButton)
            .alert(Text("Put your settings back to the defaults?", bundle: .module), isPresented: $confirming) {
                Button(role: .cancel) {
                } label: {
                    Text("Cancel", bundle: .module)
                }
                Button(role: .destructive) {
                    store.reset()
                } label: {
                    Text("Reset", bundle: .module)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.resetAllConfirmButton)
            } message: {
                Text(SettingsSyncText.resetWarning(syncEnabled: store.isSyncEnabled))
            }
    }
}

// MARK: - SettingsSyncText

/// The wording of the sync section. A server without the settings route is a normal state, not an error.
enum SettingsSyncText {
    static let nasAddressKey = "ytDlpServerURL"

    static func cloud(_ status: SettingsSyncStatus) -> String {
        switch status {
        case .off: String(localized: "iCloud: off", bundle: .module)
        // The reasons already name iCloud or the NAS profile.
        case .unavailable(SettingsSyncCoordinator.foreignCloudMessage):
            String(localized: "iCloud holds settings for another NAS profile", bundle: .module)
        case .unavailable(SettingsSyncCoordinator.unknownProfileMessage):
            String(localized: "Waiting for the NAS to say whose profile this is", bundle: .module)
        case .unavailable(let reason): reason
        case .idle(nil): String(localized: "iCloud: ready", bundle: .module)
        case .idle(let date?): String(localized: "iCloud: synced \(relative(date))", bundle: .module)
        case .syncing: String(localized: "iCloud: syncing…", bundle: .module)
        case .failed(let message): String(localized: "iCloud: \(message)", bundle: .module)
        }
    }

    static func nas(_ status: SettingsSyncStatus) -> String {
        switch status {
        case .off: String(localized: "NAS: sign in to sync", bundle: .module)
        // The only reason the coordinator gives for the NAS: the server predates /v1/settings.
        case .unavailable:
            String(localized: "NAS: this server does not support settings sync yet", bundle: .module)
        case .idle(nil): String(localized: "NAS: ready", bundle: .module)
        case .idle(let date?): String(localized: "NAS: synced \(relative(date))", bundle: .module)
        case .syncing: String(localized: "NAS: syncing…", bundle: .module)
        case .failed(let message): String(localized: "NAS: \(message)", bundle: .module)
        }
    }

    /// There is a NAS copy to delete only on a server that has the route and a signed-in person.
    static func canReset(_ status: SettingsSyncStatus) -> Bool {
        switch status {
        case .idle, .failed: true
        case .off, .unavailable, .syncing: false
        }
    }

    static func resetWarning(syncEnabled: Bool) -> String {
        syncEnabled
            ? String(
                localized:
                    "This resets your settings on this device and on every device that syncs them with it, and removes the Settings PIN on this device. Sign-ins, server addresses and the NAS download mode are kept.",
                bundle: .module)
            : String(
                localized:
                    "This resets settings on this device only and removes the Settings PIN. Sign-ins, server addresses and the NAS download mode are kept. Settings synced elsewhere come back when you switch Sync settings on.",
                bundle: .module)
    }

    static func replacementTitle(for key: String) -> String {
        key == nasAddressKey
            ? String(localized: "iCloud has a different NAS server address", bundle: .module)
            : String(localized: "iCloud has a different PO token service address", bundle: .module)
    }

    private static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}
