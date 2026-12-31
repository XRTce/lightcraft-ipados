# Security

This app opens files from cards, cameras and other apps, keeps the key of a photo server, and talks to other devices on your network.

**Found a problem that could harm someone?** Report it with GitHub's [private vulnerability reporting](https://github.com/XRTce/lightcraft-ipados/security/advisories/new),
not in a public issue. Say which version, which iPad or Mac, what happens and how to make it happen. Leave out photos, passwords and keys.
If that page does not open, write an issue that says only that you found a security problem, without any details.

**Is it in the engine?** If the official LightCraft has it too (decoding a raw file, for example), report it
[to LightCraft](https://github.com/storytold/lightcraft/security/advisories/new).

Good to know:

- Server keys are in the Keychain, and can do only what sync and export need ([docs/sync.md](docs/sync.md)).
- While LightCraft on the Mac was opened with *Open LightCraft for Syncing*, other programs on that Mac can control it. The network cannot.
- Fixes go into the newest version only.
