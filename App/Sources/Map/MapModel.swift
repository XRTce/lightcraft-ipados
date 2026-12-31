import CoreLocation
import LightCraftBridge
import Observation

/// A place with a name and a radius. Exports can leave the position out of photos taken in a private one.
nonisolated struct SavedPlace: Decodable, Identifiable, Equatable, Sendable {
    /// 0 until it is saved.
    var id: UInt64
    var name: String
    var lat: Double
    var lon: Double
    /// Metres.
    var radius: Double
    var `private`: Bool
    var folder: UInt64?
    var photos: Int

    init(at c: CLLocationCoordinate2D, name: String = "", folder: UInt64? = nil) {
        (id, self.name, lat, lon, radius, self.private, self.folder, photos) = (0, name, c.latitude, c.longitude, 1000, false, folder, 0)
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var parameters: [String: JSON] {
        ["name": JSON(name), "lat": JSON(lat), "lon": JSON(lon), "radius": JSON(radius), "private": JSON(`private`), "folder": JSON(folder)]
    }
}

nonisolated struct SavedPlaces: Decodable, Equatable, Sendable {
    nonisolated struct Folder: Decodable, Identifiable, Equatable, Sendable { let id: UInt64; let name: String; let parent: UInt64?; let open: Bool; let photos: Int }
    var locations: [SavedPlace] = []
    var folders: [Folder] = []
    /// Some entries could not be read.
    var incomplete = false
}

/// `map.trackLog`.
nonisolated struct LoadedTrack: Decodable, Equatable, Sendable {
    nonisolated struct Track: Decodable, Equatable, Sendable { let index: Int; let name: String?; let points: Int }
    let loaded: Bool
    let name: String?
    let tracks: [Track]?
    let active: Int?
    let offset: String?
    let startLocal: String?
    let endLocal: String?
}

/// What the map shows beside the photos.
@Observable
final class MapModel {
    private let library: LibraryModel
    private(set) var places = SavedPlaces()
    private(set) var track: LoadedTrack?
    private(set) var lines: [TrackLine] = []
    /// Where to move the map; cleared by the map when it is there.
    var target: Target?
    /// The middle of the map.
    var centre = CLLocationCoordinate2D()

    nonisolated struct Target: Equatable, Sendable {
        let lat: Double, lon: Double, metres: Double
        /// At once, for a map that opens there.
        var jumps = false
    }

    init(library: LibraryModel) { self.library = library }

    func load() async {
        if let new = await library.ask(.savedPlaces, as: SavedPlaces.self) { places = new }
        await readTrack(.track)
    }

    func change(_ call: Call) async {
        await library.run(call).value
        if let new = await library.ask(.savedPlaces, as: SavedPlaces.self) { places = new }
    }

    func show(_ place: SavedPlace) { target = Target(lat: place.lat, lon: place.lon, metres: place.radius * 3) }

    /// Changes the track, or only reads it.
    func readTrack(_ call: Call) async {
        guard let new = await library.ask(call, as: LoadedTrack.self) else { return }
        track = new.loaded ? new : nil
        await library.report { lines = new.loaded ? try await library.engine?.trackLines() ?? [] : [] }
    }

    func loadTrack(_ file: URL) async {
        await library.report {
            let text = try await Task.detached {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                return try String(contentsOf: file, encoding: .utf8)
            }.value
            await readTrack(.loadTrack(text))
        }
        if let first = lines.first(where: { !$0.points.isEmpty })?.points { target = Self.around(first) }
    }

    nonisolated static func around(_ points: [Place]) -> Target? {
        guard let south = points.map(\.latitude).min(), let north = points.map(\.latitude).max(),
              let west = points.map(\.longitude).min(), let east = points.map(\.longitude).max() else { return nil }
        let size = CLLocation(latitude: south, longitude: west).distance(from: CLLocation(latitude: north, longitude: east))
        return Target(lat: (south + north) / 2, lon: (west + east) / 2, metres: max(500, size * 1.2))
    }

    nonisolated deinit {}
}
