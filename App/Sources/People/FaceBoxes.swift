import LightCraftBridge
import SwiftUI

/// In Info: who is in this photo, and the way to name them and put their boxes right.
struct FacesSection: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @State private var faces: [FaceBox] = []
    @State private var canFind = false
    @State private var finding = false
    @State private var edits = false
    @State private var naming: FaceBox?
    @State private var people: PeopleModel?

    var body: some View {
        // (not a group: while that is empty its task does not run)
        VStack(spacing: 0) {
            if !faces.isEmpty || canFind {
                PanelSection(String(localized: "People"), id: "info.people", isOpen: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 96), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(faces, id: \.index) { face in
                                Button { naming = face } label: {
                                    VStack(spacing: 4) {
                                        FaceImage(photo: photo, face: face.at).clipShape(.circle)
                                        Text(face.title).font(.caption).lineLimit(1).foregroundStyle(face.name == nil ? .secondary : .primary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .hoverEffect()
                                .accessibilityHint("Names this face")
                                .accessibilityIdentifier("info-face")
                            }
                        }
                        HStack {
                            if !faces.isEmpty { Button("Edit Boxes…", systemImage: "person.crop.rectangle") { edits = true }.accessibilityIdentifier("faces-edit") }
                            Spacer()
                            if finding { ProgressView() } else if canFind { Button("Find Faces", systemImage: "sparkle.magnifyingglass") { Task { await find() } } }
                        }
                        .font(.subheadline)
                        .frame(minHeight: Design.row)
                    }
                }
            }
        }
        .task(id: library.version(of: photo)) { await load() }
        .sheet(isPresented: $edits) { FaceBoxEditor(photo: photo) }
        .sheet(item: $naming) { face in
            if let people {
                NamePicker(title: "Who Is This?", suggested: nil) { name in library.run(.nameFace(Int(face.index), in: photo, name)) }.environment(people)
            }
        }
    }

    private func load() async {
        guard let engine = library.engine else { return }
        await library.report {
            faces = try await engine.faces(in: photo)
            canFind = try await engine.ask(.faceModels, as: FaceModels.self).models.contains { $0.isDetector && $0.installed }
        }
        if people == nil {
            let model = PeopleModel(library: library)
            await model.loadPeople()
            people = model
        }
    }

    private func find() async {
        finding = true
        await library.run(.findFaces(in: [photo])).value
        finding = false
    }
}

extension FaceBox: @retroactive Identifiable {
    public var id: UInt32 { index }
    var title: String { name ?? (pet ? String(localized: "Pet") : String(localized: "No Name")) }
}

