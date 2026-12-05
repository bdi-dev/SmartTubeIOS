# TestFlight distribution (route B, alongside SideStore) — plan

> Status: proposed, not started. **Additive.** SideStore stays route A and keeps working and
> documented; this plan adds route B (TestFlight internal testing) to be set up later and switched
> over to when the owner decides. Do ONE task at a time, run its checks, then commit.
> Order across the four December plans: `2026-12-05-README-order.md`.

## Goal
Distribute OurTube to the owner and spouse through TestFlight internal testing with the paid Apple
Developer account: no 7-day re-signing, no 3-app limit, iCloud and App Groups fully available.
Both routes coexist until the owner flips over; every feature must keep working on route A.

## Non-goals
- **Do not retire, rename or de-emphasise** `scripts/build-sidestore-ipa.sh`, `scripts/free-account.sh`,
  `scripts/personal-bundle-id.sh` or `docs/how-to/sidestore-refresh.md` now. They are only listed
  under "At switch-over" for a future decision.
- No App Store release, no external TestFlight groups, no public link, no review submission.
- No CI-driven upload in this plan (the owner's Apple ID is signed in to Xcode on the Mac;
  an App Store Connect API key for CI is an open question).
- No change to the bundle IDs: they are already `com.bdi.ourtube.*` (pinned by the rename).

## Current state (verified in the repo)
- Release script exists: `scripts/testflight_upload.sh <build>`. It `sed`s
  `CURRENT_PROJECT_VERSION` in `OurTubeApp/OurTubeApp.xcodeproj/project.pbxproj`, runs
  `xcodebuild archive` (scheme `OurTube`, Release, generic iOS, `-allowProvisioningUpdates`), checks the
  archive's `CFBundleVersion`, writes an export options plist (`method app-store-connect`,
  `destination upload`, `teamID 5A4JA438MW`, automatic signing, `manageAppVersionAndBuildNumber false`)
  and runs `xcodebuild -exportArchive`, which uploads straight to App Store Connect. Output and logs in
  `~/DevTemp/ourtube`. So the upload mechanics are mostly there; what is missing is the written
  runbook, the Apple-side setup and verification that it works end to end.
- `docs/how-to/release.md` says signing/archiving/TestFlight steps are undocumented, and tells the
  reader to bump versions in `OurTubeApp/Config/Base.xcconfig`. **That is wrong today:**
  `project.pbxproj` holds `MARKETING_VERSION = 5.6` and `CURRENT_PROJECT_VERSION = 24` and has no
  `baseConfigurationReference`, so the xcconfigs (which say 5.1 and 3) are not applied. The script's
  `sed` on the pbxproj is therefore the real mechanism (see task T2).
- Bundle IDs in the project: `com.bdi.ourtube.app` (iOS app; the tvOS app reuses it),
  `com.bdi.ourtube.app.shareextension`, `.SafariExtension`, `.downloadwidget`; UI-test bundles are not
  shipped. App group `group.com.bdi.ourtube` on the app, Share extension and Download widget
  (entitlements files under `OurTubeApp/`). iCloud: only the key-value store entitlement
  (`com.apple.developer.ubiquity-kvstore-identifier = $(TeamIdentifierPrefix)com.bdi.ourtube`), in the iOS
  and macOS app entitlements.
- Signing team inconsistency to resolve: most targets use `DEVELOPMENT_TEAM = 5A4JA438MW`, but two
  build settings blocks (pbxproj lines ~1031 and ~1520) use `BWG5B5Q74K`, and `Base.xcconfig`
  expects `$(OURTUBE_TEAM_ID)` from a gitignored `Secrets.xcconfig` that the project does not
  reference. The owner must say which team ID is the paid account (task T0); do not guess.
- `ITSAppUsesNonExemptEncryption = false` is already in `OurTubeApp/OurTubeApp/Info.plist` (so
  App Store Connect will not ask the export-compliance question per build).
- ATS: `NSAllowsArbitraryLoads = true` in `OurTubeApp/OurTubeApp/Info.plist` and
  `OurTubeApp/OurTubeTVApp/Info.plist`.
- Route A machinery: `build-sidestore-ipa.sh` switches IDs (`personal-bundle-id.sh`) and strips the
  iCloud entitlement (`free-account.sh`), builds unsigned, and restores the tree on exit.
- CI: `.github/workflows/pr.yml` (macos-26) and `nightly-live.yml` (self-hosted runner label `ourtube`);
  neither archives.

