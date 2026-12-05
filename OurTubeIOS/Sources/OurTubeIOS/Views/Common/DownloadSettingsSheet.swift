import OurTubeIOSCore
import SwiftUI

#if os(iOS)
/// The download switches, opened from the Downloads toolbar. The identifiers are the ones the
/// toggles had when they sat at the top of the screen.
struct DownloadSettingsSheet: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(VideoDownloadService.self) private var downloadService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settingsStore
        NavigationStack {
            Form {
                Section {
                    Toggle("Enable downloads", isOn: $settings.settings.downloadsEnabled)
                        .accessibilityIdentifier(AccessibilityID.Downloads.enableToggle)
                        .onChange(of: settings.settings.downloadsEnabled) { _, _ in
                            downloadService.refreshPolicy()
                        }
                    Toggle("Enable cellular", isOn: $settings.settings.allowCellularDownloads)
                        .accessibilityIdentifier(AccessibilityID.Downloads.cellularToggle)
                        .disabled(!settings.settings.downloadsEnabled)
                        .onChange(of: settings.settings.allowCellularDownloads) { _, _ in
                            downloadService.refreshPolicy()
                        }
                }
            }
            .navigationTitle("Download settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier(AccessibilityID.Downloads.settingsDone)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
#endif