/// The photo with a box around each face, to move, resize, name and remove.
struct FaceBoxEditor: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var picture: CGImage?
    @State private var faces: [FaceBox] = []
    @State private var chosen: UInt32?
    /// The box under the finger, before the engine has it.
    @State private var moved: CGRect?
    @State private var people: PeopleModel?
    @State private var naming: FaceBox?
    @State private var suggestions: [Int: String] = [:]

    private var face: FaceBox? { faces.first { $0.index == chosen } }

    var body: some View {
        NavigationStack {
            Group {
                if let picture { canvas(picture) } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Design.surround)
            .safeAreaInset(edge: .bottom) { bar }
            .environment(\.colorScheme, .dark)
            .navigationTitle("Faces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { library.run(.undo) }.disabled(library.history.undo == nil)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("faces-done") }
            }
        }
        .presentationSizing(.page)
        .task(id: library.version(of: photo)) { await load() }
        .sheet(item: $naming) { face in
            if let people {
                NamePicker(title: "Who Is This?", suggested: suggestions[Int(face.index)]) { name in library.run(.nameFace(Int(face.index), in: photo, name)) }
                    .environment(people)
            }
        }
    }

    @ViewBuilder private var bar: some View {
        HStack(spacing: 24) {
            if let face {
                Button(face.name ?? String(localized: "Name…"), systemImage: "pencil") { naming = face }
                    .fontWeight(.semibold)
                    .accessibilityHint("Changes the name")
                    .accessibilityIdentifier("face-name")
                if face.name != nil { Button("Remove Name") { library.run(.nameFace(Int(face.index), in: photo, nil)) } }
                Spacer()
                Button("Remove Box", role: .destructive) {
                    chosen = nil
                    library.run(.removeFace(Int(face.index), in: photo))
                }
                .accessibilityIdentifier("face-remove")
            } else {
                Text(faces.isEmpty ? "No faces are marked in this photo." : "Tap a box to name, move or resize it.").foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: Design.row)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .frame(maxWidth: 560)
        .glassEffect(in: .rect(cornerRadius: 24))
        .padding()
    }

    private func canvas(_ picture: CGImage) -> some View {
        Image(decorative: picture, scale: 1).resizable().scaledToFit()
            .overlay {
                GeometryReader { space in
                    ForEach(faces.sorted { $1.index == chosen && $0.index != chosen }, id: \.index) { box($0, in: space.size) }
                }
                .coordinateSpace(.named("photo"))
            }
            .padding()
            .contentShape(.rect)
            .onTapGesture { chosen = nil }
    }

    private func box(_ face: FaceBox, in size: CGSize) -> some View {
        let isChosen = face.index == chosen
        let rect = isChosen ? moved ?? face.rect : face.rect
        return ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isChosen ? Color.accentColor : .white, lineWidth: isChosen ? 3 : 2)
                .shadow(color: .black.opacity(0.6), radius: 1)
                .contentShape(.rect)
                .gesture(drag(face, in: size) { start, by in start.offsetBy(dx: by.width, dy: by.height) })
                .simultaneousGesture(TapGesture().onEnded { chosen = face.index })
            if isChosen {
                Circle().fill(Color.accentColor).frame(width: 18, height: 18).overlay { Circle().stroke(.white, lineWidth: 2) }
                    .frame(width: Design.row, height: Design.row).contentShape(.rect)
                    .offset(x: Design.row / 2, y: Design.row / 2)
                    .gesture(drag(face, in: size) { start, by in CGRect(x: start.minX, y: start.minY, width: max(0.01, start.width + by.width), height: max(0.01, start.height + by.height)) })
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) { Text(face.title).badge().fixedSize().offset(y: -34).opacity(isChosen || face.name != nil ? 1 : 0).allowsHitTesting(false) }
        .frame(width: rect.width * size.width, height: rect.height * size.height)
        .offset(x: rect.minX * size.width, y: rect.minY * size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.title)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { chosen = face.index }
        .accessibilityAdjustableAction { direction in
            let by = direction == .increment ? 0.01 : -0.01
            library.run(.moveFace(Int(face.index), in: photo, to: face.rect.insetBy(dx: -by, dy: -by).inside))
        }
        .accessibilityIdentifier("face-box")
    }

    /// One drag is one undo step: the engine hears of it at the end.
    private func drag(_ face: FaceBox, in size: CGSize, _ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("photo"))
            .onChanged { value in
                chosen = face.index
                moved = change(face.rect, CGSize(width: value.translation.width / size.width, height: value.translation.height / size.height)).inside
            }
            .onEnded { _ in
                guard let rect = moved else { return }
                Task {
                    await library.run(.moveFace(Int(face.index), in: photo, to: rect)).value
                    await load()
                    moved = nil
                }
            }
    }

    private nonisolated struct Suggestions: Decodable, Sendable {
        nonisolated struct Photo: Decodable, Sendable { let faces: [Face] }
        nonisolated struct Face: Decodable, Sendable { let index: Int; let suggestion: Name? }
        nonisolated struct Name: Decodable, Sendable { let name: String }
        let photos: [Photo]
    }

    private func load() async {
        guard let engine = library.engine else { return }
        await library.report {
            faces = try await engine.faces(in: photo)
            if picture == nil { picture = try await engine.facePhoto(photo, longEdge: 1600) }
            if people == nil {
                let model = PeopleModel(library: library)
                await model.loadPeople()
                people = model
            }
            if faces.contains(where: { $0.name == nil }), try await engine.ask(.faceModels, as: FaceModels.self).isReady {
                let found: Suggestions = try await engine.ask(.suggestNames(in: photo))
                suggestions = Dictionary(found.photos.flatMap(\.faces).compactMap { face in face.suggestion.map { (face.index, $0.name) } }) { $1 }
            }
        }
    }
}

private extension FaceBox {
    var rect: CGRect { CGRect(x: at.x, y: at.y, width: at.width, height: at.height) }
}

extension CGRect {
    /// Moved and cut so that it lies in 0 to 1.
    var inside: CGRect {
        let size = CGSize(width: min(1, width), height: min(1, height))
        return CGRect(x: min(max(0, minX), 1 - size.width), y: min(max(0, minY), 1 - size.height), width: size.width, height: size.height)
    }
}
