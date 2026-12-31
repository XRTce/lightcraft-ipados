import LightCraftBridge
import SwiftUI
import UIKit

extension Router {
    // MARK: When

    /// Whether `item` makes sense now. A key without sense is free for another command.
    func allows(_ item: Shortcut, _ library: LibraryModel) -> Bool {
        guard let scope = item.scope, let work = item.work, library.engine != nil else { return false }
        if case .act(let act) = work, act == .copy || act == .paste || act == .undo || act == .selectAll, Typing.shared.isActive { return true }
        // Letters type while a text field is in use.
        if Typing.shared.isActive, Keys(item.keys)?.types == true { return false }
        guard !isCovered else { return false }
        // Escape cancels a crop or a picker first.
        if item.keys == "Escape", let editor, editor.isCropping || editor.adjust.aim != nil { return false }
        if culling != nil { return allowsWhileCulling(item) && holds(scope, library) }
        return holds(scope, library)
    }

    /// Going through photos has keys of its own for moving and comparing.
    private func allowsWhileCulling(_ item: Shortcut) -> Bool {
        switch item.work {
        case .call: true
        case .act(let act): [.undo, .redo, .copy, .paste, .target, .grid, .step(1), .step(-1), .newLibraryWindow].contains(act)
        case nil: false
        }
    }

    private func holds(_ scope: MenuScope, _ library: LibraryModel) -> Bool {
        let selection = library.state.selection
        let isGrid = editor == nil && place == .photos && !isPhotoWindow
        // (on the other pages nobody sees what is chosen in the grid)
        let hasPhotos = editor != nil || place == .photos
        switch scope {
        case .always: return true
        case .browsing: return !isPhotoWindow
        case .elsewhere: return !isGrid || culling != nil
        case .photos: return !library.photos.isEmpty
        case .selection: return hasPhotos && !selection.ids.isEmpty
        case .several: return hasPhotos && selection.ids.count > 1
        case .editor: return editor != nil
        case .photo: return editor != nil || cull != nil
        case .grid: return isGrid
        case .gridSelection: return isGrid && !selection.ids.isEmpty
        case .album: return isGrid && library.ordinaryAlbum != nil && !selection.ids.isEmpty
        case .undo: return library.history.undo != nil
        case .redo: return library.history.redo != nil
        case .clipboard: return library.state.clipboard && !selection.ids.isEmpty
        case .selectionOutside(let tool): return hasPhotos && !selection.ids.isEmpty && editor?.tool != tool
        case .inTool(let tool): return editor?.tool == tool
        case .brushing: return editor.map { $0.tool == .remove || ($0.tool == .mask && $0.masks.hand == .brush) } ?? false
        }
    }

    // MARK: What

    func run(_ item: Shortcut, _ library: LibraryModel) {
        guard allows(item, library), let work = item.work else { return }
        // A sheet or popover of a view in this window: its keys are its own.
        if Keys(item.keys)?.types == true, culling == nil, window?.rootViewController?.presentedViewController != nil { return }
        switch work {
        case .act(let act): self.act(act, library)
        case .call(let call): run(call, named: item.title, library)
        }
    }

    private func run(_ call: Call, named title: LocalizedStringResource?, _ library: LibraryModel) {
        var call = call
        let marks = ["photo.flag", "photo.rate", "photo.label"].contains(call.id)
        if let cull {
            if cull.mode != .single { call.parameters["ids"] = JSON([cull.current]) }
            // (as the buttons and swipes there do)
            if marks, cull.mode == .single, UserDefaults.standard.object(forKey: "cull.advance") as? Bool ?? true { call.parameters["advance"] = true }
        }
        // (a closed stack is one photo in the grid, and goes as one)
        if call.id == "photo.delete", cull == nil, self.editor == nil { call.parameters["stacks"] = true }
        // (the editor leads and the engine's selection follows it, not the other way round)
        let editor = cull == nil ? editor : nil
        let steps = editor != nil && call.parameters["advance"]?.bool == true
        if steps { call.parameters["advance"] = false }
        let count = cull == nil ? library.state.selection.ids.count : 1
        let undo = library.history.undo
        Task {
            guard let after = await library.beforeDeleting(call), let answer = await library.ask(call, as: JSON.self) else { return }
            await after()
            if let text = leftOut(by: call, answer) { library.failure = text; return }
            if steps { editor?.step(1) }
            if call.parameters["stacks"]?.bool == true, count > 1 { library.run(.selectNone) }
            guard let text = Self.told(call, title, answer) else { return }
            let changed = library.history.undo != undo && !marks
            say(count > 1 && marks ? String(localized: "\(text), \(count) photos") : text, canUndo: changed || call.id == "photo.delete")
        }
    }

