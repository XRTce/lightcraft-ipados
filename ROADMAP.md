# Open points

## Only a real iPhone can tell (*device*)

The app works on an iPhone 17 Pro, 17 and 13 mini. These points still need a closer look there:

- Memory: a 45 MP raw, zoomed in, with sliders moving, on an iPhone with 6 or 8 GB
- Remote control of an iPad and of a Mac over real Wi-Fi: does the picture follow the finger?
- Import from the Photos app, a card reader and the share sheet
- Uploads to Immich while the app is closed

## Only a real iPad can tell (*device*)

- Unplug a camera during an import, take new pictures while it is connected
- Install a newer build over an older one: are photos and edits still there?
- Back up to a USB-C drive, delete the app, install it, restore
- Share 100 raws from Photos and from Files (needs a signing tool that gives the share window its storage)
- AI Defringe on photos with real fringes: too much, too little?
- Export 50 raws to an SSD and lock the iPad
- Exposure on a 45 MP raw: does the picture follow the finger?
- AI denoise on ten 45 MP raws in a row: time and heat (single photos work)
- Pencil: roll and squeeze
- HDR editing on an iPad with an HDR display
- AirPrint: size and colour
- Sync with Immich: presets, albums and HDR brackets between iPad and Mac, a day with a second device, uploads while the app is closed, away from home
- Live preview and *Continue on …* between iPad and Mac over Wi-Fi

## To build

- Accessibility: go from import to export with VoiceOver. Xcode's audit still reports the system's own bar buttons (they do not grow with the text size), and
  text over glass and photos that measures 4.5 to 1 or more
- Live Photos come in without their video
- Masks from a description, as on the desktop (needs a model of about 3.4 GB)

## Ideas

- A Mac version of this app through Mac Catalyst. LightCraft itself already has a full Mac app, which `mac/` connects.
- TestFlight or the App Store. Needs someone with a paid developer account, and the LightCraft team's word on name and icon.
