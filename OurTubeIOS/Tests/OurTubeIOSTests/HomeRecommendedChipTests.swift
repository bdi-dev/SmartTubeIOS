import Foundation
import Testing

@testable import OurTubeIOS
@testable import OurTubeIOSCore

// MARK: - HomeRecommendedChipTests
//
// The Recommended chip is not forced onto Home. It appears only when the user has
// enabled the Recommended section in Settings, at the position the user chose.

// `HomeView` is a SwiftUI view, so its static helpers are main-actor isolated.
@MainActor
@Suite("HomeView.visibleSections Recommended chip")
struct HomeRecommendedChipTests {

    @Test("Default settings do not show a Recommended chip")
    func defaultSettingsOmitRecommended() {
        var settings = AppSettings()
        settings.hideShorts = false
        let types = HomeView.visibleSections(for: settings).map(\.type)
        #expect(!types.contains(.recommended))
    }

    @Test("An enabled Recommended section appears in the user's order")
    func enabledRecommendedKeepsUserOrder() {
        var settings = AppSettings()
        settings.hideShorts = false
        settings.enabledSections = [.channels, .recommended, .home]
        let types = HomeView.visibleSections(for: settings).map(\.type)
        #expect(types == [.channels, .recommended, .home])
    }
}
