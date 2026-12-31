# Sync through Immich

Every device works on a library of its own and never waits for the network. Immich holds what they share: originals, edits, finished pictures.
On one network the devices also talk to each other directly, for speed only; nothing is kept that way alone.

Written from Immich's public documentation (api.immich.app, docs.immich.app) and tried against Immich 4.0.1. Its source is AGPL: never read it.

## For photographers

1. *Settings › Sync › Sign In to Immich*: enter the server's address and sign in as you do in the browser, with a passkey if your sign-in service
   has them. Then turn on sync. Imports then go to Immich in the background, also while the app is closed.
2. On a second device, add the same server and turn on sync. *In Immich* in the sidebar lists what the others have; take photos whole, or small to edit.
3. Edits, stars, flags, labels, texts, versions and virtual copies travel by themselves. If two devices changed the same photo, the newer edit shows and
   the other one is kept as a version, "Edited on …".
   Presets, albums, folders, smart albums and changed HDR brackets are the same on all devices too.
   *Settings › Sync › Get Photos* brings them by themselves: those of your other devices, or everything in Immich, such as the library you
   have there already. Small copies to edit, or with their originals.
   Your albums are in Immich too, and follow when you add or take out photos, rename or delete one (a switch in
   *Settings › Sync*). When you delete photos, the app asks where:
   - *Free Up Space* deletes only the originals on this device. The photos stay in the library with a small copy to edit.
   - *Delete on iPad* takes them out of this library. They stay in Immich.
   - *Delete on iPad and in Immich* also moves them to Immich's trash. They come back from it when you restore them here.
   Icons in the grid say where an original is: on this device only, on both (a cloud with a check mark), or only in Immich (a filled cloud). *Actions* has *Free Up Space*
   and *Download Originals* for the chosen photos, *Settings › Photos on Drives* has it for all. If you open a photo that is only in Immich, you work with the small
   copy at once, and the original is loaded meanwhile (a switch in *Settings › Sync*; on Wi-Fi only if sending is).

   <img src="guide/delete.jpg" width="560" alt="Three photos are chosen, and the app asks: Free Up Space, Delete on iPad, or Delete on iPad and in Immich">
4. *Export › Immich* puts finished pictures into a new or existing album. *Settings › Outbox* shows originals and exports until the server has them.
   In the sidebar, a ring fills as they go; the number in it is how many photos are left.

   <img src="guide/outbox.jpg" width="560" alt="The Outbox: 16 of 24 originals sent, those on their way, and a button to pause">
5. With both devices on one network, one shows live what the other edits, and goes along from photo to photo, in the editor and in *Go Through Photos*. A photo that is not in
   Immich yet is sent before all others, and shows on the other device as soon as it is there. *Continue on …* carries on there. Which
   devices are connected is shown in the sidebar and in *Settings › Sync* on the iPad, and in the menu of *LightCraft Link*, whose lynx in the menu bar is then filled.
6. An iPhone is also a **remote control**. Its *Remote* tab lists the devices on this Wi-Fi and shows the photo that is open there. Swipe or tap to step on, rate, flag, undo,
   and move the most important sliders; the photo itself does not have to be on the iPhone. *Continue Here* takes it over. It shows what is open in the editor, not yet what is open in *Go Through Photos*. To forbid it on a device, turn off
   *Settings › Sync › Remote Control*, or *Remote Control by the iPhone* in the menu of *LightCraft Link*. Both devices need sync turned on once, with the same account, and version 0.2 or newer.

**Libraries that exist already** are put together, not doubled. Photos are the same when their bytes are the same, whatever their names. With *Only New Ones*,
photos that were here before are not sent until you say so: select them and choose *Actions › Send to Immich*, or send all the rest with
*Settings › Sync › Send All to Immich*. Those Immich has already are found and their edits travel. A photo deleted on one device stays on the
others, and does not come back by itself. *In Immich* still lists it, unless it was deleted there too. If originals that are only in Immich lie in its trash, *Settings › Sync* says so and can
download them.

**Immich is no backup by itself.** Edits lie in its database, originals in its folders; both need backing up.

### Signing in, and the API key

The app does not stay signed in. It uses the sign-in once to make an API key of its own, which can do only what is listed here, keeps that in the Keychain, and
signs out. The key is named after its use and the time, like "LightCraft iPad, sync and export, 2026-12-31 14:05:32". Signing in again makes a new one and
deletes the one this device made before. Removing a server here leaves its key there: delete it in Immich under *Account Settings › API Keys*.

- With a sign-in service (OAuth) in Immich, its page opens in the system's own window: the app sees neither password nor passkey. The service must allow the
  address `app.immich:///oauth-callback`, which Immich's documentation asks for anyway, for its own app.
- Without one, or after closing that window, the app asks for email and password and does not keep them.
- *Enter a Key Yourself* is there too. Never give such a key more rights than these:

