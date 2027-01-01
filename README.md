<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="LightCraft icon: an engraved lynx on an amber tile">
</p>

<h1 align="center">LightCraft for iPad and iPhone</h1>

<h3 align="center">The whole darkroom, in your hands.</h3>

<p align="center">
  A community app for iPad and iPhone on the engine of <a href="https://github.com/storytold/lightcraft">LightCraft</a>, the open-source photo library and raw developer.<br>
  Import, cull, develop, mask, merge, export and print, all on the iPad. The essentials on the iPhone.
</p>

<p align="center">
  <img alt="iPadOS and iOS 26 or newer" src="https://img.shields.io/badge/iPadOS%20%7C%20iOS-26%2B-f2a516?style=flat-square&logo=apple&logoColor=white">
  <img alt="Engine: LightCraft in Rust" src="https://img.shields.io/badge/engine-LightCraft%20in%20Rust-8a5800?style=flat-square&logo=rust&logoColor=white">
  <img alt="Interface: SwiftUI" src="https://img.shields.io/badge/interface-SwiftUI-8a5800?style=flat-square&logo=swift&logoColor=white">
  <img alt="License: MIT OR Apache-2.0" src="https://img.shields.io/badge/license-MIT%20OR%20Apache--2.0-8a5800?style=flat-square">
  <a href="../../actions/workflows/ci.yml"><img alt="Tests" src="https://img.shields.io/github/actions/workflow/status/XRTce/lightcraft-ipados/ci.yml?branch=main&style=flat-square&label=tests"></a>
</p>

<p align="center">
  <a href="#install"><b>Install</b></a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#one-library-several-devices">Sync</a> ·
  <a href="#how-it-is-built">How it is built</a> ·
  <a href="ROADMAP.md">Roadmap</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <img src="docs/edit.jpg" alt="The editor: a lavender field at sunset, the filmstrip below it, and the Light and Color panels at the right" width="100%">
</p>