## Route A vs route B
| | A: SideStore (today) | B: TestFlight internal (target) |
|---|---|---|
| Account | free Apple ID (secondary) | paid Developer Program |
| Signing | on the phone, 7 days, 3 apps | Apple, builds valid 90 days |
| iCloud KVS, App Groups | KVS stripped by `free-account.sh`; groups unverified | available (declared in entitlements) |
| Bundle IDs | committed `com.bdi.ourtube.*` (script can switch prefix) | committed IDs, registered once |
| Update | rebuild IPA, SideStore refresh | `scripts/testflight_upload.sh <build>`, testers update in the TestFlight app |
| Review | none | none for internal testers; processing only |
Both build from the same source. Feature code must not assume either: it detects iCloud through
`ICloudAvailability` (settings-sync plan S5), which reads the flag `free-account.sh` flips.

## ATS and plain HTTP: recommended order
Facts: ATS does not apply to IP-address literals, and the app already sets `NSAllowsArbitraryLoads`,
so `http://` NAS URLs work on any host today (the server README line saying otherwise is stale; fixed in
the onboarding plan N4). TestFlight **internal** builds are not reviewed, so the exception does not
block route B. A reviewer would question it for external testing or the App Store.
Order:
1. **Now (both routes):** keep `NSAllowsArbitraryLoads`. Reason: YouTube/WebView/BotGuard flows and
   the plain-HTTP NAS may depend on it; removing it blind could break playback.
2. **Next, independent of TestFlight:** the Tailscale HTTPS plan
   (`2026-11-25-nas-https-tailscale.md`) so tokens stop travelling in cleartext. This is the real
   security fix; do it before or right after the first TestFlight build because tokens are now
   handed to a second person.
3. **Only after HTTPS is the default and the app has been audited:** replace the blanket exception with
   `NSAllowsLocalNetworking = true` plus, if needed, a narrow `NSExceptionDomains` entry for a
   specific hostname. Audit: run the app with the exception removed on a debug build and look for ATS
   errors in `docs/how-to/device-logs.md` flow (`grep -rn "http://" OurTubeIOS/Sources` currently shows
   only comments, the device-flow grant string and the Settings footer, which is encouraging but not
   proof for runtime-built URLs). Not required for route B.

## Tasks

### T0. Owner-only Apple account checklist (not agent work) [owner]
See "Owner checklist" below. Output needed back by the agent: the paid Team ID, confirmation that
App IDs and the App Store Connect record exist, and the tester Apple IDs added.

### T1. Resolve the team ID and signing configuration [S]
Files: read-only investigation first (`grep -n DEVELOPMENT_TEAM OurTubeApp/OurTubeApp.xcodeproj/project.pbxproj`
and map each block to its target). Report which targets use `BWG5B5Q74K`. Proposed fix (needs the
owner's Team ID): a single value for every shipped target through Xcode (project.pbxproj is never
hand-edited by an agent; the owner or an Xcode-capable session makes the change in the Signing UI).
Deliverable: a short note in `docs/how-to/release.md` of the Team ID location (not the ID itself if the owner
prefers) and the Xcode steps.
Acceptance: `xcodebuild -showBuildSettings` for each shipped target (OurTube, ShareExtension, SafariExtension,
DownloadWidget) prints the same `DEVELOPMENT_TEAM`.

### T2. Versioning scheme and the real source of truth [S]
Decision proposed: `MARKETING_VERSION` = `major.minor` of the user-visible release (today 5.6);
`CURRENT_PROJECT_VERSION` = a single increasing integer shared by all targets (today 24; App Store
Connect requires a build number strictly higher than any earlier upload of the same marketing version,
and TestFlight orders builds by it). The script keeps writing the integer with `sed`, the owner passes it.
Files: `scripts/testflight_upload.sh` (add: refuse when the argument is not an integer or is not
greater than the current value; print the marketing version; optionally `--next` to take current + 1),
`docs/how-to/release.md` (fix the wrong xcconfig instruction; document the pbxproj as the source of
truth and that `Config/Base.xcconfig` values are not applied; or align them, owner decides),
`Config/Base.xcconfig` (either mark "not used by the project" in a comment or set it to match).
Tests: a `scripts/tests/` shell test is not in the repo today; instead add a `--dry-run` flag that
prints what would change and make the brief run it twice (valid and invalid argument).
Acceptance: `scripts/testflight_upload.sh --dry-run 25` prints "5.6 (25)" and changes no file.

