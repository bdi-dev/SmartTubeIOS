> status: current (2026-11-30)

# How to run tests

**When to use:** running unit or UI tests locally, or setting up a fresh simulator.

All commands are `just` recipes (run `just` from the repo root to list them). Don't use
`mcp_xcode_RunAllTests`/`mcp_xcode_RunSomeTests` or any other `mcp_xcode_*` tool to run tests.

## Target simulator

The default iOS simulator is `iPhone 17`; override it with `just sim="<name>" <recipe>`.
List locally available devices with `xcrun simctl list devices available`. If more than one device
has the same name, select a unique name or UDID when running `xcodebuild` directly. tvOS builds
use `just tv_sim="<name>" build-tvos` when the default is unavailable.

### One-time simulator setup

Disable the crash dialog so a mid-test crash doesn't block subsequent tests (persists across
reboots, reset if the simulator is erased):

Use the selected simulator's UDID, not a machine-specific value from another checkout:

```bash
xcrun simctl boot <UDID>
xcrun simctl bootstatus <UDID> -b
xcrun simctl spawn <UDID> defaults write com.apple.CrashReporter DialogType none
xcrun simctl spawn <UDID> defaults read com.apple.CrashReporter DialogType
```

The last command should print `none`.

## Memory ceiling

16 GB Mac Mini. Each simulator clone adds ~500–750 MB RAM (copy-on-write). **3 workers is the
ceiling** — 5 stalls clone boot indefinitely with no output. `justfile` hardcodes 3; don't raise
it without more RAM.

## Commands

- `just test-unit` — Swift Testing package tests, no simulator.
- `just test-unit-filter <Name>` — a filtered package test run on the host.
- `just test-unit-sim` — package tests on the iOS simulator, serially; used by `just ci`.
- `just test-ui` — the existing `OurTube` UI plan, including live network-dependent tests, with
  at most 3 workers. It is manual; the scheduled workflow is disabled.
- `just test-ui-legacy` — UI-test target without a specific plan, at most 3 workers.
- `just test-smoke` — currently fails explicitly: there is no hermetic Smoke plan yet.
- `just test-ui-one <OurTubeUITests/Suite/testMethod>` — a single UI test.
- Device/app log capture during a test run: `docs/how-to/device-logs.md`.

The debug-only `SmokeFixtureUITests` exercise search and download navigation using fixture data
and local media. They can be selected with
`just test-ui-one OurTubeUITests/SmokeFixtureUITests` on a disposable simulator. The fixture is
not a network firewall: player stop and other app paths can still initiate network requests, so
these tests are not a hermetic smoke gate and must not be used to claim offline isolation.

The UI recipes use fixed result-bundle paths. Move or remove the previous result bundle before
rerunning a recipe; `xcodebuild` refuses to overwrite an existing bundle.

## Test limitations

The host package build is no longer blocked by the earlier native-macOS compilation errors.
Simulator package tests run serially because some view-model suites are order-sensitive in parallel.
The existing UI plan depends on live services and is not a hermetic PR smoke gate. Device-only
behavior such as PiP and background refresh requires separate real-device verification.

Simulator app builds also require `OurTubeApp/OurTubeApp/GoogleService-Info.plist`, even with
signing disabled. For a build-only check without Firebase credentials, the checked-in
`GoogleService-Info.plist.example` can be copied to that path temporarily. Do not overwrite an
existing configuration; the example is not a usable Firebase configuration. Remove only the
temporary copy after the check.

## Manual accessibility checks

On iPhone or iPad, turn on VoiceOver and exercise search suggestions and filters, local download
playback and retry, player controls, and Settings. Check that controls announce their purpose and
state, are individually operable, and that focus returns sensibly after dismissing a sheet.
Repeat those journeys with an accessibility Dynamic Type size and check for clipped text and
unreachable controls. On Apple TV, navigate Home, Search, Settings, and both player engines using
only the Siri Remote; verify focus visibility, movement, activation, and return from overlays.
Record device, OS, player engine, and any failures; simulator UI identifiers alone do not verify
VoiceOver or remote usability.
