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
| Waiting for the NAS to say whose profile this is | A NAS is set up but has not answered with a profile for this token. iCloud is left alone until it does. |
| NAS: The NAS did not accept the sign-in | The token was revoked or is wrong. |

## Reset

- **Reset NAS copy** (Settings sync): deletes your copy on the server. Settings on the device stay and
  are uploaded again at the next sync, from this and your other devices.
- The admin page has **Reset settings** per user, with the same effect.
- **Reset All Settings** (About) asks first. With **Sync settings** on, the defaults become the newest
  values and sync to your other devices. With it off, only this device is reset, nothing is uploaded
  later, and the synced settings come back when you switch it on again. Either way sign-ins, the two
  server addresses and the NAS download mode are kept, and the Settings PIN on this device is removed.

## Several people

Settings belong to a person on the NAS: a server profile (`/v1/me`).

- When a device is signed in to a different profile than before, **that profile's copy wins**. Nothing
  changed by the previous person is uploaded to it. Values the new profile has never set stay on the
  device as they were, but are not uploaded until somebody changes them there.
- A new token for the same profile changes nothing. The same token at another address (home address to
  Tailscale name, say) for the same profile changes nothing either, and changes not yet uploaded are
  kept. A new token **and** a new address at once count as a different person.
- On a server older than profiles (no `/v1/me`) only the token tells people apart. Something else
  answering at the address (a router page, a sign-in portal) is an error and changes nothing.
- Until the server has said whose a new token is, nothing is uploaded and iCloud is neither read nor
  written. The app remembers (as a hash) that the token was used: if somebody else's token is confirmed
  next, what was changed meanwhile is not uploaded to them. A token the server refuses does not count.
  The cost: a mistyped token saved while the server was unreachable also counts, so after correcting it
  the NAS copy wins and earlier changes on this device are not uploaded.
- To notice a change of person, the app asks the server whose token it is even while **Sync settings**
  is off. No settings are sent or read then.
- iCloud follows the Apple ID, not the NAS profile. The iCloud copy is marked with the addresses and
  profile it belongs to; a device signed in to a different one neither reads nor writes it (apart from
  reading the server addresses) and shows **iCloud holds settings for another NAS profile**. **Use
  iCloud for this profile** replaces that copy with this device's settings; nothing in it is read.
- Two devices of one person that have only ever used different addresses see each other's iCloud copy
  as another profile's. Connect one of them once through the other's address, with the same token.

## Limits

- One iCloud copy per Apple ID: two people sharing an Apple ID share it. NAS copies are per profile.
- Settings customised before sync existed are uploaded only where the copy has no value yet; any real
  change on another device beats them.
- The copy is capped at 64 KB. If the blocked or excluded channel lists make it larger, those two lists
  are left out of the upload.
