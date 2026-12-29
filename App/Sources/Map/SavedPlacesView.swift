import MapKit
import SwiftUI

/// The saved places, in folders. A tap moves the map there.
struct SavedPlacesView: View {
    let map: MapModel
    let showPhotos: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SavedPlace?
    @State private var naming: Naming?
    @State private var name = ""

    private struct Naming { let folder: SavedPlaces.Folder?; let parent: UInt64? }
    private nonisolated struct Photos: Decodable, Sendable { let ids: [UInt64] }

    var body: some View {
        NavigationStack {
            List {
                if map.places.incomplete { incomplete }
                PlaceLevel(parent: nil, map: map, place: row, folder: folder)
            }
            .overlay {
                if map.places.locations.isEmpty, map.places.folders.isEmpty, !map.places.incomplete {
                    ContentUnavailableView("No Saved Places", systemImage: "mappin.square", description: Text("Save places you often photograph at. Exports can leave out the position of photos taken in private ones, like your home."))
                }
            }
            .navigationTitle("Saved Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Add", systemImage: "plus") {
                        Button("Place at the Middle of the Map…", systemImage: "mappin") { editing = SavedPlace(at: map.centre) }.accessibilityIdentifier("place-add")
                        Button("Folder…", systemImage: "folder") { ask(nil, inside: nil) }
                    }
                    .accessibilityIdentifier("places-add")
                }
            }
        }
        .sheet(item: $editing) { SavedPlaceForm(place: $0) { Task { await map.load() } } }
        .alert(naming?.folder == nil ? "New Folder" : "Rename Folder", isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard let naming else { return }
                let name = name.trimmingCharacters(in: .whitespaces)
                Task { await map.change(naming.folder.map { .renamePlaceFolder($0.id, name) } ?? .addPlaceFolder(name, inside: naming.parent)) }
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var incomplete: some View {
        Section {
            Button("Keep the List as It Is") { Task { await map.change(.confirmPlaces) } }
        } footer: {
            Text("Some saved places could not be read. Until you check the list and keep it, exports leave out the position of every photo, so that no private place gets out.").foregroundStyle(Design.quiet)
        }
    }

    private func row(_ place: SavedPlace) -> some View {
        Button {
            map.show(place)
            dismiss()
        } label: {
            HStack {
                Label(place.name, systemImage: place.private ? "lock" : "mappin")
                Spacer()
                Text(place.photos, format: .number).foregroundStyle(.secondary).accessibilityLabel(counted("^[\(place.photos) photo](inflect: true)"))
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .swipeActions { Button("Delete", role: .destructive) { Task { await map.change(.removePlace(place.id)) } } }
        .contextMenu {
            if place.photos > 0 { Button("Show Photos", systemImage: "photo.on.rectangle") { Task { await show(.photosInPlace(place.id)) } } }
            Button("Edit…", systemImage: "pencil") { editing = place }
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await map.change(.removePlace(place.id)) } }
        }
        .accessibilityIdentifier("place-\(place.name)")
    }

    private func folder(_ folder: SavedPlaces.Folder) -> some View {
        HStack {
            Label(folder.name, systemImage: "folder")
            Spacer()
            Text(folder.photos, format: .number).foregroundStyle(.secondary).accessibilityLabel(counted("^[\(folder.photos) photo](inflect: true)"))
        }
        .contextMenu {
            if folder.photos > 0 { Button("Show Photos", systemImage: "photo.on.rectangle") { Task { await show(.photosInPlaceFolder(folder.id)) } } }
            Button("New Place Here…", systemImage: "mappin") { editing = SavedPlace(at: map.centre, folder: folder.id) }
            Button("New Folder Inside…", systemImage: "folder.badge.plus") { ask(nil, inside: folder.id) }
            Button("Rename…", systemImage: "pencil") { ask(folder, inside: folder.parent) }
            Button("Delete Folder, Keep Its Places", systemImage: "trash", role: .destructive) { Task { await map.change(.removePlaceFolder(folder.id)) } }
        }
    }

    private func ask(_ folder: SavedPlaces.Folder?, inside parent: UInt64?) {
        name = folder?.name ?? ""
        naming = Naming(folder: folder, parent: parent)
    }

    private func show(_ call: Call) async {
        guard let found = await library.ask(call, as: Photos.self), !found.ids.isEmpty else { return }
        await library.run(.showOnly(found.ids)).value
        dismiss()
        showPhotos()
    }
}

/// The folders and places inside one folder.
private struct PlaceLevel<Place: View, Folder: View>: View {
    let parent: UInt64?
    let map: MapModel
    let place: (SavedPlace) -> Place
    let folder: (SavedPlaces.Folder) -> Folder

    var body: some View {
        ForEach(map.places.folders.filter { $0.parent == parent }) { item in
            DisclosureGroup(isExpanded: Binding { item.open } set: { open in Task { await map.change(.openPlaceFolder(item.id, open)) } }) {
                AnyView(PlaceLevel(parent: item.id, map: map, place: place, folder: folder))
            } label: {
                folder(item)
            }
        }
        ForEach(map.places.locations.filter { $0.folder == parent }) { place($0) }
    }
}

/// Name, size and privacy of a saved place, over a map that shows how far it reaches.
struct SavedPlaceForm: View {
    @State var place: SavedPlace
    let saved: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [SavedPlaces.Folder] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Map(position: .constant(.region(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: place.radius * 3, longitudinalMeters: place.radius * 3))), interactionModes: []) {
                        MapCircle(center: place.coordinate, radius: place.radius).foregroundStyle(.tint.opacity(0.2)).stroke(.tint, lineWidth: 2)
                    }
                    .frame(height: 220)
                    .listRowInsets(EdgeInsets())
                    .accessibilityHidden(true)
                }
                TextField("Name", text: $place.name).accessibilityIdentifier("place-name")
                Section {
                    LabeledContent("Radius") { Text(Measurement(value: place.radius, unit: UnitLength.meters), format: .measurement(width: .abbreviated, usage: .road)) }
                    // (even steps from a garden to a region)
                    Slider(value: Binding { log10(place.radius) } set: { place.radius = pow(10, $0).rounded() }, in: 1.7...5) { Text("Radius") }
                }
                Section {
                    Toggle("Private", isOn: $place.private).accessibilityIdentifier("place-private")
                } footer: {
                    Text("Exports leave out the position of photos taken in a private place.").foregroundStyle(Design.quiet)
                }
                if !folders.isEmpty {
                    Picker("Folder", selection: $place.folder) {
                        Text("None").tag(UInt64?.none)
                        ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
            }
            .navigationTitle(place.id == 0 ? "New Place" : "Edit Place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(place.name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("place-save")
                }
            }
        }
        .task { folders = await library.ask(.savedPlaces, as: SavedPlaces.self)?.folders ?? [] }
    }

    private func save() async {
        var done = false
        await library.report {
            try await library.engine?.run(place.id == 0 ? .addPlace(place) : .updatePlace(place))
            done = true
        }
        saved()
        if done { dismiss() }
    }
}
