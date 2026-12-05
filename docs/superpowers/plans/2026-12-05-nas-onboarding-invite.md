# NAS onboarding and skippable invite — implementation plan

> Status: proposed, not started. Builds on [NAS multiple users](2026-11-25-nas-multi-user.md)
> (implemented; see the status fix in task N6). Do ONE task at a time, run its checks, then commit.
> Order across the four December plans: `2026-12-05-README-order.md`.

## Goal
Make connecting a person to the home server easy and optional. An invite link can set up the app's
NAS settings in one tap, or only sign in, or be ignored. A first-run screen in plain language
explains the NAS the first time someone opens Downloads. "Test connection" tests the connection
instead of poking a fake video id. The admin decides, per person, which defaults a new device gets.

## Non-goals
- No new auth scheme, no QR code (still an open question in the multi-user plan), no in-app admin UI.
- Defaults never overwrite a setting the person already changed, never re-apply silently later
  (only at the moment of "Set up everything"), and never carry secrets.
- Settings *sync* between devices is a different plan (`2026-12-05-settings-sync.md`); server
  defaults here are admin-chosen starting values, not a copy of the user's settings.
- Works unchanged under the free-account/SideStore build: nothing here needs a paid capability.

## Current state (verified in code)
- Invite parsing: `OurTubeIOS/Sources/OurTubeIOSCore/NASInviteLink.swift`. Accepts `ourtube://nas?url=&token=`
  and the legacy `smarttube://` scheme (`OurTubeURLScheme.isAppScheme`); requires http or https URL
  with a host and a non-empty token. `accept(into:)` sets `ytDlpServerURL` and saves the token in
  the Keychain (`YtDlpServerConfig.saveToken`) and deliberately **leaves `ytDlpMode` alone**. Tests:
  `Tests/OurTubeIOSTests/NASInviteLinkTests.swift`.
- Confirmation: `OurTubeIOS/Sources/OurTubeIOS/ViewModels/NASInviteController.swift` (`pending`,
  `receive`, `decline`, `accept(into:)`) and `Views/Settings/NASInviteAlert.swift` (`nasInviteAlert`:
  title "Use this NAS server?", buttons Save and Cancel, shows host only). Wired in
  `OurTubeApp/Sources/AppEntry.swift` (`@State nasInvite`, two `.nasInviteAlert(...)` call sites,
  `handleOpenURL` receives the invite). The invite is already confirm-first and skippable by Cancel,
  but there are only two outcomes, nothing is verified, and nothing is turned on.
- Identity: `YtDlpServerClient.me()` -> `YtDlpMe {id, name, role}`
  (`OurTubeIOSCore/YtDlpMe.swift`; it ignores unknown JSON keys, so extra fields are backward
  compatible). `NASAccountViewModel` (`ViewModels/NASAccountViewModel.swift`) maps 401 to
  `.rejected`, 404 to `.unsupported`, other errors to `.unreachable`.
- Settings UI: `Views/Settings/SettingsView+Downloads.swift`, private `YtDlpServerSettingsRows`.
  Problems found:
  1. `SecureField("Token")` has `.onChange(of: tokenText) { YtDlpServerConfig.saveToken(text) ... }`:
     the Keychain is written on **every keystroke**, and `accountKey` includes `tokenText`, so
     `.task(id: accountKey)` fires a `GET /v1/me` per keystroke while typing or pasting. The URL field
     likewise writes `settings.ytDlpServerURL` per keystroke (and rebuilds the NAS model in
     `DownloadsView` through `serverIdentity`).
  2. `testConnection()` calls `health()` and then `jobState(videoId: "AAAAAAAAAAA")` and treats a
     404 whose message contains "does not know" as "token accepted". That is a string-matched hack
     against a fake id; with the multi-user server a 404 can also mean "not yours".
  3. The Settings footer and `tools/ytdlp-server/README.md` line 12 claim plain `http://` works only
     for IP addresses "because of App Transport Security". Both iOS and tvOS Info.plists set
     `NSAllowsArbitraryLoads = true` (`OurTubeApp/OurTubeApp/Info.plist`, `OurTubeTVApp/Info.plist`), so
     any `http://` host works today. The README is stale (see the ATS decision in
     `2026-12-05-testflight-distribution.md`).
