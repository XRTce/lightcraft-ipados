import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// Presets and profiles as pictures of the photo itself.
struct PresetsPanel: View {
    let editor: EditorModel
    @State private var presets: [LookItem] = []
    @State private var profiles: [LookItem] = []
    @State private var presetGroups = PresetGroups(created: [], favorites: [])
    @State private var search = ""
    @State private var sheet: Sheet?
    @State private var isImporting = false
    @State private var imported: String?
    @State private var naming: Naming?
    @State private var newName = ""
    @State private var deleting: Deleting?
    @State private var exported: URL?

    private var library: LibraryModel { editor.library }
    /// The last one applied to this photo that is still in it.
    private var applied: AppliedPreset? { editor.photo.flatMap { library.presets[$0]?.last } }
    private var showsProfiles: Bool { editor.adjust.browsesProfiles }
    private var looks: [LookItem] { showsProfiles ? profiles : presets }

    private struct Seen: Equatable { let photo: UInt64?; let history: EditHistory; let isTrying: Bool }
    private enum Sheet: Identifiable { case create; var id: Int { 0 } }
    /// What the name being typed is for.
    private enum Naming {
        case preset(LookItem), profile(LookItem), group(String), newGroup, groupFor(LookItem)
        var title: LocalizedStringKey {
            switch self {
            case .preset, .profile: "Rename"
            case .group: "Rename Group"
            case .newGroup, .groupFor: "New Group"
            }
        }
    }
    private enum Deleting {
        case preset(LookItem), profile(LookItem), group(LookGroup)
        var name: String {
            switch self {
            case .preset(let look), .profile(let look): look.name
            case .group(let group): group.name
            }
        }
    }

