# Architecture overview

> How to update this doc: regenerate the module table's line counts with `just metrics`;
> update the target list whenever WS8 changes `Package.swift` targets. This doc describes
> the system as it is, not the target state — the modernization plan (private repo, see [docs/README.md](README.md)) describes that.

## Containers

```mermaid
graph TD
    subgraph Apps["App targets (OurTubeApp/)"]
        iOS["iOS + Catalyst app<br/>(iPhone/iPad/Mac)"]
        TV["tvOS app"]
        Share["Share Extension"]
        Safari["Safari Web Extension"]
        Widget["Download Widget"]
    end
    subgraph Pkg["OurTubeIOS/ (Swift Package)"]
        UI["OurTubeIOS<br/>Views, ViewModels, Services"]
        Core["OurTubeIOSCore<br/>View models, Stores, Settings, Decision engines"]
        Kit["InnerTubeKit<br/>InnerTube API, client profiles, PoToken, HLS parsing, wire models"]
    end
    subgraph Ext["External systems"]
        InnerTube["InnerTube endpoints<br/>(youtubei.googleapis.com, www.youtube.com)"]
        SponsorBlock["SponsorBlock / DeArrow APIs"]
        Firebase["Firebase (Crashlytics, Analytics)"]
        iCloudKVS["iCloud Key-Value Store"]
        WebPlayer["WKWebView-hosted YouTube pages<br/>(TOS player, BotGuard, N-descrambling)"]
    end

    iOS --> UI
    TV --> UI
    Share --> Core
    Safari -.->|"re-implements YouTubeLinkHandler.videoID in JS"| Core
    Widget --> Core
    UI --> Core
    Core --> Kit
    Kit --> InnerTube
    Core --> SponsorBlock
    UI --> Firebase
    Core --> iCloudKVS
    UI --> WebPlayer
    WebPlayer --> InnerTube
```

Dependency direction: `InnerTubeKit` depends on nothing and must never import `OurTubeIOSCore`
(enforced — it is a separate target, ADR-0010). `OurTubeIOSCore` must never import `OurTubeIOS`, SwiftUI, UIKit, AVFoundation, or WebKit (declared in `Package.swift`, **not currently enforced** — see `docs/modernization/AUDIT.md` §2.1). App targets depend on the package; the package never depends on an app target.

## Modules

| Module / area | Directory | Owner workstream | Notes |
|---|---|---|---|
| `InnerTubeKit` (stream extractor) | `OurTubeIOS/Sources/InnerTubeKit/` | WS6, WS8 | InnerTube API, client profiles, PoToken/BotGuard, HLS parsers, wire models. No app state. ADR-0010 |
| `OurTubeIOSCore` | `OurTubeIOS/Sources/OurTubeIOSCore/` | WS6 (core hardening), WS3 (tests) | Re-exports `InnerTubeKit`. Should be Foundation-only; currently imports SwiftUI/AVFoundation/ActivityKit too |
| `OurTubeIOS` (views/view models/services) | `OurTubeIOS/Sources/OurTubeIOS/` | WS7 (UI/composition), WS4/WS5 (player) | |
| Playback (`PlaybackViewModel` + AVPlayer path) | `OurTubeIOS/Sources/OurTubeIOS/ViewModels/PlaybackViewModel*.swift` | WS4 (seams/pipeline), WS5 (session) | The critical path — see below |
| TOS player (WKWebView embed) | `OurTubeIOS/Sources/OurTubeIOS/Views/Player/TOSPlayer*.swift` | WS5 | Default player on iOS (ADR pending, WS2-T2.3) |
| Shorts embed player | `OurTubeIOS/Sources/OurTubeIOS/Views/Player/ShortsEmbed*.swift` | WS5 | |
| mpv engine (tvOS, opt-in) | `OurTubeIOS/Sources/OurTubeIOS/Views/Player/MPV/`, `OurTubeIOSCore/MPVStreamSelector.swift` | WS5 | libmpv via MPVKit, tvOS slice only. Routed by `PlayerScreen`. ADR-0011 |
| Stream resolution (JS extractors, descramblers) | `OurTubeIOS/Sources/OurTubeIOS/Services/YouTube*.swift`, `BotGuardWebViewRunner.swift` | WS4 | New `StreamResolver` target planned (WS8) |
| App targets, composition roots | `OurTubeApp/Sources/`, `OurTubeApp/OurTubeTV/` | WS7, WS1 | |
| Tests | `OurTubeIOS/Tests/`, `OurTubeApp/UITests/` | WS3 | |
| Tooling / CI | repo root, `.github/`, `scripts/`, `justfile` | WS1 | |
| Docs / tasks | `docs/**`, `tasks/**` | WS2 | |

