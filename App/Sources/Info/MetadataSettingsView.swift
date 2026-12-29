import LightCraftBridge
import SwiftUI

/// Settings: what is written beside the photos, the keyword list, place names and faces.
struct MetadataSettingsView: View {
    @Environment(LibraryModel.self) private var library
    @State private var sidecars: Sidecars?
    @State private var names: PlaceNames?
    @State private var people: PeopleModel?
    @State private var outcome: String?
    @State private var showsSets = false
    @State private var choosesModel = false
    @State private var modelFile: ModelFile?
    @State private var lenses = 0
    /// Photos looked at so far, while lens profiles are looked up again.
    @State private var lookedUp: Int?

    private struct ModelFile: Identifiable { let url: URL; let inspected: PeopleModel.Inspected; var id: URL { url } }
    private nonisolated struct LensDatabase: Decodable, Sendable { let lenses: Int }
    private nonisolated struct Relooked: Decodable, Sendable { let found: [UInt64] }
    private nonisolated struct Page: Decodable, Sendable {
        nonisolated struct Row: Decodable, Sendable { let id: UInt64 }
        let total: Int
        let photos: [Row]
    }

    /// `library.xmpPreferences`.
    private nonisolated struct Sidecars: Decodable, Sendable { let autoWrite: Bool; let naming: String; let regionFrame: String }
    private nonisolated struct Waiting: Decodable, Sendable { let written: Int; let waiting: Int }
    private nonisolated struct PlaceNames: Decodable, Sendable { let downloaded: Bool; let bytes: Int64?; let downloading: Bool?; let lastError: String? }

    var body: some View {
        Form {
            if let sidecars { files(sidecars) }
            Section("Keywords") {
                NavigationLink("Manage Keywords") { KeywordManagerView() }.accessibilityIdentifier("settings-keywords")
                Button("Keyword Sets…") { showsSets = true }
            }
            faces
            places
            focus
            if lenses > 0 { lensProfiles }
        }
        .navigationTitle("Metadata")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            sidecars = await library.ask(.sidecarSettings)
            lenses = await library.ask(.lensDatabase, as: LensDatabase.self)?.lenses ?? 0
            let model = PeopleModel(library: library)
            await model.refresh()
            people = model
        }
        .task(id: names?.downloading) { await watchNames() }
        .sheet(isPresented: $showsSets) { KeywordSetsView() }
        .fileImporter(isPresented: $choosesModel, allowedContentTypes: [.data]) { picked in
            guard case .success(let file) = picked, let people else { return }
            Task { if let (copy, found) = await people.inspect(file) { modelFile = ModelFile(url: copy, inspected: found) } }
        }
        .sheet(item: $modelFile) { file in
            if let people { FaceModelFile(file: file.url, inspected: file.inspected, people: people) }
        }
        .alert("Metadata", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") {} } message: { Text(outcome ?? "") }
    }

    private func files(_ now: Sidecars) -> some View {
        Section {
            Toggle("Save Changes Automatically", isOn: Binding { now.autoWrite } set: { set("autoWrite", JSON($0)) }).accessibilityIdentifier("sidecars-auto")
            Picker("File Name", selection: Binding { now.naming } set: { set("naming", JSON($0)) }) {
                Text(verbatim: "IMG_1.xmp").tag("stem")
                Text(verbatim: "IMG_1.CR3.xmp").tag("full")
            }
            Picker("Face Boxes in Files", selection: Binding { now.regionFrame } set: { set("regionFrame", JSON($0)) }) {
                Text("Detect Rotation").tag("detect")
                Text("Never Rotated").tag("stored")
            }
            Button("Save Waiting Files Now") {
                Task {
                    guard let done = await library.ask(.writeWaitingSidecars, as: Waiting.self) else { return }
                    outcome = done.written + done.waiting == 0
                        ? String(localized: "No files are waiting.") : String(localized: "Saved: \(done.written). Still waiting for their drive: \(done.waiting).")
                }
            }
        } header: {
            Text("XMP Files")
        } footer: {
            Text("Information and edits are kept in the library. An XMP file beside each original also gives them to the desktop app and other editors. Files on a drive that is away are saved when it is back.").foregroundStyle(Design.quiet)
        }
    }

    private func set(_ key: String, _ value: JSON) {
        Task { if let new = await library.ask(.setSidecars(key, to: value), as: Sidecars.self) { sidecars = new } }
    }