> [!NOTE]
> This app is **unofficial**. The ArtCraft team makes LightCraft, but does not make, endorse or support this app. Please report problems with it
> [here](../../issues), not there.
>
> **Based on** <!-- engine -->LightCraft 0.24.0, in the development version of 29 December 2026 ([`89af844`](https://github.com/storytold/lightcraft/commit/89af844400c6eb80bef837164cd4c161feb5b7b2))<!-- /engine -->. The apps for iPad and iPhone are one app with one engine.

## What it does

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/library.jpg" alt="The library, with albums in the sidebar and photos by month">

**Bring them in.** From a card, a camera on a cable, a drive, Files, Photos, or the share sheet of any app. Rate and flag with a finger, a
key or the Pencil, side by side if you like.
</td>
<td width="50%" valign="top">
<img src="docs/masks.jpg" alt="A mask on the sky, with sliders of its own">

**Develop all of it, or a part.** LightCraft's controls, presets and versions, and masks that find people, the sky or the object you tap.
Originals are never changed.
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/ai.jpg" alt="The page of AI features, each with one button">

**AI that stays on the device.** Denoise, defringe, remove, people. What needs a model gets it with one tap, and no photo leaves the device.
</td>
<td width="50%" valign="top">
<img src="docs/export.jpg" alt="The export sheet with a preview">

**Hand them on.** HDR and panorama merges, exports with your presets and watermark, AirPrint, contact sheets and slideshows.
</td>
</tr>
</table>

On the iPad it is an iPad app through and through: Apple Pencil, the menu bar with LightCraft's shortcuts, several windows, Stage Manager, Shortcuts, light and dark. In English and
German.

## On the iPhone

<p align="center">
  <img src="docs/iphone.png" alt="Four iPhone screens: the photo grid, the editor with the Color sliders, the crop tool, and the remote control with the photo that is open on the iPad" width="820">
</p>

The same app, with an interface for one hand: browse, rate and cull; Auto, presets, crop, light, color, effects, sharpening and versions; import, export and Immich. Masks,
retouching and the finer color tools stay on the larger screens, and what you did with them shows here too.

**A remote control as well.** On one Wi-Fi the iPhone shows the photo that is open on your iPad or Mac: step on, rate it, move its sliders.

## One library, several devices

With your own [Immich](https://immich.app) server, originals, edits, presets and albums are the same on all your devices. On one Wi-Fi, a second screen shows live
what you edit, goes along from photo to photo, and carries on where you stopped. *LightCraft Link*, a small menu bar app, connects the official LightCraft on a Mac.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/sync-dark.svg">
    <img src="docs/sync.svg" alt="iPad, iPhone and Mac each keep a library of their own. Originals and edits go through your Immich server; live preview goes straight from one to the other over Wi-Fi." width="720">
  </picture>
</p>

**Room on the iPad.** Free up space, and the originals stay on your server while a small copy to edit stays with you. Open such a photo, and its original comes back.
Icons on the photos say what is where, and deleting asks: here only, or in Immich too.

**Uploads that go on.** iPadOS sends whole libraries in the background, also when the app is closed. A ring in the sidebar fills as they go and counts what is left.

<p align="center">
  <img src="docs/sync.jpg" alt="The library during an upload: icons on the photos say where each original is, and a ring at the bottom of the sidebar counts 8 photos left" width="720">
</p>

No account with us, no server of ours. How it works, and what is stored where: [docs/sync.md](docs/sync.md).

## Install

There is no App Store version yet. [SideStore](https://sidestore.io) or AltStore signs the app with your own Apple Account; a free one is enough, and SideStore renews
the signature, which lasts 7 days, on the iPad.

1. Set up SideStore as its site describes.
2. Add this source. Updates then show up by themselves:

   ```text
   https://github.com/XRTce/lightcraft-ipados/releases/latest/download/source.json
   ```
3. Install *LightCraft*, and keep its extension when asked: that is LightCraft in the share sheet.

Or take the `.ipa` from the [latest release](../../releases/latest). *LightCraft Link* for the Mac is there too.

**Status: young.** It is tested in the iPad and iPhone simulators with every change and used on an iPad Air, but not on every iPad and camera. The iPhone interface is new in version 0.2 and was tried on an iPhone 17 Pro, 17 and 13 mini. Keep your originals somewhere else too.

## How it is built

SwiftUI and UIKit on top, LightCraft's Rust engine below, **unchanged**: decoding, develop settings, masks, rendering, history and export are LightCraft's own, so a photo
looks the same here as on the desktop. `engine/` is a submodule at one exact version, connected with [UniFFI](https://github.com/mozilla/uniffi-rs). More in
[ARCHITECTURE.md](ARCHITECTURE.md) and [DESIGN.md](DESIGN.md).

On a Mac with Xcode 26.3 or newer and [Homebrew](https://brew.sh):

```sh
git clone --recurse-submodules https://github.com/XRTce/lightcraft-ipados && cd lightcraft-ipados
scripts/mac.sh open      # opens Xcode, ready to run on your own iPad
scripts/mac.sh test      # all tests in the iPad simulator
scripts/mac.sh ipa       # the unsigned .ipa
```

The first build compiles the whole engine and takes a while.

## Maintenance

[@XRTce](https://github.com/XRTce) looks after this project and supports new LightCraft versions within weeks. The routine runs by itself: every day the newest
stable LightCraft is built and tested with the app, which moves to it when all is well; every pull request is tested the same way.

Help is welcome, most of all from people with an iPad or iPhone, a card reader or a camera: see [CONTRIBUTING.md](CONTRIBUTING.md). Security problems:
[SECURITY.md](SECURITY.md).

## Licence and thanks

MIT or Apache-2.0, at your choice, like LightCraft. This app stands on the work of the [ArtCraft team](https://getartcraft.com/) and LightCraft's contributors. The lynx is
LightCraft's icon, under the same licences ([attribution](App/Resources/ATTRIBUTION.md)); the photos in the pictures are LightCraft's generated demo scenes. The licences of all
parts are in the app under Settings.
