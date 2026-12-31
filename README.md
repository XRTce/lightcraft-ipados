# LightCraft for iPad (community app)

An **unofficial** native iPad app on the engine of [LightCraft](https://github.com/storytold/lightcraft), the open-source photo library
and raw developer by the ArtCraft team. The ArtCraft team does not make, endorse or support this app. Please report problems with it
[here](../../issues), not there.

Import from a card, a camera, Files or Photos; cull, develop, mask, merge, export and print, all on the iPad. SwiftUI and UIKit on top,
LightCraft's Rust engine below, unchanged. In English and German.

With your own [Immich](https://immich.app) server: originals and edits sync in the background, exports go straight into an album to share, and a
second iPad or LightCraft on a Mac shows live what you edit and carries on with it. How that works: [docs/sync.md](docs/sync.md).

| | |
|---|---|
| ![Library](docs/library.jpg) | ![Colour grading](docs/color-grading.jpg) |
| ![Sky mask](docs/sky-mask.jpg) | ![Comparing two photos](docs/compare.jpg) |

**Status: early.** It passes its tests in the iPad simulator and is little tested on real iPads. Keep your originals somewhere else too.
Needs iPadOS 26.

## Install

There is no App Store version. The app comes as an unsigned `.ipa` that [SideStore](https://sidestore.io) or AltStore signs with your own
Apple Account. With a free account a signature lasts 7 days; SideStore renews it on the iPad.

Once there is a [release](../../releases), add this source and updates show up by themselves:

    https://github.com/XRTce/lightcraft-ipados/releases/latest/download/source.json

## Build

On a Mac with Xcode 26.3 or newer and [Homebrew](https://brew.sh):

```sh
git clone --recurse-submodules https://github.com/XRTce/lightcraft-ipados && cd lightcraft-ipados
scripts/mac.sh open      # opens Xcode, ready to run on your own iPad
scripts/mac.sh test      # all tests in the iPad simulator
scripts/mac.sh ipa       # the unsigned .ipa
```

The first build compiles the whole engine and takes a while.

## Who maintains this

[@XRTce](https://github.com/XRTce), with reasonable effort: support for a new LightCraft comes within weeks, not months. It is a free-time project, so an
answer can take a few days. The routine runs by itself.

| By itself | By people |
|---|---|
| Every day: is there a new stable LightCraft? The app is built and tested on it, and moves to it if all is well | Fixing the app when a new LightCraft breaks it (an issue is opened) |
| Every pull request is built and tested | Reviewing and merging pull requests |
| A weekly release if something changed, when it is switched on | Trying it on real iPads |

**Help is wanted**, most of all from people with an iPad, a card reader or a camera: see [CONTRIBUTING.md](CONTRIBUTING.md) and
[ROADMAP.md](ROADMAP.md). If you would like to review and merge, say so in an issue.

## Licence

MIT or Apache-2.0, at your choice, like LightCraft. The icon is LightCraft's lynx, under the same licences
([attribution](App/Resources/ATTRIBUTION.md)). The licences of all parts are in the app under Settings.
