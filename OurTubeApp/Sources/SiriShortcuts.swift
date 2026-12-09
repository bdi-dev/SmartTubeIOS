#if os(iOS)
import AppIntents
import UIKit
import OurTubeIOS
import OurTubeIOSCore

// MARK: - OpenYouTubeVideoIntent

/// Opens a YouTube video directly in OurTube from Siri or the Shortcuts app.
///
/// Siri phrases (registered via ``OurTubeShortcuts``):
///   - "Watch on OurTube"
///   - "Open YouTube video in OurTube"
///   - "Play in OurTube"
///
/// The intent extracts the video ID using ``YouTubeLinkHandler`` and fires the
/// existing `ourtube://video/<id>` deep link, which ``AppEntry.handleOpenURL``
/// already handles — no new playback wiring required.
struct OpenYouTubeVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Open YouTube Video in OurTube"
    static let description = IntentDescription(
        "Opens a YouTube video or Short URL directly in OurTube."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "YouTube URL", description: "A YouTube video, Short, or youtu.be URL.")
    var url: URL

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let videoID = YouTubeLinkHandler.videoID(from: url) else {
            throw OurTubeIntentError.notYouTubeURL
        }
        guard let deepLink = URL(string: "ourtube://video/\(videoID)") else {
            throw OurTubeIntentError.invalidURL
        }
        await UIApplication.shared.open(deepLink)
        return .result()
    }
}

// MARK: - Opening the app at a route

/// Intents that open the app hand it a `ourtube://` route, so AppEntry.handleOpenURL is
/// the single place that turns requests into navigation (same as the Share Extension).
@MainActor
private func open(_ route: OurTubeRoute) async {
    await UIApplication.shared.open(route.url)
}

// MARK: - SearchYouTubeIntent

struct SearchYouTubeIntent: AppIntent {
    static let title: LocalizedStringResource = "Search YouTube in OurTube"
    static let description = IntentDescription("Searches YouTube in OurTube.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Search for", requestValueDialog: "What do you want to search for?")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search OurTube for \(\.$query)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OurTubeIntentError.emptySearch }
        await open(.search(query: trimmed))
        return .result()
    }
}

// MARK: - OpenSectionIntent

enum OurTubeSection: String, AppEnum {
    case home, recommended, subscriptions, history, watchLater, playlists, channels
    case shorts, music, news, gaming, live, sports, rss

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Section"
    static let caseDisplayRepresentations: [OurTubeSection: DisplayRepresentation] = [
        .home: "Home", .recommended: "Recommended", .subscriptions: "Subscriptions",
        .history: "History", .watchLater: "Watch Later", .playlists: "Playlists",
        .channels: "Channels", .shorts: "Shorts", .music: "Music", .news: "News",
        .gaming: "Gaming", .live: "Live", .sports: "Sports", .rss: "RSS",
    ]

    var sectionType: BrowseSection.SectionType? { BrowseSection.SectionType(rawValue: rawValue) }
}

struct OpenSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open OurTube Section"
    static let description = IntentDescription("Opens a Home page section such as Subscriptions or Watch Later.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Section")
    var section: OurTubeSection

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$section) in OurTube")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let type = section.sectionType else { throw OurTubeIntentError.invalidURL }
        await open(.section(type))
        return .result()
    }
}

// MARK: - PlayWatchLaterIntent / ContinueWatchingIntent

struct PlayWatchLaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Watch Later"
    static let description = IntentDescription("Plays the first video in your Watch Later playlist.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await open(.playWatchLater)
        return .result()
    }
}

struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Resumes the video you watched last in OurTube.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await open(.continueWatching)
        return .result()
    }
}

// MARK: - Player controls (run without opening the app)

struct PlayPauseVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause OurTube"
    static let description = IntentDescription("Plays or pauses the video playing in OurTube.")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard PlayerRemote.togglePlayPause() else { throw OurTubeIntentError.nothingPlaying }
        return .result()
    }
}

struct SkipForwardIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Forward in OurTube"
    static let description = IntentDescription("Skips forward in the video playing in OurTube.")

    @Parameter(title: "Seconds", default: 10, inclusiveRange: (1, 600))
    var seconds: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        guard PlayerRemote.skip(by: TimeInterval(seconds)) else { throw OurTubeIntentError.nothingPlaying }
        return .result()
    }
}

struct SkipBackwardIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Back in OurTube"
    static let description = IntentDescription("Skips back in the video playing in OurTube.")

    @Parameter(title: "Seconds", default: 10, inclusiveRange: (1, 600))
    var seconds: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        guard PlayerRemote.skip(by: -TimeInterval(seconds)) else { throw OurTubeIntentError.nothingPlaying }
        return .result()
    }
}

struct NextVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Video in OurTube"
    static let description = IntentDescription("Plays the next video in OurTube.")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard PlayerRemote.playNext() else { throw OurTubeIntentError.nothingPlaying }
        return .result()
    }
}

// MARK: - OurTubeShortcuts

/// Registers app shortcuts so they surface in Spotlight, Siri and the Shortcuts app
/// automatically — no user setup required. Apple allows at most 10; skip back/forward stay
/// available as Shortcuts actions.
struct OurTubeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenYouTubeVideoIntent(),
            phrases: [
                "Open YouTube video in \(.applicationName)",
                "Watch on \(.applicationName)",
                "Play in \(.applicationName)",
            ],
            shortTitle: "Open in OurTube",
            systemImageName: "play.rectangle"
        )
        AppShortcut(
            intent: SearchYouTubeIntent(),
            phrases: ["Search \(.applicationName)", "Search YouTube in \(.applicationName)"],
            shortTitle: "Search",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenSectionIntent(),
            phrases: ["Open \(\.$section) in \(.applicationName)", "Show \(\.$section) in \(.applicationName)"],
            shortTitle: "Open Section",
            systemImageName: "square.grid.2x2"
        )
        AppShortcut(
            intent: PlayWatchLaterIntent(),
            phrases: ["Play Watch Later in \(.applicationName)", "Play my Watch Later in \(.applicationName)"],
            shortTitle: "Play Watch Later",
            systemImageName: "clock"
        )
        AppShortcut(
            intent: ContinueWatchingIntent(),
            phrases: ["Continue watching in \(.applicationName)", "Resume \(.applicationName)"],
            shortTitle: "Continue Watching",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: PlayPauseVideoIntent(),
            phrases: ["Pause \(.applicationName)", "Play or pause \(.applicationName)"],
            shortTitle: "Play/Pause",
            systemImageName: "playpause"
        )
        AppShortcut(
            intent: NextVideoIntent(),
            phrases: ["Next video in \(.applicationName)", "Skip video in \(.applicationName)"],
            shortTitle: "Next Video",
            systemImageName: "forward.end"
        )
    }
}

// MARK: - OurTubeIntentError

enum OurTubeIntentError: LocalizedError {
    case invalidURL
    case notYouTubeURL
    case emptySearch
    case nothingPlaying

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Could not build a OurTube deep link."
        case .notYouTubeURL: "The URL doesn't appear to be a YouTube video link."
        case .emptySearch: "Say or type what to search for."
        case .nothingPlaying: "Nothing is playing in OurTube."
        }
    }
}
#endif
