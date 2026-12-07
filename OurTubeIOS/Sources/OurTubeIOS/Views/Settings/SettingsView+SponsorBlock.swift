import OurTubeIOSCore
import SwiftUI

// The SponsorBlock and DeArrow sections, moved out of SettingsView.swift to keep its body under the
// length limit.

extension SettingsView {
    // MARK: - SponsorBlock

    var sponsorBlockSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("Enable SponsorBlock", isOn: $store.settings.sponsorBlockEnabled)
                .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockToggle)

            if store.settings.sponsorBlockEnabled {
                ForEach(SponsorSegment.Category.allCases, id: \.self) { cat in
                    HStack {
                        Circle()
                            .fill(cat.color)
                            .frame(width: 10, height: 10)
                        SettingsPicker(
                            LocalizedStringKey(cat.displayName),
                            selection: Binding(
                                get: { store.settings.sponsorBlockActions[cat] ?? .nothing },
                                set: { store.settings.sponsorBlockActions[cat] = $0 }
                            ),
                            options: [
                                .init(title: "Skip", value: AppSettings.SponsorBlockAction.skip),
                                .init(title: "Show Toast", value: AppSettings.SponsorBlockAction.showToast),
                                .init(title: "Nothing", value: AppSettings.SponsorBlockAction.nothing),
                            ]
                        )
                        .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockAction(cat.rawValue))
                    }
                }

                // Minimum segment duration
                SettingsPicker(
                    "Min. Segment Length", selection: $store.settings.sponsorBlockMinSegmentDuration,
                    options: [
                        .init(title: "Off", value: 0.0),
                        .init(title: "1s", value: 1.0),
                        .init(title: "2s", value: 2.0),
                        .init(title: "5s", value: 5.0),
                        .init(title: "10s", value: 10.0),
                    ])

                // Excluded channels
                NavigationLink("Excluded Channels (\(store.settings.sponsorBlockExcludedChannels.count))") {
                    SponsorBlockExcludedChannelsView()
                }
                .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockExcludedChannels)
            }
        } header: {
            Text("SponsorBlock")
        } footer: {
            Text("Skip \u{2014} auto-skips. Show Toast \u{2014} shows a skip button. Nothing \u{2014} plays through.")
        }
    }

    // MARK: - DeArrow

    var deArrowSection: some View {
        @Bindable var store = store
        return Section {
            Toggle("Enable DeArrow", isOn: $store.settings.deArrowEnabled)
        } header: {
            Text("DeArrow")
        } footer: {
            Text("Replace clickbait titles and thumbnails with community-sourced alternatives.")
        }
    }
}
