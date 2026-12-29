import SwiftUI

/// A JSON object of the engine's settings, with typed access that SwiftUI can bind to. Keeps what it has no name for.
nonisolated protocol EngineSettings {
    var values: [String: JSON] { get set }
}

nonisolated extension EngineSettings {
    subscript(number key: String, default standard: Double) -> Double {
        get { values[key]?.double ?? standard }
        set { values[key] = JSON(newValue) }
    }
    subscript(whole key: String, default standard: Int) -> Int {
        get { values[key]?.double.map { Int($0) } ?? standard }
        set { values[key] = JSON(newValue) }
    }
    subscript(flag key: String, default standard: Bool) -> Bool {
        get { values[key]?.bool ?? standard }
        set { values[key] = JSON(newValue) }
    }
    subscript(text key: String, default standard: String) -> String {
        get { values[key]?.string ?? standard }
        set { values[key] = JSON(newValue) }
    }
}

/// The settings of one export, as `app.export` takes them.
nonisolated struct ExportSettings: EngineSettings, Codable, Equatable, Sendable {
    var values: [String: JSON] = [:]

    enum Format: String, CaseIterable, Identifiable, Sendable {
        case jpeg, png, tiff, psd, webp, avif, jxl, rendereddng, dng, original
        var id: Self { self }

        /// The first is the format's own.
        var depths: [Int] {
            switch self {
            case .png, .jxl: [8, 16]
            case .tiff: [16, 8, 32]
            case .psd: [16, 8]
            case .avif: [8, 10]
            default: []
            }
        }
        /// Pixels are rendered; the others copy the photo's own data.
        var isRendered: Bool { self != .dng && self != .original }
        var hasColorSpace: Bool { isRendered && self != .avif }
        var canBeHDR: Bool { [.jpeg, .avif, .png, .jxl, .tiff, .rendereddng].contains(self) }
    }

    var format: Format {
        get { Format(rawValue: self[text: "format", default: "jpeg"].lowercased()) ?? .jpeg }
        set { self[text: "format", default: ""] = newValue.rawValue }
    }

    var hasQuality: Bool {
        switch format {
        case .jpeg, .avif: true
        case .jxl: !self[flag: "jxlLossless", default: false]
        case .dng: self[text: "dngCompression", default: ""] == "lossy"
        default: false
        }
    }

    var bitDepth: Int {
        get {
            let depth = self[whole: "bitDepth", default: 0]
            return format.depths.contains(depth) ? depth : format.depths.first ?? 8
        }
        set { self[whole: "bitDepth", default: 0] = newValue }
    }

    // MARK: Size

    enum SizeMode: String, CaseIterable, Identifiable, Sendable {
        case full, longEdge, shortEdge, width, height, dimensions, megapixels, percent
        var id: Self { self }
        var standard: Double {
            switch self {
            case .full: 0
            case .megapixels: 12
            case .percent: 50
            default: 2048
            }
        }
    }

    struct Size: Equatable, Sendable {
        var mode = SizeMode.full
        var value = 0.0
        /// Of ``SizeMode/dimensions``.
        var height = 0.0
    }

    private static let sizeKeys = ["resize", "width", "height", "longEdge", "shortEdge", "megapixels", "percent", "fit"]

    var size: Size {
        get {
            if case .object(let resize) = values["resize"] {
                let name = resize["mode"]?.string ?? "longEdge"
                return Size(
                    mode: name == "widthHeight" ? .dimensions : SizeMode(rawValue: name) ?? .longEdge, value: resize["value"]?.double ?? 2048,
                    height: resize["height"]?.double ?? 2048)
            }
            func given(_ key: String) -> Double? { values[key]?.double.flatMap { $0 > 0 ? $0 : nil } }
            if let width = given("width"), let height = given("height") { return Size(mode: .dimensions, value: width, height: height) }
            for mode in [SizeMode.width, .height, .longEdge, .shortEdge, .megapixels, .percent] {
                if let value = given(mode.rawValue) { return Size(mode: mode, value: value) }
            }
            return Size()
        }
        set {
            let enlarges = enlarges
            for key in Self.sizeKeys { values[key] = nil }
            switch newValue.mode {
            // (a size of 0 also replaces a preset's)
            case .full: self[number: "longEdge", default: 0] = 0
            case .dimensions:
                self[number: "width", default: 0] = newValue.value
                self[number: "height", default: 0] = newValue.height
            default: self[number: newValue.mode.rawValue, default: 0] = newValue.value
            }
            self.enlarges = enlarges
        }
    }

    /// Photos smaller than the size asked for are made larger.
    var enlarges: Bool {
        get { !(values["dontEnlarge"]?.bool ?? values["resize"]?["dontEnlarge"].bool ?? true) }
        set { self[flag: "dontEnlarge", default: true] = !newValue }
    }

    // MARK: Watermark and rights

    var watermark: Watermark? {
        get {
            switch values["watermark"] {
            case .object(let v): Watermark(values: v)
            case .string(let text): Watermark(values: ["text": JSON(text)])
            default: nil
            }
        }
        set { values["watermark"] = newValue.map { .object($0.values) } }
    }

    /// Text by the engine's keys: creator, copyright, usageTerms, copyrightUrl. Empty text leaves the photo's own.
    subscript(right key: String) -> String {
        get { values["rights"]?[key].string ?? "" }
        set {
            var rights: [String: JSON] = if case .object(let v) = values["rights"] { v } else { [:] }
            // (`? nil : JSON(…)` would store JSON's own null)
            if newValue.isEmpty { rights.removeValue(forKey: key) } else { rights[key] = JSON(newValue) }
            if rights.isEmpty { values.removeValue(forKey: "rights") } else { values["rights"] = .object(rights) }
        }
    }

    var metadata: String {
        get { self[text: "metadata", default: "all"] }
        set { self[text: "metadata", default: ""] = newValue }
    }

    // MARK: For the engine

    /// Without what does not apply to the format (the engine refuses it), and without where the files go.
    var parameters: [String: JSON] {
        var v = values
        for key in ["destinationMode", "addToPhotos", "photosAlbum", "id", "ids", "path", "dir", "preset", "background"] { v[key] = nil }
        if let depth = v["bitDepth"]?.double, !format.depths.contains(Int(depth)) { v["bitDepth"] = nil }
        if format != .jpeg { v["limitKb"] = nil }
        for key in ["quality", "ppi", "limitKb", "startNumber"] { v[key] = v[key]?.double.map { JSON($0.rounded()) } }
        if !format.canBeHDR { v["hdr"] = nil }
        if format.isRendered, metadata == "none" { v["rights"] = nil }
        if var mark = watermark, let image = mark.values["image"]?.string, !image.isEmpty {
            mark.values["image"] = JSON(Watermark.path(of: image))
            v["watermark"] = .object(mark.values)
        }
        return v
    }
}