### T3. Runbook: `docs/how-to/testflight.md` [H]
New file with: prerequisites, registering identifiers, creating the app record, the archive/upload
command, expected log lines, how to verify in TestFlight, how to roll back, troubleshooting (common
errors: "No profiles for ...", build number too low, missing compliance, processing stuck). Link
from `docs/how-to/release.md` (replace the "Not yet documented" section). Include both mechanisms:
- Preferred (already scripted): `xcodebuild archive` then `xcodebuild -exportArchive` with
  `destination upload`.
- Alternative: export an `.ipa` (`destination export`, `method app-store-connect`) and upload with
  Transporter or `xcrun altool --upload-app -f OurTube.ipa -t ios --apiKey <key> --apiIssuer <issuer>`
  (needs an App Store Connect API key). `altool` upload is deprecated in some Xcode versions in favour
  of `xcrun notarytool` for notarisation and Transporter/`xcodebuild` for builds; **verify on the
  installed Xcode** before documenting it as supported (assumption).
Acceptance: `scripts/check-doc-links.sh` passes; a reader who has never done this can follow it.

### T4. Entitlements and capabilities audit for route B [S]
Files: read first; changes only if the audit finds a gap. Check, on the paid team, that the App IDs
carry: App Groups (app, share extension, widget; the Safari extension has its own entitlements file,
check whether it needs the group), iCloud with **Key-value storage** (no CloudKit container needed),
Push is **not** required (local notifications and background refresh only), Associated Domains not
used. Compare each target's entitlements file with what Xcode's Signing & Capabilities tab shows
(`OurTubeApp/**/*.entitlements`). Add `docs/how-to/testflight.md` table of capabilities per bundle ID.
Acceptance: an archive signed by the paid team contains the entitlements it needs
(`codesign -d --entitlements :- <app>` on the exported app shows kvstore identifier and the group) and the
app installs and shows iCloud as available (settings-sync plan S5 status line).
Note: the committed entitlements already contain both; `free-account.sh` only edits the working tree
for route A builds, so route B needs no repo change unless the audit finds one.

### T5. First upload dry run and tester onboarding [owner + S]
The owner runs `scripts/testflight_upload.sh <next build>` once the checklist is done; an agent may
help read logs. Acceptance: build appears in App Store Connect > TestFlight with status "Ready to
Test"; installed through the TestFlight app on the owner's phone; the NAS invite flow, downloads and
Share extension work; settings sync shows "iCloud: synced".

### T6. Optional: tvOS build for TestFlight [S]
tvOS reuses `com.bdi.ourtube.app` and `OurTubeTV` scheme (`OurTubeApp/OurTubeTV`, `OurTubeTVApp`). Add
the tvOS platform to the same app record and archive with `-scheme OurTubeTV -destination
'generic/platform=tvOS'`. Only if the owner wants it; unverified here whether the target archives
(mpv dependencies, MPVKit) cleanly. Acceptance: a tvOS build processes in App Store Connect.

### T7. Docs for coexistence and the future switch [H]
Files: `docs/how-to/sidestore-refresh.md` (add one note at the top: "Route A. TestFlight route B is
documented in `docs/how-to/testflight.md`", no other change), `docs/how-to/free-account-build.md` (one
line cross-reference), `docs/features/roadmap.md` (Planned list entry, done by the README task).
No deletions.

## Owner checklist (steps only the owner can do in their Apple account)
1. Confirm the paid Apple Developer Program membership is active (developer.apple.com > Account >
   Membership) and note the **Team ID**. Accept any pending agreements (App Store Connect >
   Business/Agreements; the Paid Apps agreement is not needed for free TestFlight apps, but the
   Apple Developer Program License Agreement must be current).
2. In Xcode > Settings > Accounts, sign in with the account that owns the paid team; set the same
   team on all shipped targets (task T1).
3. Register App IDs (Certificates, Identifiers & Profiles > Identifiers; Xcode's automatic signing can
   do this on first archive with `-allowProvisioningUpdates`, but check): `com.bdi.ourtube.app`,
   `com.bdi.ourtube.app.shareextension`, `com.bdi.ourtube.app.SafariExtension`,
   `com.bdi.ourtube.app.downloadwidget`.
