import LightCraftBridge
import SwiftUI

/// Everyone in the library, and the faces that have no name yet.
struct PeopleView: View {
    @State private var model: PeopleModel
    @Environment(LibraryModel.self) private var library
    @State private var chosen: Set<Face> = []
    @State private var naming = false
    @State private var choosesModel = false
    @State private var showsHidden = false
    /// Shows a person's photos in the grid; the view that opened this one leaves it.
    let showPhotos: () -> Void

    init(library: LibraryModel, showPhotos: @escaping () -> Void) {
        _model = State(initialValue: PeopleModel(library: library))
        self.showPhotos = showPhotos
    }

    private let columns = [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let models = model.models, !models.isReady { FaceSetup(models: models) }
                if let progress = model.progress, progress.pendingPhotos > 0 {
                    ProgressView { Text("Looking for faces. ^[\(progress.pendingPhotos) photo](inflect: true) to go. This pauses when the device is hot or its battery is low.") }
                        .frame(maxWidth: .infinity)
                }
                if !model.shown.isEmpty || showsHidden { peopleGrid }
                if let unnamed = model.unnamed, !unnamed.faces.isEmpty { unnamedGrid(unnamed) }
                if model.people.isEmpty, model.unnamed?.faces.isEmpty != false, model.models?.isReady == true, model.progress?.pendingPhotos == 0 {
                    ContentUnavailableView("No Faces Found", systemImage: "person.crop.square", description: Text("Faces in your photos appear here."))
                }
            }
            .padding()
        }
        .remembersScroll("people", isReady: model.unnamed != nil && model.progress != nil)
        .navigationTitle("People")
        .environment(model)
        .task { await model.watch() }
        .toolbar {
            if !model.hidden.isEmpty {
                ToolbarItem { Toggle("Show Hidden People", systemImage: showsHidden ? "eye" : "eye.slash", isOn: $showsHidden) }
            }
            if model.models?.isReady == true {
                ToolbarItem { Button("Recognition Model…", systemImage: "brain") { choosesModel = true }.accessibilityIdentifier("faces-model") }
            }
        }
        .safeAreaInset(edge: .bottom) { if !chosen.isEmpty { chosenBar } }
        .sheet(isPresented: $choosesModel) { if let models = model.models { FaceModelTerms(models: models).environment(model) } }
        .sheet(isPresented: $naming) {
            NamePicker(title: "Name ^[\(chosen.count) Face](inflect: true)", suggested: Array(chosen).compactMap { $0.suggestion?.name }.first) { name in
                let faces = Array(chosen)
                chosen = []
                Task { await model.name(faces, name) }
            }
            .environment(model)
        }
    }

    private var peopleGrid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(showsHidden ? model.people : model.shown, id: \.name) { person in
                NavigationLink {
                    PersonView(name: person.name, showPhotos: showPhotos).environment(model)
                } label: {
                    VStack(spacing: 4) {
                        FaceImage(photo: person.photo, face: person.face).clipShape(.circle)
                        Text(person.name).font(.subheadline).lineLimit(1)
                        Text("^[\(Int(person.photos)) photo](inflect: true)").font(.caption).foregroundStyle(Design.quiet)
                    }
                    .opacity(model.hidden.contains(person.name) ? 0.5 : 1)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .contextMenu {
                    let hidden = model.hidden.contains(person.name)
                    Button(hidden ? "Show" : "Hide", systemImage: hidden ? "eye" : "eye.slash") { model.hide(person.name, !hidden) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("person")
            }
        }
    }

    private func unnamedGrid(_ unnamed: PeopleModel.Unnamed) -> some View {
        VStack(alignment: .leading) {
            Text("Who Is This?").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text("Without a name: ^[\(unnamed.total) face](inflect: true). Look-alikes are next to each other: choose those of one person and name them together.")
                .font(.subheadline).foregroundStyle(Design.quiet)
            FaceGrid(faces: unnamed.faces, chosen: $chosen)
        }
    }

    private var chosenBar: some View {
        HStack {
            Button("Cancel") { chosen = [] }
            Spacer()
            Text("\(chosen.count) chosen").monospacedDigit()
            Spacer()
            Button("Name…") { naming = true }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent).accessibilityIdentifier("name-faces")
        }
        .padding()
        .frame(maxWidth: 480)
        .glassEffect(in: .rect(cornerRadius: 20))
        .padding()
    }
}

/// Faces to choose from. One with a suggestion says whom it looks like.
struct FaceGrid: View {
    let faces: [Face]
    @Binding var chosen: Set<Face>

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90, maximum: 130), spacing: 10)], spacing: 10) {
            ForEach(faces) { face in
                let isChosen = chosen.contains(face)
                Button { if isChosen { chosen.remove(face) } else { chosen.insert(face) } } label: {
                    VStack(spacing: 2) {
                        FaceImage(photo: face.photo, face: face.part)
                            .clipShape(.rect(cornerRadius: 12))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, isChosen ? Color.accentColor : .white).font(.title3).shadow(radius: 2).padding(5)
                            }
                        if let suggestion = face.suggestion { Text("\(suggestion.name)?").font(.caption).lineLimit(1) }
                    }
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityLabel(face.suggestion.map { Text("Face, maybe \($0.name)") } ?? Text("Face without a name"))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}