- Downloads tab: `DownloadsView` shows the "Available on NAS" section only when the gate is visible;
  with no server configured a person sees nothing about the NAS.
- Server (`tools/ytdlp-server/server.py`, API_VERSION 5): `me_view(p)` returns `{id,name,role,capBytes}`;
  `parse_fields(body, allowed)` validates profile patches; `PATCH /v1/admin/users/{id}` accepts
  `name, role, capBytes`; the admin page (`ADMIN_PAGE`, inline HTML+JS) already shows an editable cap
  and builds the invite link (`ourtube://nas?url=...&token=...`, JS near line 1087, and the CLI
  prints the same). Tests: `tools/ytdlp-server/tests/test_server.py` (`MultiUserTests`, `StatusTests`).

## Design

### The invite alert
Three buttons, in this order, all named for what they do:
- **Set up everything**: verify, save URL and token, turn the NAS mode on, apply the server's
  defaults for this person, then show "Signed in as <name>".
- **Just sign in**: verify, save URL and token only (today's behaviour). Mode and other settings stay.
- **Not now** (cancel role): nothing is saved, nothing is contacted.
Message: "Connect to the NAS at <host>? 'Set up everything' also turns on NAS downloads and applies
the household's suggested settings. Your personal token is kept in the Keychain."
The link format is unchanged (no new parameters), so existing links and the admin page keep working.

### Verify before commit
`NASInviteController.accept(choice:into:)` is async. It builds a client from the invite's URL and
token, calls `me()`, and only on success writes the Keychain and settings:
- 200: commit, then toast/inline "Signed in as <name>" (`ToastCenter.shared.show`).
- 401: nothing saved; alert "That invite's token was not accepted. Ask for a new link."
- unreachable: alert "Could not reach <host>. Are you on Wi-Fi or Tailscale?" with **Save anyway** and
  **Cancel**; Save anyway commits (only for the chosen mode) without defaults, because defaults need
  the server.
- 404 from `/v1/me` (old server): treated as accepted for sign-in, no defaults.

### Server-defined defaults
Stored per profile on the server as `defaults`, a small closed object. Allowed keys and types
(unknown key -> 400 `bad defaults`):

| Key | Type | App setting | Applied when |
|---|---|---|---|
| `ytDlpMode` | `"off"`, `"fallback"`, `"always"` | `AppSettings.ytDlpMode` | current value is `.off` (the built-in default) |
| `downloadMaxHeight` | int 144..4320 or null | `AppSettings.downloadQuality` (plan: downloads-tab-redesign D1; maps to the nearest enum case) | current value is `.auto` |
| `allowCellularDownloads` | bool | same name | current value equals the built-in default (`true`) |
| `downloadsEnabled` | bool | same name | current value equals the built-in default |
| `autoDownloadWatchLater` | bool | same name | current value equals the built-in default (`false`) |
| `autoDownloadOnlyOnWiFi` | bool | same name | current value equals the built-in default |

New profiles start with `{"ytDlpMode": "always"}` (the NAS mode on, matching "accepting turns the NAS
mode on"); existing profiles get `{}` (no suggestion) on first start of the new version (migration only
adds the field when absent, and never overwrites one). Owner decision, changed after review: an existing
profile must not silently get a household-wide setting; an admin can set it on the page. Admin edits any profile's `defaults` on the web page; users cannot (the app has
no write path, and `PATCH /v1/admin/users/*` stays admin-only).

"Has not already customised that setting" is implemented as **current value equals the built-in
default** (pure function over `AppSettings`, no extra state). This is an approximation: a person who
deliberately set a value back to the default is treated as not customised. The settings-sync plan
later records per-key change timestamps; swapping the predicate to "key has no user timestamp" is
a one-function change (`NASDefaultsApplier.isCustomised`). Assumption flagged for the owner.