Full file-ownership-during-parallel-work table: `docs/modernization/PLAN.md` §4 (private repo, pending WS2-T2.6).

## Playback

The pipeline as it exists today (**legacy cascade** — pre-WS4; WS4 replaces the ordered-branch cascade with a `StreamSource`/`ResolutionPipeline` strangler fig, see `docs/modernization/workstreams/WS4-playback-seams-and-pipeline.md`):

1. A tap reaches `PlayerRouter.open` (`PlayerRouter.swift:41-48`) — the one clean routing seam in the whole subsystem.
2. `PlayerRouter` picks one of two branches:
   - **TOS branch** (default on iOS): `TOSPlayerViewModel` drives a WKWebView-hosted YouTube IFrame player.
   - **AVPlayer branch**: `PlayerStateStore` → `PlayerView.onAppear` → `PlaybackViewModel.load` → `loadAsync` → a primary iOS-client HLS attempt → `exhaustiveRetry` if that fails.
3. `exhaustiveRetry` (`PlaybackViewModel+Fallback.swift:88-528`, ~440 lines) tries stream methods in a hand-written, ordered cascade — roughly 20 branches across 13 named stream methods (`StreamMethodProbeSupport.knownMethods`) plus 6 unnamed ones (proxy-HLS, DASH composition, muxed itag-18, yt-dlp-style, n-descrambled, embed). One race of three paths runs concurrently; the 7-InnerTube-client list is written twice in different shapes (a `TaskGroup` and a serial loop) that must be kept in sync by hand.
4. Whichever path succeeds calls into the repeated-six-times `.readyToPlay` bookkeeping ritual (duration refresh, seek restore, load audio tracks, clear loading state, record timing) — one of the concrete duplication problems WS4 targets first.

On tvOS and macOS the player is presented straight from a view through `PlayerScreen`, the
counterpart of `PlayerRouter`. On tvOS it also picks the engine: with
`AppSettings.useMPVPlayerOnTV` on, `MPVPlayerView` asks a short list of client profiles for a
`PlayerInfo`, lets `MPVStreamSelector` rank every direct stream and HLS variant by what the device
decodes smoothly, and hands the best `MPVStreamPlan` to libmpv — none of the cascade above is
involved (ADR-0011).

Three players — AVPlayer, TOS, Shorts embed — each independently wire SponsorBlock, watch-history and Now Playing rather than sharing one interface; WS5 introduces `PlaybackSession` to unify them once WS4's seams exist.

Full evidence and line numbers: `docs/modernization/AUDIT.md` §2.2.

## Deep links

Four entry adapters converge on one point:

- Share Extension → `YouTubeLinkHandler.videoID`
- Siri Shortcuts
- Safari Web Extension (re-implements `YouTubeLinkHandler.videoID` in JavaScript, kept in sync by hand with a policing test — a duplication WS6 should resolve)
- Custom URL scheme

All four set `browseViewModel.deepLinkedVideo`, which `AppEntry`/`BrowseView` observes to open the player. There is no router; navigation state (`selectedVideo`, `selectedPlaylist`, `channelDestination`, `showSignIn`) is re-declared per-view in 6-7 places (WS7-T7.x introduces `AppRouter`).

## Downloads

Personal-build offline library (ADR-0012). `VideoDownloadService` (OurTubeIOS) queues downloads
and delegates network work to a `DownloadFetching` seam; `DownloadStore` (OurTubeIOSCore) owns
the manifest, per-video status and the files in `Documents/OurTubeDownloads`. `DownloadsView`
lists them and plays completed files through the AVPlayer pipeline (`PlayerRouter.openLocal`).

**Events.** `VideoDownloadService.downloadEvents()` gives each subscriber its own `AsyncStream` of
`DownloadEvent` (completed or failed, with the title; cancellations produce none). `RootView` and the
player turn them into toasts; `DownloadNotifier` posts a local notification when the app is not active
(iOS only).

**Queue persistence.** Each manifest entry stores the whole request (audio only, `maxHeight`,
`forceServer`), so a relaunch or Retry asks for the same thing. `recoverInterruptedDownloads()` puts
queued entries back in manifest order, re-attaches live background transfers, finishes fully staged
ones and marks the rest failed ("Interrupted"). The quality cap is sent to the yt-dlp server.

## Settings sync

`SettingsStore` stamps each setting the person changes; `SettingsSyncCoordinator` (`OurTubeIOSCore`)
merges the device, iCloud and NAS copies, newest change per key. The app layer supplies
`UbiquitousSettingsCloudStore` and `URLSessionSettingsRemote`. See
[how-to/settings-sync.md](how-to/settings-sync.md).