    var body: some View {
        @Bindable var adjust = editor.adjust
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $adjust.browsesProfiles) {
                    Text("Presets").tag(false)
                    Text("Profiles").tag(true)
                }
                .pickerStyle(.segmented)
                addMenu
            }
            .padding(.horizontal, Design.margin)
            .padding(.top, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    searchField
                    ForEach(groups) { group in
                        PanelSection(translated(group.name), id: "looks.\(showsProfiles).\(group.name)", isOpen: true) {
                            if group.looks.isEmpty {
                                Text("Nothing in this group yet. Hold a preset to move it here.").font(.footnote).foregroundStyle(Design.quiet)
                            } else {
                                grid(group.looks)
                            }
                        } accessory: {
                            if group.isFavorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Favorite") }
                            if !group.isFavorites { groupMenu(group) }
                        }
                    }
                    if groups.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) }
                }
                .padding(.bottom, 24)
            }
            .remembersScroll(showsProfiles ? "profiles" : "presets", isReady: !looks.isEmpty)
            .id(showsProfiles)
            amount
        }
        .task(id: library.history) { await load() }
        .onChange(of: library.shelfTaken) { Task { await load() } }
        .task(id: Seen(photo: editor.photo, history: library.history, isTrying: editor.steady != nil)) {
            if let photo = editor.photo, editor.steady == nil { await AppliedPreset.forgetUndone(of: photo, library) }
        }
        .onDisappear { editor.endAmount() }
        .sheet(item: $sheet) { _ in
            NewPresetView(groups: ownGroups) { name, group, settings in change(.createPreset(name, in: group, settings)) }
        }
        .modifier(LookDialogs(
            isImporting: $isImporting, imported: $imported, naming: naming?.title, isNaming: Binding { naming != nil } set: { if !$0 { naming = nil } }, newName: $newName,
            deleting: Binding { deleting?.name } set: { if $0 == nil { deleting = nil } }, exported: $exported, onImport: importFiles, onName: named,
            onDelete: delete))
    }

    private var groups: [LookGroup] {
        LookGroup.groups(
            of: looks, favorites: String(localized: "Favorites"), matching: search, starred: showsProfiles ? [] : Set(presetGroups.favorites),
            empty: showsProfiles ? [] : presetGroups.created)
    }

    /// The groups the person's own presets or profiles can go to.
    private var ownGroups: [String] {
        let own = showsProfiles ? profiles.filter(\.isMovable) : presets.filter(\.isOwnPreset)
        return (own.map(\.group) + (showsProfiles ? [] : presetGroups.created)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $search, prompt: Text("Search").foregroundStyle(Color(.secondaryLabel))).textFieldStyle(.plain).submitLabel(.search)
                .autocorrectionDisabled().accessibilityIdentifier("looks-search")
            if !search.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
            }
        }
        .padding(.leading, 12)
        .frame(height: Design.row)
        .background(Design.raised, in: .rect(cornerRadius: 10))
        .padding(Design.margin)
    }

    // MARK: Looks

    private func grid(_ looks: [LookItem]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 10) {
            ForEach(looks) { look in
                LookCell(editor: editor, look: look, kind: showsProfiles ? .profile(id: look.id) : .preset(id: look.id, amount: 100), isOn: isOn(look)) {
                    apply(look)
                }
                .contextMenu { menu(look) }
            }
        }
    }

    private func isOn(_ look: LookItem) -> Bool {
        showsProfiles ? library.develop?.profile == look.id : applied?.id == look.id
    }

    private func apply(_ look: LookItem) {
        guard let photo = editor.photo else { return }
        editor.trial = nil
        guard !showsProfiles else { library.run(.profile(look.id)); return }
        // (a tap on the one that is on takes it off again)
        if let applied, applied.id == look.id {
            Task { await applied.takeOut(library) }
        } else {
            Task { await AppliedPreset.apply(id: look.id, name: look.name, 100, to: photo, library) }
        }
    }

    @ViewBuilder private func menu(_ look: LookItem) -> some View {
        Button(look.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: look.favorite ? "star.slash" : "star") {
            change(showsProfiles ? .favoriteProfile(look.id, !look.favorite) : .favoritePreset(look.id, !look.favorite))
        }
        if showsProfiles {
            if look.imported == true {
                Button("Rename…", systemImage: "pencil") { newName = look.name; naming = .profile(look) }
                if look.isMovable { moveMenu(look) { .moveProfile(look.id, to: $0) } }
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .profile(look) }
            }
        } else {
            Button("Export…", systemImage: "square.and.arrow.up") { export(name: look.name) { .exportPresets(ids: [look.id], to: $0) } }
            if look.isOwnPreset {
                Button("Update with Current Settings", systemImage: "arrow.triangle.2.circlepath") { change(.updatePreset(look.id)) }
                Button("Rename…", systemImage: "pencil") { newName = look.name; naming = .preset(look) }
                moveMenu(look) { .movePreset(look.id, to: $0) }
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = .preset(look) }
            }
        }
    }

    private func moveMenu(_ look: LookItem, _ move: @escaping (String) -> Call) -> some View {
        Menu("Move to Group", systemImage: "folder") {
            ForEach(ownGroups.filter { $0 != look.group }, id: \.self) { group in Button(group) { change(move(group)) } }
            Button("New Group…", systemImage: "folder.badge.plus") { newName = ""; naming = .groupFor(look) }
        }
    }

    @ViewBuilder private func groupMenu(_ group: LookGroup) -> some View {
        let isOwn = showsProfiles ? !group.looks.isEmpty && group.looks.allSatisfy(\.isMovable) : group.looks.allSatisfy(\.isOwnPreset)
        if isOwn || !showsProfiles {
            Menu {
                if !showsProfiles {
                    Button(group.isFavorite ? "Remove Group from Favorites" : "List Group First", systemImage: group.isFavorite ? "star.slash" : "star") {
                        change(.favoritePresetGroup(group.name, !group.isFavorite))
                    }
                }
                if isOwn {
                    Button("Rename Group…", systemImage: "pencil") { newName = group.name; naming = .group(group.name) }
                    if !showsProfiles, !group.looks.isEmpty {
                        Button("Export Group…", systemImage: "square.and.arrow.up") { export(name: group.name) { .exportPresets(group: group.name, to: $0) } }
                    }
                    Button("Delete Group…", systemImage: "trash", role: .destructive) { deleting = .group(group) }
                }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: Design.row, height: Design.row).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(translated(group.name)) Options"))
        }
    }

    private var addMenu: some View {
        Menu {
            if !showsProfiles {
                Button("New Preset…", systemImage: "plus") { sheet = .create }
                Button("New Group…", systemImage: "folder.badge.plus") { newName = ""; naming = .newGroup }
            }
            Button(showsProfiles ? "Import Profiles…" : "Import Presets…", systemImage: "square.and.arrow.down") { isImporting = true }
        } label: {
            Image(systemName: "plus").frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .accessibilityLabel("Add")
        .accessibilityIdentifier("looks-add")
    }

    // MARK: Amount

    @ViewBuilder private var amount: some View {
        if showsProfiles {
            if let control = library.develop?.control("profile.amount") {
                bar { ControlSlider(editor: editor, control: control, title: String(localized: "Profile Amount")) }
            }
        } else if let applied {
            bar { PresetAmount(editor: editor, applied: applied) }
        }
    }

    private func bar<Slider: View>(@ViewBuilder _ slider: () -> Slider) -> some View {
        slider().padding(.horizontal, Design.margin).padding(.vertical, 8).background(Design.raised)
    }

    // MARK: Changes

    private func load() async {
        presets = await library.ask(.presets) ?? presets
        profiles = await library.ask(.profiles) ?? profiles
        if let groups = try? await library.engine?.presetGroups() { presetGroups = groups }
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func named() {
        let asProfiles = showsProfiles
        switch naming {
        case .preset(let look): change(.renamePreset(look.id, newName))
        case .profile(let look): change(.renameProfile(look.id, newName))
        case .group(let name): change(asProfiles ? .renameProfileGroup(name, newName) : .renamePresetGroup(name, newName))
        case .newGroup: change(.createPresetGroup(newName))
        case .groupFor(let look): change(asProfiles ? .moveProfile(look.id, to: newName) : .movePreset(look.id, to: newName))
        case nil: break
        }
    }

    private func delete() {
        switch deleting {
        case .preset(let look): change(.deletePreset(look.id))
        case .profile(let look): change(.deleteProfile(look.id))
        case .group(let group): change(showsProfiles ? .deleteProfileGroup(group.name) : .deletePresetGroup(group.name, holding: group.looks.map(\.id)))
        case nil: break
        }
    }

    private func importFiles(_ urls: [URL]) {
        let asProfiles = showsProfiles
        Task {
            var results: [LookImport] = []
            await withAccess(to: urls) { paths in
                for call in LookImport.calls(for: paths, asProfiles: asProfiles) {
                    if let result = await library.ask(call, as: LookImport.self) { results.append(result) }
                }
            }
            await load()
            // (show what came, also when it is of the other kind)
            if asProfiles, results.count == 1, let result = results.first, !result.imported.isEmpty, result.isOfPresets, (result.lookProfiles ?? []).isEmpty {
                editor.adjust.browsesProfiles = false
            }
            if !results.isEmpty { imported = results.map(\.report).joined(separator: "\n") }
        }
    }

    /// Written to a temporary file first, which the person then puts where they want it.
    private func export(name: String, _ call: @escaping (String) -> Call) {
        let safe = name.replacing("/", with: "-").replacing(":", with: "-")
        let file = URL.temporaryDirectory.appending(path: "\(safe).lcpreset")
        Task {
            await library.report {
                try await library.engine?.run(call(file.path(percentEncoded: false)))
                exported = file
            }
        }
    }
}

/// The panel's alerts and file pickers.
private struct LookDialogs: ViewModifier {
    @Binding var isImporting: Bool
    @Binding var imported: String?
    let naming: LocalizedStringKey?
    @Binding var isNaming: Bool
    @Binding var newName: String
    @Binding var deleting: String?
    @Binding var exported: URL?
    let onImport: ([URL]) -> Void
    let onName: () -> Void
    let onDelete: () -> Void
    @Environment(LibraryModel.self) private var library

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data, .folder, .zip], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): onImport(urls)
                case .failure(let error): library.failure = text(of: error)
                }
            }
            .fileMover(isPresented: Binding { exported != nil } set: { if !$0 { exported = nil } }, file: exported) { result in
                if case .failure(let error) = result { library.failure = text(of: error) }
            }
            .alert("Import", isPresented: Binding { imported != nil } set: { if !$0 { imported = nil } }) {
                Button("OK") {}
            } message: {
                Text(imported ?? "")
            }
            .alert(naming ?? "Rename", isPresented: $isNaming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save", action: onName).disabled(newName.isEmpty)
            }
            .confirmationDialog("Delete “\(deleting ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: onDelete)
            } message: {
                Text("This cannot be undone. Edited photos keep their settings.")
            }
    }
}

