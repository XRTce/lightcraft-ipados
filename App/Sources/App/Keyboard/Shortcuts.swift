import SwiftUI

/// The menus of the menu bar that hold our own commands.
nonisolated enum MenuPlace: String, CaseIterable, Sendable { case app, file, edit, photo, rating, view, go, tools, help }

/// What a key or menu item does in a window (``Router/act(_:library:)``). Everything that is a plain engine command is a ``Call``.
nonisolated enum MenuAct: Hashable, Sendable {
    case undo, redo, copy, paste, selectAll, deselectAll, selectOnlyActive, chooseSettings
    case importPhotos, importFromPhotos, importFromFiles, export, exportAgain, print, slideshow, merge(MergeKind)
    case newAlbum, newFolder, newSmartAlbum, find, filter, toggleFilter, autoSync, target, rename, newLibraryWindow, source(PhotoSource)
    case grid, editPhoto, cull, compare, survey, step(Int), newWindow, sidebar, filmstrip, info, keywords
    case place(Router.Place), tool(EditTool), profiles, section(String), mask(MaskKind), whiteBalance, upright
    case softProof, focusPoint
    case before, sideBySide, split, clipping, maskTint, cropGuide, visualizeSpots, lockAspect, turnCrop
    case zoom(ZoomStep), thumbnails(Int), slider(Int), nudge(Double), brush(size: Double, feather: Double)
    case settings, help, shortcuts
}

nonisolated enum ZoomStep: Hashable, Sendable { case fit, full, toggle, closer, wider }

/// Where a command makes sense. Outside, its menu item is grey and its key free for another.
nonisolated enum MenuScope: Sendable {
    /// `photo`: one is shown large, in the editor or while going through photos. `browsing`: the window can show other photos.
    /// `elsewhere`: it shows something else than the grid.
    case always, browsing, elsewhere, photos, selection, several, editor, photo, grid, album, undo, redo, clipboard
    /// In the editor, but not in the tool that has the key for itself.
    case selectionOutside(EditTool), gridSelection, inTool(EditTool), brushing
}

/// One keyboard shortcut of the desktop app (docs/library-shortcuts.md, crates/ui-egui/src/menus) and what it is here.
/// A bridge test checks that none is missing; `ShortcutTests` that every key does something.
nonisolated struct Shortcut: Sendable {
    enum Work: Sendable, Equatable { case call(Call), act(MenuAct) }
    enum Answer: Sendable {
        case item(MenuPlace, LocalizedStringResource, MenuScope, Work)
        /// A second key for something that is in a menu.
        case key(MenuScope, Work)
        /// iPadOS, or the view that has the focus, does it.
        case system(String)
        /// Why there is no such key on iPad.
        case none(String)
    }
    /// The desktop's command.
    let id: String
    var isArrow: Bool { ["Left", "Right"].contains(keys) }

    /// The desktop's keys; empty for an item without any.
    let keys: String
    let answer: Answer

    init(_ id: String, _ keys: String, _ answer: Answer) { (self.id, self.keys, self.answer) = (id, keys, answer) }
    static func item(_ id: String, _ keys: String, _ place: MenuPlace, _ title: LocalizedStringResource, _ scope: MenuScope, _ act: MenuAct) -> Self {
        Self(id, keys, .item(place, title, scope, .act(act)))
    }
    static func item(_ id: String, _ keys: String, _ place: MenuPlace, _ title: LocalizedStringResource, _ scope: MenuScope, call: Call) -> Self {
        Self(id, keys, .item(place, title, scope, .call(call)))
    }

    var title: LocalizedStringResource? { if case .item(_, let title, _, _) = answer { title } else { nil } }
    var scope: MenuScope? {
        switch answer {
        case .item(_, _, let scope, _), .key(let scope, _): scope
        case .system, .none: nil
        }
    }
    var work: Work? {
        switch answer {
        case .item(_, _, _, let work), .key(_, let work): work
        case .system, .none: nil
        }
    }
}

