> status: current (2026-09-11), partial — see "Signing and TestFlight upload" below

# How to cut a release

**When to use:** bumping the version and preparing a changelog entry before shipping a build.

## What's actually automated today

1. Bump the version in `OurTubeApp/Config/Base.xcconfig` — `MARKETING_VERSION` (user-facing,
   e.g. `5.1`) and `CURRENT_PROJECT_VERSION` (build number, monotonic integer). These are single
   source of truth once WS1-T1.4's pbxproj wiring lands (see `docs/adr/0001-maintainability-baseline.md`
   for status); until then also check `project.pbxproj` doesn't have a stale hardcoded value.
2. `just changelog` regenerates the `Unreleased` section of `CHANGELOG.md` from Conventional
   Commits since the last tag (`cliff.toml`, WS1-T1.7). Review and edit before committing — it's a
   draft, not a final copy-paste.
3. `just ci` — must pass before tagging.

## Signing and TestFlight upload

The TestFlight (route B, paid Apple Developer account) runbook is [testflight.md](testflight.md).
The upload is scripted: `scripts/testflight_upload.sh <build>` archives the iOS app and uploads it
to App Store Connect. SideStore (route A) is unchanged; see [sidestore-refresh.md](sidestore-refresh.md).

### Signing team (resolve before the first upload)

Checked in `OurTubeApp/OurTubeApp.xcodeproj/project.pbxproj` (`xcodebuild -showBuildSettings`, Release):

- The `OurTube` iOS app target (`com.bdi.ourtube.app`) sets `DEVELOPMENT_TEAM = BWG5B5Q74K` in Debug and Release.
- `OurTubeShareExtension`, `SafariExtension` and `OurTubeDownloadWidget` set `DEVELOPMENT_TEAM = 5A4JA438MW`.
- The tvOS target sets `5A4JA438MW` through an `[sdk=appletvos*]` override.
- `scripts/testflight_upload.sh` writes `teamID 5A4JA438MW` into its export options.

So the iOS app and the other shipped targets currently name two different teams. The repo does not
say which one is the paid account; the owner decides. Until every shipped target uses the paid team,
do not upload.

To set one team (owner, in Xcode; agents do not edit `project.pbxproj`):

1. Xcode > Settings > Accounts: confirm the paid team is listed. Its Team ID is shown at
   developer.apple.com > Account > Membership.
2. Select the project, then each shipped target (`OurTube`, `OurTubeShareExtension`,
   `SafariExtension`, `OurTubeDownloadWidget`, and `OurTubeTV` if tvOS ships) > Signing & Capabilities >
   Team. Choose the paid team for Debug and Release.
3. Check that every target prints the same team:
   `xcodebuild -project OurTubeApp/OurTubeApp.xcodeproj -target OurTube -configuration Release -showBuildSettings | grep DEVELOPMENT_TEAM`
   (repeat for each target).