### First-run screen
A card shown on the Downloads tab when no NAS is configured (`!YtDlpServerConfig.current().isConfigured`)
and the person has not dismissed it (UserDefaults flag `ourtube_nas_firstrun_dismissed`, device-local,
not synced). Plain language:
"Connect to your home server. OurTube can save videos on your own computer at home and keep your
list there, so downloads are faster and shared with your family. You need the link or the code
from whoever runs the server. [Paste invite link] [Enter server details] [Not now]"
- **Paste invite link** uses `PasteButton` (no clipboard-permission banner) and feeds the same
  `NASInviteController` so the three-button alert follows.
- **Enter server details** opens fields for URL and token, with a **Test connection** button and
  inline result ("Connected. Signed in as Sam."). Nothing is saved until **Connect**.
- **Not now** dismisses and sets the flag; Settings > Downloads still has everything.

### Test connection
No new endpoint is needed. `GET /v1/health` (reachable, version) then `GET /v1/me` (token valid, who).
A server older than API 4 returns 404 for `/v1/me`; then fall back to `GET /v1/library?limit=1`
(exists since API 2; 401 means bad token, 200 means fine). The fake-id probe and the "does not know"
string match are deleted. Results are one enum (`NASConnectionResult`): `connected(name?, version)`,
`badToken`, `unreachable(reason)`, `notAnOurTubeServer` (health JSON has no `ok`).

