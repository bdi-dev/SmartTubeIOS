# Downloads tab redesign — implementation plan

> Status: proposed, not started. Personal-use build (SideStore today, TestFlight later; see
> `2026-12-05-testflight-distribution.md`). Do ONE task at a time, run its checks, then commit.
> Order across the four December plans: `2026-12-05-README-order.md`.

## Goal
Make the Downloads tab feel like a normal iOS list screen and fix its practical gaps: a real
navigation title, one row design for device and NAS items that VoiceOver reads as one element, sort,
filter and search, multi-select for batch actions, a visible download button with progress, a
completion notification that names the video, a download queue that survives relaunch, and a
quality choice that reaches the server.

## Non-goals
- No change to server endpoints (`POST /v1/jobs` already accepts `maxHeight`; checked in
  `tools/ytdlp-server/server.py`, `_post_job`).
- Swipe-delete on "Available on NAS" stays **without confirmation** (owner decision, deliberate).
  Do not add an alert there. A batch delete from NAS in multi-select (task D8) is a different
  gesture and does get one confirmation.
- No tvOS or macOS Downloads list (`DownloadsView.tvOSBody` is an empty state; unchanged).
- No auto-deletion of anything (roadmap constraint).
- No new settings sync work; D1 adds one setting and the sync plan classifies it.

## Baseline: pending fix on `fix/downloads-nas-first-load`
Commit `0c58d53` ("loading state, refreshable empty state and gate retry; prefetch thumbnails") is
not on master yet. It touches `Views/Common/DownloadsView.swift`, `ViewModels/NASLibraryViewModel.swift`,
`Views/Browse/BrowseView.swift`, new `Views/Browse/ThumbnailPrefetcher.swift`,
`Views/Common/AccessibilityID.swift` and `NASLibraryViewModelTests.swift`. **Merge it first**
(task D0). Every task below is written against the state after that merge; line numbers quoted
below are from master and will shift, so find code by name.

