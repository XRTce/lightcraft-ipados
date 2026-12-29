import SwiftUI

/// What to move to another folder on disk.
enum FilesToMove: Identifiable {
    case photos([UInt64])
    case folder(LibraryFolder)

    var id: String {
        switch self {
        case .photos(let ids): "photos \(ids.first ?? 0) \(ids.count)"
        case .folder(let folder): folder.path
        }
    }
}

/// Chooses a folder of the library, or makes one, and moves files there.
struct FolderChooser: View {
    let moving: FilesToMove
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: String?
    /// Made here just now: without photos in it, the library does not list it yet.
    @State private var made: [Place] = []
    @State private var naming = false
    @State private var name = ""
    @State private var failure: String?
    @State private var isMoving = false

    struct Place: Identifiable, Equatable {
        var path: String
        var depth: Int
        var id: String { path }
        var name: String { path == FolderChooser.home ? String(localized: "LightCraft Folder in Files") : URL(filePath: path).lastPathComponent }
    }

    /// Photos can always go here: the app's own folder.
    static let home = URL.documentsDirectory.path(percentEncoded: false).trimmingSuffix("/")

    static func places(_ folders: [LibraryFolder], made: [Place]) -> [Place] {
        var places = [Place(path: home, depth: 0)]
        func add(_ folders: [LibraryFolder], _ depth: Int) {
            for folder in folders {
                if folder.selectable, folder.path != home { places.append(Place(path: folder.path, depth: depth)) }
                add(folder.children, depth + 1)
            }
        }
        add(folders, 1)
        for new in made where !places.contains(where: { $0.path == new.path }) {
            let parent = URL(filePath: new.path).deletingLastPathComponent().path(percentEncoded: false).trimmingSuffix("/")
            let at = places.firstIndex { $0.path == parent }
            places.insert(Place(path: new.path, depth: (at.map { places[$0].depth } ?? 0) + 1), at: at.map { $0 + 1 } ?? places.endIndex)
        }
        return places
    }

    var body: some View {
        let places = Self.places(library.folders.shortened, made: made)
        NavigationStack {
            List(selection: $chosen) {
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                ForEach(places) { place in
                    Label(place.name, systemImage: "folder")
                        .padding(.leading, Double(min(place.depth, 6)) * 20)
                        .tag(place.path)
                        .disabled(!isAllowed(place.path))
                        .selectionDisabled(!isAllowed(place.path))
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") { Task { await move() } }.disabled(chosen == nil || isMoving).accessibilityIdentifier("folder-move")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("New Folder…") { name = ""; naming = true }
                }
            }
            .alert("New Folder", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") { Task { await create() } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            } message: {
                Text("In “\(places.first { $0.path == chosen }?.name ?? places[0].name)”")
            }
        }
        .presentationSizing(.form)
        .interactiveDismissDisabled(isMoving)
    }

    private var title: LocalizedStringKey {
        switch moving {
        case .photos(let ids): "Move ^[\(ids.count) Photo](inflect: true) To"
        case .folder(let folder): "Move “\(folder.name)” To"
        }
    }

    /// Not into itself, and not where it is.
    private func isAllowed(_ path: String) -> Bool {
        guard case .folder(let folder) = moving else { return true }
        return path != folder.path && !path.hasPrefix(folder.path + "/")
    }

    private nonisolated struct Made: Decodable, Sendable { let path: String }

    private func create() async {
        guard let engine = library.engine else { return }
        do {
            let new: Made = try await engine.ask(.createFolder(name, in: chosen ?? Self.home))
            made.append(Place(path: new.path, depth: 0))
            (chosen, failure) = (new.path, nil)
        } catch {
            failure = text(of: error)
        }
    }

    private func move() async {
        guard let engine = library.engine, let chosen else { return }
        isMoving = true
        do {
            switch moving {
            case .photos(let ids): try await engine.run(.moveFiles(ids, to: chosen))
            case .folder(let folder): try await engine.run(.moveFolder(folder.path, into: chosen))
            }
            dismiss()
        } catch {
            failure = text(of: error)
        }
        isMoving = false
    }
}

nonisolated extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self }
}
