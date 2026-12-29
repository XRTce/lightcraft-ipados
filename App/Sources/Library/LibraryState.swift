import Foundation

/// `library.state`.
nonisolated struct LibraryState: Decodable, Equatable, Sendable {
    nonisolated struct Selection: Decodable, Equatable, Sendable { var active: UInt64?; var ids: [UInt64] = [] }
    nonisolated struct Sort: Decodable, Equatable, Sendable { var key = "captureDate"; var ascending = false; var group = "auto" }

    var selection = Selection()
    /// `{kind, id?, path?}`, as `library.source` takes it.
    var source: JSON = ["kind": "all"]
    var sourceLabel = ""
    /// `sourceLabel` for the person: an album or a folder has the name it was given.
    var title: String { ["album", "libraryFolder"].contains(source["kind"].string ?? "") ? sourceLabel : translated(sourceLabel) }
    /// The folder shown while `source` is `libraryFolder`.
    var libraryFolder: String?
    var sort = Sort()
    /// As `library.filter` takes it.
    var filter: JSON = [:]
    var activeMask: Int?
    var activeSpot: Int?
    /// Edit settings were copied and can be pasted.
    var clipboard = false
    var visibleCount = 0
}

/// `albums.list`: an album, a smart album, or a folder of them.
nonisolated struct Album: Decodable, Identifiable, Equatable, Sendable {
    let id: UInt64
    let name: String
    let count: Int
    let cover: UInt64?
    let folder: Bool
    let children: [Album]
    var smart: Bool?
    var rules: JSON?
}

/// `library.folders`: where the photos' files are.
nonisolated struct LibraryFolder: Decodable, Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let count: Int
    let children: [LibraryFolder]
    /// Photos directly in it, not in a folder below.
    let own: Int
    /// `false`: only opens, as showing it would show other disks too.
    let selectable: Bool
    /// `red`…
    var label: String? = nil
    var id: String { path }
}

/// `library.groups`: photos `start ..< start + count` of the grid under one header.
nonisolated struct PhotoGroup: Decodable, Identifiable, Equatable, Sendable {
    let key: String
    let label: String
    let start: Int
    let count: Int
    var id: String { key }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        key = try values.decode(String.self, forKey: .key)
        // (the engine's own words are always English; made here, off the main actor and once per answer)
        label = try DayTitle.text(key) ?? values.decode(String.self, forKey: .label)
        start = try values.decode(Int.self, forKey: .start)
        count = try values.decode(Int.self, forKey: .count)
    }

    private enum CodingKeys: String, CodingKey { case key, label, start, count }
}

/// `develop.get`, without the sliders (those are in `Develop`).
nonisolated struct Edits: Decodable, Equatable, Sendable {
    nonisolated struct Point: Decodable, Equatable, Sendable { var x: Double; var y: Double }
    nonisolated struct Rect: Decodable, Equatable, Sendable { var x0: Double; var y0: Double; var x1: Double; var y1: Double }

    /// `rect`: of the photo turned by `angle` degrees around its middle, 0 to 1.
    nonisolated struct Crop: Decodable, Equatable, Sendable {
        nonisolated struct Geometry: Decodable, Equatable, Sendable { var rect: Rect; var angle: Double }
        var geometry: Geometry
        var aspect: [Double]?
        var flip_h: Bool
        var flip_v: Bool
    }

    nonisolated struct Mask: Decodable, Equatable, Identifiable, Sendable {
        /// `shape` is the engine's `MaskShape`: `kind` and its fields, as `mask.update` takes it back.
        nonisolated struct Component: Decodable, Equatable, Sendable { var op: String; var invert: Bool; var shape: JSON; var name: String? }
        var id: Int
        var name: String
        var visible: Bool
        var invert: Bool
        /// Slider values by the engine's names, plus settings that are no numbers.
        var adjust: [String: JSON]
        var components: [Component]
        /// The rest is absent while it is neutral.
        var refine: Double?
        /// Of `tone`, `color`, `pointColor`, `effects`, `detail`: kept, but not applied.
        var disabled_sections: [String]?
        var point_colors: [PointColor]?
    }

    nonisolated struct Geometry: Decodable, Equatable, Sendable {
        /// Lines the person drew, each from its first to its second point.
        var guides: [[Point]]
    }

    /// `size` and `source_offset` are parts of the photo's long edge and of its size.
    nonisolated struct Spot: Decodable, Equatable, Sendable {
        var mode: String
        var points: [Point]
        var size: Double
        var feather: Double
        var opacity: Double
        var source_offset: Point?
    }

    /// Points 0 to 1; no points: a straight line.
    nonisolated struct Curve: Decodable, Equatable, Sendable {
        var master: [Point]
        var red: [Point]
        var green: [Point]
        var blue: [Point]
    }

    nonisolated struct PointColor: Decodable, Equatable, Sendable {
        var hue: Double, chroma: Double, lum: Double
        var hue_shift: Double, sat_shift: Double, lum_shift: Double, variance: Double
        var range: Double, hue_range: Double, sat_range: Double, lum_range: Double
    }

    var crop: Crop
    var geometry: Geometry
    /// `Normal`, `Rotate90`… of the stored picture.
    var orientation: String?
    var masks: [Mask]
    var spots: [Spot]
    var curve: Curve
    var point_colors: [PointColor]
    var red_eye: [JSON]
    var disabled_sections: [String]
    var treatment: String
    /// Read through ``Edits`` extensions; the engine leaves out what is neutral.
    var hdr: JSON?
    var detail: JSON?
    var enhance: JSON?
    var optics: JSON?
    var lens_blur: JSON?
    var negative: JSON?
    var infrared: Bool?
}
