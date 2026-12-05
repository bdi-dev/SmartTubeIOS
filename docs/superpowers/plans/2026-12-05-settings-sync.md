# Settings sync (iCloud and NAS) — implementation plan

> Status: proposed, not started. Do ONE task at a time, run its checks, then commit.
> Order across the four December plans: `2026-12-05-README-order.md`.

## Goal
Keep a person's app settings when they reinstall or add a device, with two independent copies:
1. **iCloud** (key-value store): restores a reinstall almost instantly, with no server.
2. **NAS** (a per-profile settings blob on the yt-dlp server): restores on any new device after the
   person signs in to the NAS, and is per profile (the spouse has their own).
Conflict rule: **the newest change wins, per setting** (per-key timestamps).

## Non-goals
- Never sync secrets: the NAS token, YouTube sign-in tokens and the Keychain stay on the device.
  The Settings PIN hash is also kept local.
- No syncing of watch history, subscriptions, queue or video state: `iCloudSyncManager` already
  syncs those stores (opt-in via `AppSettings.iCloudSyncEnabled`) and is unchanged.
- No CloudKit, no new capability: the KVS entitlement is already in the committed entitlements.
- No end-to-end encryption of the NAS blob (the server owner can read it; tokens are not in it).
- No history or undo of settings; no merge UI.
- Route A (SideStore, free account) must keep working: see "Free-account behaviour".

## Choice: `NSUbiquitousKeyValueStore`, not CloudKit
- It is **already entitled**: both app entitlements carry
  `com.apple.developer.ubiquity-kvstore-identifier` (`OurTubeApp/OurTubeApp/OurTubeApp.entitlements`,
  `-macOS.entitlements`) and `scripts/free-account.sh` already switches exactly that key off for free
  builds. `OurTubeIOSCore/iCloudSyncManager.swift` already wraps it for other stores.
- The payload is small (a few KB, capped at 64 KB here). KVS limits are 1 MB per app, 1024 keys,
  1 MB per value (Apple docs, from memory: verify before relying on the exact figures); we use one key.
- A reinstall restores it automatically for the same Apple ID, and
  `NSUbiquitousKeyValueStore.didChangeExternallyNotification` reports remote changes.
- CloudKit would add a container, schema, subscriptions and error handling for no benefit at this
  size. Rejected. Weakness of KVS (eventual consistency, no ordering guarantee) is exactly what the
  per-key timestamps handle.
- Existing key naming: `ourtube_` prefix. New key: `ourtube_settings_v1`.

## Current state (verified in code)
- `OurTubeIOS/Sources/OurTubeIOSCore/AppSettings.swift` (547 lines): one `Codable` struct; JSON key
  names are the `CodingKeys` raw values; a hand-written tolerant `init(from:)` uses `safeDecode`
  (an unreadable or missing value becomes the *default*, never throws). Persisted as one JSON blob
  in `UserDefaults` under `AppSettings.persistenceKey = "ourtube_app_settings"`.
- `OurTubeIOS/Sources/OurTubeIOS/Services/SettingsStore.swift`: `@MainActor @Observable`;
  `settings` `didSet` saves the blob and sets `iCloudSyncManager.shared.syncEnabled`. There is no
  per-setting change information, only "something changed".
- `iCloudSyncManager` (Core, actor, singleton): pushes/pulls Codable values for four stores; `start()`
  returns early if `FileManager.default.ubiquityIdentityToken == nil` (no iCloud account) and
  registers for identity changes. It is started from `OurTubeIOS/OurTubeApp.swift` (near line 66).
  `SettingsView.swift` (~line 251) has the "Sync to iCloud" toggle and an "iCloud unavailable" note
  (`AccessibilityID.Settings.iCloudUnavailableNote`, uses `ubiquityIdentityToken`).
- Server: `tools/ytdlp-server/server.py` has profiles, per-profile data under `<data>/owners/`, atomic
  JSON writes (`atomic_write_json`), body limit `MAX_BODY = 1 << 20`, `API_VERSION = 5`.
  Client: `URLSessionYtDlpServerClient` in `Services/YtDlpServerFetcher.swift` (private `request`,
  `perform`, `send` helpers).
- Entitlement absent case: `scripts/free-account.sh on` deletes the kvstore key from both
  entitlement files; `scripts/build-sidestore-ipa.sh` runs it for every SideStore build.