## Current state (master, verified in code)
Paths are under `OurTubeIOS/Sources/OurTubeIOS/` unless noted.
- `Views/Common/DownloadsView.swift` (508 lines). `iOSBody` is a `VStack`: a hand-made header row
  (`Text("Downloads")` + `storageSummary`), then `downloadToggles` (two `Toggle`s: "Enable
  downloads", "Enable cellular"), then a `List` with device entries sorted newest first and
  `nasSection`. There is no `.navigationTitle` although the tab is already wrapped in a
  `NavigationStack` (`RootView.swift`: `NavigationStack { section.destination(api:) }`, so do **not**
  add another).
- Two row views with duplicated layout: private `DownloadedVideoRow` (device, 100x56 thumbnail, title,
  channel, status, badges, date) and private `NASLibraryRow` (NAS). Neither sets an accessibility
  label or `.accessibilityElement(children: .combine)`; the thumbnail has no label; the NAS pin and
  download buttons are 36x44 and 44x44; the device row's pause button is 28x28 (below 44pt); sizes
  use fixed `.frame(width: 100, height: 56)` and a `String(format:)` size helper that duplicates
  `formatByteCount`.
- Device delete: swipe sets `deleteConfirmationVideoId`, alert "Delete Download" says "This video
  will be removed from your device. You can re-download it from the player."
- No sort, filter or search. No `EditMode`. Context menu has only Share / Save to Files.
- Download button: `Views/Common/DownloadActionButton.swift` is a menu item (`Label` + status text) used
  from the card context menu (`Views/Browse/VideoCardView.swift`) and the player "..." menu
  (`Views/Player/PlayerView+ControlElements.swift`). No icon on the card itself, no progress ring.
- `Services/VideoDownloadService.swift` (653 lines): `enqueue(video:audioOnly:forceServer:)`,
  in-memory `pending: [Video]` and `forcedServer: Set<String>`. `DownloadStore` (Core) persists
  entries (a manifest) including `.queued` ones, but `recoverInterruptedDownloads()` marks any
  in-flight entry without a staging job as `failed("Interrupted")`, so **queued-but-unstarted items
  become failures after a relaunch** (roadmap "Review findings" says "lost"). `retry` rebuilds the
  `Video` from the entry but forgets `forceServer`.
- Completion UI: `RootView.swift` watches `VideoDownloadService.state`; on `.done` it shows a toast
  "Download Complete / Video has been saved to Downloads." (no title); on `.failed(reason)` "Download
  Failed". `playerOwnsCompletionAlert` suppresses it while the AVPlayer view is open. There is no
  local notification for completion (only `NewUploadNotifier` posts notifications, via
  `UNUserNotificationCenter`). A Live Activity exists (`DownloadActivityAttributes`).
- Quality: `YtDlpJobRequest` (`Services/YtDlpServerFetcher.swift`) has no `maxHeight` field although
  the server accepts `maxHeight` 144 to 4320 and falls back to `YTDLP_MAX_HEIGHT` (1080).
  `InnerTubeDownloadFetcher` has no height cap (grep for `maxHeight` finds nothing).
  `AppSettings.preferredQuality` is a playback setting and is not used for downloads.
- Accessibility ids: `AccessibilityID.Downloads` (`Views/Common/AccessibilityID.swift`). UI tests in
  `OurTubeApp/UITests/` (`VideoDownloadUITests.swift`, `DownloadsPlaybackUITests.swift`) match
  these strings; keep every existing value byte-identical.

## Design decisions
1. **Title and settings.** `.navigationTitle("Downloads")` with inline display mode. The two
   toggles and the new default-quality picker move into a "Download settings" sheet opened from a
   toolbar menu button; the storage summary becomes the list footer (text) so it is not lost.
   Existing identifiers `downloads.enableToggle` / `downloads.cellularToggle` stay on the same
   controls (inside the sheet), so UI tests need only an extra tap to open the sheet; update them.
2. **One row.** A value type `LibraryRowModel` in `OurTubeIOSCore` (Foundation-only, so the label
   builder is unit tested) built from either a `DownloadedVideo` or a `YtDlpLibraryItem`; one view
   `LibraryRow` renders it. Location badge: device icon, NAS icon, or both when a NAS copy exists
   (the NAS list only shows items not on the device today, so "both" is future; model supports it).
3. **Accessibility contract for the row:** one element (`.accessibilityElement(children: .ignore)`
   plus an explicit label and value), label = "Title, channel, duration, size, status", value =
   progress percent or "Kept on NAS"; actions exposed with `.accessibilityAction(named:)` for Play,
   Download to device, Keep or Unkeep, Delete, Pause, Resume, Retry. The thumbnail is decorative
   inside the combined element; every other tappable target is at least 44x44 pt
   (`.frame(minWidth: 44, minHeight: 44)`); text uses Dynamic Type styles only; the thumbnail
   width uses `ScaledMetric` and the row switches to a vertical layout at accessibility sizes.
4. **Sort and filter** are view state plus a pure function in Core
   (`DownloadListQuery`: sort key, filter, search text -> ordered ids), persisted in
   `@AppStorage`-style UserDefaults keys (device-local). Sort: date added (default), title,
   channel, size, duration. Filter: All, On this device, On the NAS only, Audio only, Failed,
   In progress, Kept (NAS). `.searchable` matches title and channel (case and diacritic insensitive).
5. **Multi-select** uses `EditMode` with `List(selection:)`. Batch actions by selection kind:
   device rows: Delete (one alert, mentions NAS copy stays), Share is excluded; NAS rows: Keep,
   Unkeep, Download to device, Delete from NAS (one alert listing the count; the single-row swipe is
   still alert-free). Mixed selections enable only the actions valid for every selected row.
6. **Download button.** A `DownloadButton` view (icon-only, 44x44) with states: idle (arrow
   down), queued (clock), downloading (progress ring with percent in the accessibility value),
   merging (spinner), complete (checkmark, tap opens Downloads tab or plays), failed (retry). Used on
   `VideoCardView` (overlay corner) and in the player controls next to the "..." button. The menu
   item `DownloadActionButton` stays for the context menu and is reimplemented on the same status
   helper (`DownloadActionLabel`).
7. **Quality.** `DownloadQuality` enum in Core: `auto`, `p1080`, `p720`, `audioOnly`, with
   `maxHeight: Int?` (auto -> nil -> server default) and `isAudioOnly`. Stored as the default in
   `AppSettings.downloadQuality`; the Download button long-press and the card menu offer a per-video
   choice. `audioOnly` maps to the existing `audioOnly` flag. The server path sends `maxHeight`;
   the native extractor path ignores the cap (assumption, verify in D2: `InnerTubeDownloadFetcher`
   has no height logic today) and the picker footnote says "Applies to downloads from your NAS".
8. **Queue persistence.** Persist the request options needed to rebuild a queued download
   (`audioOnly`, `forceServer`, `maxHeight`) on the `DownloadedVideo` entry (new optional,
   tolerantly decoded fields), and make recovery re-queue `.queued` entries that have no staging job
   instead of failing them.
9. **Completion feedback.** `VideoDownloadService` publishes a `DownloadEvent` stream
   (`completed(videoId,title)`, `failed(videoId,title,message)`). RootView toasts
   "Saved: <title>" / "Failed: <title>"; a `DownloadNotifier` (protocol seam, app target,
   `UNUserNotificationCenter`) posts a local notification only when the app is not active; the first
   enqueue asks notification permission once (same pattern as `NewUploadNotifier.requestAuthorization`).

## Tasks
Mark: `[S]` suggested agent sonnet, `[H]` haiku. "Files" lists what the task may touch; two
writers must never share a file, see "Parallelism" below.

### D0. Merge the baseline [H]
Merge `fix/downloads-nas-first-load` to master (owner's PR flow; not in this plan's scope to push).
Acceptance: master contains `ThumbnailPrefetcher.swift` and the NAS loading state. Nothing else.

### D1. `DownloadQuality` and the setting [H]
Files: new `OurTubeIOSCore/DownloadQuality.swift`; `OurTubeIOSCore/AppSettings.swift` (add
`downloadQuality`, CodingKeys case, default in `init()`, `safeDecode` in `init(from:)`);
new test `Tests/OurTubeIOSTests/DownloadQualityTests.swift`; extend `AppSettingsMigrationTests`.
Tests: `maxHeight` per case; raw values stable; old JSON without the key decodes to `.auto`;
encode/decode round trip.
Acceptance: package builds; `AppSettings` default unchanged for all other keys.
Note: `AppSettings.swift` is also the file the sync plan classifies keys of; this task is the only
December task that edits it (see README-order).

### D2. Send `maxHeight` to the server [H]
Files: `Services/YtDlpServerFetcher.swift` (`YtDlpJobRequest` gains `maxHeight: Int?`, written in
`jsonObject`; `YtDlpServerFetcher` and `ConfigurableDownloadFetcher.resolve` gain a `maxHeight`
parameter with default nil); `Services/VideoDownloadService.swift` is **not** touched here: add a
`DownloadFetching.resolve(video:audioOnly:forceServer:maxHeight:)` overload with the default
forwarding to the old one so existing fakes keep compiling; new tests in
`Tests/OurTubeIOSTests/YtDlpServerFetcherTests` (find the existing file with
`grep -l YtDlpJobRequest Tests`).
Tests: request JSON contains `maxHeight` only when set; out-of-range values (<144, >4320) are
dropped, not sent (server returns 400 otherwise); fake client records the body.
Acceptance: `POST /v1/jobs` body carries `maxHeight` for `.p720`.

### D3. Queue persistence and recovery [S]
Files: `OurTubeIOSCore/DownloadStore.swift` (`DownloadedVideo` gains optional `forceServer`,
`maxHeight`; CodingKeys; tolerant decode), `Services/VideoDownloadService.swift`
(`enqueue(video:audioOnly:forceServer:quality:)` stores options; `recoverInterruptedDownloads`
re-queues `.queued` entries without staging via `store.video(for:)`; `retry` keeps `forceServer`
and quality), `Tests/OurTubeIOSTests/VideoDownloadServiceTests.swift` and `DownloadStoreTests.swift`.
Depends on D1 (type) and D2 (parameter).
Tests with the existing fakes (`autoRecover: false`, then call `recoverInterruptedDownloads()`):
two queued entries and no staging become `.queued` again and `pump()` starts them in order;
a `.downloading` entry with no staging is still `failed("Interrupted")`; old manifest JSON decodes;
`retry` of a NAS download keeps `forceServer`.
Acceptance: kill and relaunch with three queued items continues them (manual check on simulator).

### D4. Completion events, toast naming the video, local notification [S]
Files: `Services/VideoDownloadService.swift` (event stream; coordinate with D3: same file, so D4
runs after D3 or the same writer does both), new `Services/DownloadNotifier.swift` (protocol
`DownloadNotifying` + `UNUserNotificationCenter` implementation, `#if os(iOS)`),
`Views/RootView.swift` (toast text from the event; keep `playerOwnsCompletionAlert`),
`Views/Player/...` only if the player alert needs the same text (find with
`grep -rn playerOwnsCompletionAlert`), tests `DownloadNotifierTests.swift` with a fake poster.
Tests: completed event carries the title; notifier posts only when `appIsActive == false`;
permission requested once; failed event includes the message; no notification when downloads are
cancelled by the user.
Acceptance: finishing a download while the app is backgrounded shows "<title> saved"; in the
foreground the toast shows the title. Localised strings via `String(localized:bundle:)` like the
surrounding code.

### D5. Row model and shared row view [S]
Files: new `OurTubeIOSCore/LibraryRowModel.swift`; new `Views/Common/LibraryRow.swift`;
`Views/Common/AccessibilityID.swift` (only add ids, keep existing); new tests
`LibraryRowModelTests.swift`. Do **not** edit `DownloadsView.swift` here (that is D6).
Tests (Core): label for a complete device item ("Title, Channel, 12 minutes, 340 MB"); label for an
in-progress item includes percent; NAS kept item says "kept on NAS"; missing duration or size is
omitted without stray commas; audio-only adds "audio only"; failed item includes the error.
UI check: Xcode previews at default, XXXL and accessibility sizes (document screenshots in the PR).
Acceptance: row is one VoiceOver element with actions; all buttons >= 44 pt (assert via constants
in the model: `LibraryRow.minimumTarget == 44`).

### D6. Screen restructure: title, settings sheet, footer, use `LibraryRow` [S]
Files: `Views/Common/DownloadsView.swift` (only this file plus a new
`Views/Common/DownloadSettingsSheet.swift` for the toggles and quality picker). Remove
`DownloadedVideoRow` and `NASLibraryRow` (replaced by D5), keep swipe actions, context menu, ids,
the NAS gate and `task(id: serverIdentity)`. Device delete alert text becomes: "This video will be
removed from this device. If it is also on your NAS, the NAS copy stays." Depends on D5 and D0.
Tests: UI test updates in `OurTubeApp/UITests/DownloadsPlaybackUITests.swift` and
`VideoDownloadUITests.swift` (open the settings sheet before toggling; these files must be edited in
Xcode per AGENTS.md if new files are needed, existing edits are fine). Smoke the alert wording in a
view-model-free way by moving the string to `DownloadsCopy` in Core and unit testing it.
Acceptance: navigation title visible; toggles reachable and functional; list identical in behaviour.

### D7. Sort, filter, search [S]
Files: new `OurTubeIOSCore/DownloadListQuery.swift`, tests `DownloadListQueryTests.swift`;
`Views/Common/DownloadsView.swift` (toolbar `Menu` with `Picker`s, `.searchable`). Depends on D6
(same file; strictly after).
Tests: each sort key ascending/descending, stable tie-break by video id; each filter; search with
diacritics and case; empty result shows "No matches" state (id `downloads.noMatches`).
Acceptance: menu persists the choice across launches; search clears with the field.

### D8. Multi-select and batch actions [S]
Files: `Views/Common/DownloadsView.swift` (EditMode, selection, bottom toolbar), new
`OurTubeIOSCore/DownloadBatchPlan.swift` (which actions a selection allows) + tests;
`ViewModels/NASLibraryViewModel.swift` (`setKeep(videoIds:keep:)`, `deleteFromNAS(videoIds:)`
looping with per-item error collection; tests in `NASLibraryViewModelTests.swift`). Depends on D7
(same view file).
Tests: plan for device-only, NAS-only and mixed selections; batch keep reports partial failures in
`message`; batch delete from NAS removes only the successful ids; the 409 "still downloading" id
stays.
Acceptance: Edit button, select 3 NAS rows, Keep all, then Download to device all (they enqueue in
order with `forceServer: true` and the default quality).

### D9. Download button with progress ring [S]
Files: new `Views/Common/DownloadButton.swift`; `Views/Browse/VideoCardView.swift` (overlay);
`Views/Player/PlayerView+ControlElements.swift` (button beside the "..." menu);
`Views/Common/DownloadActionButton.swift` (menu item reuses the state helper); tests
`DownloadButtonStateTests.swift` for a pure `DownloadButtonState(status:progress:isPaused:)` mapping
in Core. Reads `downloadService.status(for:)` and the store entry progress (observable already).
Independent of D5 to D8 (different files) and of D6, so it can run in parallel with them.
Acceptance: tapping on a card queues the download; ring advances; complete shows a check; failed
shows retry; audio-only long-press option present.

### D10. Quality picker UI [H]
Files: `Views/Common/DownloadSettingsSheet.swift` (default quality row), `Views/Common/DownloadActionButton.swift`
(per-video "Download..." submenu with Auto, 1080p, 720p, Audio only; the menu item that exists
today stays the default action), strings. Depends on D1, D2, D6, D9.
Tests: `DownloadQuality` display names; mapping of the menu choice to `enqueue` arguments through a
tiny pure function with a test.
Acceptance: choosing 720p on a NAS download sends `maxHeight: 720` (check with the fake client in a
service test added in D3's suite, or by reading the server log).

### D11. Docs and roadmap [H]
Files: `docs/features/roadmap.md` (mark Download management polish, if applicable) and
`CHANGELOG` is generated, do not edit. Update `docs/architecture.md` "Downloads" paragraph with the
event stream and queue persistence.

## Parallelism and file ownership
- Contention files: `Views/Common/DownloadsView.swift` (D6, D7, D8, in that order, one writer),
  `Services/VideoDownloadService.swift` (D3 then D4, one writer), `Views/Common/AccessibilityID.swift`
  (additions only; D5, D6, D9 add ids: merge conflicts are trivial but do not run them in the same
  worktree), `OurTubeIOSCore/AppSettings.swift` (D1 only), `Views/Common/DownloadActionButton.swift` (D9 then D10).
- Safe in parallel: {D1 -> D2} || {D5} || {D9}; after D1/D2: D3; D6 needs D5; D10 last.
- Suggested waves: Wave 1 D0, D1, D5, D9 (D9 and D5 touch different files). Wave 2 D2, D6.
  Wave 3 D3, D7. Wave 4 D4, D8, D10. Wave 5 D11.

## Checks (put these in every implementer brief; subagents do not read AGENTS.md)
- After each Swift edit: `xcrun swift-format format --in-place --configuration .swift-format <files>`;
  `xcrun swift-format lint --strict --configuration .swift-format <files>` must print nothing;
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --quiet --config .swiftlint.yml <files> 2>&1 | grep -E "error:|warning:"`
  and report the violation count before and after (must not rise; never edit `.swiftlint.baseline`).
- Tests: `cd OurTubeIOS && swift test --no-parallel --filter <SuiteName>`; before committing
  `just ci` (secrets check, doc links, format check, lint, `just test-unit-sim`).
- Rules: Swift 6 strict concurrency, `@MainActor @Observable`, no Combine or `DispatchQueue`;
  `OurTubeIOSCore` is Foundation-only; icons from `AppSymbol`; ids from `AccessibilityID`; no
  `Task.sleep` or live network in tests; never edit `project.pbxproj`; logging via `os.Logger`.
- Commit: Conventional Commits, body lists the checks that ran, trailer
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.

## Open questions
- Should "Delete" in multi-select for device rows also offer "Delete and remove from NAS"? (Default
  here: no; the device-delete alert says the NAS copy stays.)
- Native-extractor downloads ignore the quality cap. Acceptable, or add a height cap to
  `InnerTubeDownloadFetcher` (separate, larger task)?