4. Register the App Group `group.com.bdi.ourtube` and enable App Groups on the four App IDs.
5. Enable iCloud (key-value storage) on `com.bdi.ourtube.app`; Xcode derives the identifier from
   `$(TeamIdentifierPrefix)com.bdi.ourtube`.
6. App Store Connect > Apps > New App: platform iOS (add tvOS later if wanted), name "OurTube" (the
   name must be unique on the store; pick another display name if taken, it can differ from the home
   screen name set by `CFBundleDisplayName`), primary language, bundle ID `com.bdi.ourtube.app`, SKU any
   string. Privacy policy URL: `PRIVACY_POLICY.md` is in the repo; internal testing does not require
   one but the record may ask: host it or leave blank for internal-only.
7. Users and Access: invite the spouse's Apple ID as a user (any role that allows TestFlight internal
   testing, for example "Customer Support" or "Developer": assumption, verify in the UI); they accept
   the email invitation. Add both people to an **Internal Testing** group in TestFlight with "Automatic
   distribution" on so new builds appear without manual assignment.
8. Install the TestFlight app on both phones and sign in with the same Apple IDs.
9. First upload: run `scripts/testflight_upload.sh <build>` (sign-in to Xcode must be current).
   Builds take a few minutes to process; fill the "What to test" text if asked.
10. Remember the **90-day expiry**: upload a new build at least every 90 days or testers lose the app.
    Put a calendar reminder.
11. Decide the open question below about SideStore before deleting anything.

## At switch-over (future, not now; only when the owner says so)
When TestFlight has been the daily route for a few weeks, the owner may retire route A. The follow-up
change then: delete `scripts/build-sidestore-ipa.sh`, `scripts/free-account.sh` (and its `just
free-account` recipe), `scripts/personal-bundle-id.sh`, `docs/how-to/sidestore-refresh.md` and
`docs/how-to/free-account-build.md`; remove the "Free-account friendly" constraint from
`docs/features/roadmap.md` and the free-account paragraphs in `docs/superpowers/plans/2026-11-28-rename-ourtube.md`
history only if desired; drop the `OurTubeICloudEntitled` flag (settings-sync plan S5) and make iCloud
unconditional; and re-check the ATS decision. Until then none of these are touched, and the
SideStore build must still pass the settings-sync "free-account behaviour" tests.

## Parallelism and file ownership
- T0 and the owner checklist are the critical path (waiting on the owner).
- T1 (investigation, then owner or Xcode session) || T3 (new doc) || T7 (small doc edits): different files.
- T2 edits `scripts/testflight_upload.sh`, `docs/how-to/release.md`, `Config/Base.xcconfig`; T3 also
  links from `release.md`: land T2 before T3's `release.md` edit, or give both to one writer.
- T4 reads entitlements; it touches `docs/how-to/testflight.md` (T3's file): after T3.
- T5 after T0..T4; T6 after T5.
- No file overlaps with the other three plans except `docs/features/roadmap.md` (README task only),
  `docs/how-to/free-account-build.md` (settings-sync S5 adds a row; T7 adds a line: serialise) and
  `OurTubeApp/OurTubeApp/Info.plist` (settings-sync S5 adds a key; this plan does not edit it).

## Checks (put these in every implementer brief; subagents do not read AGENTS.md)
- Shell scripts: `bash -n scripts/testflight_upload.sh` and `shellcheck` if installed; run `--dry-run`.
- Docs: `scripts/check-doc-links.sh`; `just ci` before committing.
- Swift edits (none planned): `xcrun swift-format format --in-place --configuration .swift-format <files>`,
  `xcrun swift-format lint --strict ...`, swiftlint count before and after.
- Never edit `project.pbxproj` from an agent (a hook blocks it); the owner edits signing in Xcode.
- Never commit Team IDs into `Secrets.xcconfig`, tokens, API keys or `.p8` files
  (`scripts/check-no-secrets.sh` must pass). Do not run `testflight_upload.sh` for real: only the owner does.
- Commit: Conventional Commits, checks in the body, trailer
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.

## Open questions
- Which Team ID is the paid account (`5A4JA438MW` or `BWG5B5Q74K`)? Why do two blocks use the other one?
- Does the owner want an App Store Connect API key for scripted uploads and later CI?
- SideStore retirement date, or keep both indefinitely?
- Does the spouse have their own Apple ID (needed for TestFlight and for per-person iCloud settings sync)?
- tvOS on TestFlight: wanted?
