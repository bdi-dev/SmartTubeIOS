# Project review and improvement plan

**Reviewed:** 2026-11-30
**Scope:** Static, sampled review of the app's documented features, search and download journeys,
privacy disclosures, accessibility affordances, and delivery gates. This is not an exhaustive audit
or a claim that every feature was exercised. The app already has substantial playback, offline,
local-subscription, and platform-specific functionality; the priorities below focus on making those
capabilities trustworthy and discoverable before adding more breadth.

**Constraints:** Preserve offline downloads and explicit-user-only deletion; support free personal
Apple teams; keep iOS, Catalyst, and tvOS behavior platform-appropriate. Coordinate with the
[feature roadmap](../../features/roadmap.md) and existing NAS and modernization work rather than
duplicating it.

## Implementation progress — 2026-11-30

- Added debug-only fixture inputs and two real-navigation UI tests for search-to-player and
  download-to-player; both passed on a disposable simulator. The fixture is not a network firewall,
  so it is not a hermetic smoke plan. P0 remains deferred; physical-device accessibility and
  playback still need hands-on checks.
- Added action-specific labels to native-player navigation, playback, seek, menu, and PiP controls,
  plus a player-label UI assertion. Strict formatting passed and the touched-file SwiftLint count
  remained 22 before and after; the UI assertion still needs a runnable simulator test.
- Local and direct-stream playback now bypasses YouTube stream preparation when the fast path
  succeeds. A downloaded-file regression test passed; this does not establish that other playback
  paths such as thumbnail fetching, prefetch, or stop-time prewarming are network-free.
- Added player and NAS setup paths to the capability matrix and updated the roadmap and downloads
  ADR to describe restored queues and manifest recovery. Device-specific claims remain unverified.
- P0 is explicitly deferred by request; no privacy-policy or telemetry work is planned in this pass.
- P1 download persistence and queue recovery: implemented, including receipt-based finalization
  recovery and a retry path; 57 focused tests and an isolated iOS simulator package build passed.
  Finalization from older versions without receipts may still require manual file recovery.
- P1 search state and P2 search accessibility: implemented; 53 filtered search tests and strict
  formatting passed, with no added SwiftLint violations. Device accessibility checks remain open.
- P2 NAS recovery and download-row accessibility: implemented; 25 focused tests passed.
  NAS empty-library UI coverage and real-device checks were not run.
- P2 release gates: the live recipe now selects the existing `OurTube` plan; CI explicitly reports
  that UI tests do not run. A hermetic smoke plan remains open: existing launch, search, player,
  and WebKit paths can access the network, and the offline flag does not isolate those calls.
- P3 platform documentation: an implementation-based capability matrix was added to the README;
  Catalyst and device-only behavior still need live verification.
- VoiceOver, Dynamic Type, tvOS focus, and device-only behavior still require hands-on verification.
- Checks so far: the `OurTube` test plan is attached to the scheme; documentation links and secrets
  checks pass. The Smoke recipe now reports its missing plan explicitly instead of pretending it
  can run. A session-local `just` and SwiftLint were obtained without modifying system tools.
- Search, NAS, and download focused tests passed (53, 25, and 57 respectively); after a test-only
  concurrency warning fix, 34 download-service tests passed again. `just format-check`, `just lint`
  (with an existing invalid-rule configuration warning), `just secrets-check`, and `just doc-links`
  passed. App builds for iOS and tvOS simulators passed with a temporary Firebase example
  configuration. A build without that file failed; no independent linker failure was reproduced.
  Apart from the two fixture tests, UI/device checks remain unverified.
- `just ci` passed on 2026-12-01, including 1,348 simulator package tests.

## P0 — Make the privacy promise accurate

