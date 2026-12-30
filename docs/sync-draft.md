# Draft: live sync between devices

Status: idea, 30 December 2026. Nothing is built or tried against a real server. From Immich's public API documentation and our code only.

## Idea
Immich is the shared storage; a direct link on the local network carries the live part. No fixed master: of two edits of one photo the newest wins,
and the other is kept as a version.

## Steps
1. Edits, ratings and flags through Immich, for photos that are already there.
   - One value per photo under a key of ours: `PUT /assets/{id}/metadata` (stable, API key, `asset.update`). It holds what `lc:settings` holds
     in an XMP file: the complete develop settings, exact. Not the sidecar: no documented way to replace one of an existing photo.
   - Written when a slider is let go, not during the drag.
   - Changes of others: `POST /sync/stream` with `AssetMetadataV1`, every few seconds (stable, API key, `sync.stream`).
   - Photos are matched by the checksum of the original.
2. Upload new originals once (`POST /assets`), merged HDR files too. Edits never change an original.
3. Direct link: Bonjour and Apple's Network framework, one device hosts the connection. Slider movements and a large preview.
   iPadOS pauses apps in the background; such a device catches up through Immich.

## To find out first
- How large a value per photo may be (masks found by a model carry their grid).
- Whether `/sync/stream` really takes an API key: the documentation says so, one other app's comments say no.
- Whether a change of the metadata alone shows up in the stream.
- Test with copies in a separate Immich account, never a real library. Never read Immich's source (AGPL).

## Mac
Steps 1 and 2 work between iPads first. For the desktop app a small helper could pass edits on through XMP files and the control server
(127.0.0.1 only), without a change in LightCraft.