### Validation without saving per keystroke
A draft model holds `urlText` and `tokenText`. Validation (pure, in Core) runs as they type and only
shows hints; **saving** happens on Return, on focus loss, or on **Connect**/**Test connection**, never
per keystroke. Token rule: trimmed, no internal whitespace, matches `[A-Za-z0-9_-]{16,128}` (server
tokens are `secrets.token_urlsafe(32)`, 43 chars; the admin token may be 64 hex chars). URL rule:
http or https with a host. The account check (`/v1/me`) runs on commit, not per edit.

## Tasks

### Server (all in `tools/ytdlp-server/`; Python stdlib only)

#### N1. Profile `defaults` model and validation [S]
Files: `server.py` (`new_profile`, `public_profile`, `me_view`, `parse_fields`, `_load_profiles`
migration, new `DEFAULT_KEYS` table and `parse_defaults(obj)`), `tests/test_server.py` (new
`DefaultsTests`). `API_VERSION` -> 6 with a comment line. Take the next free integer if the settings
sync plan lands first (see README-order).
Behaviour: `GET /v1/me` returns `{id,name,role,capBytes,defaults}` (`defaults` always an object);
`PATCH /v1/admin/users/{id}` accepts `defaults` (replaces the object; null clears it to `{}`);
`GET /v1/admin/users` rows include `defaults`.
Tests: new profile gets `{"ytDlpMode":"always"}`; admin patches defaults; user PATCH is 403; bad key,
bad enum, `downloadMaxHeight` 100 and 5000 are 400; `/v1/me` includes defaults and an old client's
fields are unchanged; migration adds defaults only when absent and is idempotent; `public_profile`
never leaks the token hash; the revoked-token and last-admin tests still pass.
Acceptance: `cd tools/ytdlp-server && python3 -m unittest discover -s tests -v` passes.

#### N2. Admin page: per-user defaults editor [S]
Files: `server.py` (`ADMIN_PAGE` string only), `tests/test_server.py` (page contains the controls and
no `innerHTML` with user data; reuse `test_admin_page_is_served_without_cookies` style).
UI: in each user's row a **Defaults** button opening an inline form: NAS mode select (Off, Fallback,
Always), max quality select (Auto, 1080, 720, 480), toggles Allow cellular, Downloads enabled,
Auto-download Watch Later, Auto-download only on Wi-Fi, each with "Don't set" so a key can be left
out. Save sends `PATCH {defaults}`. Use `textContent`, not `innerHTML`, like the rest of the page.
Depends on N1 (same file; run after N1, one writer for `server.py`).
Acceptance: manual: edit a user's defaults, reload, values persist; `curl /v1/me` as that user shows them.

#### N3. Invite link carries nothing new; CLI shows defaults [H]
Files: `server.py` (`add-user` CLI prints the defaults it assigned), `tests/test_server.py`
(`test_cli_add_revoke_and_reissue` extended). Same file as N1/N2: run after them.

#### N4. README and plan status [H]
Files: `tools/ytdlp-server/README.md` (document `defaults`, the `/v1/me` field, `API` table row, and
fix line 12: "plain http:// works on any host because the app allows arbitrary loads; prefer https
(Tailscale) so the token is not sent in cleartext"), `docs/superpowers/plans/2026-11-25-nas-multi-user.md`
(Status line: implemented, server API 4, app side shipped; the plan text stays as history; also
note the invite scheme is `ourtube://`). Independent of N1 to N3 (other files) so it can run in
parallel, but the README `API` table edit should come after N1 to avoid conflicts: do the stale-text
fixes first, the table row last.
Acceptance: `scripts/check-doc-links.sh` passes.

### App (`OurTubeIOS/`, `OurTubeApp/`)

#### N5. Core types: defaults model, applier, validators, connection result [S]
Files (all new in `OurTubeIOSCore/`): `NASSetupDefaults.swift` (Codable, tolerant of unknown keys),
`NASDefaultsApplier.swift`, `NASCredentialValidator.swift`, `NASConnectionResult.swift`; edit
`YtDlpMe.swift` (add `defaults: NASSetupDefaults` decoded with `decodeIfPresent`, default empty;
keep `init(id:name:role:)` source compatible by adding a defaulted parameter). Tests:
`NASSetupDefaultsTests`, `NASDefaultsApplierTests`, `NASCredentialValidatorTests`, extend any
`YtDlpMe` decode test.
Tests to write: decode with and without `defaults`; unknown keys ignored; applier sets `ytDlpMode` only
when `.off`, never when `.fallback`; applier skips each key already differing from default and reports
the applied key names; `downloadMaxHeight` maps 720 -> `.p720` and 900 -> nearest lower case; token
validator accepts 43-char urlsafe and 64 hex, rejects spaces, short and empty; URL validator.
Depends on plan 1 task D1 for `DownloadQuality`; until D1 lands, omit the `downloadMaxHeight` row
(applier ignores it) and add it in N7.
Acceptance: package tests green.

#### N6. Invite controller and alert: three choices, verify first [S]
Files: `ViewModels/NASInviteController.swift` (async `accept(choice:)`, `State` enum with
`pending`, `verifying`, `failed(message)`, `unreachable`, `done(name)`; injectable client factory
for tests), `Views/Settings/NASInviteAlert.swift` (three buttons; secondary alert for failure),
`OurTubeIOSCore/NASInviteLink.swift` (new `accept(into:mode:)` helper that also sets the mode when
asked; keep the old method), tests `NASInviteControllerTests.swift` with a fake `YtDlpServerClient`
and `InMemoryKeychainStore` (exists in `Tests/OurTubeIOSTests/`), extend `NASInviteLinkTests`.
`OurTubeApp/Sources/AppEntry.swift` needs no change if the `nasInviteAlert(_:settings:)` signature is
kept; if it must change, edit both call sites in the same commit.
Tests: Set up everything with defaults applies mode and defaults and stores the token; Just sign in
changes neither mode nor defaults; Not now writes nothing and makes no request; 401 saves nothing;
unreachable then Save anyway commits without defaults; a second invite while one is pending replaces
it; token never appears in logs (assert the alert message strings do not contain it).
Acceptance: open an invite link on the simulator (`xcrun simctl openurl booted "ourtube://nas?url=...&token=..."`)
against a local server (`tools/ytdlp-server` with the fake yt-dlp) and see all three outcomes.

#### N7. Settings rows: commit on submit, validation, real Test connection [S]
Files: `Views/Settings/SettingsView+Downloads.swift` (`YtDlpServerSettingsRows`),
`ViewModels/NASAccountViewModel.swift` (add `testConnection(client:)` returning
`NASConnectionResult`, and `load` no longer auto-runs per edit), `Views/Common/AccessibilityID.swift`
(ids for the validation hints; reuse existing `ytDlpTestResult`), tests `NASAccountViewModelTests.swift`
(exists) extended. Remove the fake-id probe and the "does not know" string match.
Tests: connected shows name and version; 401 -> `badToken`; 404 on `/v1/me` falls back to
`library(limit:1)`; unreachable maps to a plain-language message; typing 20 characters triggers
zero client calls and zero Keychain writes (fake counts); Return commits once; token with a space is
rejected with a hint.
Acceptance: pasting a token causes one `/v1/me` request, not one per character (check the server log).
This task owns `SettingsView+Downloads.swift`; N6 does not touch it.

#### N8. First-run card on Downloads [S]
Files: new `Views/Common/NASFirstRunView.swift` (card and detail sheet), new
`OurTubeIOSCore/NASFirstRunPolicy.swift` (`shouldShow(configured:dismissed:)`) + tests, and **one**
hook line in `Views/Common/DownloadsView.swift`. That file belongs to plan 1 (tasks D6 to D8):
land the hook only after D8, or let the plan 1 writer add the line. Strings in plain language.
Tests: policy truth table; the flag key is a named constant.
Acceptance: fresh install shows the card on first Downloads visit; "Not now" hides it for good;
configuring the server hides it.

#### N9. Docs [H]
Files: `docs/features/roadmap.md` (Planned list entry, done by the README task of this batch);
Settings footer string in `SettingsView+Downloads.swift` is **N7's** (reword the "(an http:// address
is fine there)" parenthesis to "(https is safer)"). No other doc work here.

## Parallelism and file ownership
- `server.py` and `tests/test_server.py`: N1 -> N2 -> N3, one writer. N4 (README, other plan file)
  runs in parallel with the server tasks.
- App: N5 first (new files). Then N6 and N7 can run in parallel (different files: controller/alert
  vs settings rows/account view model); both read N5's types. `Views/Common/AccessibilityID.swift`
  is also touched by plan 1: serialise or accept a trivial merge.
- N8 last, and only after plan 1's D8 for the `DownloadsView.swift` hook.
- Server track and app track are independent until the end-to-end check. The app tolerates a server
  without `defaults`: "Set up everything" then only turns the mode on (`.always`); N6 has a test for it.

## Checks (put these in every implementer brief; subagents do not read AGENTS.md)
- Swift edits: `xcrun swift-format format --in-place --configuration .swift-format <files>`;
  `xcrun swift-format lint --strict --configuration .swift-format <files>` prints nothing;
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --quiet --config .swiftlint.yml <files> 2>&1 | grep -E "error:|warning:"`
  with before and after counts (no new violations; never touch `.swiftlint.baseline`).
- Swift tests: `cd OurTubeIOS && swift test --no-parallel --filter <Suite>`; then `just ci`.
- Server tests: `cd tools/ytdlp-server && python3 -m unittest discover -s tests -v`.
- Rules: Swift 6 strict concurrency, `@MainActor @Observable`, `OurTubeIOSCore` Foundation-only,
  `AppSymbol` and `AccessibilityID`, no `Task.sleep` or live network in tests, no `project.pbxproj`
  edits, `os.Logger` only, never log tokens. Server: stdlib only, never log tokens.
- Do not redeploy the NAS stack from an agent; the owner redeploys stack 42 with `server.py`
  embedded gzipped (server README deploy note).
- Commit: Conventional Commits, checks listed in the body, trailer
  `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.

## Open questions
- Is "NAS mode on" = `always` the right default for the family, or `fallback`? (Plan default: `always`.)
- Accept the "equals built-in default" approximation for "not customised" until sync timestamps exist?
- Should "Just sign in" still turn on the "Available on NAS" list? It already appears whenever a URL
  and token are set, regardless of mode (`NASLibraryViewModel` gate); no change planned.
