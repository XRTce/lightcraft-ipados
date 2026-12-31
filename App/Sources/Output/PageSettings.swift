import Foundation

/// A print's settings as the sheet shows them. The engine's `print.set` lays the pages out; only a contact sheet with file
/// names is its `export.contactSheet`, which writes them under the photos.
nonisolated struct PageSettings: Codable, Equatable, Sendable {
    /// By the engine's names.
    nonisolated enum Layout: String, Codable, CaseIterable, Identifiable, Sendable {
        case photos = "singleImage", contactSheet, package = "picturePackage", free = "customPackage"
        var id: Self { self }
        /// Its frames are placed one by one.
        var hasFrames: Bool { self == .package || self == .free }
    }
    var layout = Layout.photos
    var landscape = false

    var paper = "a4"
    /// Inches, as all lengths here.
    var margin = 0.25
    var fills = false
    var turns = true
    /// 0 for none.
    var border = 0.0
    /// A line around each photo, in points; 0 for none.
    var stroke = 0.0
    var cropMarks = false
    var pageNumbers = false

    var columns = 3
    var rows = 4
    var spacing = 0.1
    var squares = false
    var captions = true

    var sharpening = "standard"
    /// matte or glossy.
    var media = "glossy"
    /// -100 to 100.
    var brightness = 0.0
    var contrast = 0.0
    /// srgb or adobeRgb.
    var space = "srgb"
    /// A printer and paper's own profile, by the name of its file in ``profiles``; `nil`: the printer converts from ``space``.
    var profile: String?
    /// With a profile: colours out of its reach are clipped, instead of all being shifted.
    var clips: Bool?

    static let profiles = URL.applicationSupportDirectory.appending(path: "Print Profiles", directoryHint: .isDirectory)
    static func file(of profile: String) -> URL { profiles.appending(path: profile + ".icc") }

    /// Keep a copy of a profile, which can be gone the next time.
    static func keep(_ profile: Data, named name: String) throws -> String {
        let name = String(name.map { "/:\\".contains($0) ? "-" : $0 }.drop { $0 == "." })
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        try profile.write(to: file(of: name), options: .atomic)
        return name
    }

    /// The names of the profiles kept.
    static func kept() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "icc" }.map { $0.deletingPathExtension().lastPathComponent }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var target: JSON {
        guard let profile else { return ["kind": "managed", "space": JSON(space)] }
        return ["kind": "icc", "path": JSON(Self.file(of: profile).path(percentEncoded: false))]
    }

    /// Contact sheets with file names come in these only.
    static let sheetPapers = ["a4", "letter"]
    var hasCaptions: Bool { layout == .contactSheet && captions }

    var printParameters: [String: JSON] {
        let m = JSON(margin), gap = JSON(spacing)
        return [
            "layout": [
                "style": JSON(layout.rawValue),
                "page": ["paper": JSON(paper), "orientation": landscape ? "landscape" : "portrait", "margins": ["top": m, "right": m, "bottom": m, "left": m]],
                "grid": ["columns": JSON(columns), "rows": JSON(rows), "spacingX": gap, "spacingY": gap, "keepSquare": JSON(squares)],
                "spacing": gap,
            ],
            "image": [
                "zoomToFill": JSON(fills), "rotateToFit": JSON(turns), "borderEnabled": JSON(border > 0), "borderWidth": JSON(border),
                "strokeEnabled": JSON(stroke > 0), "strokeWidthPt": JSON(stroke),
            ],
            "page": ["cropMarks": JSON(cropMarks), "pageNumbers": JSON(pageNumbers)],
            "job": [
                "color": [
                    "profile": target, "intent": clips == true ? "relative" : "perceptual", "sharpen": JSON(sharpening), "media": JSON(media),
                    "brightness": JSON(brightness.rounded()), "contrast": JSON(contrast.rounded()),
                ]
            ],
        ]
    }

    var sheetParameters: JSON {
        [
            "paper": JSON(Self.sheetPapers.contains(paper) ? paper : "a4"), "landscape": JSON(landscape), "columns": JSON(columns), "rows": JSON(rows),
            "captions": JSON(captions),
        ]
    }

    /// Take over what the engine has, after a template was applied.
    mutating func read(_ settings: JSON) {
        let (page, grid) = (settings["layout"]["page"], settings["layout"]["grid"])
        let (image, color) = (settings["image"], settings["job"]["color"])
        layout = settings["layout"]["style"].string.flatMap(Layout.init) ?? layout
        paper = page["paper"].string ?? paper
        landscape = page["orientation"].string == "landscape"
        margin = page["margins"]["top"].double ?? margin
        columns = grid["columns"].double.map { Int($0) } ?? columns
        rows = grid["rows"].double.map { Int($0) } ?? rows
        spacing = (layout.hasFrames ? settings["layout"]["spacing"] : grid["spacingX"]).double ?? spacing
        squares = grid["keepSquare"].bool ?? squares
        captions = false
        fills = image["zoomToFill"].bool ?? fills
        turns = image["rotateToFit"].bool ?? turns
        border = image["borderEnabled"].bool == true ? image["borderWidth"].double ?? 0 : 0
        stroke = image["strokeEnabled"].bool == true ? image["strokeWidthPt"].double ?? 0 : 0
        cropMarks = settings["page"]["cropMarks"].bool ?? cropMarks
        pageNumbers = settings["page"]["pageNumbers"].bool ?? pageNumbers
        sharpening = color["sharpen"].string ?? sharpening
        media = color["media"].string ?? media
        brightness = color["brightness"].double ?? brightness
        contrast = color["contrast"].double ?? contrast
        // (a template of another device names a file that is not here)
        profile = color["profile"]["path"].string.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }.flatMap { Self.kept().contains($0) ? $0 : nil }
        if profile == nil { space = color["profile"]["space"].string ?? space }
        clips = color["intent"].string == "relative" ? true : nil
    }
}

/// `print.get`: the pages as the engine has them.
nonisolated struct PrintPages: Decodable, Sendable {
    nonisolated struct Paper: Decodable, Identifiable, Hashable, Sendable {
        let name: String
        let width: Double
        let height: Double
        var id: String { name }
    }
    /// A photo's place on a page of a package.
    nonisolated struct Frame: Decodable, Identifiable, Equatable, Sendable {
        nonisolated struct Place: Decodable, Equatable, Sendable { var x, y, w, h: Double }
        let id: Int
        let page: Int
        let rect: Place
        let photo: UInt64?
    }
    private nonisolated struct Settings: Decodable, Sendable { let layout: Layout }
    private nonisolated struct Layout: Decodable, Sendable { let cells: [Frame]; let pages: Int }
    private enum Key: String, CodingKey { case settings, papers, pageWidth, pageHeight }

    let settings: JSON
    let papers: [Paper]
    let frames: [Frame]
    let pages: Int
    /// Inches.
    let size: CGSize

    init(from decoder: any Decoder) throws {
        let all = try decoder.container(keyedBy: Key.self)
        settings = try all.decode(JSON.self, forKey: .settings)
        papers = try all.decode([Paper].self, forKey: .papers)
        let layout = try all.decode(Settings.self, forKey: .settings).layout
        (frames, pages) = (layout.cells, layout.pages)
        size = CGSize(width: try all.decode(Double.self, forKey: .pageWidth), height: try all.decode(Double.self, forKey: .pageHeight))
    }
}