/// A preset that was applied to a photo, and what it changed.
struct AppliedPreset: Equatable {
    let id: String
    let name: String
    let photo: UInt64
    var amount: Double
    /// The photo's settings before it and after it.
    let before: String, after: String
    /// The undo step it made.
    let step: String?

    /// On top of what is there, or `replacing` the one on top at another strength.
    static func apply(id: String, name: String, _ amount: Double, to photo: UInt64, replacing: Bool = false, _ library: LibraryModel) async {
        guard let engine = library.engine else { return }
        await library.report {
            guard let before = try await engine.settingsText(photo) else { return }
            try await engine.run(.applyPreset(id, amount: amount, to: photo))
            guard let after = try await engine.settingsText(photo) else { return }
            let new = AppliedPreset(id: id, name: name, photo: photo, amount: amount, before: before, after: after, step: try await engine.history().undo)
            if replacing { library.presets[photo]?.removeLast() }
            library.presets[photo, default: []].append(new)
        }
    }

    /// Its settings go back to what they were. What was edited since stays.
    func takeOut(_ library: LibraryModel) async {
        await library.report {
            try await library.engine?.takeOutLook(of: photo, before: before, after: after)
            if library.presets[photo]?.last == self { library.presets[photo]?.removeLast() }
        }
    }

