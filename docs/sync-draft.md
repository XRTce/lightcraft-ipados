# Draft: sync through Immich, export to Immich, several devices

Status: plan, 30 December 2026. Nothing is built; step 0 was tried against a real server (section 8). From Immich's public documentation (api.immich.app,
docs.immich.app) and our own code. Immich's source is AGPL: never read it.

## Idea
- Every device works on its own library and never waits for the network.
- Immich is the shared place for originals, edits and finished pictures. It is the "cloud", reached at home or from outside.
- On the same network two devices also talk directly. That is only for speed: live preview and handover. Nothing is stored that way alone.
- The library's files (`catalog.snap`, `catalog.log`) are never synced. Two devices writing one catalog would destroy it.

## What is kept where

| What | On the device | In Immich | Leaves the device when |
|---|---|---|---|
| Original (raw, merged DNG) | library folder | asset, unchanged, with our XMP as its sidecar at upload | only when asked ("Free Up Space"), once Immich confirms the checksum |
| Edits: develop settings, versions | catalog | metadata of the original's asset, key `io.github.xrtce.lightcraft.develop` | never |
| Rating, flag, label, keywords | catalog | metadata, key `….info`; the rating also as Immich's own | never |
| Virtual copies | catalog | metadata of the same original, key `….copies` | never |
| Smart preview | library folder | no, each device makes its own | when asked |
| Exported picture | `Application Support/Outbox` | asset of its own, in the chosen album, stacked with its original | Immich confirms the checksum, or it is given up by hand |
| What is still to send | `sync.db` | no | sent |
| API key | Keychain | no | the server is removed |

The outbox is not in `Caches`: iPadOS may empty that at any time.

## 1. Import and upload of originals
1. Import works as now: the photo is in the local library and can be edited at once.
2. A job goes into `sync.db`: photo, SHA-1 (made once, Immich compares by it), state.
3. `POST /assets/bulk-upload-check` tells which ones Immich has. Those are only linked, not sent again. One in Immich's trash is reported, not sent.
4. `POST /assets` sends the rest with capture date and sidecar, two or three at a time. Without the `filename` field: with it and a sidecar the server
   refuses ("Unsupported file type"). For a photo it has, the server answers and hangs up before the file is through, so step 3 comes first.
   Then edits made meanwhile follow.
5. The album chosen at import can become an Immich album (a switch in the import options).

- Uploads run in a background `URLSession`: iPadOS goes on with them while the app is closed. Not after a force quit; then at the next start.
- An upload that breaks off starts that one file again. The documentation shows no way to continue in the middle of a file.
- Switches: only on Wi-Fi, pause, all photos or chosen albums. Photos already in the library are offered once.
- Each photo shows: only here, waiting, in Immich, failed (with the reason and Retry).

## 2. Edits
- Sent about 2 seconds after the last change and when the app leaves the front, not during a drag.
- Develop settings, info and copies are separate values, so that a rating on one device and an edit on the other do not meet.
- Each value: settings, number, the number it was made from, device, time, engine version. Compressed, as brush masks are long.
- **The board** tells what changed, as Immich's change feed refuses API keys: one tiny picture, the same bytes from every device, in the archive.
  Every device finds it by its checksum. Each writes only its own key there: which photos it changed, with their numbers. One request
  every few seconds reads all of them, then only the changed photos are fetched. It also holds the last open photo, for "Continue from iPad".
- Read when the app opens, when a photo opens, and every few seconds while in use. A device that finds a gap asks for every photo once.
- A value may be 5 MB, not 12. Larger ones (masks found by a model) are split over several keys.
- **Both changed the same photo:** seen by the number it was made from, not by the clock. The newer one is shown, the other is kept as a version
  "Edited on iPad, 14:32". Nothing is lost and nobody is asked.
- **Older app on one device:** it shows edits from a newer engine but does not overwrite them, and says "Update LightCraft".
- Undo stays on the device where the step was made.

## 3. Export to Immich
A fourth destination beside Folder, Photos and Share.
1. Album: new, named after the album the photos are in (else import album, else the date), to be changed; or an existing one.
2. Export writes into the outbox. Rendering and sending are separate: a lost connection never means exporting again.
3. Send, add to the album, stack, and only then empty the outbox. Every step can be repeated without a second copy.
4. Then offer "Copy Link": a shared link with end date, password and download as switches. Off unless asked for.

**Duplicates.** The original and its export are two assets, on purpose. They become one **stack** with the export on top, so the timeline shows one
picture. The album holds only the export. Switch: originals of an import into Immich's archive, for a timeline of finished pictures only.

**Exported again.** The app remembers photo, album and settings of each export and asks: *Replace* (default) or *Add*. Replace: send the new one, carry over
albums, links, favourite and stack with `PUT /assets/copy`, then put the new one on top of the stack, take the old one out of it, and move that to Immich's
trash. A link already shared then shows the new picture.

**Privacy.** An album for sharing: location and camera data left out is a switch right there, next to the album.

## 4. A second device
1. It asks Immich for photos with our metadata and lists them at once, with Immich's previews.
2. Opening a photo fetches the original. Others follow in the background, or stay in Immich (choice per album).
3. Without the original it works on a smart preview, as the app already does for photos on a drive that is away.
4. Photos are matched by SHA-1, never by name.

## 5. Live preview and handover
- **Possibly today:** the app shows the open photo alone on a second screen, live. By AirPlay that can be a Mac (AirPlay Receiver in System
  Settings). To be tried. A video picture, so not for judging sharpness or colour.
