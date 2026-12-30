import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// A keyword and those inside it.
nonisolated struct KeywordNode: Decodable, Identifiable, Hashable, Sendable {
    let name: String
    /// `a|b` is `b` inside `a`.
    let path: String
    let count: Int
    let children: [KeywordNode]
    var id: String { path }
    /// This one and all inside it.
    var all: [KeywordNode] { [self] + children.flatMap(\.all) }
}

/// The library's keyword list as a tree: create, nest, merge, clean up, bring in and hand on.
struct KeywordManagerView: View {
    /// Shows a keyword's photos; `nil` where there is no grid to go to.
    var showPhotos: (() -> Void)?
    @Environment(LibraryModel.self) private var library
    @State private var tree: [KeywordNode]?
    @State private var marks = KeywordMarks(shortcut: [], parent: nil)
    @State private var search = ""
    @State private var open: Set<String> = []
    @State private var chosen: Set<String> = []
    @State private var isChoosing = false
    @State private var creating: Creating?
    @State private var name = ""
    @State private var editing: KeywordNode?
    @State private var target: Target?
    @State private var deleting: [KeywordNode] = []
    @State private var purging = false
    @State private var importing = false
    @State private var exported: TextFile?
    @State private var outcome: String?
    @State private var showsSets = false
    /// A new keyword, which the list scrolls to.
    @State private var created: String?

    private struct Creating { let parent: String? }
    /// Keywords that need another one chosen: to go into it, or to become it.
    private struct Target: Identifiable { let keywords: [String]; let merges: Bool; var id: Bool { merges } }

    private var all: [KeywordNode] { tree?.flatMap(\.all) ?? [] }

    // (on their own: Xcode 26.3 gives up on the whole body otherwise)
    private var creatingTitle: LocalizedStringKey {
        guard let parent = creating?.parent else { return "New Keyword" }
        return "New Keyword in “\(Keywords.shown(parent))”"
    }

    /// Every keyword except those being moved and what is inside them.
    private func places(for target: Target) -> [KeywordNode] {
        all.filter { candidate in !target.keywords.contains { candidate.path == $0 || candidate.path.hasPrefix($0 + "|") } }
    }

