import LightCraftBridge
import SwiftUI

/// The selected photos' metadata. Beside the grid and in the editor.
struct InfoPanel: View {
    @Environment(LibraryModel.self) private var library
    @State private var info: PhotoInfo?
    /// The photos `info` is of: what is typed goes to them, also when others are selected meanwhile.
    @State private var ids: [UInt64] = []

    private struct Key: Equatable { let ids: [UInt64]; let version: Int }
    private var key: Key {
        let selected = library.state.selection.ids
        return Key(ids: selected, version: selected.reduce(0) { $0 + library.version(of: $1) })
    }

    var body: some View {
        ScrollView {
            if let info, info.count > 0 {
                VStack(spacing: 0) {
                    InfoHeader(info: info, ids: ids)
                    InfoTexts(info: info, ids: ids)
                    PanelSection(String(localized: "Keywords"), id: "info.keywords", isOpen: true) { KeywordEditor(info: info, ids: ids) }
                    if ids.count == 1, let photo = ids.first { FacesSection(photo: photo) }
                    if ids.count == 1, let photo = ids.first { SyncSection(photo: photo) }
                    PlaceSection(info: info, ids: ids)
                    CameraSection(info: info, ids: ids)
                    if ids.count == 1, let photo = ids.first { RecipeSection(photo: photo) }
                }
                .id(ids)
                .padding(.bottom, 40)
            } else {
                ContentUnavailableView("No Photo Selected", systemImage: "info.circle", description: Text("Select photos to see and change their information."))
                    .padding(.top, 60)
            }
        }
        .remembersScroll("info", isReady: info != nil)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("info-panel")
        .task(id: key) {
            let wanted = key.ids
            await library.report {
                let new = try await library.engine?.photoInfo(wanted)
                guard !Task.isCancelled else { return }
                (info, ids) = (new, wanted)
            }
        }
    }
}

/// How many photos, when they were taken, and the menu for everything at once.
private struct InfoHeader: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var editsTime = false

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info.count == 1 ? (info.facts.first { $0.id == "file" }?.value ?? "") : String(localized: "\(Int(info.count)) Photos"))
                    .font(.headline)
                    .lineLimit(2)
                Button { editsTime = true } label: {
                    Text(info.captured.mixed ? String(localized: "Different Times") : info.captured.value.isEmpty ? String(localized: "No Date") : CaptureTime.shown(info.captured.value))
                        .font(.subheadline)
                        .frame(minHeight: Design.row)
                        .contentShape(.rect)
                }
                .accessibilityHint("Changes when the photos were taken")
                .accessibilityIdentifier("info-time")
            }
            Spacer()
            InfoMenu(ids: ids)
        }
        .padding(.horizontal, Design.margin)
        .padding(.top, 12)
        .sheet(isPresented: $editsTime) { CaptureTimeEditor(info: info, ids: ids) }
    }
}

private struct InfoMenu: View {
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    private nonisolated struct Preset: Decodable, Sendable { let name: String }
    @State private var presets: [String] = []
    @State private var naming = false
    @State private var name = ""
    @State private var showsAll = false
    @State private var showsKeywords = false
    @State private var reading = false
    @State private var outcome: String?

    private nonisolated struct Files: Decodable, Sendable {
        nonisolated struct Failure: Decodable, Sendable { let error: String }
        let failed: [Failure]
        let written: [String]?
    }

