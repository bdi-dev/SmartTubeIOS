# Settings sync (iCloud and NAS)

OurTube keeps your app settings in two optional copies, so a reinstall or a new device gets them back.
The newest change wins, setting by setting.

| Copy | What you need | Free-account (SideStore) build |
|---|---|---|
| iCloud | The same Apple ID | Not available |
| NAS | A sign-in to your yt-dlp server (API 7 or later) | Works |

The switch is **Settings > Settings sync > Sync settings** (on by default, per device). **Sync to iCloud**
in General is a different switch: it covers subscriptions, feeds, watch positions and the queue, and is
not affected by this one.

## What syncs

Player, browsing, appearance, SponsorBlock, DeArrow, blocked channels, download and server-mode
settings. The full classification is `SettingsSyncPolicy` (`OurTubeIOSCore`). Only settings you have
actually changed are uploaded.

Two server addresses (NAS and PO token service) go to iCloud only. If iCloud has an address different
from this device's, it is **not** applied by itself: Settings sync shows it and asks, because the token
kept on this device would be sent there.

## What never syncs

- The NAS token, your YouTube sign-in and anything else in the Keychain.
- The Settings PIN.
- Device choices: grid columns, Liquid Glass, analytics, per-device recommendations, new-upload alerts,
  the platform player engines, Sidebar Home and **Sync to iCloud**.
- Watch history, subscriptions, queue and downloads.

The NAS copy is not encrypted from the person who runs the server. The admin page shows its size and
date, never its contents.

## When it syncs

At launch, when the app returns to the foreground, a few seconds after you change a setting, when
iCloud reports a change, and after you sign in to the NAS. **Sync now** forces a full pass.

## After a reinstall or on a new device

**With iCloud** (paid or TestFlight build): sign in to the same Apple ID and open the app. Settings
arrive by themselves, possibly after a short delay.

**Without iCloud, with the NAS** (the SideStore build):

1. Open your invite link again, or enter the address and token under Settings > Downloads.
2. Your settings are pulled from the NAS. With **Set up everything**, the server's suggested settings
   fill only what you never set yourself.

**Without either**: settings start at the defaults.

## Status lines

| Line | Meaning |
|---|---|
| iCloud: iCloud sync is not part of this build | Free-account build. Expected; the NAS still syncs. |
| NAS: sign in to sync | No server address and token on this device. |
| NAS: this server does not support settings sync yet | The server is older than API 7. Update it (see the [server README](../../tools/ytdlp-server/README.md)), then press **Sync now**. Nothing else is affected. |
| NAS: The NAS did not accept the sign-in | The token was revoked or is wrong. |

## Reset

- **Reset NAS copy** (Settings sync): deletes your copy on the server. Settings on the device stay and
  are uploaded again at the next sync, from this and your other devices.
- The admin page has **Reset settings** per user, with the same effect.
- **Reset All Settings** (About) is a change like any other: the defaults become the newest values and
  sync to your other devices. To reset one device only, switch **Sync settings** off first.

## Limits

- One iCloud copy per Apple ID: two people sharing an Apple ID share it. NAS copies are per profile.
- Signing a device in to another person's NAS profile merges this device's changed settings into that
  profile (newest wins).
- The copy is capped at 64 KB. If the blocked or excluded channel lists make it larger, those two lists
  are left out of the upload.