    var body: some View {
        ScrollViewReader { list in
            List(selection: $chosen) {
                if !search.isEmpty {
                    ForEach(all.filter { $0.name.localizedStandardContains(search) }) { row($0, title: Keywords.shown($0.path)) }
                } else {
                    ForEach(tree ?? []) { KeywordBranch(node: $0, open: $open) { row($0, title: $0.name) } }
                }
            }
            .onChange(of: created) { if let created { withAnimation { list.scrollTo(created, anchor: .center) } } }
        }
        .environment(\.editMode, .constant(isChoosing ? .active : .inactive))
        .overlay { placeholder }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle("Keywords")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: library.history) { await load() }
        .alert(creatingTitle, isPresented: Binding { creating != nil } set: { if !$0 { creating = nil } }) {
            TextField("Name", text: $name).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .sheet(item: $editing) { KeywordForm(keyword: $0.path, isShortcut: marks.shortcut.contains($0.path), shortcut: marks.shortcut) { Task { await load() } } }
        .sheet(item: $target) { target in
            KeywordChooser(
                title: target.merges ? "Merge Into" : "Move Into", keywords: places(for: target),
                offersTop: !target.merges
            ) { place in
                if target.merges { if let place { change(.mergeKeywords(target.keywords, into: place)) } } else { change(.moveKeywords(target.keywords, into: place)) }
            }
        }
        .sheet(isPresented: $showsSets) { KeywordSetsView() }
        .confirmationDialog(
            deleting.count == 1 ? "Delete “\(deleting[0].name)”?" : "Delete \(deleting.count) Keywords?",
            isPresented: Binding { !deleting.isEmpty } set: { if !$0 { deleting = [] } }, titleVisibility: .visible, presenting: deleting
        ) { keywords in
            Button("Delete", role: .destructive) { change(.deleteKeywords(keywords.map(\.path))) }
        } message: { keywords in
            Text("Keywords inside go too. They are taken from ^[\(keywords.map(\.count).reduce(0, +)) photo](inflect: true). You can undo it.")
        }
        .confirmationDialog("Remove Unused Keywords?", isPresented: $purging, titleVisibility: .visible) {
            Button("Remove ^[\(unused) Keyword](inflect: true)", role: .destructive) { change(.removeUnusedKeywords) }
        } message: {
            Text("They are taken off the list because no photo has them. You can undo it.")
        }
        .alert("Keywords", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") {} } message: { Text(outcome ?? "") }
        .fileExporter(isPresented: Binding { exported != nil } set: { if !$0 { exported = nil } }, document: exported, contentType: .plainText, defaultFilename: String(localized: "Keywords")) { result in
            if case .failure(let error) = result { library.failure = error.localizedDescription }
        }
        // (a view of its own: one view holds one importer or exporter)
        .background { Color.clear.fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .commaSeparatedText]) { read($0) } }
    }

    private var unused: Int { all.count { $0.count == 0 } }

    @ViewBuilder private var placeholder: some View {
        if tree == nil {
            ProgressView()
        } else if all.isEmpty {
            ContentUnavailableView("No Keywords", systemImage: "tag", description: Text("Add keywords to photos in Info, or import a list."))
        } else if !search.isEmpty, !all.contains(where: { $0.name.localizedStandardContains(search) }) {
            ContentUnavailableView.search(text: search)
        }
    }

    private func row(_ node: KeywordNode, title: String) -> some View {
        Button { editing = node } label: {
            HStack {
                Text(title).lineLimit(2)
                if marks.parent == node.path { Image(systemName: "tray.and.arrow.down").foregroundStyle(Design.quiet).accessibilityLabel("New keywords go inside") }
                if marks.shortcut.contains(node.path) { Image(systemName: "star.fill").foregroundStyle(Design.quiet).accessibilityLabel("Favorite") }
                Spacer()
                Text(node.count, format: .number).foregroundStyle(Design.quiet).monospacedDigit().accessibilityLabel(counted("^[\(node.count) photo](inflect: true)"))
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .tag(node.path)
        .id(node.path)
        .accessibilityIdentifier("keyword-\(node.path)")
        .swipeActions(edge: .trailing) { Button("Delete", systemImage: "trash", role: .destructive) { deleting = [node] } }
        .contextMenu { menu(node) }
    }

    @ViewBuilder private func menu(_ node: KeywordNode) -> some View {
        let selected = library.state.selection.ids
        Button("Edit…", systemImage: "pencil") { editing = node }
        Button("New Keyword Inside…", systemImage: "plus") { ask(inside: node.path) }
        if let showPhotos, node.count > 0 {
            Button("Show Photos", systemImage: "photo.on.rectangle") {
                library.run(.showKeyword(node.path))
                showPhotos()
            }
        }
        if !selected.isEmpty { Button("Add to \(selected.count) Selected Photos", systemImage: "tag") { change(.addKeywords([node.path], to: selected)) } }
        Section {
            Button("Move Into…", systemImage: "folder") { target = Target(keywords: [node.path], merges: false) }
            Button("Merge Into…", systemImage: "arrow.triangle.merge") { target = Target(keywords: [node.path], merges: true) }
            Toggle("Put New Keywords Inside", systemImage: "tray.and.arrow.down", isOn: Binding { marks.parent == node.path } set: { change(.putNewKeywords(inside: $0 ? node.path : nil)) })
        }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = [node] }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if !isChoosing {
                Button("New Keyword", systemImage: "plus") { ask(inside: marks.parent) }.accessibilityIdentifier("keyword-new")
                Menu("More", systemImage: "ellipsis") {
                    Button("Keyword Sets…", systemImage: "square.grid.3x3") { showsSets = true }
                    Section {
                        Button("Import List…", systemImage: "square.and.arrow.down") { importing = true }
                        Button("Export List…", systemImage: "square.and.arrow.up") { Task { await export() } }.disabled(all.isEmpty)
                    }
                    Button("Remove Unused Keywords…", systemImage: "sparkles") { purging = true }.disabled(unused == 0)
                }
                .accessibilityIdentifier("keyword-more")
            }
            Button(isChoosing ? "Done" : "Select") {
                isChoosing.toggle()
                chosen = []
            }
            .disabled(all.isEmpty)
        }
        if isChoosing {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Move…") { target = Target(keywords: chosen.sorted(), merges: false) }.disabled(chosen.isEmpty)
                Spacer()
                Button("Merge…") { target = Target(keywords: chosen.sorted(), merges: true) }.disabled(chosen.isEmpty)
                Spacer()
                Button("Delete…", role: .destructive) { deleting = all.filter { chosen.contains($0.path) } }.disabled(chosen.isEmpty)
            }
        }
    }

    // MARK: Changes

    private func ask(inside parent: String?) {
        name = ""
        creating = Creating(parent: parent)
    }

    private func create() {
        guard let creating else { return }
        if let parent = creating.parent { open.insert(parent) }
        let name = name.trimmingCharacters(in: .whitespaces)
        created = nil
        Task {
            await library.run(.createKeyword(name, inside: creating.parent)).value
            await load()
            created = [creating.parent, name].compactMap(\.self).joined(separator: "|")
        }
    }

    private func change(_ call: Call) {
        chosen = []
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func load() async {
        guard let engine = library.engine else { return }
        await library.report {
            let new = try await engine.ask(.keywordTree, as: [KeywordNode].self)
            (tree, marks) = (new, try await engine.keywordMarks())
        }
    }

    private nonisolated struct Exported: Decodable, Sendable { let text: String?; let keywords: Int; let unwritable: [String]? }
    private nonisolated struct Imported: Decodable, Sendable { let added: Int; let updated: Int }

    private func export() async {
        guard let list = await library.ask(.exportKeywords, as: Exported.self), let text = list.text else { return }
        exported = TextFile(text: text)
        if let lost = list.unwritable, !lost.isEmpty { outcome = String(localized: "The file format cannot hold these, so they are left out: \(lost.map(Keywords.shown).formatted())") }
    }

    private func read(_ picked: Result<URL, any Error>) {
        Task {
            await library.report {
                let file = try picked.get()
                let text = try await Task.detached {
                    let access = file.startAccessingSecurityScopedResource()
                    defer { if access { file.stopAccessingSecurityScopedResource() } }
                    return try String(contentsOf: file, encoding: .utf8)
                }.value
                guard let done = try await library.engine?.ask(.importKeywords(text), as: Imported.self) else { return }
                outcome = counted("Added: ^[\(done.added) keyword](inflect: true). Known ones with new synonyms: \(done.updated).")
            }
            await load()
        }
    }
}

