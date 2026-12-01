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
}