    /// Whether the last undo step is still this preset.
    func isLast(_ library: LibraryModel) async -> Bool {
        guard let engine = library.engine, library.state.selection.active == photo else { return false }
        guard let now = try? await engine.settingsText(photo), let undo = try? await engine.history().undo else { return false }
        return now == after && undo == step
    }

    /// Undo, a reset or later edits can take a preset away, too.
    static func forgetUndone(of photo: UInt64, _ library: LibraryModel) async {
        // (one that changed nothing, as at strength 0, stays: its slider is in use)
        guard let last = library.presets[photo]?.last, last.before != last.after,
            (try? await library.engine?.hasLook(photo, before: last.before, after: last.after)) == false
        else { return }
        if library.presets[photo]?.last == last { library.presets[photo]?.removeLast() }
    }
}

/// How strong the applied preset is. The preset is taken back when the drag begins, shown at the new strength while it goes
/// on, and applied once at its end, so the photo has one undo step for it.
private struct PresetAmount: View {
    let editor: EditorModel
    let applied: AppliedPreset
    @State private var amount: Double?
    @State private var taken: Task<Bool, Never>?
    private var library: LibraryModel { editor.library }

    var body: some View {
        ValueSlider(
            title: String(localized: "\(translated(applied.name)) Amount"), value: amount ?? applied.amount, range: 0...200, neutral: 100,
            onChange: { value in
                take()
                amount = value
                editor.trial = .preset(id: applied.id, amount: value)
                if !isDragging { finish() }
            },
            onDrag: { begins in
                isDragging = begins
                if begins { take() } else { finish() }
            })
    }