    /// What a command did, in a few words.
    static func told(_ call: Call, _ title: LocalizedStringResource?, _ answer: JSON) -> String? {
        switch call.id {
        case "photo.rate":
            let stars = Int(call.parameters["rating"]?.double ?? 0)
            return stars == 0 ? String(localized: "No Rating") : String(repeating: "★", count: stars)
        case "photo.flag": return FilterText.flag(call.parameters["flag"]?.string ?? "none")
        case "photo.delete": return answer["changed"].double.map { LibraryModel.deleted(Int($0)) }
        case "photo.label": return PhotoActions.title(ofLabel: call.parameters["label"]?.string ?? "none")
        case "keyword.toggleFromSet", "keyword.toggleShortcut":
            let words = answer["keywords"].array.compactMap(\.string)
            return (words.isEmpty ? answer["keyword"].string.map { [$0] } ?? [] : words).joined(separator: ", ").nonEmpty
        case "keyword.nextSet", "keyword.previousSet": return answer["current"].string ?? answer["set"].string
        default: return title.map { String(localized: $0) }
        }
    }

    func act(_ act: MenuAct, _ library: LibraryModel) {
        let selection = library.state.selection
        let photo = cull?.current ?? editor?.photo ?? selection.active ?? library.photos.first?.id
        let chosen = editor?.photo.map { [$0] } ?? library.photos.map(\.id).filter(Set(selection.ids).contains)
        switch act {
        case .undo:
            if Typing.shared.isActive, let undo = window?.firstTextField?.undoManager, undo.canUndo { undo.undo() } else if !Typing.shared.isActive { step(library, back: true) }
        case .redo: step(library, back: false)
        case .copy: if !Typing.shared.take(#selector(UIResponderStandardEditActions.copy(_:))) { run(.copySettings(), named: "Settings Copied", library) }
        case .paste: if !Typing.shared.take(#selector(UIResponderStandardEditActions.paste(_:))) { run(.pasteSettings(nil), named: "Settings Pasted", library) }
        case .selectAll:
            if !Typing.shared.take(#selector(UIResponderStandardEditActions.selectAll(_:))) { request = .selecting(true); library.run(.selectAll) }
        case .deselectAll: request = .selecting(false)
        case .selectOnlyActive: if let active = selection.active { library.run(.select([active])) }
        case .chooseSettings: request = .chooseSettings

        case .importPhotos: showGrid(); request = .importPhotos
        case .importFromPhotos: showGrid(); request = .importFromPhotos
        case .importFromFiles: showGrid(); request = .importFromFiles
        case .export: if !chosen.isEmpty { output = .export(chosen) }
        case .exportAgain: exportAgain(chosen)
        case .print: if !chosen.isEmpty { output = .print(chosen) }
        case .slideshow: slideshow = Slideshow(photos: chosen.count > 1 ? chosen : library.photos.map(\.id))
        case .merge(let kind):
            if chosen.count >= kind.least { output = .merge(kind, chosen) } else { say(String(localized: "Choose at least \(kind.least) photos")) }

        case .newAlbum: showSidebar(); request = .newAlbum
        case .newFolder: showSidebar(); request = .newFolder
        case .newSmartAlbum: showSidebar(); request = .newSmartAlbum
        case .sidebar:
            if isCompact { turn(to: showsSidebarAlone ? .detail : .sidebar) } else { withAnimation { sidebar = showsSidebar ? .detailOnly : .all } }
        case .find: request = .find
        case .filter: request = .filter
        case .toggleFilter: library.toggleFilter()
        case .autoSync:
            library.setAutoSync(!library.isAutoSyncing)
            say(library.isAutoSyncing ? String(localized: "Edits now change all selected photos") : String(localized: "Edits change one photo again"))
        case .target: library.toggleTarget(cull.map { [$0.current] })
        case .rename: request = .rename
        case .grid: 
            if culling != nil { culling = nil } else if isPhotoWindow { closeWindow() } else { showGrid() }
        case .place(let wanted): if !isPhotoWindow { show(wanted) }
        case .editPhoto: if editor == nil, let photo { edit(photo) }
        case .source(let source): showGrid(); library.run(.show(source))
        case .newLibraryWindow: UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest())
        case .newWindow: if let photo { openPhoto(photo) }
        case .cull: if let photo { culling = CullStart(photos: [library.photos.contains { $0.id == photo } ? photo : library.photos.first?.id ?? photo]) }
        case .compare:
            guard let photo else { return }
            let at = library.photos.firstIndex { $0.id == photo } ?? 0
            let other = library.photos.indices.contains(at + 1) ? at + 1 : at - 1
            guard library.photos.indices.contains(other) else { return }
            culling = CullStart(photos: chosen.count > 1 ? Array(chosen.prefix(2)) : [photo, library.photos[other].id])
        case .survey: culling = CullStart(photos: chosen)
        case .step(let by): if let cull { cull.step(by) } else { editor?.step(by) }
        case .thumbnails(let by):
            let size = UserDefaults.standard.object(forKey: "grid.size") as? Double ?? GridGeometry.usualSize
            UserDefaults.standard.set((size + Double(by) * 30).clamped(to: 90...480), forKey: "grid.size")
        case .info: if let editor { editor.tool = editor.tool == .info ? .adjust : .info } else { showsInfo.toggle() }
        case .keywords: if let editor { editor.tool = .info } else { showsInfo = true }
        case .settings: page = .settings
        case .help: page = .help
        case .shortcuts: page = .shortcuts

        case .tool(let tool):
            if let editor { editor.tool = tool } else if let photo { wantedTool = tool; edit(photo) }
        case .filmstrip: Self.toggle("filmstrip.shown", from: true)
        case .focusPoint: Self.toggle("edit.showsFocus", from: false)
        case .before, .softProof, .sideBySide, .split, .clipping, .maskTint, .cropGuide, .visualizeSpots, .lockAspect, .turnCrop, .zoom, .section, .mask, .profiles, .whiteBalance,
            .upright, .slider, .nudge, .brush:
            if let editor { self.act(act, editor, library) }
        }
    }

    private func act(_ act: MenuAct, _ editor: EditorModel, _ library: LibraryModel) {
        switch act {
        case .before:
            editor.showsBefore.toggle()
            say(editor.showsBefore ? String(localized: "Before") : String(localized: "After"))
        case .softProof: editor.isProofing.toggle()
        case .sideBySide: editor.compare = editor.compare == .sideBySide ? .off : .sideBySide
        case .split: editor.compare = editor.compare == .split ? .off : .split
        case .clipping: editor.showClipping(!editor.adjust.showsClipping)
        case .zoom(let step): editor.onZoom?(step)
        case .section(let name):
            editor.tool = .adjust
            Self.toggle("panel.\(name)", from: name == "light" || name == "color")
        case .mask(let kind):
            editor.tool = .mask
            editor.masks.add(kind, op: nil)
        case .profiles:
            if editor.tool == .presets, editor.adjust.browsesProfiles { editor.tool = .adjust } else {
                editor.adjust.browsesProfiles = true
                editor.tool = .presets
            }
        case .whiteBalance:
            editor.tool = .adjust
            editor.adjust.aim = editor.adjust.aim == .whiteBalance ? nil : .whiteBalance
        case .upright:
            if editor.tool == .crop { editor.crop.drawsGuides.toggle() } else { editor.crop.startsWithGuides = true; editor.tool = .crop }
        case .maskTint:
            editor.masks.showsTint.toggle()
        case .cropGuide:
            let all = CropGuide.allCases, at = all.firstIndex(of: editor.crop.guide) ?? 0
            editor.crop.guide = all[(at + 1) % all.count]
        case .lockAspect: library.run(.cropAspect("toggle"))
        case .turnCrop: library.run(.turnCrop)
        case .visualizeSpots: editor.remover.threshold = editor.remover.threshold == nil ? 50 : nil
        case .slider(let by): choose(by, library)
        case .nudge(let steps): nudge(steps, library)
        case .brush(let size, let feather):
            func changed(_ brush: Brush) -> Brush {
                var brush = brush
                brush.size = (brush.size * size).clamped(to: Brush.sizes)
                brush.feather = (brush.feather + feather).clamped(to: 0...100)
                return brush
            }
            if editor.tool == .remove { editor.remover.brush = changed(editor.remover.brush) } else { editor.masks.brush = changed(editor.masks.brush) }
        default: break
        }
    }

    private func step(_ library: LibraryModel, back: Bool) {
        guard let name = back ? library.history.undo : library.history.redo else { return }
        library.run(back ? .undo : .redo)
        say(back ? String(localized: "Undid \(name)") : String(localized: "Redid \(name)"))
    }

    /// Through UIKit: SwiftUI's `isPresented` does nothing while the field is only a button in the toolbar.
    func openSearch() {
        func search(in controller: UIViewController?) -> UISearchController? {
            guard let controller else { return nil }
            if let found = controller.navigationItem.searchController { return found }
            return controller.children.lazy.compactMap { search(in: $0) }.first
        }
        guard let field = search(in: window?.rootViewController) else { return }
        field.isActive = true
        field.searchBar.becomeFirstResponder()
    }

    private func showGrid() { show(.photos) }
    private func showSidebar() { showGrid(); sidebar = .all; turn(to: .sidebar) }

    private static func toggle(_ key: String, from initial: Bool) {
        UserDefaults.standard.set(!(UserDefaults.standard.object(forKey: key) as? Bool ?? initial), forKey: key)
    }

    private func exportAgain(_ photos: [UInt64]) {
        guard !photos.isEmpty, let exporter = exporter else { return }
        // (without a folder there is nothing to repeat yet)
        guard exporter.destination != .folder || exporter.folder != nil else { output = .export(photos); return }
        exporter.start(photos, [ExportModel.Job(settings: exporter.settings)], bytes: 0)
    }

    // MARK: Sliders by keyboard

    /// `.` and `,` go through the sliders of the Edit panel, `=` and `-` move the one they are at.
    private func choose(_ by: Int, _ library: LibraryModel) {
        let controls = Self.sliders(library)
        guard !controls.isEmpty else { return }
        let at = controls.firstIndex { $0.id == slider }.map { ($0 + by + controls.count) % controls.count } ?? (by > 0 ? 0 : controls.count - 1)
        slider = controls[at].id
        say(Self.shown(controls[at], controls[at].value))
    }

    private func nudge(_ steps: Double, _ library: LibraryModel) {
        let controls = Self.sliders(library)
        guard let control = controls.first(where: { $0.id == slider }) ?? controls.first else { return }
        slider = control.id
        let value = (control.value + steps * control.step).clamped(to: control.min...control.max)
        library.set(control.id, to: value)
        say(Self.shown(control, value))
    }

    /// In the order of the Edit panel, which is not the engine's.
    private static func sliders(_ library: LibraryModel) -> [DevelopControl] {
        guard let develop = library.develop else { return [] }
        return AdjustSection.allCases.flatMap { develop.controls($0) }
    }

    private static func shown(_ control: DevelopControl, _ value: Double) -> String {
        "\(translated(control.label))  \(value.formatted(.number.precision(.fractionLength(Int(control.decimals)))))"
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }

private extension UIView {
    /// The text field in use.
    var firstTextField: UIResponder? {
        if isFirstResponder, self is any UITextInput { return self }
        for view in subviews { if let found = view.firstTextField { return found } }
        return nil
    }
}
