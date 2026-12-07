import OurTubeIOSCore
import SwiftUI

// The "Sync to iCloud" rows of the General section.

extension SettingsView {
    @ViewBuilder
    var iCloudSyncRows: some View {
        @Bindable var store = store
        let reason = Self.iCloudUnavailableReason(ICloudAvailability.current())
        Toggle("Sync to iCloud", isOn: $store.settings.iCloudSyncEnabled)
            .disabled(reason != nil)
            .accessibilityIdentifier(AccessibilityID.Settings.iCloudSyncToggle)
        if let reason {
            Text(reason)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Settings.iCloudUnavailableNote)
        }
    }

    /// Why the toggle is disabled; nil when this device and build can use iCloud.
    static func iCloudUnavailableReason(_ availability: ICloudAvailability) -> String? {
        switch availability {
        case .available: nil
        case .notInBuild: String(localized: "iCloud sync is not part of this build", bundle: .module)
        case .signedOut: String(localized: "Sign in to iCloud to use iCloud sync", bundle: .module)
        }
    }
}
