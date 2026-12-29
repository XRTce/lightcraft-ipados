import AppIntents
import CoreSpotlight
import LightCraftBridge

/// What Shortcuts and Spotlight can name: albums, edit presets, export presets.
struct AlbumEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = AlbumQuery()

    let id: String
    @Property(title: "Name") var name: String
    let count: Int

    init(_ album: Album) {
        id = String(album.id)
        count = album.count
        name = album.name
    }

    var number: UInt64 { UInt64(id) ?? 0 }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(count) photos", image: .init(systemName: "rectangle.stack"))
    }
}

struct AlbumQuery: EntityStringQuery {
    @Dependency var library: LibraryModel

    private func all() async throws -> [AlbumEntity] {
        func flat(_ albums: [Album]) -> [Album] { albums.flatMap { $0.folder ? flat($0.children) : [$0] } }
        return flat(try await library.opened().ask(.albums)).map(AlbumEntity.init)
    }
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] { try await all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [AlbumEntity] { try await all().filter { $0.name.localizedCaseInsensitiveContains(string) } }
    func suggestedEntities() async throws -> [AlbumEntity] { try await all() }
}

struct EditPresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Edit Preset"
    static let defaultQuery = EditPresetQuery()

    let id: String
    let name: String
    let group: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(group)") }
}

struct EditPresetQuery: EntityStringQuery {
    @Dependency var library: LibraryModel

    private nonisolated struct Preset: Decodable, Sendable { let id: String; let name: String; let group: String }

    private func all() async throws -> [EditPresetEntity] {
        try await library.opened().ask(.developPresets, as: [Preset].self).map { EditPresetEntity(id: $0.id, name: $0.name, group: $0.group) }
    }
    func entities(for identifiers: [String]) async throws -> [EditPresetEntity] { try await all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [EditPresetEntity] { try await all().filter { $0.name.localizedCaseInsensitiveContains(string) } }
    func suggestedEntities() async throws -> [EditPresetEntity] { try await all() }
}

struct ExportPresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Export Preset"
    static let defaultQuery = ExportPresetQuery()

    /// The preset's name.
    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct ExportPresetQuery: EntityStringQuery {
    @Dependency var library: LibraryModel

    private func all() async throws -> [ExportPresetEntity] {
        try await library.opened().ask(.exportPresets, as: [ExportPreset].self).map { ExportPresetEntity(id: $0.name) }
    }
    func entities(for identifiers: [String]) async throws -> [ExportPresetEntity] { try await all().filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [ExportPresetEntity] { try await all().filter { $0.id.localizedCaseInsensitiveContains(string) } }
    func suggestedEntities() async throws -> [ExportPresetEntity] { try await all() }
}

extension LibraryModel {
    /// The engine, once the library is open. A shortcut may start the app for it.
    func opened() async throws -> Engine {
        start()
        while engine == nil {
            if let openFailure { throw Problem(text(of: openFailure)) }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let engine else { throw CancellationError() }
        return engine
    }
}

/// Albums can be found in the system's search.
enum Spotlight {
    static func show(_ albums: [Album]) async {
        func flat(_ albums: [Album]) -> [Album] { albums.flatMap { $0.folder ? flat($0.children) : [$0] } }
        let index = CSSearchableIndex.default()
        // (search is a convenience: that it failed is nothing to tell)
        try? await index.deleteAppEntities(ofType: AlbumEntity.self)
        try? await index.indexAppEntities(flat(albums).map(AlbumEntity.init))
    }
}