/// A row, and those inside it when it is open.
private struct KeywordBranch<Row: View>: View {
    let node: KeywordNode
    @Binding var open: Set<String>
    @ViewBuilder let row: (KeywordNode) -> Row

    var body: some View {
        if node.children.isEmpty {
            row(node)
        } else {
            DisclosureGroup(isExpanded: Binding { open.contains(node.path) } set: { if $0 { open.insert(node.path) } else { open.remove(node.path) } }) {
                ForEach(node.children) { KeywordBranch(node: $0, open: $open, row: row) }
            } label: {
                row(node)
            }
        }
    }
}

/// The manager in a sheet of its own.
struct KeywordManagerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            KeywordManagerView { dismiss() }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationSizing(.page)
    }
}

/// `keyword.info`: how one keyword is written into exported files.
private nonisolated struct KeywordDetails: Decodable, Equatable, Sendable {
    let path: String
    let count: Int
    var synonyms: [String]
    var includeOnExport: Bool
    var exportContaining: Bool
    var exportSynonyms: Bool
    var person: Bool
}

private struct KeywordForm: View {
    let keyword: String
    @State var isShortcut: Bool
    let shortcut: [String]
    let done: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var details: KeywordDetails?
    @State private var name = ""
    @State private var synonyms = ""

    var body: some View {
        NavigationStack {
            Form {
                if let details {
                    let bound = Binding { self.details ?? details } set: { self.details = $0 }
                    Section {
                        TextField("Name", text: $name).accessibilityIdentifier("keyword-name")
                        if let parent = Self.parent(of: keyword) { LabeledContent("Inside", value: Keywords.shown(parent)) }
                        LabeledContent("Photos", value: details.count, format: .number)
                    }
                    Section {
                        TextField("Synonyms", text: $synonyms, axis: .vertical).lineLimit(1...5).accessibilityIdentifier("keyword-synonyms")
                    } header: {
                        Text("Synonyms")
                    } footer: {
                        Text("Other words for it, with commas between them. Searches find the photos by these too.").foregroundStyle(Design.quiet)
                    }
                    Section("In Exported Photos") {
                        Toggle("Write This Keyword", isOn: bound.includeOnExport)
                        Toggle("Write the Keywords Around It", isOn: bound.exportContaining).disabled(!details.includeOnExport)
                        Toggle("Write Its Synonyms", isOn: bound.exportSynonyms).disabled(!details.includeOnExport)
                    }
                    Section {
                        Toggle("Names a Person", isOn: bound.person)
                        Toggle("Favorite", isOn: $isShortcut)
                    } footer: {
                        Text("One button in Info gives photos all favorite keywords together.").foregroundStyle(Design.quiet)
                    }
                }
            }
            .overlay { if details == nil { ProgressView() } }
            .navigationTitle(Keywords.shown(keyword))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(details == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("keyword-save")
                }
            }
        }
        .task {
            details = await library.ask(.keywordInfo(keyword))
            guard let details else { return dismiss() }
            name = keyword.split(separator: "|").last.map(String.init) ?? keyword
            synonyms = details.synonyms.joined(separator: ", ")
        }
    }

    static func parent(of keyword: String) -> String? { keyword.lastIndex(of: "|").map { String(keyword[..<$0]) } }

    private func save() async {
        guard let details else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        var saved = false
        await library.report {
            try await library.engine?.run(.editKeyword(keyword, [
                "name": JSON(name), "synonyms": JSON(synonyms.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }),
                "includeOnExport": JSON(details.includeOnExport), "exportContaining": JSON(details.exportContaining),
                "exportSynonyms": JSON(details.exportSynonyms), "person": JSON(details.person),
            ]))
            let path = [Self.parent(of: keyword), name].compactMap(\.self).joined(separator: "|")
            let others = shortcut.filter { $0 != keyword }
            if isShortcut != shortcut.contains(keyword) { try await library.engine?.run(.setKeywordShortcut(isShortcut ? others + [path] : others)) }
            saved = true
        }
        done()
        if saved { dismiss() }
    }
}

/// Picks a keyword; `nil`: the top level.
struct KeywordChooser: View {
    let title: LocalizedStringKey
    let keywords: [KeywordNode]
    let offersTop: Bool
    let done: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                if offersTop, search.isEmpty { Button { finish(nil) } label: { Label("Top Level", systemImage: "arrow.up.to.line") } }
                ForEach(keywords.filter { search.isEmpty || $0.path.localizedStandardContains(search) }) { keyword in
                    Button(Keywords.shown(keyword.path)) { finish(keyword.path) }.foregroundStyle(.primary)
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func finish(_ keyword: String?) {
        done(keyword)
        dismiss()
    }
}

/// A text to hand to Files.
nonisolated struct TextFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    var text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