**Finding.** [Privacy policy](../../../PRIVACY_POLICY.md) says no usage data or diagnostics are
collected, no third-party service providers are used, and no data is transmitted over the Internet.
The [README](../../../README.md) lists Firebase Analytics and Crashlytics, while
[app initialization](../../../OurTubeApp/Sources/AppEntry.swift#L50) configures Firebase when a
usable configuration is present and the disable setting is off. That setting
[defaults to off](../../../OurTubeIOS/Sources/OurTubeIOSCore/AppSettings.swift#L316).
Search also [prints the entered query](../../../OurTubeIOS/Sources/OurTubeIOSCore/SearchViewModel.swift#L52)
to the console. Network calls to YouTube and optional integrations are fundamental to the app.
The policy's absolute claims therefore do not describe the implementation. Actual data collected
by Firebase depends on configuration and SDK behavior; this review did not inspect network traffic.

**Plan**
- [ ] Inventory data flows, providers, local storage, defaults, and retention for each platform and
  optional feature; distinguish developer-controlled Firebase from third-party services.
- [ ] Decide and document the intended telemetry policy, make its settings and restart behavior
  clear, and align implementation, privacy manifest, README, and policy with that decision.
- [ ] Remove raw search-query console logging; use privacy-aware diagnostics without query content.

**Acceptance:** A user can understand what leaves the device and how to disable optional telemetry;
the disclosure matches measured behavior with telemetry enabled and disabled. Regression checks
ensure search terms are not emitted in diagnostic logs.

## P1 — Protect the offline library against persistence failures

**Finding.** [DownloadStore](../../../OurTubeIOS/Sources/OurTubeIOSCore/DownloadStore.swift#L330)
silently treats an unreadable or undecodable manifest as an empty library and silently ignores
manifest write failures. A later update can overwrite the original manifest with incomplete state,
leaving downloaded files present but undiscoverable. File deletion errors are also ignored before
the record is removed ([remove](../../../OurTubeIOS/Sources/OurTubeIOSCore/DownloadStore.swift#L289)).
These are failure-path risks inferred from the code, not a reproduced data-loss incident.

**Plan**
- [x] Distinguish first launch from read/decode failure; preserve the original manifest and expose a
  recoverable error instead of treating corruption as an empty library.
- [x] Propagate and log persistence/delete failures, retain actionable records when operations fail,
  and design a safe recovery path for existing media without silently deleting it.
- [x] Add fault-injection tests for corrupt manifests, failed writes, failed deletion, and relaunch.

**Acceptance:** No failed read or write silently replaces the last recoverable manifest; users see
an actionable error, and failed deletes do not disappear from the library as if successful.

## P1 — Restore queued downloads after relaunch

**Finding.** The [in-memory pending queue](../../../OurTubeIOS/Sources/OurTubeIOS/Services/VideoDownloadService.swift#L65)
is not restored, and [recovery](../../../OurTubeIOS/Sources/OurTubeIOS/Services/VideoDownloadService.swift#L264)
marks entries without a staged job interrupted. The existing
[test](../../../OurTubeIOS/Tests/OurTubeIOSTests/VideoDownloadServiceTests.swift#L509) explicitly
captures that behavior. This is also identified in the [roadmap](../../features/roadmap.md).

**Plan**
- [x] Persist sufficient queue intent, ordering, audio-only choice, and forced-server choice to
  reconstruct unstarted work without persisting expiring stream URLs.
- [x] Restore queued work subject to current network and download policy; keep existing recovery for
  active and staged transfers, and avoid duplicate jobs on repeated recovery.
- [x] Cover queued, held, interrupted, forced-server, and repeated-relaunch cases with fakes.

**Acceptance:** A queued item survives termination and resumes when policy permits; user-paused or
policy-held transfers do not unexpectedly start, and existing in-flight recovery still works.

## P1 — Make search failures and stale results understandable

**Finding.** [SearchViewModel](../../../OurTubeIOS/Sources/OurTubeIOSCore/SearchViewModel.swift#L120)
sets an error on failure, but [SearchView](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Search/SearchView.swift#L28)
does not display it and can show “No results” instead. When a query is cleared,
[suggestions](../../../OurTubeIOS/Sources/OurTubeIOSCore/SearchViewModel.swift#L51) are reset but
an already-running suggestion task is not cancelled; its response can replace the default list.
The view filters results before rendering, while
[pagination](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Browse/BrowseView.swift#L215) is triggered
by a visible last card, so a page where every result is hidden cannot trigger the next page.

**Plan**
- [x] Model initial-load error, empty results, and page-load error separately; offer retry while
  retaining already loaded results for pagination failures.
- [x] Cancel or invalidate old suggestions and search responses when query/filter changes; associate
  pagination with the submitted query and filter, not an edited text field.
- [x] Handle fully filtered pages without trapping pagination; bound consecutive automatic loads and
  expose a load-more action if needed.
- [x] Add deterministic delayed-response, error/retry, and hidden-first-page tests.

**Acceptance:** Offline/API failure is never presented as a successful empty search; old responses
cannot replace current suggestions or results; users can reach later visible results.

## P2 — Make NAS failures recoverable from Downloads

**Finding.** On initial health or page failure,
[NASLibraryViewModel](../../../OurTubeIOS/Sources/OurTubeIOS/ViewModels/NASLibraryViewModel.swift#L106)
hides the section. When there are no local entries and the section is hidden,
[DownloadsView](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Common/DownloadsView.swift#L60)
shows its empty state instead of the refreshable list; a configured but temporarily unreachable NAS
has no in-place explanation or refresh gesture. Initial hiding is an intentional
[existing design](2026-11-23-nas-library.md#phase-3--available-on-nas-section-ios-only), so this is a
usability change rather than an accidental regression.

**Plan**
- [x] For a configured server, distinguish unavailable, incompatible, unauthorized, loading, and
  genuinely empty states; offer an explicit retry even when there are no local downloads.
- [x] Preserve the current hidden behavior for an unconfigured server and keep existing local files
  playable while the NAS is unavailable.
- [x] Add view-model tests for first-load failure and recovery.
- [ ] Add and run hermetic UI coverage for an empty local library when the smoke fixtures exist.

**Acceptance:** A user can discover and recover from an unreachable configured NAS without leaving
Downloads, and unconfigured users are not shown unnecessary server UI.

## P2 — Improve accessible navigation and controls

**Finding.** Search uses image-only
[clear/filter buttons](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Search/SearchView.swift#L97)
without explicit action labels; suggestion-row image actions and
[filter-chip removal](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Search/SearchView.swift#L318)
have the same issue. Download rows use
[tap gestures](../../../OurTubeIOS/Sources/OurTubeIOS/Views/Common/DownloadsView.swift#L76)
for playback rather than an explicit button. The actual VoiceOver output and touch targets have not
been verified on device.

**Plan**
- [x] Give the reviewed search image-only controls localized, action-specific labels and
  appropriate state/value; use
  semantic buttons for playable download rows without nesting competing controls.
- [ ] Audit search, playback, Downloads, and Settings with VoiceOver, large Dynamic Type, and tvOS
  focus; fix verified issues rather than treating accessibility identifiers as labels.
- [ ] Run targeted accessibility/UI regression checks and document results of manual device checks.
  Player-label assertions and a manual checklist exist, but have not been verified on device.

**Acceptance:** Each action is independently discoverable and operable with VoiceOver; key screens
remain usable at accessibility text sizes and via the Siri Remote.

## P2 — Make the release gates executable and visible

**Finding.** [Smoke and Live recipes](../../../justfile#L67) name test plans that are not tracked;
the [scheme](../../../OurTubeApp/OurTubeApp.xcodeproj/xcshareddata/xcschemes/OurTube.xcscheme#L45)
references only `OurTube.xctestplan`. The [nightly live job](../../../.github/workflows/nightly-live.yml#L10)
is disabled, and the PR workflow's separate Unit-plan job is conditional on a missing plan.
`just ci` does invoke simulator package tests, so this is not a claim that CI runs no unit tests.
[Test documentation](../../how-to/run-tests.md#known-failure) also contradicts the current
[agent guide](../../../AGENTS.md#gotchas) about native macOS test compilation.

**Plan**
- [ ] Define and attach a genuinely hermetic Smoke plan covering launch, search, playback routing,
  and local downloads; run it on PRs where runner resources allow. Debug fixture tests exercise
  search and local playback routing, but remaining network paths prevent treating them as hermetic.
- [x] Either provision and explicitly enable the Live job with its prerequisites, or clearly mark
  it as manual; do not report a disabled job as coverage.
- [ ] Reconcile recipes, scheme, runner Xcode/simulator selection, and test documentation with
  commands actually exercised on a clean checkout. Preserve the three-worker simulator ceiling.

**Acceptance:** Documented commands resolve to existing plans and run in their intended environment;
CI clearly reports which unit, smoke, and live checks ran or were intentionally skipped.

## P3 — Clarify cross-platform feature availability

**Finding.** The [README](../../../README.md#features) presents offline downloads under general
integrations, while [AppSection](../../../OurTubeIOS/Sources/OurTubeIOS/Views/RootView.swift#L105)
excludes Downloads on tvOS and native macOS. Catalyst follows the iOS compilation path; the review
did not exercise that target. The app is already feature-rich, so mismatched expectations are a more
immediate issue than proposing another broad feature.

**Plan**
- [ ] Publish a concise platform/engine capability matrix for downloads, PiP, captions, background
  playback, sign-in, and NAS; verify each entry against actual targets and device behavior.
- [ ] Make unavailable features and relevant setup requirements clear in context; evaluate tvOS/NAS
  expansion only after reliability and accessibility work above.

**Acceptance:** Users can tell which features work on their device before setup, with no unsupported
platform promises. Device-only behavior is labeled separately from simulator-tested behavior.

## Suggested sequencing and verification

1. Privacy inventory and truthful disclosure can proceed independently; prioritize it alongside
   manifest safety.
2. Queue recovery builds on reliable persistence. Search and accessibility can proceed separately;
   NAS error states should reuse the same accessible error/retry conventions.
3. Add hermetic smoke coverage as the relevant fixes land; use real devices for background refresh,
   PiP, VoiceOver, and tvOS focus, and keep live-service checks separate from deterministic tests.
4. Update the roadmap and capability matrix after changes are verified, not merely implemented.

**Review validation:** `scripts/check-doc-links.sh` passed before this plan was written. `just` and
SwiftLint were not installed in the review environment, so no app build, unit tests, simulator UI
tests, or live-service tests were run. Findings above are based on source and documentation
inspection, except where explicitly marked as recommendations or unverified risks.