/// Text or a graphic over each exported photo, sized in parts of the photo.
nonisolated struct Watermark: EngineSettings, Equatable, Sendable {
    var values: [String: JSON] = [:]

    static let anchors = ["topLeft", "top", "topRight", "left", "center", "right", "bottomLeft", "bottom", "bottomRight"]
    static var anchorNames: [LocalizedStringKey] {
        ["Top Left", "Top", "Top Right", "Left", "Center", "Right", "Bottom Left", "Bottom", "Bottom Right"]
    }

    var usesImage: Bool { !self[text: "image", default: ""].isEmpty }

    /// The same distance from both edges.
    var inset: Double {
        get { values["insetX"]?.double ?? values["inset"]?.double ?? 0.025 }
        set {
            values["inset"] = nil
            values["insetX"] = JSON(newValue)
            values["insetY"] = JSON(newValue)
        }
    }

    /// Move the mark, which covers `box` of a picture (0 to 1 from its top left), by `shift` of the picture. The place is
    /// kept as the engine has it: a corner, an edge or the middle, and the distance from it.
    mutating func move(_ box: CGRect, by shift: CGSize, picture: CGSize) {
        guard picture.width > 0, picture.height > 0 else { return }
        let short = min(picture.width, picture.height)
        let anchor = self[text: "anchor", default: "bottomRight"].lowercased()
        // On one axis: before (0), the middle (1) or after (2), and the distance from that edge in parts of the short side.
        func place(_ low: Double, _ size: Double, _ shift: Double, _ side: Double, was: Int, _ inset: Double) -> (Int, Double) {
            let start = low + shift, middle = start + size / 2
            if abs(middle - 0.5) < 0.03 { return (1, inset) }
            let now = middle < 0.5 ? 0 : 2
            // (from the old distance where it can be: the letters are a little smaller than the box the engine places)
            if now == was { return (now, (inset + (now == 0 ? shift : -shift) * side / short).clamped(to: 0...0.4)) }
            return (now, ((now == 0 ? start : 1 - start - size) * side / short).clamped(to: 0...0.4))
        }
        let column = anchor.hasSuffix("left") ? 0 : anchor.hasSuffix("right") ? 2 : 1
        let row = anchor.hasPrefix("top") ? 0 : anchor.hasPrefix("bottom") ? 2 : 1
        let both = values["inset"]?.double ?? 0.025
        let x = place(box.minX, box.width, shift.width, picture.width, was: column, values["insetX"]?.double ?? both)
        let y = place(box.minY, box.height, shift.height, picture.height, was: row, values["insetY"]?.double ?? both)
        values["inset"] = nil
        self[text: "anchor", default: ""] = Self.anchors[y.0 * 3 + x.0]
        values["insetX"] = JSON(x.1)
        values["insetY"] = JSON(y.1)
    }

    /// Red, green and blue, 0 to 1.
    var color: [Double] {
        get {
            let c = values["color"]?.array.compactMap(\.double) ?? []
            return c.count == 3 ? c.map { $0 / 255 } : [1, 1, 1]
        }
        set { values["color"] = .array(newValue.map { JSON(Int(($0.clamped(to: 0...1) * 255).rounded())) }) }
    }

    /// Graphics are kept here, so a preset goes on working when the person deletes the file it came from.
    static let folder = URL.documentsDirectory.appending(path: "Watermarks", directoryHint: .isDirectory)

    /// The app's folder has another path after an update.
    static func path(of image: String) -> String {
        if FileManager.default.fileExists(atPath: image) { return image }
        return folder.appending(path: URL(filePath: image).lastPathComponent).path(percentEncoded: false)
    }

    /// Keep a copy of the graphic at `url` and use it.
    mutating func use(_ url: URL) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let copy = Self.folder.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.copyItem(at: url, to: copy)
        values["image"] = JSON(copy.path(percentEncoded: false))
    }
}

/// `export.presets`.
nonisolated struct ExportPreset: Decodable, Identifiable, Equatable, Sendable {
    let name: String
    let builtin: Bool
    let params: [String: JSON]
    var id: String { name }
    var settings: ExportSettings { ExportSettings(values: params) }

    /// The ones used last come first.
    static func sorted(_ presets: [ExportPreset], recent: [String]) -> [ExportPreset] {
        recent.compactMap { name in presets.first { $0.name == name } } + presets.filter { !recent.contains($0.name) }
    }
}
