import SwiftUI
import UniformTypeIdentifiers

/// What happens to the photos while they are imported.
struct ImportOptionsView: View {
    @Environment(ImportModel.self) private var importer
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var choosingBackup = false
    @State private var presets: [Preset] = []
    @State private var metadata: [MetadataPreset] = []
    @State private var addingMetadata = false
    @State private var saved = ImportChoices.presets
    @State private var naming = false
    @State private var newName = ""

    private nonisolated struct Preset: Decodable, Identifiable { let id: String; let name: String; let group: String }
    private nonisolated struct MetadataPreset: Decodable, Identifiable { let name: String; var id: String { name } }

    var body: some View {
        @Bindable var importer = importer
        NavigationStack {
            Form {
                importPresets
                Section("Files") {
                    NameTemplateField(
                        title: "File names stay as they are", template: $importer.choices.rename,
                        file: importer.shots.first.map { ($0.name, $0.files[0].captured) }, start: Int(importer.choices.renameStart))
                    if !importer.choices.rename.isEmpty { NumberField(title: "First Number", value: $importer.choices.renameStart, range: 1...999_999) }
                    if importer.choices.usesEvent { TextField("Event", text: $importer.choices.event) }
                    Picker("Folders", selection: $importer.choices.folders) {
                        Text("Year and Day").tag(ImportChoices.Folders.date)
                        Text("Year and Month").tag(ImportChoices.Folders.month)
                        Text("Month").tag(ImportChoices.Folders.yearMonth)
                        Text("None").tag(ImportChoices.Folders.flat)
                    }
                }
                Section {
                    Button { choosingBackup = true } label: {
                        LabeledContent("Second Copy") { Text(importer.choices.backup?.name ?? String(localized: "Off")) }
                    }
                    .accessibilityIdentifier("import-backup")
                    if importer.choices.backup != nil { Button("No Second Copy", role: .destructive) { importer.choices.backup = nil } }
                } footer: {
                    Text("Every photo is also copied to this folder, on another drive for example, and both copies are checked.").foregroundStyle(Design.quiet)
                }
                Section("In the Library") {
                    Picker("Album", selection: $importer.choices.album) {
                        Text("None").tag(UInt64?.none)
                        ForEach(plainAlbums(library.albums)) { Text($0.name).tag(UInt64?.some($0.id)) }
                    }
                    Picker("Edit Preset", selection: $importer.choices.preset) {
                        Text("None").tag(String?.none)
                        ForEach(presets) { Text("\($0.group): \($0.name)").tag(String?.some($0.id)) }
                    }
                    Picker("Metadata Preset", selection: $importer.choices.metadataPreset) {
                        Text("None").tag(String?.none)
                        ForEach(metadata) { Text($0.name).tag(String?.some($0.name)) }
                    }
                    Button("New Metadata Preset…") { addingMetadata = true }
                    TextField("Keywords, separated by commas", text: $importer.choices.keywords)
                }
                if importer.canRemoveOriginals {
                    Section {
                        Toggle("Remove from Source After Import", isOn: $importer.choices.removesOriginals)
                            .accessibilityIdentifier("import-removes")
                    } footer: {
                        Text("Only photos whose copy was checked and is in the library are removed. You are asked again before the import starts.").foregroundStyle(Design.quiet)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Import Options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            presets = await library.ask(.developPresets) ?? []
            metadata = await library.ask(.metadataPresets) ?? []
        }
        .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.folder]) { picked in
            guard case .success(let url) = picked else { return }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            importer.choices.backup = SavedFolder(url)
        }
        .sheet(isPresented: $addingMetadata) {
            NewMetadataPreset { name in
                importer.choices.metadataPreset = name
                Task { metadata = await library.ask(.metadataPresets) ?? [] }
            }
        }
    }

    private var importPresets: some View {
        Section {
            Menu {
                ForEach(saved.keys.sorted(), id: \.self) { name in
                    Button { if let choices = saved[name] { importer.choices = choices } } label: {
                        if saved[name] == importer.choices { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                LabeledContent("Import Preset") { Text(saved.keys.sorted().first { saved[$0] == importer.choices } ?? String(localized: "None")) }
            }
            .disabled(saved.isEmpty)
            .accessibilityIdentifier("import-preset")
            Button("Save as Import Preset…") {
                newName = ""
                naming = true
            }
            .accessibilityIdentifier("import-preset-save")
            if !saved.isEmpty {
                RowMenu(title: "Delete Import Preset") {
                    ForEach(saved.keys.sorted(), id: \.self) { name in
                        Button(name, role: .destructive) {
                            ImportChoices.presets[name] = nil
                            saved = ImportChoices.presets
                        }
                    }
                }
            }
        } footer: {
            Text("The choices below are remembered for “\(importer.sourceName)”. A preset uses them for any source.").foregroundStyle(Design.quiet)
        }
        .alert("Save Import Preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                ImportChoices.presets[newName.trimmingCharacters(in: .whitespaces)] = importer.choices
                saved = ImportChoices.presets
            }
            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            Text("A preset of the same name is replaced.")
        }
    }

    /// Photos can be put only into plain albums.
    private func plainAlbums(_ albums: [Album]) -> [Album] {
        albums.flatMap { $0.folder ? plainAlbums($0.children) : $0.smart == true || $0.rules.map({ $0 != .null }) == true ? [] : [$0] }
    }
}

private struct NewMetadataPreset: View {
    let done: (String) -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var fields: [String: String] = [:]

    private static let titles: [(key: String, title: LocalizedStringKey)] = [
        ("creator", "Creator"), ("copyright", "Copyright"), ("usageTerms", "Usage Terms"), ("copyrightUrl", "Copyright Web Page"),
        ("title", "Title"), ("caption", "Caption"), ("location", "Place"), ("city", "City"), ("state", "State or Province"), ("country", "Country"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                TextField("Preset Name", text: $name)
                Section {
                    ForEach(Self.titles, id: \.key) { field in
                        TextField(field.title, text: Binding { fields[field.key] ?? "" } set: { fields[field.key] = $0 })
                    }
                } footer: {
                    Text("Empty fields leave what the photo says.").foregroundStyle(Design.quiet)
                }
            }
            .navigationTitle("New Metadata Preset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let given = fields.filter { !$0.value.isEmpty }.mapValues { JSON($0) }
                            guard await library.ask(.saveMetadataPreset(name, given), as: JSON.self) != nil else { return }
                            done(name)
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || fields.allSatisfy(\.value.isEmpty))
                }
            }
        }
    }
}
