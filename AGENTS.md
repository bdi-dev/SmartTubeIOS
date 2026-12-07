# OurTube — agent guide

Native Swift/SwiftUI YouTube client for iOS/iPadOS (17+), macOS Catalyst (14+) and tvOS (17+).
Package `OurTubeIOS/` (targets `InnerTubeKit` = the stream extractor: InnerTube API, client
profiles, PoToken, HLS parsing, wire models — no app state; `OurTubeIOSCore` = Foundation-only
view models/stores/settings, re-exports `InnerTubeKit`; `OurTubeIOS` = SwiftUI views, view
models, services) + Xcode project `OurTubeApp/`
(iOS+Catalyst app, tvOS app, Share/Safari extensions, Download widget, UI-test targets).
Architecture map: docs/architecture.md · Glossary: CONTEXT.md · Decisions: docs/adr/ · Plan: docs/modernization/

## Commands (always via `just`; run `just` to list)
- `just ci` — secrets check + format check + lint + unit tests. Run before every commit.
- `just build` / `just build-tvos` — simulator builds, no signing needed.
- `just test-unit` / `just test-unit-filter <Name>` — Swift Testing package tests (no simulator).
- `just test-unit-sim` — the same package tests through `xcodebuild` on the simulator (the working command; see Gotchas).
- `just test-smoke` — hermetic UI smoke plan. `just test-ui` — live UI plan (needs signed-in simulator; 3 workers max, see docs/how-to/run-tests.md).
- `just format` — swift-format in place. `just lint` — SwiftLint against the committed baseline.

## Lint and format on every code change
Any change to a `.swift` file is checked before you commit and before you report it done. Run these on the files you touched:
1. `just format`, or `xcrun swift-format format --in-place --configuration .swift-format <files>`.
2. `xcrun swift-format lint --strict --configuration .swift-format <files>` — must print nothing.
3. `swiftlint lint --quiet --config .swiftlint.yml <files> 2>&1 | grep -E "error:|warning:"` — count the violations before and after your change. A change must not add any.
Then `just ci` before the commit. If `just` is not installed, run what its recipes run: `scripts/check-no-secrets.sh`, `scripts/check-doc-links.sh`, the format and lint commands above, and the unit tests (see Gotchas for the test command that works). Say in the commit body which checks ran.
- Fix violations; do not add them to `.swiftlint.baseline`. Regenerating the baseline is a deliberate, separate change (`just lint-baseline`).
- SwiftLint aborts unless `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` is set (when `xcode-select` points at the Command Line Tools), and it writes violations to stderr, so use `2>&1`. Install with `brew install swiftlint`.
- Repo-wide `just format-check` and `just lint` currently fail on code that predates any given change. Judge your change by the files you touched; the cleanup plan is in `docs/superpowers/plans/`.
- A Claude Code hook (`scripts/hooks/swift-post-edit.sh`, registered in `.claude/settings.json`) runs after every Edit/Write of a `.swift` file: it formats the file, then reports any SwiftLint or swift-format violation the edit added compared with the committed version (exit 2 sends the message back to the agent). It does not replace the checks above or `just ci`.
- A subagent does not read this file unless told to. When you brief one to edit Swift, put these commands in its brief and ask for the before and after violation counts in its report.

## Disk space: clear build output (the build Mac's disk fills up)
Run `just clean-builds` (this project's build output only; keeps source and the exported `.ipa`):
- **after every deploy** (once the SideStore `.ipa` is built and copied out, or the NAS is updated);
- **when build output is stale**: after a branch or PR is merged, before starting a new batch of work, and whenever free space is under 30 GB (`df -h ~`).
- When a worktree's branch is merged and the worktree is clean, remove it too (`git worktree remove <path>`): each holds gigabytes of build output.
- Brief subagents that build to delete their worktree's `OurTubeIOS/.build` and any derived data they made before reporting done, unless a review will build in that worktree next.
- Never clean while another build is running (the script refuses).

## Rules that differ from defaults
- Swift 6 strict concurrency everywhere. View models are `@MainActor @Observable`. No `ObservableObject`, `@Published`, Combine, `DispatchQueue`, completion handlers in new code.
- `OurTubeIOSCore` must stay Foundation-only (no SwiftUI/UIKit/AVFoundation/WebKit). Put platform code in `OurTubeIOS`.
- One definition per constant/identifier/threshold. SF Symbols come from `AppSymbol` (`Views/ViewHelpers.swift`). Accessibility identifiers come from `AccessibilityID` (`Views/Common/AccessibilityID.swift`); add new ids there and keep every value byte-identical to the string UI tests match. There is no `PlaybackTuning` type yet (it is planned; a SwiftLint custom rule already warns on raw `accessibilityIdentifier("…")`). Until it exists, keep a new timeout as one named constant, and reuse an existing identifier rather than adding a near-duplicate.
- Wrap UIKit-only API in `#if os(iOS)`; provide AppKit/tvOS branches. Never nest `NavigationStack`s.
- Never hand-edit `project.pbxproj` (a hook blocks it). New Swift files under synchronized folders are picked up automatically; UI-test files must be added in Xcode.
- Tests: Swift Testing for unit tests; no `Task.sleep`, no live network, fakes at protocol seams. UI tests use the same identifiers and `waitForExistence`, never `sleep`.
- Logging via `os.Logger` (subsystem `appSubsystem`), never `print`.
- Commits: Conventional Commits with the task ID, e.g. `fix(player): … (#312)`.

## Gotchas
- The Simulator cannot decode VP9/AV1 and cannot run PiP; assert stream *selection* in tests, not decoding.
- WKWebView `evaluateJavaScript` has no user activation: PiP/fullscreen cannot be triggered from Swift.
- Authenticated InnerTube calls use the TVHTML5 client on youtubei.googleapis.com with a Bearer token and no API key; the WEB client rejects Bearer tokens. Never call `/oauth2/v3/userinfo` for account info (the TV OAuth client isn't Data-API-v3-enabled) — use `account/accounts` with the TVHTML5 context instead.
- The 16 GB build Mac stalls with > 3 parallel simulator clones; `just` hardcodes 3.
- Playback fallback code (`PlaybackViewModel+Fallback.swift`) is under active decomposition (WS4). Do not add branches there; add a `StreamSource`.
- YouTube-side fixes go in `Sources/InnerTubeKit/` (ADR-0010). It must not import `OurTubeIOSCore`; expose what Core needs as `package`. Tests touching its internals need `@testable import InnerTubeKit`.
- tvOS has a second, opt-in player engine: mpv (`Views/Player/MPV/`, ADR-0011), routed by `PlayerScreen`. It is tvOS-only (`#if os(tvOS)`, MPVKit links only there) and does not use `PlaybackViewModel`. Launch with `--uitesting-enable-mpv-player --uitesting-deeplink-video=<id>` to open a video straight in it.
- `swift test` (and `just test-unit`) builds on native macOS again (the `TOSPlayerView` `onWindowReady` and `NSImage.pngData()` break is fixed). `just test-unit-sim` runs the package tests through `xcodebuild` on the simulator and is what `just ci` uses; it runs with parallel testing off, because the view-model suites (Home, Browse, Search/Channel/Playlist feed-hide, TOS autoplay) starve each other and fail intermittently when run in parallel; with it off they pass.

## Where things are
- Playback: docs/architecture.md#playback · Tests how-to: docs/how-to/run-tests.md · Device logs: docs/how-to/device-logs.md
- Open items and feature status: docs/features/roadmap.md · Plans: docs/superpowers/plans/ · The modernization program lives in a private repo (see docs/README.md)
