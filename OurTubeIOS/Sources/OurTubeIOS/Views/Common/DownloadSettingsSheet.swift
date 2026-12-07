import OurTubeIOSCore
import SwiftUI

#if os(iOS)
/// The download switches and default quality, opened from the Downloads toolbar. The toggle
/// identifiers are the ones they had when they sat at the top of the screen.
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
                Section {
                    Picker(selection: $settings.settings.downloadQuality) {
                        ForEach(DownloadQuality.allCases, id: \.self) { quality in
                            Text(quality.localizedName).tag(quality)
                        }
                    } label: {
                        Text("Default quality", bundle: .module)
                    }
                    .accessibilityIdentifier(AccessibilityID.Downloads.qualityPicker)
                } footer: {
                    Text("Resolution limits apply to downloads from your NAS.", bundle: .module)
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