    @ViewBuilder private var faces: some View {
        if let people, let models = people.models {
            Section {
                let installed = models.models.filter(\.installed)
                Toggle("Recognize Faces", isOn: Binding { models.enabled } set: { on in Task { await people.recognize(on) } })
                    .disabled(!models.enabled && !installed.contains { !$0.isDetector })
                ForEach(installed) { model in
                    HStack {
                        if !model.isDetector, installed.count(where: { !$0.isDetector }) > 1 {
                            Button("Use \(model.name)", systemImage: model.selected ? "checkmark.circle.fill" : "circle") { Task { await people.use(model) } }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .accessibilityAddTraits(model.selected ? .isSelected : [])
                        }
                        LabeledContent(model.name, value: model.sizeBytes.formatted(.byteCount(style: .file)))
                    }
                        .swipeActions { Button("Delete", role: .destructive) { Task { await people.remove(model) } } }
                        .contextMenu { Button("Delete Model", systemImage: "trash", role: .destructive) { Task { await people.remove(model) } } }
                }
                Button("Add a Model File…") { choosesModel = true }.accessibilityIdentifier("faces-file")
            } header: {
                Text("People")
            } footer: {
                Text(models.models.contains { !$0.isDetector && $0.installed } ? "All of it happens on this iPad." : "Set this up in People, where the models and their terms are shown.").foregroundStyle(Design.quiet)
            }
        }
    }

    private var places: some View {
        Section {
            if names?.downloading == true {
                HStack { Text("Downloading…"); Spacer(); ProgressView() }
            } else if names?.downloaded == true {
                LabeledContent("Place Names", value: (names?.bytes ?? 0).formatted(.byteCount(style: .file)))
            } else {
                Button("Download Place Names (3 MB)") {
                    Task {
                        await library.run(.downloadPlaceNames).value
                        names = await library.ask(.placeNames)
                    }
                }
            }
        } header: {
            Text("Places")
        } footer: {
            Text("Towns by GeoNames, CC BY 4.0. With them Info and the map fill in town and country without sending your photos’ places anywhere.").foregroundStyle(Design.quiet)
        }
    }

    private var focus: some View {
        Section {
            if let task = library.tasks.first(where: { $0.kind == "focus" }) {
                ProgressView(value: task.total > 0 ? Double(min(task.done, task.total)) / Double(task.total) : nil) { Text("Reading focus points…") }
            } else {
                Button("Read Focus Points") { library.run(.readFocusPoints) }
            }
        } header: {
            Text("Focus")
        } footer: {
            Text("For photos imported before LightCraft read where the camera had focused. Only some cameras write it.").foregroundStyle(Design.quiet)
        }
    }

    private var lensProfiles: some View {
        Section {
            if let lookedUp {
                ProgressView { Text("Looking up lens profiles… \(lookedUp)") }
            } else {
                Button("Look Up Lens Profiles Again") { Task { await lookUpLenses() } }.accessibilityIdentifier("lenses-again")
            }
        } header: {
            Text("Lenses")
        } footer: {
            Text("For photos imported before the lens list was downloaded. Photos that have a profile keep it. The correction is switched on only for photos you have not edited.").foregroundStyle(Design.quiet)
        }
    }

    /// A few photos at a time, so the app can be used meanwhile.
    private func lookUpLenses() async {
        lookedUp = 0
        defer { lookedUp = nil }
        var (found, total) = (0, 1)
        while let done = lookedUp, done < total {
            guard !Task.isCancelled, let page = await library.ask(.everyPhoto(from: done, 20), as: Page.self), !page.photos.isEmpty,
                  let new = await library.ask(.lookUpLenses(of: page.photos.map(\.id)), as: Relooked.self) else { break }
            found += new.found.count
            (lookedUp, total) = (done + page.photos.count, page.total)
        }
        guard library.failure == nil else { return }
        outcome = found == 0 ? String(localized: "No more photos have a lens profile now.") : counted("New lens profiles: ^[\(found) photo](inflect: true).")
    }

    private func watchNames() async {
        names = await library.ask(.placeNames)
        while names?.downloading == true, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            names = await library.ask(.placeNames)
        }
        if let error = names?.lastError, names?.downloaded == false { library.failure = error }
    }
}
