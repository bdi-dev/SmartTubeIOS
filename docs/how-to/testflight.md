# TestFlight distribution (route B)

> status: proposed. Route B is set up alongside SideStore (route A, [sidestore-refresh.md](sidestore-refresh.md)),
> which keeps working. Nothing here has been run end to end yet: the first upload is still pending.
> Unverified items are marked **(unverified)**.

**When to use:** the owner uploads a build for the owner and spouse to test through TestFlight
internal testing (paid Apple Developer account). Testers update in the TestFlight app; no re-signing
every 7 days.

**Not covered:** App Store release, external testing groups, public links, App Review, CI uploads.

## Prerequisites

- Paid Apple Developer Program membership, active, with the **Team ID** noted. Pick the team first:
  [release.md, "Signing team"](release.md#signing-team-resolve-before-the-first-upload).
- Every shipped target uses that team (`DEVELOPMENT_TEAM`). This is an owner step in Xcode.
- The Apple ID that owns the paid team is signed in under Xcode > Settings > Accounts on the Mac that
  uploads. The upload uses that account; no API key is needed for the scripted path.
- App IDs, the App Group and the iCloud capability are registered (see the table below).
- The App Store Connect app record exists (bundle ID `com.bdi.ourtube.app`).
- Working tree is clean on the release commit, and `just ci` passes.

## Identifiers and capabilities

| Bundle ID | Target | Capabilities (committed entitlements) |
|---|---|---|
| `com.bdi.ourtube.app` | iOS app (tvOS app reuses the ID) | App Groups `group.com.bdi.ourtube`; iCloud key-value storage (`$(TeamIdentifierPrefix)com.bdi.ourtube`) |
| `com.bdi.ourtube.app.shareextension` | Share extension | App Groups `group.com.bdi.ourtube` |
| `com.bdi.ourtube.app.SafariExtension` | Safari extension | Own entitlements file; whether it needs the group is **(unverified)** |
| `com.bdi.ourtube.app.downloadwidget` | Download widget | App Groups `group.com.bdi.ourtube` |

Push notifications and Associated Domains are not used. The owner registers the IDs, the group and
iCloud in the Apple developer portal, or lets Xcode do it on the first archive with
`-allowProvisioningUpdates`. The owner checklist in
[the TestFlight plan](../superpowers/plans/2026-12-05-testflight-distribution.md#owner-checklist-steps-only-the-owner-can-do-in-their-apple-account)
lists the steps.

Export compliance: `ITSAppUsesNonExemptEncryption` is already `false` in
`OurTubeApp/OurTubeApp/Info.plist`, so App Store Connect should not ask per build.

## Upload (scripted, preferred)

Run on the Mac with the paid account signed in to Xcode. Pick a build number higher than any build
already uploaded for this version (see the warning below).

```bash
scripts/testflight_upload.sh <build>
```

What the script does, from `scripts/testflight_upload.sh`:

1. Sets `CURRENT_PROJECT_VERSION` to `<build>` in `OurTubeApp/OurTubeApp.xcodeproj/project.pbxproj`
   with `sed`. The marketing version (`MARKETING_VERSION`, currently 5.6) is read from the same file.
2. Runs `xcodebuild archive` (scheme `OurTube`, Release, generic iOS, `-allowProvisioningUpdates`)
   into `~/DevTemp/ourtube/scratch/testflight/OurTube-<version>-<build>.xcarchive`.
3. Checks that the archive's `CFBundleVersion` equals `<build>`.
4. Writes `export_options.plist` (`method app-store-connect`, `destination upload`, `teamID 5A4JA438MW`,
   automatic signing) and runs `xcodebuild -exportArchive`, which uploads to App Store Connect.

Expected output: the archive step prints `archiving <version> (<build>)...`, the upload step prints
`uploading <version> (<build>)...`, and the last line is `<version> (<build>) uploaded; commit <pbxproj path>`.
On success the upload log contains `Upload succeeded`. The script then needs the owner to commit the
`project.pbxproj` change (build number bump).

Logs: `~/DevTemp/ourtube/logs/archive-<build>.log` and `~/DevTemp/ourtube/logs/upload-<build>.log`.
On failure the script prints the `error:` lines it found and the log path.

> **Warning:** the script does not yet refuse a build number that is not higher than the current one.
> That check is planned in the versioning task (T2). Until then, check the number in App Store Connect
> first.

Also note: the export options hard-code `teamID 5A4JA438MW`. If the paid team turns out to be
`BWG5B5Q74K`, the script must change too (see release.md).

## Alternative: export an .ipa, then upload

Use this only if the scripted upload fails and the owner wants a manual path.

1. Export the archive to an `.ipa` with `method app-store-connect` and `destination export`:
   `xcodebuild -exportArchive -archivePath <archive> -exportOptionsPlist <plist> -exportPath <dir>`.
2. Upload the `.ipa` with Transporter (macOS app), or with the command line tool:
   `xcrun altool --upload-app -f <ipa> --apiKey <key-id> --apiIssuer <issuer-id>`.

**(unverified)** The installed Xcode 27.2 `altool` lists `--upload-app -f` and `--apiKey`/`--apiIssuer` in its
help, so the command is present. The command has not been run against App Store Connect, and the
help does not show the `-t ios` flag that some older guides use. Needs an App Store Connect API
key (`.p8`), which must never be committed. Treat this path as untested until the owner has used it.

## Verify the upload

1. App Store Connect > your app > TestFlight. Wait for processing. Status should reach **Ready to Test**
   **(unverified: status wording as shown in the UI)**. Processing takes a few minutes.
2. Automatic distribution to the internal testing group adds the build for testers. Otherwise add it to
   the group by hand.
3. On the phone: open the TestFlight app, install, and confirm the app version and build number.

## Roll back

TestFlight does not revert a build. Options **(unverified in the UI)**:

- Expire the bad build in App Store Connect so testers can no longer install it, and upload a fixed
  build with a **higher** build number.
- Testers who already installed it keep it until they update or delete it.

Route A (SideStore) is unaffected by a TestFlight rollback.

## Troubleshooting

| Symptom | Likely cause | Action |
|---|---|---|
| `No profiles for 'com.bdi.ourtube.app' were found` (or a similar Xcode signing error) | An App ID, the App Group or iCloud is not registered for the team, or the target uses another team | Owner checklist steps 3 to 5; check `DEVELOPMENT_TEAM` per target (release.md) |
| `the archive is build N, not M` | `CURRENT_PROJECT_VERSION` was not written, or the build set differs by target | Check the pbxproj and the `sed` line; rerun |
| Upload rejected because the build number was already used or is too low **(unverified: exact message)** | The build must be higher than any earlier upload of this version | Use a higher integer |
| Missing export compliance question | Should not appear: `ITSAppUsesNonExemptEncryption` is `false` | If it appears, check Info.plist of each target |
| Build stays in processing | Normal for a few minutes; sometimes longer | Check the Activity tab in App Store Connect; re-check later |
| `archive failed` with no `error:` lines | Read the archive log in full | `~/DevTemp/ourtube/logs/archive-<build>.log` |

## Related

- Release steps and the signing team: [release.md](release.md)
- Route A (free account): [free-account-build.md](free-account-build.md), [sidestore-refresh.md](sidestore-refresh.md)
- Plan and owner checklist: [TestFlight distribution plan](../superpowers/plans/2026-12-05-testflight-distribution.md)
