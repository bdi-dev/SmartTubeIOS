import Foundation

/// Test-only launch switches shared by the app and its Foundation-only services.
public enum UITestLaunchConfiguration {
    public static let smokeFixtureEnabled: Bool = {
        #if DEBUG && os(iOS)
        ProcessInfo.processInfo.arguments.contains("--uitesting")
            && ProcessInfo.processInfo.arguments.contains("--uitesting-smoke-fixture")
        #else
        false
        #endif
    }()

    /// True when UI tests need the Recommended section enabled, because they tap its chip:
    /// `--uitesting-enable-recommended`, or `--uitesting-inject-recommended-ids=` (the injected
    /// feed only shows once the section is enabled).
    public static var enablesRecommendedSection: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--uitesting-enable-recommended")
            || args.contains { $0.hasPrefix("--uitesting-inject-recommended-ids=") }
    }
}
