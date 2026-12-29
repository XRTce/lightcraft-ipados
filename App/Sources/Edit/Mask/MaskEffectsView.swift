import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// The saved effects for masks: order them, share them, and choose what new masks start with.
struct MaskEffectsView: View {
    let library: LibraryModel
    /// The selected mask, which an effect can take its sliders from.
    let mask: Edits.Mask?
    @State private var effects: MaskEffects?
    @State private var search = ""
    @State private var asked: Question?
    @State private var answer = ""
    @State private var deleting: String?
    @State private var isImporting = false
    @State private var exported: URL?
    @State private var note: String?
    @Environment(\.dismiss) private var dismiss

    private enum Question: Equatable {
        case rename(String), renameGroup(String), newGroup(String)
        var title: LocalizedStringKey {
            switch self {
            case .rename: "Rename Effect"
            case .renameGroup: "Rename Group"
            case .newGroup: "New Group"
            }
        }
    }
    private nonisolated struct Imported: Decodable, Sendable {
        nonisolated struct Effect: Decodable, Sendable { let name: String; let unmapped: [String]? }
        let imported: [Effect]
        let failed: [[JSON]]
        let notSaved: String?
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(effects?.groups ?? []) { group in
                    let names = group.effects.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
                    if !names.isEmpty { Section { ForEach(names, id: \.self, content: row) } header: { header(group) } }
                }
                if effects?.effects.isEmpty == false, search.isEmpty { starts }
            }
            .searchable(text: $search)
            .overlay {
                if effects?.effects.isEmpty == true {
                    ContentUnavailableView {
                        Label("No Effects", systemImage: "sparkles")
                    } description: {
                        Text("Set a mask's sliders and choose Save as Effect, or import effects from a file.")
                    } actions: {
                        Button("Import…") { isImporting = true }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent)
                    }
                }
            }
            .navigationTitle("Mask Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }.accessibilityIdentifier("effects-import")
                    Button("Export All…", systemImage: "square.and.arrow.up") { export(nil) }.disabled(effects?.effects.isEmpty ?? true)
                }
            }
        }
        .task { await load() }
        .alert(asked?.title ?? "", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, presenting: asked) { question in
            TextField("Name", text: $answer)
            Button("Cancel", role: .cancel) {}
            Button("OK") { finish(question) }.disabled(answer.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .confirmationDialog("Delete “\(deleting ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting) { name in
            Button("Delete Effect", role: .destructive) { run(.deleteMaskEffects([name])) }
        } message: { _ in
            Text("Masks that use it stay as they are.")
        }
        .alert("Import", isPresented: Binding { note != nil } set: { if !$0 { note = nil } }) { Button("OK") {} } message: { Text(note ?? "") }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data, .folder, .zip], allowsMultipleSelection: true) { result in
            Task { await library.report { try await read(result.get()) } }
        }
        .fileMover(isPresented: Binding { exported != nil } set: { if !$0 { exported = nil } }, file: exported) { result in
            if case .failure(let error) = result { library.failure = text(of: error) }
        }
    }

    private func header(_ group: MaskEffects.Group) -> some View {
        HStack {
            Text(group.name.isEmpty ? String(localized: "Effects") : group.name)
            Spacer()
            if effects?.effects.contains(where: { $0.group == group.name }) == true {
                Button("Rename Group", systemImage: "pencil") { ask(.renameGroup(group.name), group.name) }.labelStyle(.iconOnly)
                    .frame(width: Design.row, height: Design.row)
            }
        }
    }

    private func row(_ name: String) -> some View {
        let effect = effects?.effects.first { $0.name == name }, isStarred = effect?.favorite ?? false
        return HStack {
            Button(isStarred ? "Remove from Favorites" : "Add to Favorites", systemImage: isStarred ? "star.fill" : "star") {
                run(.starMaskEffect(name, !isStarred))
            }
            .labelStyle(.iconOnly).foregroundStyle(isStarred ? .yellow : .secondary).frame(width: Design.row, height: Design.row)
            Text(effect?.title ?? name)
            Spacer()
            if name == effects?.current { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Used by the selected mask") }
            Menu("Effect Actions", systemImage: "ellipsis") { actions(name, effect) }.labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
        }
        .buttonStyle(.borderless)
        .contextMenu { actions(name, effect) }
        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { deleting = name } }
    }

    @ViewBuilder private func actions(_ name: String, _ effect: MaskEffects.Effect?) -> some View {
        Button("Rename…", systemImage: "pencil") { ask(.rename(name), name) }
        Button("Duplicate", systemImage: "plus.square.on.square") { run(.duplicateMaskEffect(name)) }
        if let mask { Button("Update from “\(translated(mask.name))”", systemImage: "arrow.trianglehead.2.clockwise") { run(.updateMaskEffect(name, mask.id)) } }
        Menu("Group", systemImage: "folder") {
            ForEach(Set(effects?.effects.compactMap(\.group) ?? []).filter { !$0.isEmpty }.sorted(), id: \.self) { group in
                Button(group, systemImage: effect?.group == group ? "checkmark" : "folder") { run(.groupMaskEffect(name, group)) }
            }
            Button("None", systemImage: (effect?.group ?? "").isEmpty ? "checkmark" : "folder.badge.minus") { run(.groupMaskEffect(name, "")) }
            Button("New Group…", systemImage: "folder.badge.plus") { ask(.newGroup(name), "") }
        }
        Button("Export…", systemImage: "square.and.arrow.up") { export(name) }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = name }
    }

    /// The engine lets a new mask start with the effect last used on one of its kind.
    private var starts: some View {
        Section {
            ForEach(MaskKind.allCases) { kind in
                let key = kind == .people ? "prompt" : kind.rawValue
                Picker(selection: Binding { effects?.toolEffects[key] ?? "" } set: { run(.newMaskEffect(kind, $0.isEmpty ? nil : $0)) }) {
                    Text("None").tag("")
                    ForEach(effects?.effects ?? []) { Text($0.title).tag($0.name) }
                } label: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
        } header: {
            Text("New Masks Start With")
        } footer: {
            Text("Using an effect on a mask also sets it here for the next mask of that kind.").foregroundStyle(Design.quiet)
        }
    }

    // MARK: Work

    private func load() async { effects = await library.ask(.maskEffects) }

    private func run(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func ask(_ question: Question, _ text: String) { (answer, asked) = (text, question) }

    private func finish(_ question: Question) {
        let text = answer.trimmingCharacters(in: .whitespaces)
        switch question {
        case .rename(let name): run(.renameMaskEffect(name, text))
        case .renameGroup(let group): run(.renameMaskEffectGroup(group, text))
        case .newGroup(let name): run(.groupMaskEffect(name, text))
        }
    }

    private func read(_ files: [URL]) async throws {
        guard let result = await withAccess(to: files, { await library.ask(.importMaskEffects($0), as: Imported.self) }) else { return }
        var lines = [String(localized: "Effects imported: \(result.imported.count)")]
        let partly = result.imported.filter { $0.unmapped?.isEmpty == false }.map(\.name)
        if !partly.isEmpty { lines.append(String(localized: "Not every setting is supported here: \(partly.joined(separator: ", "))")) }
        if !result.failed.isEmpty { lines.append(failures(result.failed)) }
        if let why = result.notSaved { lines.append(why) }
        note = lines.joined(separator: "\n")
        await load()
    }

    /// Written to a temporary file first, which the person then puts where they want it.
    private func export(_ name: String?) {
        let title = (name ?? String(localized: "Mask Effects")).replacing("/", with: "-").replacing(":", with: "-")
        let file = URL.temporaryDirectory.appending(path: "\(title).lceffect")
        Task {
            await library.report {
                try await library.engine?.run(.exportMaskEffects(name.map { [$0] }, to: file.path(percentEncoded: false)))
                exported = file
            }
        }
    }
}

/// How the selection is shown.
struct SelectionDisplayView: View {
    @Binding var display: SelectionDisplay

    var body: some View {
        Form {
            Picker("Show Selection As", selection: $display.style) {
                Text("Color").tag(SelectionDisplay.Style.color)
                Text("Color on Gray").tag(SelectionDisplay.Style.colorOnGray)
                Text("Photo on Black").tag(SelectionDisplay.Style.photoOnBlack)
                Text("Photo on White").tag(SelectionDisplay.Style.photoOnWhite)
                Text("White on Black").tag(SelectionDisplay.Style.whiteOnBlack)
            }
            if display.style.hasColor {
                HStack(spacing: 4) {
                    ForEach(SelectionDisplay.colors, id: \.self) { color in
                        Button { display.color = color } label: {
                            Circle().fill(Color(uiColor: UIColor(hex: color))).frame(width: 26, height: 26)
                                .overlay { if display.color == color { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black) } }
                                .frame(width: 40, height: Design.row)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(name(color))
                        .accessibilityAddTraits(display.color == color ? .isSelected : [])
                    }
                    ColorPicker("Own Color", selection: own, supportsOpacity: false).labelsHidden().frame(minWidth: Design.row)
                }
                ValueSlider(
                    title: String(localized: "Opacity"), value: display.opacity, range: 0...100, neutral: 50, onChange: { display.opacity = $0 })
            }
            Toggle("All Masks", isOn: $display.all)
            Toggle("Pins", isOn: $display.pins)
        }
        .scrollContentBackground(.hidden)
        .frame(minWidth: 340, minHeight: display.style.hasColor ? 390 : 230)
        .presentationBackground(Design.panel)
    }

    private var own: Binding<Color> {
        Binding { Color(uiColor: UIColor(hex: display.color)) } set: { new in
            var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
            UIColor(new).getRed(&r, green: &g, blue: &b, alpha: nil)
            display.color = [r, g, b].reduce(0) { $0 << 8 | UInt32(($1.clamped(to: 0...1) * 255).rounded()) }
        }
    }

    private func name(_ color: UInt32) -> LocalizedStringKey {
        switch SelectionDisplay.colors.firstIndex(of: color) {
        case 0: "Red"
        case 1: "Green"
        case 2: "Blue"
        case 3: "Yellow"
        default: "Pink"
        }
    }
}