nonisolated extension Shortcut {
    static let all: [Shortcut] = app + file + edit + photo + rating + view + go + tools + help + secondKeys + elsewhere

    static let find = "view.focusSearch"

    static func items(in place: MenuPlace) -> [Shortcut] {
        all.filter { if case .item(place, _, _, _) = $0.answer { true } else { false } }
    }

    /// Items with a line above them.
    static let startsGroup: Set<String> = [
        "file.addPhotos", "dialog.export", "source.all", "view.people", "dialog.print", "photo.saveMetadataToFile", "library.selectAll", "view.focusSearch", "photo.copyMetadata",
        "version.create", "photo.rotateLeft", "stack.group", "album.moveEarlier", "dialog.mergeHdr", "photo.delete", "photo.decreaseRating",
        "view.slideshow", "view.filterBar", "panel.info", "view.showOriginal",
        "tool.brush", "section.light", "view.maskOverlay",
    ]

    /// Menus within a menu, by the commands in them.
    static let submenus: [(title: LocalizedStringResource, symbol: String, ids: Set<String>)] = [
        ("Flag", "flag", ["photo.pick", "photo.reject", "photo.unflag", "photo.cycleFlag", "photo.increaseFlag", "photo.decreaseFlag"]),
        ("Rating", "star", Set((0...5).map { "photo.rate\($0)" } + ["photo.decreaseRating", "photo.increaseRating"])),
        ("Color Label", "circle.hexagongrid", ["photo.labelRed", "photo.labelYellow", "photo.labelGreen", "photo.labelBlue", "photo.labelPurple", "photo.labelNone"]),
        ("Keywords", "tag", ["panel.keywords", "keyword.toggleShortcut", "keyword.nextSet", "keyword.previousSet"]),
        ("Stack", "square.stack.3d.up", ["stack.group", "stack.ungroup", "stack.toggle", "stack.setTop"]),
        ("Merge", "square.3.layers.3d.down.forward", ["dialog.mergeHdr", "dialog.mergePanorama", "dialog.mergeHdrPanorama"]),
        ("Thumbnail Size", "photo.on.rectangle", ["view.thumbSizeUp", "view.thumbSizeDown"]),
        ("Zoom", "plus.magnifyingglass", ["view.zoomFit", "view.zoom100", "view.zoomToggle", "view.zoomIn", "view.zoomOut"]),
        ("Before and After", "square.split.2x1", ["view.showOriginal", "view.beforeAfter", "view.beforeAfterSplit"]),
        ("Panel Sections", "slider.horizontal.3", ["section.light", "section.color", "section.effects", "section.detail", "section.optics", "section.lensBlur"]),
        ("Sliders", "slider.horizontal.below.rectangle", [
            "develop.focusNextControl", "develop.focusPreviousControl", "develop.nudgeFocused", "develop.decreaseFocused", "develop.increaseFocusedLarge",
            "develop.decreaseFocusedLarge",
        ]),
        ("Brush", "paintbrush.pointed", ["brush.smaller", "brush.larger", "brush.featherLess", "brush.featherMore"]),
    ]

    static let app: [Shortcut] = [.item("app.settings", "", .app, "Settings…", .always, .settings)]

    static let file: [Shortcut] = [
        .item("dialog.newAlbum", "Cmd+N", .file, "New Album…", .browsing, .newAlbum),
        .item("dialog.newFolder", "Cmd+Shift+N", .file, "New Album Folder…", .browsing, .newFolder),
        .item("dialog.newSmartAlbum", "Cmd+Alt+N", .file, "New Smart Album from Filter…", .browsing, .newSmartAlbum),
        .item("view.secondWindow", "Cmd+F11", .file, "Open Photo in New Window", .selection, .newWindow),
        .item("window.new", "", .file, "New Window", .always, .newLibraryWindow),
        .item("file.addPhotos", "Cmd+Shift+I", .file, "Import Photos…", .browsing, .importPhotos),
        .item("import.photos", "", .file, "Import from the Photos App…", .browsing, .importFromPhotos),
        .item("import.files", "", .file, "Import from Files…", .browsing, .importFromFiles),
        // (the system's key for it; on the desktop it opens another app)
        .item("dialog.export", "Cmd+Shift+E", .file, "Export…", .selection, .export),
        .item("app.exportPrevious", "Cmd+Alt+Shift+E", .file, "Export with Last Settings", .selection, .exportAgain),
        .item("dialog.print", "Cmd+P", .file, "Print…", .selection, .print),
        .item("photo.saveMetadataToFile", "Cmd+S", .file, "Save Metadata Beside the Files", .selection, call: Call("photo.saveMetadataToFile")),
    ]

    static let edit: [Shortcut] = [
        .item("edit.undo", "Cmd+Z", .edit, "Undo", .undo, .undo),
        .item("edit.redo", "Cmd+Shift+Z", .edit, "Redo", .redo, .redo),
        .item("develop.copy", "Cmd+C", .edit, "Copy Settings", .selection, .copy),
        .item("dialog.copySettings", "Cmd+Shift+C", .edit, "Copy Chosen Settings…", .gridSelection, .chooseSettings),
        .item("develop.paste", "Cmd+V", .edit, "Paste Settings", .clipboard, .paste),
        .item("develop.pastePrevious", "Cmd+Alt+V", .edit, "Paste Settings from Previous Photo", .selection, call: Call("develop.pastePrevious")),
        .item("library.selectAll", "Cmd+A", .edit, "Select All", .grid, .selectAll),
        .item("library.selectNone", "Cmd+Shift+A", .edit, "Deselect All", .grid, .deselectAll),
        .item("library.selectOnlyActive", "Cmd+Shift+D", .edit, "Select Only This Photo", .gridSelection, .selectOnlyActive),
        .item("view.focusSearch", "Cmd+F", .edit, "Find Photos", .grid, .find),
        .item("photo.copyMetadata", "Cmd+Alt+Shift+C", .edit, "Copy Metadata", .selection, call: Call("photo.copyMetadata")),
        .item("photo.pasteMetadata", "Cmd+Alt+Shift+V", .edit, "Paste Metadata", .selection, call: Call("photo.pasteMetadata")),
    ]

    static let photo: [Shortcut] = [
        .item("develop.auto", "Shift+A", .photo, "Auto Adjust", .selection, call: Call("develop.auto")),
        .item("develop.autoFix", "Alt+Shift+A", .photo, "Auto Fix", .selection, call: Call("develop.autoFix")),
        .item("develop.treatment", "V", .photo, "Black and White or Color", .selection, call: Call("develop.treatment")),
        .item("develop.reset", "Cmd+Shift+R", .photo, "Reset Settings", .selection, call: Call("develop.reset")),
        .item("crop.reset", "Cmd+Alt+R", .photo, "Reset Crop", .selection, call: Call("crop.reset")),
        .item("version.create", "Cmd+Shift+S", .photo, "Create Version", .selection, call: Call("version.create")),
        .item("develop.autoSync", "Cmd+Alt+Shift+A", .photo, "Edit All Selected Photos Together", .several, .autoSync),
        .item("photo.rotateLeft", "Cmd+[", .photo, "Rotate Left", .selection, call: Call("photo.rotateLeft")),
        .item("photo.rotateRight", "Cmd+]", .photo, "Rotate Right", .selection, call: Call("photo.rotateRight")),
        .item("photo.virtualCopy", "Cmd+'", .photo, "Create Virtual Copy", .selection, call: Call("photo.virtualCopy")),
        .item("stack.group", "Cmd+G", .photo, "Group into Stack", .several, call: Call("stack.group")),
        .item("stack.ungroup", "Cmd+Shift+G", .photo, "Ungroup Stack", .gridSelection, call: Call("stack.ungroup")),
        .item("stack.toggle", "S", .photo, "Expand or Collapse Stack", .gridSelection, call: Call("stack.toggle")),
        .item("stack.setTop", "Shift+S", .photo, "Move to Top of Stack", .gridSelection, call: Call("stack.setTop")),
        .item("album.moveEarlier", "Cmd+Shift+Left", .photo, "Move Earlier in Album", .album, call: Call("album.moveEarlier")),
        .item("album.moveLater", "Cmd+Shift+Right", .photo, "Move Later in Album", .album, call: Call("album.moveLater")),
        .item("dialog.mergeHdr", "Ctrl+H", .photo, "Merge to HDR…", .several, .merge(.hdr)),
        .item("dialog.mergePanorama", "Ctrl+M", .photo, "Merge to Panorama…", .several, .merge(.panorama)),
        .item("dialog.mergeHdrPanorama", "", .photo, "Merge to HDR Panorama…", .several, .merge(.hdrPanorama)),
        .item("dialog.rename", "F2", .photo, "Rename Files…", .gridSelection, .rename),
        .item("album.toggleTarget", "B", .photo, "Add to Target Album", .gridSelection, .target),
        .item("photo.delete", "Delete", .photo, "Delete", .selectionOutside(.remove), call: Call("photo.delete")),
    ]

    static let rating: [Shortcut] = [
        .item("photo.pick", "P", .rating, "Pick", .selection, call: .flag("pick")),
        .item("photo.reject", "X", .rating, "Reject", .selectionOutside(.crop), call: .flag("reject")),
        .item("photo.unflag", "U", .rating, "No Flag", .selection, call: .flag("none")),
        .item("photo.cycleFlag", "`", .rating, "Next Flag", .selection, call: Call("photo.cycleFlag")),
        .item("photo.increaseFlag", "Cmd+Up", .rating, "Raise Flag", .selection, call: Call("photo.increaseFlag")),
        .item("photo.decreaseFlag", "Cmd+Down", .rating, "Lower Flag", .selection, call: Call("photo.decreaseFlag")),
        .item("photo.rate0", "0", .rating, "No Rating", .selection, call: .rate(0)),
        .item("photo.rate1", "1", .rating, "★", .selection, call: .rate(1)),
        .item("photo.rate2", "2", .rating, "★★", .selection, call: .rate(2)),
        .item("photo.rate3", "3", .rating, "★★★", .selection, call: .rate(3)),
        .item("photo.rate4", "4", .rating, "★★★★", .selection, call: .rate(4)),
        .item("photo.rate5", "5", .rating, "★★★★★", .selection, call: .rate(5)),
        .item("photo.decreaseRating", "[", .rating, "One Star Less", .gridSelection, call: Call("photo.decreaseRating")),
        .item("photo.increaseRating", "]", .rating, "One Star More", .gridSelection, call: Call("photo.increaseRating")),
        .item("photo.labelRed", "6", .rating, "Red Label", .selection, call: .label("red")),
        .item("photo.labelYellow", "7", .rating, "Yellow Label", .selection, call: .label("yellow")),
        .item("photo.labelGreen", "8", .rating, "Green Label", .selection, call: .label("green")),
        .item("photo.labelBlue", "9", .rating, "Blue Label", .selection, call: .label("blue")),
        .item("photo.labelPurple", "", .rating, "Purple Label", .selection, call: .label("purple")),
        .item("photo.labelNone", "", .rating, "No Label", .selection, call: .label("none")),
        .item("panel.keywords", "K", .rating, "Keywords", .selection, .keywords),
        .item("keyword.toggleShortcut", "Shift+K", .rating, "Add or Remove the Quick Keywords", .selection, call: Call("keyword.toggleShortcut")),
        .item("keyword.nextSet", "Alt+0", .rating, "Next Keyword Set", .always, call: Call("keyword.nextSet")),
        .item("keyword.previousSet", "Alt+Shift+0", .rating, "Previous Keyword Set", .always, call: Call("keyword.previousSet")),
    ]

    static let view: [Shortcut] = [
        .item("view.gridToggle", "G", .view, "Photo Grid", .elsewhere, .grid),
        .item("view.detail", "D", .view, "Edit Photo", .selection, .editPhoto),
        .item("view.fullScreenPreview", "F", .view, "Go Through Photos", .photos, .cull),
        .item("view.compare", "Shift+C", .view, "Compare", .photos, .compare),
        .item("view.survey", "N", .view, "Compare All Selected", .several, .survey),
        .item("view.slideshow", "Cmd+Alt+Enter", .view, "Slideshow", .photos, .slideshow),
        .item("view.filterBar", "Shift+F", .view, "Filter…", .grid, .filter),
        .item("library.toggleFilters", "Cmd+L", .view, "Filter On or Off", .browsing, .toggleFilter),
        .item("panel.info", "I", .view, "Info", .always, .info),
        .item("view.leftPanel", "Cmd+Shift+L", .view, "Sidebar", .browsing, .sidebar),
        .item("view.softProof", "S", .view, "Soft Proof", .editor, .softProof),
        .item("view.focusPoint", "Alt+F", .view, "Focus Point", .editor, .focusPoint),
        .item("view.filmstrip", "/", .view, "Filmstrip", .editor, .filmstrip),
        .item("view.showOriginal", "\\", .view, "Show Before", .editor, .before),
        .item("view.beforeAfter", "Y", .view, "Before and After Side by Side", .editor, .sideBySide),
        .item("view.beforeAfterSplit", "Shift+Y", .view, "Before and After Split", .editor, .split),
        .item("view.clipping", "J", .view, "Show Clipping", .editor, .clipping),
        .item("view.zoomFit", "Cmd+0", .view, "Zoom to Fit", .editor, .zoom(.fit)),
        .item("view.zoom100", "Cmd+Alt+0", .view, "Actual Size", .editor, .zoom(.full)),
        .item("view.zoomToggle", "Z", .view, "Zoom In or Out", .editor, .zoom(.toggle)),
        .item("view.zoomIn", "Cmd+=", .view, "Zoom In", .editor, .zoom(.closer)),
        .item("view.zoomOut", "Cmd+-", .view, "Zoom Out", .editor, .zoom(.wider)),
        .item("view.thumbSizeUp", "=", .view, "Larger Thumbnails", .grid, .thumbnails(1)),
        .item("view.thumbSizeDown", "-", .view, "Smaller Thumbnails", .grid, .thumbnails(-1)),
    ]

    /// The albums follow these.
    static let go: [Shortcut] = [
        .item("library.previous", "Left", .go, "Previous Photo", .photo, .step(-1)),
        .item("library.next", "Right", .go, "Next Photo", .photo, .step(1)),
        .item("source.all", "", .go, "All Photos", .browsing, .source(.all)),
        .item("source.recentlyAdded", "", .go, "Recently Added", .browsing, .source(.recentlyAdded)),
        .item("source.picks", "", .go, "Picks", .browsing, .source(.picks)),
        .item("source.missing", "", .go, "Originals Not Found", .browsing, .source(.missing)),
        .item("source.recentlyDeleted", "", .go, "Recently Deleted", .browsing, .source(.recentlyDeleted)),
        .item("view.people", "", .go, "People", .browsing, .place(.people)),
        .item("view.map", "Cmd+Alt+3", .go, "Map", .browsing, .place(.map)),
        .item("view.brackets", "", .go, "HDR Brackets", .browsing, .place(.brackets)),
    ]

    static let tools: [Shortcut] = [
        .item("panel.edit", "E", .tools, "Edit", .selection, .tool(.adjust)),
        .item("panel.presets", "Shift+P", .tools, "Presets", .selection, .tool(.presets)),
        .item("panel.profiles", "Alt+Shift+P", .tools, "Profiles", .editor, .profiles),
        .item("panel.crop", "C", .tools, "Crop", .selection, .tool(.crop)),
        .item("panel.remove", "H", .tools, "Remove", .selection, .tool(.remove)),
        .item("panel.masking", "M", .tools, "Masks", .selection, .tool(.mask)),
        .item("panel.versions", "Shift+V", .tools, "Versions", .selection, .tool(.history)),
        .item("tool.brush", "B", .tools, "New Brush Mask", .editor, .mask(.brush)),
        .item("tool.linear", "L", .tools, "New Linear Gradient", .editor, .mask(.linear)),
        .item("tool.radial", "R", .tools, "New Radial Gradient", .editor, .mask(.radial)),
        .item("tool.wbPicker", "W", .tools, "Pick White Balance", .editor, .whiteBalance),
        .item("tool.guidedUpright", "Shift+G", .tools, "Draw Perspective Lines", .editor, .upright),
        .item("section.light", "Cmd+1", .tools, "Light", .editor, .section("light")),
        .item("section.color", "Cmd+2", .tools, "Color", .editor, .section("color")),
        .item("section.effects", "Cmd+3", .tools, "Effects", .editor, .section("effects")),
        .item("section.detail", "Cmd+4", .tools, "Detail", .editor, .section("detail")),
        .item("section.optics", "Cmd+5", .tools, "Optics", .editor, .section("optics")),
        .item("section.lensBlur", "Cmd+6", .tools, "Lens Blur", .editor, .section("lensBlur")),
        .item("develop.focusNextControl", ".", .tools, "Next Slider", .editor, .slider(1)),
        .item("develop.focusPreviousControl", ",", .tools, "Previous Slider", .editor, .slider(-1)),
        .item("develop.nudgeFocused", "=", .tools, "Increase Slider", .editor, .nudge(1)),
        .item("develop.decreaseFocused", "-", .tools, "Decrease Slider", .editor, .nudge(-1)),
        .item("develop.increaseFocusedLarge", "Shift+=", .tools, "Increase Slider by Five Steps", .editor, .nudge(5)),
        .item("develop.decreaseFocusedLarge", "Shift+-", .tools, "Decrease Slider by Five Steps", .editor, .nudge(-5)),
        .item("view.maskOverlay", "O", .tools, "Mask Overlay", .inTool(.mask), .maskTint),
        .item("view.cropOverlay", "Shift+O", .tools, "Next Crop Guide", .inTool(.crop), .cropGuide),
        .item("crop.lockAspect", "A", .tools, "Lock Aspect", .inTool(.crop), .lockAspect),
        .item("crop.rotateAspect", "X", .tools, "Turn Crop", .inTool(.crop), .turnCrop),
        .item("view.visualizeSpots", "A", .tools, "Show Spots", .inTool(.remove), .visualizeSpots),
        .item("brush.smaller", "[", .tools, "Smaller Brush", .brushing, .brush(size: 1 / 1.15, feather: 0)),
        .item("brush.larger", "]", .tools, "Larger Brush", .brushing, .brush(size: 1.15, feather: 0)),
        .item("brush.featherLess", "Shift+[", .tools, "Harder Brush", .brushing, .brush(size: 1, feather: -5)),
        .item("brush.featherMore", "Shift+]", .tools, "Softer Brush", .brushing, .brush(size: 1, feather: 5)),
    ]

    static let help: [Shortcut] = [
        .item("app.help", "F1", .help, "LightCraft Help", .always, .help),
        .item("app.shortcuts", "Cmd+/", .help, "Keyboard Shortcuts", .always, .shortcuts),
    ]

    /// The desktop's fixed keys and aliases, and the iPad's own.
    static let secondKeys: [Shortcut] = [
        Shortcut("dialog.export", "Shift+E", .key(.selection, .act(.export))),
        Shortcut("app.exportPrevious", "Cmd+E", .key(.selection, .act(.exportAgain))),
        Shortcut("library.selectNone", "Cmd+D", .key(.grid, .act(.deselectAll))),
        Shortcut("view.zoomToggle", "Space", .key(.editor, .act(.zoom(.toggle)))),
        Shortcut("view.showOriginal", "\\", .key(.grid, .act(.filter))),
        Shortcut("view.infoOverlay", "Cmd+I", .key(.always, .act(.info))),
        Shortcut("panel.addKeywords", "Cmd+K", .key(.selection, .act(.keywords))),
        Shortcut("panel.editKeywords", "Cmd+Shift+K", .key(.selection, .act(.keywords))),
        Shortcut("view.back", "Escape", .key(.editor, .act(.grid))),
        Shortcut("library.open", "Enter", .key(.gridSelection, .act(.editPhoto))),
        Shortcut("version.create", "Shift+M", .key(.selection, .call(Call("version.create")))),
        Shortcut("view.thumbSizeUp", "Plus", .key(.grid, .act(.thumbnails(1)))),
        // (where = needs Shift, as on a German keyboard)
        Shortcut("develop.nudgeFocused", "Plus", .key(.editor, .act(.nudge(1)))),
        Shortcut("photo.flag", "Shift+X", .key(.selection, .call(.flag("reject", advance: true)))),
        Shortcut("photo.flag", "Shift+Z", .key(.selection, .call(.flag("pick", advance: true)))),
        Shortcut("photo.flag", "Shift+U", .key(.selection, .call(.flag("none", advance: true)))),
    ]
        + (0...5).map { Shortcut("photo.rate", "Shift+\($0)", .key(.selection, .call(.rate($0, advance: true)))) }
        + ["red", "yellow", "green", "blue"].enumerated().map {
            Shortcut("photo.label", "Shift+\($0 + 6)", .key(.selection, .call(.label($1, advance: true))))
        }
        + (1...9).map { Shortcut("keyword.toggleFromSet", "Alt+\($0)", .key(.selection, .call(Call("keyword.toggleFromSet", ["index": JSON($0)])))) }

    static let elsewhere: [Shortcut] = [
        Shortcut("app.settings", "Cmd+,", .system("iPadOS opens its own Settings app. The app's are in its menu and in the sidebar.")),
        Shortcut("library.up", "Up", .system("The grid moves its focus.")),
        Shortcut("library.down", "Down", .system("The grid moves its focus.")),
        Shortcut("grid.first", "Home", .system("The grid scrolls.")),
        Shortcut("grid.last", "End", .system("The grid scrolls.")),
        Shortcut("tool.done", "Enter", .system("The Done button of the crop tool and of every sheet.")),
        Shortcut("app.quit", "Cmd+Q", .system("iPadOS quits apps.")),
        Shortcut("folder.expandAll", "Cmd+Right", .system("The sidebar opens the focused row with the right arrow, one level at a time.")),
        Shortcut("folder.collapseAll", "Cmd+Left", .system("The sidebar closes the focused row with the left arrow.")),
        Shortcut("library.import", "Cmd+Shift+I", .system("The same key as Import Photos.")),
        Shortcut("develop.wbPick", "W", .system("The same key as Pick White Balance.")),
        Shortcut("view.allPanels", "Shift+Tab", .system("Full Keyboard Access moves the focus back with it.")),
        Shortcut("view.filmstrip", "F6", .none("Few iPad keyboards have function keys; / does the same.")),
        Shortcut("view.leftPanel", "F7", .none("Few iPad keyboards have function keys; ⇧⌘L does the same.")),
        Shortcut("view.rightPanel", "F8", .none("Few iPad keyboards have function keys; I shows and hides Info beside the grid.")),
        Shortcut("grid.extend", "Shift+Left", .none("Select chooses several photos with Return.")),
        Shortcut("grid.extend", "Shift+Right", .none("Select chooses several photos with Return.")),
        Shortcut("view.beforeAfterTopBottom", "Alt+Y", .none("Side by side puts one above the other by itself where the window is tall.")),
        Shortcut("view.beforeAfterSplitTopBottom", "Alt+Shift+Y", .none("The split is always left and right.")),
        Shortcut("view.reference", "Shift+R", .none("Two windows show two photos beside each other.")),
        Shortcut("view.histogram", "Cmd+Shift+H", .none("The histogram is always above the sliders.")),
        Shortcut("view.maskOverlayAll", "Cmd+Shift+O", .none("Only the mask in use is tinted.")),
        Shortcut("view.toolOverlay", "Shift+H", .none("Handles hide by themselves while a finger or Pencil works.")),
        Shortcut("view.lightsOut", "Shift+L", .none("Go Through Photos shows a photo alone on dark.")),
        Shortcut("view.viewOptions", "Cmd+J", .none("The grid's options are in the sort menu.")),
        Shortcut("view.layoutImage", "Cmd+Alt+O", .none("The app has no layout image.")),
        Shortcut("tool.enablePainting", "Cmd+Alt+K", .none("Keywords go to all selected photos at once in Info.")),
        Shortcut("dialog.keywordShortcut", "Cmd+Alt+Shift+K", .none("Favorite in the keyword list makes a quick keyword.")),
        Shortcut("dialog.createPreset", "Cmd+Shift+P", .none("New Preset is in the Presets panel.")),
        Shortcut("dialog.pasteSettings", "Cmd+Shift+V", .none("Copy Chosen Settings asks which ones to take.")),
        Shortcut("merge.hdrLast", "Ctrl+Shift+H", .none("The merge sheet opens with the last settings.")),
        Shortcut("view.enterFullScreen", "Ctrl+Cmd+F", .system("Globe F is the system's key for it.")),
        Shortcut("merge.panoramaLast", "Ctrl+Shift+M", .none("The merge sheet opens with the last settings.")),
        Shortcut("photo.editInPhotoCraft", "Cmd+Shift+E", .none("PhotoCraft does not run on iPad; Share opens a photo in other apps.")),
        Shortcut("photo.editInExternal", "Cmd+Alt+E", .none("Share opens a photo in other apps.")),
        Shortcut("app.openLibrary", "Cmd+O", .none("The app has one library.")),
        Shortcut("app.showInFinder", "Cmd+R", .none("There is no Finder; the originals are in the Files app.")),
    ]
}
