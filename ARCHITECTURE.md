# Architecture

```text
SwiftUI scenes, UIKit where it is faster (grid), CAMetalLayer (loupe), Pencil, ImageCaptureCore, PhotoKit
        │  App/Sources/<Feature>/
Engine.swift       queues: commands (serial), loupe, thumbnails; async API for the UI
        │  generated Swift (UniFFI)
bridge/            Core: execute(id, json), renders, grid rows; little behaviour of its own
        │  path dependency
engine/            LightCraft, unmodified, a submodule pinned to one commit
```

- `bridge/` is its own Cargo workspace. Its lock file is seeded from LightCraft's, so the app ships the versions LightCraft tested.
- `App/Sources/Phone/` is the interface on an iPhone, chosen once at the start (`Device.isPhone`). Library, panels, sync and everything below are those of the iPad;
  the editor and the remote control are its own.
- `App/project.yml` generates the Xcode project with XcodeGen; the project itself is not committed.
- `App/Sources/Sync/Core/` is shared with `mac/`, the menu bar app that connects LightCraft on the Mac ([docs/sync.md](docs/sync.md)).
- `App/Share/` is LightCraft in the share sheet of other apps. It has little memory and no engine: it puts the files into storage both can reach
  (`App/Shared/ShareInbox.swift`), and the app offers them for import.
- `App/Sources/AI/` gets the models that need a download, with one tap. `tools/defringe/` trained the one that comes with the app.
- The library is a folder in the app's Documents, visible in Files. The engine owns its format.

## Decisions

| Decision | Why |
|---|---|
| SwiftUI and UIKit, not the desktop's egui interface | Text, menus, Pencil, accessibility and multitasking as iPadOS does them. The price is a second interface |
| UniFFI, not a hand-written C interface | Safe and generated. MPL-2.0, used unmodified |
| iPadOS 26 at least | One design language, the system's menu bar and continued background tasks |
| One app for iPad and iPhone, with an interface of its own on the iPhone | One download, one library format, one sync. The iPad interface squeezed onto a phone would serve nobody: there a photo fills the screen and the tools are at the thumb. Masks, retouching, curves, color grading and AI Denoise stay with the larger screens; what they did shows on the phone and is kept |
| A remote control asks, and the controlled device acts | The phone needs neither the photo nor the edit: it gets a JPEG and the values of the sliders, and sends words like `rate` and `set` over the direct link. A word a device does not know is ignored |
| No Swift dependencies | Apple's frameworks cover the need, for sync too: SQLite, CryptoKit, Network, background `URLSession` |
| Immich's asset metadata carries the edits | One place for photos and edits, no server of our own. Immich is only spoken to through its public interface |
| On the Mac a helper beside the official app, not a second Mac app | LightCraft has a full Mac app and takes commands from other programs. Nothing in it is changed |
| Apple's Vision finds subjects, people and objects | Nothing in the app to download or license, and photos stay on the iPad. Tapping any object needs iPadOS 27, which loads the model once; iPadOS 26 finds only what stands out. No simulator runs that model |
| Our own model for AI Defringe, trained on generated pictures | LightCraft comes without one, and none was found that fits and may be shipped. 769 KB, no photo involved ([tools/defringe](tools/defringe/README.md)). Its tool uses `half`, `image` and `rayon`; the app gets none of them |
| Nothing that needs a paid developer account | Builds are unsigned and signed by each person with SideStore |
| Zoomed views and exports ask how much memory is left, and make do with it | iPadOS ends an app that takes too much, without a word, and a large photo with masks takes several GB. The app asks for each part it shows. With too little it zooms into a smaller copy of the original, shows the part less sharp, or exports in parts, each with only the retouching near it (`bridge/src/original.rs`, `view.rs`, `parts.rs`, `near.rs`) |
| HEIC through the engine's `heif` feature | Works from file paths. Look at HEVC patents again before any store release |

## How it keeps itself up to date

| Workflow | When | What |
|---|---|---|
| `update.yml` | daily | Moves `engine/` to the newest stable LightCraft on a branch, runs all of `ci.yml` on it, then moves `main` there. If a test fails, `main` stays and an issue is opened |
| `ci.yml` | pull request, `main`, update, release | Bridge: format, clippy, tests. App: unit and UI tests, on an iPad and an iPhone |
| `release.yml` | weekly, or by hand | Tests, builds the `.ipa`, publishes it with its SideStore source. Weekly only if the repository variable `AUTO_RELEASE` is `true` and the app changed |
| `accessibility.yml` | monthly | Xcode's accessibility audit. **It fails today** |

- An engine update does not wait for one test, `every_desktop_shortcut_has_an_answer`: a new shortcut on the desktop is a gap in the app, not a
  fault. It still runs, and an issue is opened when it fails. In pull requests it counts like every other test.
- `LibraryScaleTests` and `MetricsTests` measure speed, which means little on shared machines. Run them on your own Mac.
- GitHub stops scheduled workflows in a public repository after 60 days without a commit. If that happens, press *Enable* in the Actions tab.
