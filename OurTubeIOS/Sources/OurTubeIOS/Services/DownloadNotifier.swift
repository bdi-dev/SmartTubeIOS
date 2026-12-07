import Foundation
import OurTubeIOSCore
import os

#if os(iOS)
import UIKit
import UserNotifications

private let notifierLog = Logger(subsystem: appSubsystem, category: "DownloadNotifier")
#endif

// MARK: - DownloadEvent

/// How one download ended. Cancelled downloads produce no event.
public enum DownloadEvent: Sendable, Equatable {
    case completed(videoId: String, title: String)
    case failed(videoId: String, title: String, message: String)

    /// The in-app toast text.
    var alert: (title: String, message: String) {
        switch self {
        case .completed(_, let title):
            return (String(localized: "Saved: \(title)", bundle: .module), "")
        case .failed(_, let title, let message):
            return (String(localized: "Failed: \(title)", bundle: .module), message)
        }
    }

    /// The local notification shown when the app is not in front.
    var notification: DownloadNotification {
        switch self {
        case .completed(let videoId, let title):
            // A named key: "%@ saved" and "Saved: %@" would generate the same string-catalog symbol.
            let saved = String(
                localized: "download.notification.saved", defaultValue: "\(title) saved", bundle: .module)
            return DownloadNotification(videoId: videoId, title: saved, body: "")
        case .failed(let videoId, _, _):
            return DownloadNotification(videoId: videoId, title: alert.title, body: alert.message)
        }
    }
}

struct DownloadNotification: Sendable, Equatable {
    let videoId: String
    let title: String
    let body: String
}

// MARK: - DownloadNotifying

/// Raises the actual alerts. Production: `UNUserNotificationCenter` local notifications.
protocol DownloadNotifying: Sendable {
    func requestAuthorization() async
    func post(_ notification: DownloadNotification) async
}

// MARK: - DownloadNotifier

/// Announces finished downloads while the app is not active, and asks for permission the first
/// time something is queued.
@MainActor
public final class DownloadNotifier {
    private let poster: any DownloadNotifying
    private let appIsActive: @MainActor () -> Bool
    private var askedForPermission = false

    init(poster: any DownloadNotifying, appIsActive: @escaping @MainActor () -> Bool) {
        self.poster = poster
        self.appIsActive = appIsActive
    }

    /// The system notifier, or `nil` where there is none (macOS, tvOS) and under UI tests, whose
    /// runs must not be interrupted by the permission prompt.
    public static func system() -> DownloadNotifier? {
        #if os(iOS)
        guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return nil }
        return DownloadNotifier(
            poster: SystemDownloadNotificationPoster(),
            appIsActive: { UIApplication.shared.applicationState == .active })
        #else
        return nil
        #endif
    }

    func requestPermissionOnce() async {
        guard !askedForPermission else { return }
        askedForPermission = true
        await poster.requestAuthorization()
    }

    func handle(_ event: DownloadEvent) async {
        guard !appIsActive() else { return }
        await poster.post(event.notification)
    }
}

#if os(iOS)
/// Local (not push) notifications: no entitlement or paid membership involved. The system only
/// shows the permission prompt the first time, and drops posts when permission was refused.
struct SystemDownloadNotificationPoster: DownloadNotifying {
    private var center: UNUserNotificationCenter { .current() }

    func requestAuthorization() async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            notifierLog.error("authorization request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func post(_ notification: DownloadNotification) async {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "download-\(notification.videoId)", content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            notifierLog.error("could not post notification: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