struct FaceImage: View {
    let photo: UInt64
    let face: Part
    @Environment(LibraryModel.self) private var library
    @State private var image: CGImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .clipped()
            // (an original that is away leaves the tile empty, which is no error to interrupt with)
            .task(id: photo) { image = try? await library.engine?.facePicture(photo, face, edge: 256) }
    }
}

/// One person: rename, merge, hide, and confirm who else it might be.
struct PersonView: View {
    @State var name: String
    let showPhotos: () -> Void
    @Environment(PeopleModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var faces: Faces?
    @State private var chosen: Set<Face> = []
    @State private var renaming = false
    @State private var merging: String?

    private nonisolated struct Faces: Decodable, Sendable { let total: Int; let confirmed: [Face]; let more: [Face] }

    var body: some View {
        ScrollView {
            if let faces {
                VStack(alignment: .leading, spacing: 24) {
                    if !faces.more.isEmpty { section("Also \(name)?", faces.more) }
                    section("^[\(faces.total) Face](inflect: true)", faces.confirmed)
                }
                .padding()
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .navigationTitle(name)
        .task(id: name) { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Show Photos", systemImage: "photo.on.rectangle") {
                    library.run(.showPerson(name))
                    showPhotos()
                }
            }
            ToolbarItem(placement: .secondaryAction) { Button("Rename or Merge…", systemImage: "pencil") { renaming = true } }
            ToolbarItem(placement: .secondaryAction) {
                let hidden = model.hidden.contains(name)
                Button(hidden ? "Show in People" : "Hide from People", systemImage: hidden ? "eye" : "eye.slash") {
                    model.hide(name, !hidden)
                    if !hidden { dismiss() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if !chosen.isEmpty { bar } }
        .sheet(isPresented: $renaming) {
            NamePicker(title: "Rename \(name)", suggested: nil) { new in
                if model.existing(new, except: name) != nil { merging = new } else { rename(new, merge: false) }
            }
            .environment(model)
        }
        .confirmationDialog("Merge These People?", isPresented: Binding { merging != nil } set: { if !$0 { merging = nil } }, titleVisibility: .visible, presenting: merging) { other in
            Button("Merge") { rename(other, merge: true) }
        } message: { other in
            Text("All faces of \(name) get the name \(other). You can undo it.")
        }
    }

    private func section(_ title: LocalizedStringKey, _ faces: [Face]) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            FaceGrid(faces: faces, chosen: $chosen)
        }
    }

    private var bar: some View {
        let known = Set(faces?.confirmed ?? [])
        let new = chosen.subtracting(known), wrong = chosen.intersection(known)
        return HStack {
            Button("Cancel") { chosen = [] }
            Spacer()
            if !wrong.isEmpty { Button("Not \(name)", role: .destructive) { apply(Array(wrong), nil) } }
            if !new.isEmpty { Button("This Is \(name)") { apply(Array(new), name) }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent) }
        }
        .padding()
        .frame(maxWidth: 480)
        .glassEffect(in: .rect(cornerRadius: 20))
        .padding()
    }

    private func apply(_ faces: [Face], _ name: String?) {
        chosen = []
        Task {
            await model.name(faces, name)
            await load()
        }
    }

    private func rename(_ new: String, merge: Bool) {
        Task {
            await model.rename(name, to: new, merge: merge)
            if model.people.contains(where: { $0.name == new }) { name = new }
        }
    }

    private func load() async {
        faces = await library.ask(.faces(of: name))
        // (the last face can have lost this name just now)
        if faces?.total ?? 0 == 0 { dismiss() }
    }
}

/// A name, typed or one the library knows.
struct NamePicker: View {
    let title: LocalizedStringKey
    let suggested: String?
    let done: (String) -> Void
    @Environment(PeopleModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                TextField("Name", text: $name).focused($focused).textInputAutocapitalization(.words).textContentType(.name).submitLabel(.done).onSubmit { use(trimmed) }
                    .accessibilityIdentifier("person-name")
                if let suggested, name.isEmpty { Button { use(suggested) } label: { Label("Probably \(suggested)", systemImage: "sparkles") } }
                Section("People") {
                    ForEach(model.people.filter { trimmed.isEmpty || $0.name.localizedStandardContains(trimmed) }, id: \.name) { person in
                        Button(person.name) { use(person.name) }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { use(trimmed) }.disabled(trimmed.isEmpty) }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }

    private func use(_ name: String) {
        guard !name.isEmpty else { return }
        done(name)
        dismiss()
    }
}