    var body: some View {
        Menu {
            Section("Presets") {
                ForEach(presets, id: \.self) { preset in Button(preset) { library.run(.applyInfoPreset(preset, to: ids)) } }
                Button("Save as Preset…", systemImage: "plus") { naming = true }
                if !presets.isEmpty {
                    Menu("Delete Preset", systemImage: "trash") {
                        ForEach(presets, id: \.self) { preset in
                            Button(preset, role: .destructive) { change(.deleteInfoPreset(preset)) }
                        }
                    }
                }
            }
            Section {
                Button("Copy Information", systemImage: "doc.on.doc") { library.run(.copyInfo) }
                Button("Paste Information", systemImage: "doc.on.clipboard") { library.run(.pasteInfo(to: ids)) }
            }
            Section {
                Button("Manage Keywords…", systemImage: "tag") { showsKeywords = true }.accessibilityIdentifier("info-keywords")
                if ids.count == 1 { Button("All Metadata…", systemImage: "list.bullet.rectangle") { showsAll = true } }
            }
            // (files that other apps read, too: Finder, the desktop app, other editors)
            Section("XMP Files beside the Originals") {
                Button("Save to Files", systemImage: "square.and.arrow.down") { Task { await exchange(.saveInfoToFiles(of: ids)) } }
                Button("Read from Files…", systemImage: "arrow.up.doc") { reading = true }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .accessibilityLabel("Presets and More")
        .accessibilityIdentifier("info-menu")
        .task { await load() }
        .alert("New Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { name = "" }
            Button("Save") {
                let new = name.trimmingCharacters(in: .whitespaces)
                name = ""
                if !new.isEmpty { change(.saveInfoPreset(new)) }
            }
        } message: {
            Text("Keeps the creator, copyright and place of the active photo, to use on others. A preset of the same name is replaced.")
        }
        .sheet(isPresented: $showsKeywords) { KeywordManagerSheet() }
        .confirmationDialog("Read Metadata from Files?", isPresented: $reading, titleVisibility: .visible) {
            Button("Read") { Task { await exchange(.readInfoFromFiles(of: ids)) } }
        } message: {
            Text("Information, ratings and edits in the files replace those here. You can undo it.")
        }
        .alert("XMP Files", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") {} } message: { Text(outcome ?? "") }
        .sheet(isPresented: $showsAll) { if let id = ids.first { AllMetadataView(photo: id) } }
    }

    private func exchange(_ call: Call) async {
        guard let done = await library.ask(call, as: Files.self) else { return }
        guard !done.failed.isEmpty else {
            outcome = done.written.map { counted("Saved: ^[\($0.count) XMP file](inflect: true).") } ?? String(localized: "The files were read.")
            return
        }
        let reasons = Set(done.failed.map(\.error)).sorted().prefix(3).joined(separator: "\n")
        library.failure = String(localized: "Left out: \(done.failed.count) of \(ids.count).\n\(reasons)")
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func load() async { presets = await library.ask(.infoPresets, as: [Preset].self)?.map(\.name) ?? [] }
}

private struct InfoTexts: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library

    var body: some View {
        PanelSection(String(localized: "Description"), id: "info.text", isOpen: true) {
            fields([("title", "Title"), ("caption", "Caption"), ("altText", "Description for Screen Readers")])
        }
        PanelSection(String(localized: "Copyright"), id: "info.rights") {
            fields([("creator", "Creator"), ("copyright", "Copyright")])
            status
            fields([("usageTerms", "Usage Terms"), ("copyrightUrl", "Copyright Web Address")])
        }
    }

    private func fields(_ list: [(String, LocalizedStringResource)]) -> some View {
        ForEach(list, id: \.0) { id, title in
            if let field = info.texts.first(where: { $0.id == id }) { InfoTextField(title: String(localized: title), field: field, ids: ids) }
        }
    }

    @ViewBuilder private var status: some View {
        if let field = info.texts.first(where: { $0.id == "copyrightStatus" }) {
            LabeledContent("Status") {
                Picker("Status", selection: Binding { field.mixed ? "mixed" : field.value } set: { library.run(.setInfo(field.id, to: JSON($0), of: ids)) }) {
                    if field.mixed { Text("Mixed").tag("mixed") }
                    Text("Not Stated").tag("unknown")
                    Text("Copyrighted").tag("copyrighted")
                    Text("Public Domain").tag("publicDomain")
                }
            }
            .font(.subheadline)
            .frame(minHeight: Design.row)
        }
    }
}

/// Writes what was typed when the field is left. A mixed value stays unless something is typed.
struct InfoTextField: View {
    let title: String
    let field: InfoField
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var draft: InfoDraft
    @FocusState private var focused: Bool

    init(title: String, field: InfoField, ids: [UInt64]) {
        self.title = title
        self.field = field
        self.ids = ids
        _draft = State(initialValue: InfoDraft(field))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Design.quiet).accessibilityHidden(true)
            TextField(title, text: $draft.text, prompt: Text(field.mixed ? "Mixed" : ""), axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .accessibilityLabel(title)
                .accessibilityIdentifier("info-\(field.id)")
                .contextMenu {
                    if field.mixed || !field.value.isEmpty {
                        Button("Clear", systemImage: "xmark", role: .destructive) { library.run(.setInfo(field.id, to: "", of: ids)) }
                    }
                }
        }
        .padding(.vertical, 4)
        .onChange(of: field) { _, new in if !focused { draft = InfoDraft(new) } }
        .onChange(of: focused) { _, now in if !now { save() } }
        // (return ends a title; a caption can have more lines)
        .onChange(of: draft.text) { _, text in
            guard field.id != "caption", field.id != "extendedDescription", text.contains("\n") else { return }
            draft.text = text.replacing("\n", with: "")
            focused = false
        }
        .onDisappear(perform: save)
    }

    private func save() {
        guard let change = draft.change else { return }
        draft = InfoDraft(InfoField(id: field.id, value: change, mixed: false))
        library.run(.setInfo(field.id, to: JSON(change), of: ids))
    }
}

/// What the camera wrote, as rows; equal values once, others as mixed.
private struct CameraSection: View {
    let info: PhotoInfo
    let ids: [UInt64]

    var body: some View {
        PanelSection(String(localized: "Camera and File"), id: "info.camera", isOpen: true) {
            ForEach(info.facts.filter { $0.mixed || !$0.value.isEmpty }, id: \.id) { fact in
                LabeledContent {
                    Text(fact.mixed ? String(localized: "Mixed") : value(fact)).textSelection(.enabled).multilineTextAlignment(.trailing)
                } label: {
                    Text(title(fact.id))
                }
                .font(.subheadline)
                .frame(minHeight: 32)
            }
        }
        PanelSection(String(localized: "Film"), id: "info.film") {
            ForEach(info.texts.filter { $0.id.hasPrefix("film") }, id: \.id) { field in
                InfoTextField(title: String(localized: title(field.id)), field: field, ids: ids)
            }
        }
    }

    private func value(_ fact: InfoField) -> String {
        fact.id == "bytes" ? (Int64(fact.value) ?? 0).formatted(.byteCount(style: .file)) : fact.value
    }

    private func title(_ id: String) -> LocalizedStringResource {
        switch id {
        case "file": "File"
        case "format": "Format"
        case "size": "Size"
        case "bytes": "File Size"
        case "camera": "Camera"
        case "lens": "Lens"
        case "focalLength": "Focal Length"
        case "aperture": "Aperture"
        case "shutter": "Shutter Speed"
        case "iso": "Sensitivity"
        case "bias": "Exposure Correction"
        case "filmStock": "Film"
        case "filmCamera": "Film Camera"
        default: "Film Lens"
        }
    }
}

/// `photo.fujiRecipe`.
nonisolated struct FilmRecipe: Decodable, Equatable, Sendable {
    nonisolated struct Line: Decodable, Equatable, Sendable { let tag: Int; let label: String; let value: String }
    let present: Bool
    let text: String?
    let lines: [Line]?
}

/// The film simulation and what else was set in a Fujifilm camera. Nothing for other photos.
struct RecipeSection: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @State private var recipe: FilmRecipe?

    var body: some View {
        // (a stack, not a group: an empty group has nothing the task below could run on)
        VStack(spacing: 0) {
            if let recipe, let lines = recipe.lines {
                PanelSection(String(localized: "Fujifilm Recipe"), id: "info.recipe", isOpen: true) {
                    ForEach(lines, id: \.tag) { line in
                        LabeledContent(line.label, value: line.value).font(.subheadline).frame(minHeight: 32).textSelection(.enabled)
                    }
                    if let text = recipe.text {
                        Button("Copy Recipe", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                            .font(.subheadline).frame(minHeight: Design.row)
                    }
                }
            }
        }
        // (only a hint: a photo whose original is away has its other information)
        .task(id: photo) { recipe = try? await library.engine?.ask(.filmRecipe(of: photo), as: FilmRecipe.self) }
    }
}

/// Every tag in the file and the library, to look things up.
private struct AllMetadataView: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var all: Everything?
    @State private var search = ""

    private nonisolated struct Tag: Decodable, Sendable { let group: String?; let name: String; let value: String }
    private nonisolated struct Everything: Decodable, Sendable { let catalog: [Tag]; let exif: [Tag]; let xmp: [Tag]; let note: String? }

    var body: some View {
        NavigationStack {
            List {
                if let all {
                    if let note = all.note { Label(note, systemImage: "exclamationmark.triangle") }
                    section("Library", all.catalog)
                    section("Camera", all.exif)
                    section("XMP", all.xmp)
                }
            }
            .overlay { if all == nil { ProgressView() } }
            .searchable(text: $search)
            .navigationTitle("All Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            all = await library.ask(.allInfo(of: photo))
            if all == nil { dismiss() }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, _ tags: [Tag]) -> some View {
        let found = search.isEmpty ? tags : tags.filter { $0.name.localizedStandardContains(search) || $0.value.localizedStandardContains(search) }
        if !found.isEmpty {
            Section(title) {
                ForEach(Array(found.enumerated()), id: \.offset) { _, tag in
                    LabeledContent(tag.name) { Text(tag.value).textSelection(.enabled) }
                }
            }
        }
    }
}