- **Direct link (own app on both):** found by Bonjour, paired once with a code, encrypted, Network framework.
  - Live preview: the iPad sends only the settings, a few KB per step. The Mac renders from its own copy of the original, in its own size and
    colour. Without the original there, the iPad sends a large picture instead.
  - Handover: "Continue on Mac" sends photo, zoom, tool, chosen mask and what is not yet in Immich. One device edits at a time, the other
    follows; touching a control there takes over.
- **Over the internet:** the last open photo and place are kept in Immich too, so "Continue from iPad" works a few seconds later. Live preview goes
  the same way when both are in one VPN such as Tailscale and its address is typed in, as Bonjour does not reach through one.

**The Mac side: LightCraft's own app with a small helper of ours.** The official Mac app takes commands from programs on the same Mac: its
`lightcraft-cli mcp` finds the open window, reads and sets develop settings, also step by step during a drag, and imports. The helper talks to Immich
and to the iPad, and passes edits on in both directions. So the official app gets sync, live preview and handover without a change in it. To be
tried first with a library made for it, never a real one. Only if that is not good enough: this app on the Mac through Mac Catalyst.
iCloud and Apple's Handoff are out: iCloud needs a paid developer account, Handoff needs both apps signed by the same team.

## 6. Reaching the server
- Two addresses per server, home and away; the app takes the one that answers. One key.
- From outside: VPN or Tailscale (the easiest), or HTTPS through a reverse proxy. Never the bare port 2283 (Immich warns of it).
- Some tunnels limit the size of an upload (Cloudflare's free plan: 100 MB). The app says so when a large DNG is refused.
- A key of its own with only: `asset.read`, `.view`, `.download`, `.upload`, `.update`, `.copy`, `album.*` to read, create and fill, `stack.create`,
  `stack.update`, `sharedLink.create`. `asset.delete` only for Replace. The app checks which are missing.

## 7. Rules that protect photos
- Deleting in the app never deletes in Immich by itself; it asks, and then uses Immich's trash.
- Deleted in Immich: the local photo stays and shows "no longer in Immich".
- "Free Up Space" only after the checksum was compared again at that moment.
- **Immich is no backup by itself.** Edits live in its database, originals in its folders: both need backing up. The app's own backup stays.
- Sync can be switched off per server; everything local stays.

## 8. What the tests showed (step 0)
Immich 4.0.1, over the internet, a test user, synthetic 24 MP photos, `all` rights, 30 December 2026.

| Question | Answer |
|---|---|
| Raw, merged HDR DNG | taken, come back byte for byte, Immich shows a preview |
| Sidecar at upload | rating, text and tags arrive, but only without the `filename` field |
| Edit data per photo | 5 MB works, 12 MB is refused (413). 20,000 brush points are 0.2 MB compressed |
| Does it survive changes in Immich? | yes: rating changed there and file read again |
| Change feed with an API key | **no** (403). An edit does not change the photo's time either |
| The board instead | yes: 1.5 to 1.7 s until a second reader has the edit, 5 of 5. Six writers at once lose nothing |
| Album, stack, link, replace | yes. After `copy` the new export has to be put on top by hand |
| Upload broken off in the middle | nothing half is left, sending again works |
| Speed | 0.5 MB/s for one upload, 1.2 MB/s for three at once. At home not measured |

Not tried: a key with few rights, a restored backup, a login instead of a key, anything from the iPad itself.

## 9. What goes where

| | Where | Why |
|---|---|---|
| Uploads in the background, export to Immich, outbox, state per photo | this repository | iPadOS only |
| What we store in Immich: keys, board, numbers | this repository, described in `docs/` | so that others can read and write it |
| Mac helper | this repository, `mac/` | works with the official app as it is |
| Upload, albums, stacks and metadata in the Immich client (`crates/immich`) | here first; offered to storytold/lightcraft when it works | their client only browses and imports |
| Sync inside the official apps | theirs to decide | see below |

LightCraft's side, 30 December 2026: storytold/lightcraft#880 asks for sync over storage of one's own. A maintainer agreed to a read-only prototype
for originals in a bucket and keeps "sync across devices" for a separate decision. storytold/lightcraft#5225 (one library, several computers, same network, paired)
is open and has conflicts. So nothing of ours should wait for them, and nothing should be opened there before a maintainer wants it. If #5225 is merged,
the direct link (section 5) should speak its protocol instead of one of ours.

## 10. Steps

| | What | Size | Useful alone |
|---|---|---|---|
| 0 | Questions to the server | done | |
| 1 | Outbox and export to Immich: album, link, stack, replace | medium | sharing |
| 2 | Originals up in the background, state per photo | large | originals safe in Immich |
| 3 | Edits up and down through the board, conflicts, second device, smart previews | large | two iPads, a new iPad |
| 4 | Mac helper: edits in both directions with the official app | medium | iPad and Mac |
| 5 | Direct link: live preview, handover | medium | the desk |
| 6 | "Continue from iPad" over the internet, Free Up Space | small to medium | on the road |

Tests: a small stand-in server in the bridge's tests and UI tests (as the import from Immich has now) that breaks off, repeats, refuses, fills up.

## Later
HDR bracket groups, presets and LightCraft albums between devices; comments and likes from a shared album as a list of favourites ("which ones do you want?");
videos; other servers behind the same outbox (WebDAV, S3).