## Which settings sync (every `AppSettings.CodingKeys` case, classified)
Classes: **S** = synced to iCloud and NAS; **I** = iCloud only (needed before the NAS can be reached,
or personal to the Apple ID); **L** = device-local, never leaves the device; **M** = metadata.
| Class | Keys |
|---|---|
| S | preferredQuality, playbackSpeed, autoplayEnabled, subtitlesLanguage, backgroundPlaybackEnabled, landscapeAlwaysPlay, pipEnabled, miniPlayerEnabled, seekBackSeconds, seekForwardSeconds, controlsHideTimeout, videoGravityMode, loopEnabled, shuffleEnabled, queueShuffleEnabled, defaultSection, compactThumbnails, highResThumbnails, hideWatchedVideos, hideWatchedThreshold, hideShorts, hideLiveShorts, hideVideoPremieres, themeName, accentColor, enabledSections, historyState, sponsorBlockEnabled, sponsorBlockActions, sponsorBlockMinSegmentDuration, sponsorBlockExcludedChannels, blockedChannels, preferredAudioLanguage, preferredCaptionLanguage, deArrowEnabled, audioOnlyMode, preferH264, autoDownloadWatchLater, autoDownloadOnlyOnWiFi, downloadsEnabled, allowCellularDownloads, ytDlpMode, useTOSPlayerOnIOS, and `downloadQuality` (added by the downloads plan D1) |
| I | ytDlpServerURL (so a reinstall knows where the NAS is; the NAS blob cannot carry it because it is fetched from there), poTokenServiceURL |
| L | settingsPINHash (derived secret), disableLiquidGlass (OS specific), disableAnalytics (read once at launch, privacy choice per device), perDeviceRecommendationsEnabled, gridColumnsPortrait, gridColumnsLandscape (screen size), iCloudSyncEnabled (the existing data-store opt-in), notifyNewUploads (needs notification permission per device), useTOSPlayerOnMac, useMPVPlayerOnTV, useSidebarHome (platform specific) |
| M | settingsVersion (never synced) |
Never in `AppSettings` and never synced: the NAS token (`YtDlpServerConfig`, Keychain), InnerTube
sign-in tokens, and anything under `KeychainStore`.
A unit test (S1) fails if a key is added to `AppSettings` without a class, so the table cannot rot.
`sponsorBlockExcludedChannels` and `blockedChannels` can grow; the 64 KB cap (about several hundred
channels) is checked on encode and the two keys are dropped from the upload, with a log line, if
exceeded (assumption: the family will not approach it).

## Data model (Core, Foundation-only)
```
SettingsBlob        { schema: 1, entries: [String: SettingsEntry] }      // JSON, <= 64 KB
SettingsEntry       { v: JSONValue, t: Int64 /*ms since 1970, UTC*/, d: String? /*short device tag, for debugging*/ }
JSONValue           enum: null, bool, number(Double), string, array, object   // Codable, Equatable, Sendable
```
- Keys are `AppSettings` `CodingKeys` raw values; the value is that key's JSON as produced by the
  existing encoder (so enums, dictionaries and URLs keep their current encoding).
- **Only keys the user changed carry an entry.** An untouched key has no entry on any side, so
  future default changes still reach people who never touched the setting, and a fresh install
  uploads nothing (it cannot overwrite a good copy with defaults).
