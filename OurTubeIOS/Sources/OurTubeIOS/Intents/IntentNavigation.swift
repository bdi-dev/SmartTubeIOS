import Foundation

// MARK: - Navigation requests from App Intents / Spotlight
//
// AppEntry.handleOpenURL turns `ourtube://search` and `ourtube://section/…` routes into
// these notifications; MainTabView (RootView.swift) switches tab and section.

extension Notification.Name {
    /// userInfo: "query" (String)
    public static let ourTubeOpenSearch = Notification.Name("com.ourtube.intent.openSearch")
    /// userInfo: "section" (BrowseSection.SectionType raw value)
    public static let ourTubeOpenSection = Notification.Name("com.ourtube.intent.openSection")
}
