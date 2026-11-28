# Rename the app to OurTube — plan

> Status: proposed, not started. Personal-use build only (sideloaded, never submitted). A family
> app for two people, so the name is for humans: the home screen, the share sheet and the admin page.

## Goal
Show the name **OurTube** wherever a person sees it, without breaking anything that already works:
in-place SideStore updates, existing downloads and settings, existing invite links, and the NAS
server and its data.

## The name
Recommended: **OurTube**. It says what it is (our own YouTube) and does not contain "YouTube" or
"Smart". Alternatives if you want to choose: **HomeTube**, **FamTube**, **Hearth**. Pick one before
step 1; everything below is the same for any name. Check the chosen name against the App Store only
for confusion, since this app is never submitted.

## The one rule: change the display name, not the identity
Several things look like "the name" but are identities. Changing them would make SideStore treat
the app as a new one (the 3-app limit, no data) or orphan server data. **Leave these alone:**
- **Bundle ID** `com.bdi.smarttube.app` (and the extension IDs under it). Keeping it is what makes
  updates install in place and keep data.
- **App group** `group.com.void.smarttube` and the Keychain items. They hold shared downloads and
  the token; a new group is empty.
- **The NAS stack and volume names** (`smarttube-ytdlp`, `smarttube-ytdlp_ytdlp-data`). Renaming the
  Portainer stack would create a new empty volume and leave the downloads behind.
- **Code names**: the repo, Xcode targets, Swift modules (`SmartTubeIOS`, `SmartTubeIOSCore`) and
  types. About 270 files mention them and none are visible to a person. Renaming them is a large
  diff with no benefit here.

## What changes (user-visible)
1. **App name on the home screen**: the `CFBundleDisplayName` build setting for the iOS app
   (`INFOPLIST_KEY_CFBundleDisplayName`, currently "Smart Tube") and the tvOS one.
2. **Extensions and widget**: display names of the Share extension, the Safari extension (now just
   "SafariExtension") and the Download widget, so the share sheet shows "OurTube" rather than a
   code name.
3. **In-app text**: audit user-facing strings (`grep -rn '"[^"]*SmartTube[^"]*"'` in `Views/` and
   localised strings), the About screen, onboarding and notification text. Replace the name in
   strings only, not identifiers.
4. **App icon** (optional, separate): a new icon is a nice touch but not part of the rename.
5. **NAS server**: the `/admin` page title and heading, the README, the startup log line, the CLI
   description and the `Server` response header. These are plain strings in `server.py`.
6. **Docs**: README, AGENTS.md summary lines and how-to pages. Keep ADR history as written.

## URL scheme
The app uses `smarttube://` for share-extension deep links and NAS invite links. Keep it working.
Optionally also register `ourtube://` and have the admin page generate `ourtube://nas?...` links;
the app accepts both. Old links keep working because the old scheme is never removed. This is one
extra URL type entry and a small parser change in `NASInviteLink`.

## How to apply the build-setting changes
`project.pbxproj` is never hand-edited (a hook blocks it). Either:
- **In Xcode** (recommended, one time): set Display Name on the iOS, tvOS, Share, Safari and
  Widget targets; or
- **Per build**: pass `INFOPLIST_KEY_CFBundleDisplayName=OurTube` to `xcodebuild` in
  `scripts/build-sidestore-ipa.sh`. This only renames the SideStore build, and Xcode runs would
  still show the old name, so prefer the Xcode change.

## Steps
1. Choose the name (above).
2. Set the display names in Xcode (item 1 and 2). Build and confirm the home screen, share sheet,
   Safari extension list and Downloads widget picker.
3. String audit and replacement (item 3), with the existing UI tests kept green. Accessibility
   identifiers are not display text and stay byte-identical.
4. Server strings and the admin page (item 5). Redeploy the stack with `server.py` gzipped.
5. Optional second URL scheme (above) with parser tests.
6. Docs pass (item 6).
7. Install over the current app with the same bundle ID and confirm downloads, settings and the NAS
   sign-in all survive. This is the acceptance test.

## Risks
- **Free-account signing**: a changed display name does not change the App ID, so it needs no new
  provisioning. A changed bundle ID would, which is why it is excluded.
- **Notification and widget text** are cached by iOS until the next launch; a reinstall is not
  needed.
- **Attribution**: this app is derived from the open-source SmartTube project. Keep the credit and
  licence text in the About screen and docs even though the display name changes.

## Effort
About an hour of focused work, mostly the Xcode settings and the string audit. No data migration.

## Open questions
- Which name (OurTube, HomeTube, FamTube, Hearth)?
- New app icon now, or later?
- Register `ourtube://` too, or keep only `smarttube://`?
