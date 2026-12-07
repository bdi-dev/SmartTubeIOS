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
| iCloud sync is not part of this build | Free-account build. Expected; the NAS still syncs. |
| NAS: sign in to sync | No server address and token on this device. |
| NAS: this server does not support settings sync yet | The server is older than API 7. Update it (see the [server README](../../tools/ytdlp-server/README.md)), then press **Sync now**. Nothing else is affected. |
| iCloud holds settings for another NAS profile | See "Several people". The NAS still syncs. |
| NAS: The NAS did not accept the sign-in | The token was revoked or is wrong. |

## Reset

- **Reset NAS copy** (Settings sync): deletes your copy on the server. Settings on the device stay and
  are uploaded again at the next sync, from this and your other devices.
- The admin page has **Reset settings** per user, with the same effect.
- **Reset All Settings** (About) asks first. With **Sync settings** on, the defaults become the newest
  values and sync to your other devices; sign-ins and the two server addresses are kept. With it off,
  only this device is reset, nothing is uploaded later, and the synced settings come back when you
  switch it on again.

## Several people

Settings belong to a NAS profile (server address plus the profile the token belongs to).

- When a device is signed in to a different profile than before, **that profile's copy wins**. Nothing
  changed by the previous person is uploaded to it. Values the new profile has never set stay on the
  device as they were, but are not uploaded until somebody changes them there.
- To notice such a change, the app asks the server whose token it is (`/v1/me`) even while **Sync
  settings** is off. No settings are sent or read then.
- A new token for the same profile changes nothing. On a server without profiles every new token counts
  as a new person.
- The same profile reached under another address (home address to Tailscale name, say) also counts as
  different: the NAS copy wins on that device.
- iCloud follows the Apple ID, not the NAS profile. The iCloud copy is marked with the profile it
  belongs to; a device signed in to a different one neither reads nor writes it (apart from reading the
  server addresses) and shows **iCloud holds settings for another NAS profile**. There is no way yet to
  hand the iCloud copy over to another profile.

## Limits

- One iCloud copy per Apple ID: two people sharing an Apple ID share it. NAS copies are per profile.
- Settings customised before sync existed are uploaded only where the copy has no value yet; any real
  change on another device beats them.
- The copy is capped at 64 KB. If the blocked or excluded channel lists make it larger, those two lists
  are left out of the upload.