- `t` comes from a device-local table `ourtube_settings_stamps` (UserDefaults, `[String: Int64]`)
  maintained by `SettingsChangeTracker` (diff of old and new `AppSettings`, per key, by comparing each
  key's encoded JSON). Applying a remote value writes the *remote* `t`, not "now".
- Class I keys are placed in the iCloud blob only; the NAS upload filters them out.
- Future timestamps (clock skew) are clamped to now + 5 minutes when read. Assumption: the two
  devices' clocks are within a few minutes (iOS sets time automatically).

## Merge algorithm (`SettingsMerge.merge(local:remote:) -> SettingsMergeResult`)
For every key in the union of both sides' entries:
1. Only one side has an entry: that entry wins.
2. Both: higher `t` wins.
3. Equal `t` and different values: the one whose canonical JSON string (sorted keys) sorts higher
   wins, so every device converges to the same answer without coordination.
4. Equal `t` and equal value: no change.
Result: `merged` blob; `toApplyLocally: [key: SettingsEntry]` (entries where the remote won);
`remoteIsStale: Bool` (merged differs from the remote, so push). Merge is commutative, associative
and idempotent (property-tested), which makes the three-way order (local, iCloud, NAS) irrelevant.
Applying locally: for each winning key, overlay it on the current settings JSON, decode with the
tolerant decoder, re-encode that key and require it to equal the overlaid value; otherwise reject
just that key (log) so a bad or newer-schema value cannot reset the setting to its default.
Unknown keys (newer app version) are kept in the blob and round-tripped untouched, never dropped.

## Server design (`tools/ytdlp-server/server.py`)
Storage: `<data>/settings/<profileId>.json` = `{"revision": int, "updatedAt": iso, "blob": {...}}`,
written with `atomic_write_json` under the manager lock; deleted with the profile.
| Route | Auth | Behaviour |
|---|---|---|
| `GET /v1/settings` | any token | `200 {"revision": n, "updatedAt": iso|null, "blob": {...}|null}` (`revision` 0 and `blob` null when none) |
| `PUT /v1/settings` `{baseRevision, blob}` | any token | Validates: object, `schema` is an int, serialised size <= 64 KB (`SETTINGS_MAX_BYTES`, else 413), every entry has `t` int and `v`. If `baseRevision` != current revision: `409 {"error":"conflict","revision":n,"blob":{...}}`. Else stores, revision + 1, `200 {"revision","updatedAt"}`. |
| `DELETE /v1/settings` | any token | Resets the caller's blob (`200 {"deleted": true}`). |
| `DELETE /v1/admin/users/{id}/settings` | admin | Resets that user's blob. |
The server never interprets entries and never merges: the app merges and retries on 409 (max 3).
A caller can read and write only its own blob (identity comes from the token, no id in the path).
`API_VERSION` -> next free integer (7 after the onboarding plan's 6); the app treats a 404 on
`/v1/settings` as "server too old, NAS sync unavailable".
Admin visibility: `GET /v1/admin/users` rows gain `settings: {bytes, updatedAt, revision}` (or null);
the admin page shows "Settings: 3.1 KB, updated 2026-12-05" and a **Reset settings** button with a
confirm. Contents are never shown to the admin or returned by admin routes.
Logging: method and path only (existing `log_message`); never the blob.

## App design
Core (`OurTubeIOSCore`, Foundation-only, unit tested with fakes):
- `JSONValue`, `SettingsBlob`, `SettingsEntry`, `SettingsSyncPolicy` (classification), `SettingsBlobCodec`
  (encode/decode, size cap), `SettingsChangeTracker`, `SettingsSnapshot` (extract blob from
  `AppSettings` + stamps; apply entries to `AppSettings`), `SettingsMerge`.
- Protocols: `SettingsCloudStore` (`isAvailable`, `read() -> Data?`, `write(Data)`, `changes:
  AsyncStream<Void>`), `SettingsRemoteStore` (`fetch() async throws -> (revision, blob?)`,
  `put(baseRevision:blob:) async throws -> revision` with a `conflict` error, `reset()`), and
  `SettingsStamping` (read/write the stamp table).
- `SettingsSyncCoordinator` (`@MainActor @Observable`): `start()`, `localDidChange(keys:)`,
  `syncNow()`, `remoteSignedIn()`; debounce 3 s before pushes (injectable `sleep`, as in
  `YtDlpServerFetcher`); `status` per store: `.off`, `.unavailable(reason)`, `.idle(lastSync)`,
  `.syncing`, `.failed(message)`.
App target (`OurTubeIOS`):
- `UbiquitousSettingsCloudStore` (wraps `NSUbiquitousKeyValueStore.default`, key `ourtube_settings_v1`;
  `isAvailable` = build flag AND `ubiquityIdentityToken != nil`).
- `URLSessionSettingsRemote` + an extension of `URLSessionYtDlpServerClient` (in a new file; the three
  private helpers become `internal`, a one-line change in `YtDlpServerFetcher.swift`).
- `SettingsStore` calls `tracker.record(old:new:)` in `didSet` unless an `isApplyingRemote` flag is
  set, then `coordinator.localDidChange`.
- Settings UI (`Views/Settings/SettingsView+Sync.swift`, new): toggle "Sync settings" (device-local
  flag `ourtube_settings_sync_enabled`, default **on**, kept in UserDefaults and not in `AppSettings`,
  so the sync plan does not edit `AppSettings.swift`), status lines "iCloud: synced 2 min ago" /
  "iCloud: not available in this build" and "NAS: synced..." / "NAS: sign in to sync", buttons
  **Sync now** and **Reset NAS copy**. One insertion line in `SettingsView.swift`.

## Free-account behaviour (route A / SideStore, binding)
Under `scripts/build-sidestore-ipa.sh` the iCloud entitlement is removed, so iCloud sync must
degrade without crashing and NAS sync must still work:
- `scripts/free-account.sh` also writes `OurTubeICloudEntitled = false` into the app `Info.plist`
  files (`on`) and restores them with git (`off`); the committed value is `true`. The app reads it
  through a Core-testable `ICloudAvailability` (`entitled` flag + `ubiquityIdentityToken`).
  Reason: an iOS app cannot cheaply read its own entitlements at runtime, and a build-time flag
  flipped by the same script that removes the entitlement cannot disagree with it.
- When unavailable, the iCloud store reports `.unavailable("iCloud sync is not part of this build")`,
  makes **no** `NSUbiquitousKeyValueStore` call, the coordinator skips it, and the NAS path is
  unchanged. The Settings status line says so; no error alert.
- Defence in depth (assumption, to verify in S5 on a SideStore-style build): even if the flag were
  wrong, `NSUbiquitousKeyValueStore` without the entitlement only logs and does not sync; it does not
  crash.
- Tested path (S4/S5): coordinator with a cloud store whose `isAvailable == false`: NAS push and pull
  still happen, status is `.unavailable`, no throw, no call recorded on the cloud fake.
- When route B (TestFlight) is live the flag is `true` and iCloud sync turns on by itself.

## Flows
**Normal change.** User edits a setting -> `SettingsStore.didSet` -> tracker stamps the key -> after
3 s the coordinator builds the local blob, pushes to iCloud (write) and, if signed in to the NAS, to
the NAS (`PUT` with the last known revision; on 409 it merges the returned blob and retries).
**Remote change.** iCloud `didChangeExternally` or app foreground or NAS poll -> read -> merge -> apply
winning keys (flag `isApplyingRemote`, remote stamps stored) -> if the merged blob differs from a
store's copy, push.
**First launch restore, with iCloud (reinstall, same Apple ID).** On launch the coordinator reads the
KVS key immediately; if absent (the initial sync has not arrived) it waits for
`didChangeExternally` (reason `NSUbiquitousKeyValueStoreInitialSyncChange`) and then runs the same
merge. Settings apply live (they are `@Observable`), no blocking screen; a one-time toast "Settings
restored from iCloud" appears if at least one key was applied. A change the user makes in the
first seconds has a newer stamp and wins.
**Reinstall without iCloud, with the NAS.** The NAS URL and token are not restored (the token is
never synced; the URL is class I). The person opens the invite link again (or types URL and token);
on successful sign-in (the onboarding plan's controller, event `nasSignedIn`) the coordinator
fetches `GET /v1/settings`, merges (the local blob is empty so everything applies) and **then** the
server defaults are applied only to keys that still have no stamp. Result: their own settings come
back, the admin's defaults fill the gaps.
**Reinstall with neither** (free build, no NAS): nothing to restore; settings start at defaults.
(Keychain items often survive an app delete on iOS but this is not guaranteed; do not rely on it.)
**New device, same person.** Same as a reinstall; iCloud handles it if available, else the NAS.
**Two people on one Apple ID** would share the iCloud copy; the NAS copy is per profile. That is a
known limit (the family uses separate Apple IDs; confirm).

## Tasks

### S1. Blob types, policy and codec (Core) [S]
Files (new): `OurTubeIOSCore/JSONValue.swift`, `SettingsBlob.swift`, `SettingsSyncPolicy.swift`,
`SettingsBlobCodec.swift`; tests `JSONValueTests`, `SettingsSyncPolicyTests`, `SettingsBlobCodecTests`.
Tests: JSON round trip including nested enums/dicts/URL strings; **exhaustiveness**: using `Mirror`
on `AppSettings()` every stored property label has a class (so adding a setting without classifying
it fails; no edit of `AppSettings.swift` needed); the table above matches the policy; size cap
returns an error over 64 KB; unknown keys and unknown `schema` survive decode and re-encode.
Acceptance: `swift test --no-parallel --filter SettingsSyncPolicyTests` green.

### S2. Change tracker and snapshot/apply (Core) [S]
Files (new): `SettingsChangeTracker.swift`, `SettingsSnapshot.swift`; tests for both.
Tests: changing one field stamps exactly that key; changing a dictionary value stamps its key;
no-op assignment stamps nothing; apply overlays only winning keys; a bad remote value for one key
(wrong type) is rejected without resetting that or any other key; class L keys in a remote blob are
ignored; class I keys excluded from the NAS projection; applying a remote entry stores the remote
stamp; a fresh install produces an empty blob.
Depends on S1.

### S3. Merge (Core) [S]
Files (new): `SettingsMerge.swift`; test `SettingsMergeTests`.
Tests: all four rules; tie-break is symmetric (merge(a,b) == merge(b,a)); associativity over random
generated blobs (seeded, no `Task.sleep`); idempotence; future stamps clamped; unknown keys kept.
Can run in parallel with S2 (separate files; both only need S1).

### S4. Coordinator with fakes (Core) [S]
Files (new): `SettingsSyncCoordinator.swift`, `SettingsCloudStore.swift` (protocols),
`SettingsRemoteStore.swift`; tests with `FakeCloudStore`, `FakeRemoteStore` (put in `Tests/OurTubeIOSTests/`).
Tests: local change pushes once after the debounce (injected sleep); two quick changes coalesce;
cloud change merges and applies; 409 conflict merges and retries, max 3, then `.failed`; first launch
with an empty local and a populated cloud applies everything and uploads nothing; first launch with
cloud absent then initial-sync change later applies; **cloud unavailable: NAS still syncs, no cloud
call, status `.unavailable`**; remote not configured: cloud only; sign-in event pulls NAS before server
defaults apply (use a recording applier); remote throws "server too old" -> `.unavailable`, no retry
loop; disabling the sync flag stops pushes and pulls.
Depends on S1 to S3.

### S5. iCloud store, availability and free-account script [S]
Files: new `OurTubeIOS/Services/UbiquitousSettingsCloudStore.swift`, new
`OurTubeIOSCore/ICloudAvailability.swift` (+ tests), `scripts/free-account.sh` (also toggles
`OurTubeICloudEntitled` in `OurTubeApp/OurTubeApp/Info.plist` and `Info-macOS.plist`; extend `status`),
those two plists (add the key, committed `true`), `docs/how-to/free-account-build.md` (table row:
"Settings sync via iCloud: off; NAS settings sync still works").
Tests: `ICloudAvailabilityTests` (flag false -> unavailable regardless of token; true plus nil
token -> unavailable "sign in to iCloud"; true plus token -> available); script check:
`scripts/free-account.sh on && scripts/free-account.sh status && scripts/free-account.sh off`
then `git diff --stat` is empty (run in the brief, report output).
Manual: install a `scripts/build-sidestore-ipa.sh` build on a device or simulator, change a setting,
confirm no crash and the status line "not available in this build".
Does **not** touch `project.pbxproj`; plist edits only. Depends on S4 for the protocol.

### S6. Server: settings endpoints, admin visibility, tests [S]
Files: `tools/ytdlp-server/server.py` (`SETTINGS_MAX_BYTES`, manager methods `get_settings`,
`put_settings`, `reset_settings`, routes, admin row field, admin page button, delete-user cleanup,
`API_VERSION`), `tools/ytdlp-server/tests/test_server.py` (`SettingsSyncTests`),
`tools/ytdlp-server/README.md` (API table, API version note). Same file as the onboarding plan's
server tasks: do not run concurrently with them.
Tests: no token 401; empty GET is revision 0 and null blob; PUT then GET round trip; wrong
`baseRevision` gives 409 with the current blob; over 64 KB gives 413; a non-object or missing `schema`
gives 400; user A cannot read user B's blob (separate tokens, identity from token); admin list shows
bytes and `updatedAt` but no contents; admin reset clears it; deleting a user removes the file;
a revoked token cannot PUT; concurrent PUTs with the same base revision: exactly one wins (two
threads, like the existing in-flight test); health still public; old routes unchanged.
Acceptance: `cd tools/ytdlp-server && python3 -m unittest discover -s tests -v`.

### S7. App: NAS remote store [H]
Files: `Services/YtDlpServerFetcher.swift` (visibility of three helpers only), new
`Services/URLSessionSettingsRemote.swift`, tests `URLSessionSettingsRemoteTests.swift` using a
`URLProtocol` stub (look for an existing stub with `grep -rl URLProtocol Tests`).
Tests: decode GET; PUT body; 409 decodes into a `conflict` error carrying the blob; 404 maps to
"server too old"; 401 maps to rejected. Contention: `YtDlpServerFetcher.swift` is also edited by the
downloads plan (D2): serialise. Depends on S4 (protocol), S6 for the end-to-end check.

### S8. Wiring and Settings UI [S]
Files: `Services/SettingsStore.swift` (tracker call, `applyRemote`, flag), `OurTubeIOS/OurTubeApp.swift`
(create and start the coordinator beside `iCloudSyncManager.shared.start()`), new
`Views/Settings/SettingsView+Sync.swift`, one line in `Views/Settings/SettingsView.swift`,
`Views/Common/AccessibilityID.swift` (ids), `ViewModels/NASInviteController.swift` or its successor
(post the sign-in event; if the onboarding plan's N6 has not landed, expose the hook only),
`Views/RootView.swift` foreground hook if needed (scene phase is already observed in places; find
with `grep -rn scenePhase`). Tests: `SettingsStoreSyncTests` (a settings mutation records stamps and
calls the coordinator fake; `applyRemote` does not re-stamp and does not echo back).
Acceptance: two simulators with the same iCloud account (or a manual `FakeCloudStore` debug flag)
converge; toggling "Sync settings" off stops traffic.

### S9. Predicate swap for server defaults [H]
Files: `OurTubeIOSCore/NASDefaultsApplier.swift` (from the onboarding plan N5): `isCustomised(key)`
uses the stamp table instead of "equals the built-in default"; tests updated. Only after S2 and N5.

### S10. Docs [H]
Files: new `docs/how-to/settings-sync.md` (what syncs, what does not, how to reset, reinstall
recipes with and without iCloud/NAS), `tools/ytdlp-server/README.md` (if not done in S6),
`docs/features/roadmap.md` is updated by the README task of this batch. Run `scripts/check-doc-links.sh`.

## Parallelism and file ownership
- S1 first. Then S2 || S3 (disjoint new files). Then S4. Then S5 || S6 (S6 is Python and touches
  nothing Swift; S5 touches scripts/plists/Swift). S7 after S4 and (for the integration check) S6.
  S8 last, S9 after S8 and the onboarding plan's N5, S10 any time after S6.
- Contention: `server.py` and `test_server.py` (onboarding N1 to N3 vs S6: one writer, whichever
  plan is first); `YtDlpServerFetcher.swift` (downloads D2 vs S7); `SettingsView.swift` and
  `AccessibilityID.swift` (tiny one-line edits, serialise). `AppSettings.swift` is **not** touched
  by this plan.
- Core tasks S1 to S4 are pure and unit tested on the macOS host or `just test-unit-sim`.

## Checks (put these in every implementer brief; subagents do not read AGENTS.md)
- Swift edits: `xcrun swift-format format --in-place --configuration .swift-format <files>`;
  `xcrun swift-format lint --strict --configuration .swift-format <files>` prints nothing;
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --quiet --config .swiftlint.yml <files> 2>&1 | grep -E "error:|warning:"`,
  before and after counts, no new violations, never edit `.swiftlint.baseline`.
- `cd OurTubeIOS && swift test --no-parallel --filter <Suite>`; then `just ci`.
- Server: `cd tools/ytdlp-server && python3 -m unittest discover -s tests -v`.
- Rules: Swift 6 strict concurrency; `@MainActor @Observable`; `OurTubeIOSCore` is Foundation-only
  (so `NSUbiquitousKeyValueStore` and `URLSession` code for this feature lives in `OurTubeIOS`, behind
  the Core protocols; the existing `iCloudSyncManager` in Core predates the rule's enforcement and is
  left alone); no `Task.sleep`, live network or real iCloud in tests; `AppSymbol`/`AccessibilityID`;
  no `project.pbxproj` edits; `os.Logger`, never log blob contents or tokens.
- Commit: Conventional Commits, checks in the body, trailer
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`. The owner redeploys the NAS stack.

## Open questions
- Is one Apple ID per person guaranteed (else the iCloud copy is shared)?
- Default for "Sync settings": on (planned) or off?
- Should `hideShorts` and similar content filters be per-device? Planned as synced.
- Is a 64 KB cap acceptable, and is dropping the two channel dictionaries on overflow the right fallback?
