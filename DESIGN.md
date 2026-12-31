# Design

What the screens have in common, as the code has it. Sizes and colours of our own are in `App/Sources/Design/Design.swift`;
everything not named here is the system's.

## Principles

- The photo is the brightest and most colourful thing on screen. Around it everything is grey without a tint.
- System controls, menus, sheets and gestures first. A control of our own needs a reason in its comment: so far the slider,
  the tone curve, the colour wheels and what is drawn on the photo.
- What is touched most is nearest to the hand: tools at the right edge, their panel beside them, rare things in menus.
- Nothing pretends. What the engine cannot do is not there, and what failed says so in words.

## A window

| Part | Where |
|---|---|
| `ShellView` | Sidebar (places, albums, settings, what is running) and the photos, People or the map |
| `EditorView` | Photo, filmstrip, panel, tool rail. Always dark. Wider than 800 pt: panel (340 pt) and rail at the right. Narrower: below the photo, 46 % of the height |
| `CullView` | One photo, or several side by side, over the whole window |
| `PhotoWindow` | The editor alone, in a window of its own |

Each window has one `Router`: where it is, what is open over it, what the menu bar asks of it. Views change the router and
keep no navigation state of their own. What is chosen in the sidebar is a `SidebarChoice`: an album, folder or built-in source,
or a place (People, the map). In a narrow window the sidebar is a page before the photos, and the same key goes both ways. Grid and lists follow light and dark; anything that judges colour is always dark.

## An iPhone

- Three tabs: *Photos*, *Albums*, *Remote*. The tab bar goes away while a photo is open.
- The photo fills the screen. Below it, flags and stars; at the bottom edge, one row of tools. A tool opens one panel between the photo and the row, and the photo stays the larger part.
- On its side: the photo at the left, the panel and the tools at the right.
- Few tools, whole ones: a tool that needs a precise finger on the photo stays on the iPad. What it did there shows and is kept.

## Colours and sizes

| Name | Value | For |
|---|---|---|
| `Design.surround` | 9 % white | around a photo |
| `Design.panel` | 13 % white | panel, rail, filmstrip |
| `Design.raised` | 22 % white | the chosen tool, a field in a panel |
| `Design.onAccent` | white by day, black on dark | on something filled with the accent colour |
| `Design.quiet` | 64 % black by day, 72 % white on dark | text that matters less, instead of `.secondary`, which is too pale for small text |
| Accent (`AccentColor`) | amber, darker in light mode so that text in it keeps 4.5:1 | choice, links, the main button |
| `Design.margin` | 16 pt | from a panel's edge to its contents |
| `Design.row` | 44 pt | the least height of anything to tap |

Red is for rejecting and deleting only. Glass is for what floats over a grid or a photo in the library, never beside a photo
that is being edited, because it takes on colours.

Type is the system's text styles, never a fixed size: `headline` for a section, `body` and `callout` for rows, `footnote` for
explanations, monospaced digits where a number changes under the finger.

## Shared parts

- **`ValueSlider`**: drag anywhere on the row. It moves by how far the finger goes and does not jump to it; further above or
  below, it goes finer. Double-tap resets, a tap on the number types one, arrow keys and VoiceOver step.
- **`PanelSection`**: a title that folds, open or closed as it was left, with room for buttons at the right.
- **Toast** (`router.say`): what a key or a bulk action did, for a moment at the bottom, with Undo where the engine has it.
  VoiceOver reads it. Not for errors: those are an alert and stay until they are read.
- **Badge**: a small word on the photo, such as Before.

## Keyboard

Every shortcut is a line in `App/Keyboard/Shortcuts.swift`, with the desktop's command and key and what it is here. Menu bar,
second keys and the list in the settings come from it. A key works only where its command makes sense, and letters type while
a text field is in use. A view adds a `keyboardShortcut` only for Done and Cancel, and `CullView` for the keys that move in it.

## Motion

`.snappy` for what opens and closes, nothing for values that follow a finger, the system's own for navigation. No motion
carries meaning alone, and Reduce Motion is the system's to apply.

## Words

Sentences a photographer would say, not names of parts of the program. Buttons are verbs. An error says what happened and
what to do. An empty screen has the next step as a button. English is the key in `Localizable.xcstrings`
(`scripts/strings.sh` collects new texts after a build).
