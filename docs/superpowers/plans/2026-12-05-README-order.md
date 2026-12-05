# December 2026 plans: ordering and dependencies

Four plans, written 2026-12-05. Owner decisions that bind all of them: route A (SideStore, free
account) keeps working and stays documented; route B (TestFlight, paid account) is added later and
is where iCloud and App Groups are fully available; features must work on both. Swipe-delete in
"Available on NAS" stays without confirmation. Existing multi-user server rules stay.

| Plan | File | One line |
|---|---|---|
| Downloads tab redesign | `2026-12-05-downloads-tab-redesign.md` | title, one shared row, sort/filter/search, multi-select, download button, notifications, queue persistence, quality |
| NAS onboarding and invite | `2026-12-05-nas-onboarding-invite.md` | three-choice invite, server-defined per-profile defaults, first-run card, real Test connection, stale docs |
| Settings sync | `2026-12-05-settings-sync.md` | iCloud KVS plus per-profile NAS blob, per-key newest-wins merge |
| TestFlight distribution (route B) | `2026-12-05-testflight-distribution.md` | additive TestFlight setup beside SideStore, owner checklist, ATS order |

## Recommended order

1. **Onboarding server work (N1 to N4)** first or in parallel with everything: pure Python plus
   docs, no Swift, fixes stale docs, bumps `API_VERSION` to 6.
2. **Downloads D0 (merge `fix/downloads-nas-first-load`) and D1 (`downloadQuality` setting)** early:
   D1 is the only December task that edits `AppSettings.swift`, and two other plans read it.
3. **Settings sync Core (S1 to S4)** can start immediately: pure new files in `OurTubeIOSCore`,
   no dependency on the others (S1's exhaustiveness test uses `Mirror`, so it passes whether or not D1
   landed).
4. **Onboarding app work (N5 to N7)** after N1 (for the `defaults` shape) and, for the quality row, D1.
5. **Settings sync server and wiring (S5 to S8)**: S6 after the onboarding server tasks (same
   `server.py`; API 7); S8 after N6 (sign-in event hook).
6. **Downloads D2 onward** in the order given in that plan; **onboarding N8** (first-run card) only after
   Downloads D8 because it adds one line to `DownloadsView.swift`.
7. **Sync S9** (swap "equals default" for "has a stamp" in the defaults applier) after S2 and N5.
8. **TestFlight**: independent of the code plans. Start the owner checklist whenever convenient;
   T1 to T4 and T7 are small and can run any time; T5 (first upload) benefits from having the
   settings-sync iCloud status line (S5) to verify, but does not require it.

## What can run in parallel (different files)

| Wave | Tasks that may run at the same time |
|---|---|
| 1 | Onboarding N1 (server) ; Downloads D0, D1, D5, D9 ; Sync S1 ; TestFlight T1, T3, T7 and the owner checklist |
| 2 | Onboarding N2 then N3 (same file, serial) and N4 ; Downloads D2, D6 ; Sync S2 and S3 |
| 3 | Onboarding N5 ; Downloads D3, D7 ; Sync S4 ; TestFlight T2 |
| 4 | Onboarding N6 and N7 (disjoint files) ; Downloads D4, D8, D10 ; Sync S5 and S6 (S6 waits for N1 to N3) |
| 5 | Sync S7, S8 ; Onboarding N8 (after D8) ; TestFlight T4, T5 |
| 6 | Sync S9, S10 ; Downloads D11 ; TestFlight T6 |

## Files more than one plan touches (one writer at a time)

| File | Plans and tasks | Rule |
|---|---|---|
| `OurTubeIOS/Sources/OurTubeIOSCore/AppSettings.swift` | Downloads D1 only | no other plan edits it |
| `tools/ytdlp-server/server.py`, `tests/test_server.py`, server `README.md` | Onboarding N1 to N4, Sync S6 | serial; `API_VERSION` 6 (onboarding) then 7 (sync); if sync lands first it takes 6 and onboarding 7 |
| `Views/Common/DownloadsView.swift` | Downloads D6 to D8, Onboarding N8 | D6 to D8 first, N8's one-line hook last |
| `Services/YtDlpServerFetcher.swift` | Downloads D2, Sync S7 (helper visibility) | serial |
| `Views/Common/AccessibilityID.swift` | Downloads D5, D6, D9; Onboarding N7; Sync S8 | additions only; serial per worktree |
| `Views/Settings/SettingsView+Downloads.swift` | Onboarding N7 only | |
| `Views/Settings/SettingsView.swift` | Sync S8 (one line) | |
| `ViewModels/NASInviteController.swift` | Onboarding N6; Sync S8 (sign-in event hook) | N6 first |
| `OurTubeIOSCore/NASDefaultsApplier.swift` | Onboarding N5; Sync S9 | N5 first |
| `Info.plist` (iOS and macOS), `scripts/free-account.sh` | Sync S5 only | TestFlight plan does not edit them |
| `docs/how-to/free-account-build.md` | Sync S5, TestFlight T7 | serial |
| `docs/features/roadmap.md` | this batch only | |

## Route A (SideStore) guard
Every plan keeps the free-account build working. The explicit tested path is in the settings-sync
plan ("Free-account behaviour": iCloud unavailable, NAS sync still works). Onboarding and downloads
need no paid capability. Nothing here edits `scripts/build-sidestore-ipa.sh`,
`scripts/personal-bundle-id.sh` or `docs/how-to/sidestore-refresh.md`.

## Checks (for implementers; briefs for subagents must include them)
- Swift, per touched file: `xcrun swift-format format --in-place --configuration .swift-format <files>`;
  `xcrun swift-format lint --strict --configuration .swift-format <files>` prints nothing;
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --quiet --config .swiftlint.yml <files> 2>&1 | grep -E "error:|warning:"`
  with before and after violation counts (no new ones; never edit `.swiftlint.baseline`).
- Unit tests: `cd OurTubeIOS && swift test --no-parallel --filter <SuiteName>`; the gate is
  `just ci` (secrets check, doc links, format check, lint, `just test-unit-sim`).
- Server: `cd tools/ytdlp-server && python3 -m unittest discover -s tests -v`.
- Docs: `scripts/check-doc-links.sh`.
- Rules from `AGENTS.md`: Swift 6 strict concurrency, `@MainActor @Observable`, `OurTubeIOSCore`
  Foundation-only, `AppSymbol` and `AccessibilityID`, no `Task.sleep` or live network in tests, never
  edit `project.pbxproj`, `os.Logger` only, Conventional Commits with the checks listed in the body.
- Agent sizing: haiku for mechanical, fully specified tasks (marked `[H]`); sonnet for design-heavy or
  cross-cutting ones (`[S]`). The owner redeploys the NAS stack; agents never do.