    @State private var isDragging = false

    private func take() {
        guard taken == nil else { return }
        editor.beginAmount(of: .preset(id: applied.id, amount: amount ?? applied.amount))
        taken = Task {
            guard await applied.isLast(library) else { return false }
            await library.run(.undo).value
            return true
        }
    }

    private func finish() {
        Task {
            guard let wasTaken = await taken?.value else { return }
            let new = amount ?? applied.amount
            if wasTaken {
                await AppliedPreset.apply(id: applied.id, name: applied.name, new, to: applied.photo, replacing: true, library)
            } else {
                // Something else was edited since: putting the preset on top again would not be the same.
                library.failure = String(localized: "The photo was edited after this preset. Apply the preset again to change its amount.")
            }
            editor.endAmount()
            (taken, amount) = (nil, nil)
        }
    }
}

/// A preset's or profile's picture and name. A pointer or the Pencil over it shows it on the photo.
private struct LookCell: View {
    let editor: EditorModel
    let look: LookItem
    let kind: Look
    let isOn: Bool
    let onTap: () -> Void
    @State private var image: CGImage?
    @State private var why: String?
    @Environment(LibraryModel.self) private var library

    private var title: String { look.builtin == false || look.imported == true ? look.name : translated(look.name) }

    private struct Key: Equatable { let photo: UInt64?; let version: Int; let kind: Look }
    private var key: Key { Key(photo: editor.photo, version: editor.steady ?? editor.photo.map(library.version(of:)) ?? 0, kind: kind) }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                Color(white: 0.16)
                    .aspectRatio(1.25, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        } else if why != nil {
                            Image(systemName: "nosign").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: isOn ? 3 : 0) }
                    .overlay(alignment: .topTrailing) {
                        if look.favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(5) }
                    }
                Text(title)
                    .font(.caption).lineLimit(2...).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(why != nil)
        .hoverEffect()
        .onHover { over in
            // (leaving one cell can come after entering the next)
            if over { editor.trial = kind } else if editor.trial == kind { editor.trial = nil }
        }
        .help(Text(verbatim: why ?? look.note ?? title))
        .accessibilityLabel(title)
        .accessibilityHint(Text(verbatim: why ?? look.note ?? ""))
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("look-\(look.id)")
        .task(id: key) { await load() }
    }

    private func load() async {
        guard let photo = editor.photo, let engine = library.engine else { return }
        do {
            // (while the panel is flung past, nothing is asked for)
            try await Task.sleep(for: .milliseconds(120))
            let new = try await engine.tryLook(kind, on: photo, width: 240, height: 240, small: true)
            if !Task.isCancelled { (image, why) = (new, nil) }
        } catch is CancellationError {} catch {
            (image, why) = (nil, text(of: error))
        }
    }
}

/// A name, a group and which settings to keep.
private struct NewPresetView: View {
    let groups: [String]
    let onCreate: (_ name: String, _ group: String, [SettingsGroup]) -> Void
    @State private var name = ""
    @State private var group = String(localized: "My Presets")
    @State private var chosen = SettingsGroup.usual.subtracting([.negativeMeasurement, .convertNegative])
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name).accessibilityIdentifier("preset-name")
                    HStack {
                        TextField("Group", text: $group)
                        if !groups.isEmpty {
                            Menu("Choose") { ForEach(groups, id: \.self) { name in Button(name) { group = name } } }
                        }
                    }
                }
                Section("Settings") { SettingsToggles(chosen: $chosen) }
            }
            .navigationTitle("New Preset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        onCreate(name, group, SettingsGroup.allCases.filter(chosen.contains))
                        dismiss()
                    }
                    .disabled(name.isEmpty || group.isEmpty || chosen.isEmpty)
                }
            }
        }
    }
}