| Rights | For |
|---|---|
| `asset.read` `asset.view` `asset.download` `asset.upload` `asset.update` `asset.copy` | photos and edits |
| `album.read` `album.create` `album.update` `album.delete` `albumAsset.create` `albumAsset.delete` | your albums, and those of exports |
| `stack.create` `stack.read` `stack.update` `sharedLink.create` | exports |
| `asset.delete` | to move photos to the trash and back: those you delete, and exports that a newer one replaces. Only with the switch *Photos May Go to the Trash There* |

*LightCraft Link* on the Mac needs `asset.read` `asset.download` `asset.upload` `asset.update` only.

A server can have a second address for away from home. From outside, use a VPN or HTTPS, never the bare port.

### LightCraft on the Mac

1. Download it from the [latest release](https://github.com/XRTce/lightcraft-ipados/releases/latest), unpack it and move *LightCraft Link* to Applications. It is not signed by a
   registered developer, so macOS stops it the first time. If you trust it, open *System Settings › Privacy & Security* and choose *Open Anyway*.
2. Click the lynx in the menu bar, then *Settings…*. Enter the address of your Immich and sign in, with the same account as on the iPad or iPhone.
3. Quit LightCraft if it is open, and choose *Open LightCraft for Syncing* in the lynx's menu. Do it this way each time you want to sync.

<img src="guide/mac-menu.png" width="380" alt="The menu of LightCraft Link: connected devices, Continue on iPad Air, live preview, remote control, and getting or sending all photos">
<img src="guide/mac-settings.png" width="420" alt="The settings of LightCraft Link: Immich address, signing in, other devices, the name of the Mac and the folder for photos">

<sub>The pictures show example data.</sub>

*LightCraft Link* (`mac/`, `scripts/build-mac.sh`) is a small menu bar app of ours beside the official LightCraft, which stays as it is. It talks to it through its own
`lightcraft-cli mcp`. For that, LightCraft must be opened from the menu of *LightCraft Link*: *Open LightCraft for Syncing* starts it with `--control` and a free
port, open to programs on this Mac but not to the network, until it is quit. It syncs edits, presets and albums both ways, fetches new photos into a folder, and shows or takes over what is open on
the iPad or iPhone. It works while LightCraft is open.

Its menu has *Get All Photos from Immich*, with or without those of other apps, and *Send All Photos to Immich*, for the photos that are only on this Mac. Both are off at first.

- The key lies in the Mac's keychain, under a name of its own for each build. An app without a paid signature would otherwise make macOS ask for the
  password after every update, and "Always Allow" would not last. So **after an update, sign in once more** in its settings.
- A Mac with an older LightCraft shows edits that use settings it does not know, but does not write over them, and says so.

### How the sign-in works

`ImmichSignIn`, for both apps. `POST /oauth/authorize` with PKCE and a random state gives the page, `ASWebAuthenticationSession` shows it without cookies of
earlier visits, and only an answer with the same state is taken to `POST /oauth/callback`. The session that comes back may do everything, so it is held in memory for
three requests: `POST /api-keys`, `DELETE /api-keys/<the one before>`, `POST /auth/logout`. It ends also when a step fails or the person closes the
window. If the server is gone by then, the app says that the sign-in is still open there. A new key that can't be stored is deleted again.

## What is kept where

| What | On the device | In Immich | Leaves the device |
|---|---|---|---|
| Original | library folder | asset, unchanged | by *Free Up Space*, after the checksum was compared again |
| Edits, texts, copies | catalog | metadata of the original's asset | never |
| Exported picture | `Application Support/Outbox` | asset of its own, stacked on its original | when Immich has it, or by *Give Up* |
| What is sent, linked and read | `Sync/*.db` in the library (SQLite) | no | never |
| API key, private half of the link key | Keychain | no | when the server is removed |

The catalog's own files are never synced: two devices writing one catalog would destroy it.

## The data

All keys begin with `io.github.xrtce.lightcraft.`; values are JSON with `"v": 1`. `z` is Base64 of zlib-packed text.

**On a photo's asset**

| Key | Content |
|---|---|
| `develop` | settings and versions |
| `info` | rating, flag, label, texts |
| `copy.<id>.develop`, `copy.<id>.info` | the same for a virtual copy; an empty payload means it was deleted |
| `<key>.part.<0 or 1>.<n>` | pieces of a value over 3 MB (Immich refuses somewhere between 5 and 12). They are written first, beside those of the state before |

Each value: `id` (`device:number`, never used twice), `from` (the last 20 states it was made from), `device` (its name), `time`, `engine` (LightCraft's version),
`uses`, `z`.

- **Who is newer** follows from `from`, not from clocks. If neither state was made from the other, both changed: `SyncMerge` keeps both.
- **`uses`** names the settings that differ from an unedited photo's. A LightCraft that drops one of these when it takes the edit over is too old for it: it leaves
  the photo's value in Immich alone. Settings it does not know but that are unused do not matter.

**On three tiny pictures.** Immich's change feed refuses API keys. So there are three pictures with the same bytes on every device, in the archive, found by
their checksum. Each device writes only its own key.

| Picture | Key | Content |
|---|---|---|
| board | `device.<id>` | name, kind, which photos changed last with a running number, what is open, the public link key, how often its shelf changed |
| index | `index.<id>` | the ids of all photos this device linked, 16 bytes each |
| index | `exports.<id>` | the same for the finished pictures it put there, which are no photos to edit |
| shelf | `shelf.presets.<id>` `shelf.albums.<id>` `shelf.brackets.<id>` | the presets, albums and brackets this device changed last |

Besides, a device looks at the whole account now and then (`POST /search/metadata`, 1000 photos each): what other apps added, what lies in the trash, what is gone.
What is still to be read is on disk before the board counts as read, so nothing is missed if the app is ended. A photo the server fails at is passed over, told, and tried again.

One request every few seconds reads the board; only changed photos are fetched. A device that missed too much looks at every photo once. If somebody deletes the
pictures, they are made again.

**The shelf** (`Shelf`) is many small items: `p/<preset>`, `a/<album>`, `m/<album>/<photo>` for a photo in an album, `b/<photo>` for the bracket it is in. Each is
`[number, value]`, `null` for deleted. The highest number counts; at a tie, what keeps something, then the device's id. So two devices can fill one album at
the same time. Every device writes only the items it changed last, and nobody writes over another. What two devices had before they met is told by its name and
content, and is there once. A preset changed on two devices is kept twice, the second with the device's name. A photo that is not on a device yet
comes into its albums when it is; deleting a photo from one library takes it out of no album elsewhere.

## The direct link

`DirectLink`: Bonjour `_lightcraft-link._tcp`, TLS with a pre-shared key, Network framework. There is no pairing code, but it needs Immich: devices learn
there of each other, and which photo is which. A device that sleeps or leaves is noticed after some 15 seconds. Each device publishes its Curve25519 public
key on the board, where only somebody with access to the Immich account can write, and both work out the same secret (`LinkKey`). The name of the key in TLS is plain text: with a
zero byte in it the connection fails.

`LinkMessage` holds the open photo and the place in it, the settings after each step (some KB), whether a slider is being dragged, and whether the other device should
take over. The receiver renders from its own original. Only the newest message is sent when the network is slow.

What is followed live is not an edit made here: it is not sent, and leaves no "Edited on two devices" version.

## Sending in the background

`Uploads` hands originals to iPadOS (`URLSession` in the background): up to 500 ahead, or 20 GB, and always leaves 5 GB free, as each needs a copy of its file until it is
sent. iPadOS sends them also when the app is closed, and wakes it when all are through; then the next ones follow. If the person swipes the app away in the app
switcher, iPadOS stops them until the app is opened again. Exports go before originals.

## Rules that protect photos

- Deleted in Immich, a photo stays here and says so. Deleted here, it goes to Immich's trash only if the person chose that for it, and never away for
  good: a photo that is missing after a backup was restored or an import undone does not count. As long as a virtual copy is here, the file stays there.
- Out of an album in Immich go only photos this device knows to be in it. What others put in stays, and an album is deleted only if this app made it and it is empty.
- Originals leave a device only after Immich confirmed their checksum at that moment.
- An upload that breaks off starts that file again; every step can be repeated without a second copy.
- After a library backup was restored, differences are kept as versions, not written over. What the backup lacks does not count as deleted.
- An original that is only in Immich stays known as such: also when its photo is deleted and restored, or the library comes from a backup.

## Tests

`App/StandIn` is a small server in memory that breaks off, refuses and fills up on request. It has a sign-in page too, and knows which right each request needs. `SyncTests` and `SyncModelTests` run two devices against it, `SyncUITests` the screens,
`mac/Tests` the helper with the official app if it is installed, with a library made for the test.

To try the helper (debug build) without your own library, start LightCraft with `--control <port>` and a library of its own, and the helper with `LINK_TEST=<folder>`. The
folder holds `settings.json` (`LinkModel.Settings`), `key` (of a test user) and `port`. Such a run touches neither keychain nor preferences. `kill -USR1` is
the menu's *Continue on …*.

Known limits: LightCraft on the Mac takes one command per frame, so with its window hidden a live preview there moves only a few times per second. It does not
show brackets, the order inside an album or an album's place in the list, but keeps them for the other devices. These do not travel: the Quick Collection, stacks, empty preset
groups, albums of photos found by likeness, and rules about a folder mean the folder of each device.
