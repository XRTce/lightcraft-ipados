import Foundation
import LightCraftBridge

/// `denoise.status` of one photo.
nonisolated struct DenoiseStatus: Decodable, Equatable, Sendable {
    nonisolated struct Running: Decodable, Equatable, Sendable { let photo: UInt64; let done: Int; let total: Int; let seconds: Double }
    nonisolated struct Photo: Decodable, Equatable, Sendable {
        /// `notApplicable`, `ready`, `queued`, `running`, `failed` or `idle`.
        let state: String
        var ahead: Int?
        var why: String?
        var unsupported: Bool?
    }
    let running: Running?
    let photo: Photo?
    let auto: Bool

    /// Seconds to go, from the speed so far. `nil` until enough is done to tell.
    var remaining: Double? {
        guard let running, running.done > 0, running.total > 0, running.seconds > 1 else { return nil }
        return running.seconds / Double(running.done) * Double(max(0, running.total - running.done))
    }
}

/// `denoise.photo.info`: how a photo is denoised, and what else there is.
nonisolated struct DenoiseMethods: Decodable, Equatable, Sendable {
    nonisolated struct Method: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String?
        let version: String?
        let available: Bool
        var title: String { [name ?? id, version.map { "(\($0))" }].compactMap(\.self).joined(separator: " ") }
    }
    let model: Method
    let models: [Method]
}

/// What a person has to know before a model is installed. The engine asks for it back unchanged, so it is kept as it came.
nonisolated struct ModelTerms: Equatable, Identifiable, Sendable {
    let json: JSON
    var id: String { json["id"].string ?? "" }
    var name: String { json["name"].string ?? id }
    var version: String { json["version"].string ?? "" }
    var licence: String { json["licence"]["name"].string ?? json["licence"].string ?? "" }
    var notice: String? { json["licence"]["notice"].string ?? json["notice"].string }
    var url: URL? { (json["licence"]["url"].string ?? json["url"].string).flatMap(URL.init(string:)) }
    /// `nil`: the terms do not say.
    var allowsCommercialUse: Bool? { json["licence"]["commercial"].bool }
    var downloadHost: String? { json["downloadHost"].string }
    var downloadBytes: Int64? { json["downloadSizeBytes"].double.map { Int64($0) } }
    var isInstalled: Bool { json["installed"].bool ?? false }
    var isDefault: Bool { json["selected"].bool ?? false }
}

nonisolated struct ModelDownload: Decodable, Equatable, Sendable {
    let id: String
    /// `running`, `done`, `installing`, `installed`, `failed` or `cancelled`.
    let state: String
    var bytes: Double?
    var total: Double?
    var error: String?
    var isBusy: Bool { ["running", "done", "installing"].contains(state) }
}

nonisolated struct ModelDownloads: Decodable, Equatable, Sendable { let downloads: [ModelDownload] }

nonisolated struct LensProfiles: Decodable, Equatable, Sendable { let profiles: [String]; let chosen: String?; let database: Bool }

nonisolated extension Call {
    // MARK: AI Denoise

    static func denoiseStatus(_ photo: UInt64) -> Call { Call("denoise.status", ["id": JSON(photo)]) }
    static func denoiseMethods(_ photo: UInt64) -> Call { Call("denoise.photo.info", ["id": JSON(photo)]) }
    static func denoise(_ photo: UInt64, on: Bool) -> Call { Call("denoise.toggle", ["id": JSON(photo), "enabled": JSON(on)]) }
    static func denoise(_ photo: UInt64, with model: String) -> Call { Call("denoise.photo.model", ["id": JSON(photo), "model": JSON(model)]) }
    static func makeDenoised(_ photo: UInt64) -> Call { Call("denoise.queue", ["ids": JSON([photo]), "retry": true]) }
    static func cancelDenoise(_ photo: UInt64) -> Call { Call("denoise.cancel", ["id": JSON(photo)]) }

    static let denoiseModels = Call("denoise.models.list")
    /// How much the finished pictures take.
    static let denoiseUse = Call("denoise.status")
    /// `auto`, `cacheGb`.
    static func denoiseSettings(_ changes: [String: JSON]) -> Call { Call("denoise.settings", changes) }
    static let clearDenoised = Call("denoise.clear")
    static let denoiseDownloads = Call("denoise.models.downloads")
    /// Only after the person accepted the terms.
    static func downloadDenoiseModel(_ id: String) -> Call { Call("denoise.models.download", ["id": JSON(id), "acknowledged": true]) }
    static func cancelDenoiseDownload(_ id: String) -> Call { Call("denoise.models.downloadCancel", ["id": JSON(id)]) }
    static func inspectDenoiseModel(_ path: String) -> Call { Call("denoise.models.inspect", ["path": JSON(path)]) }
    static func installDenoiseModel(_ path: String, _ accepted: ModelTerms) -> Call {
        Call("denoise.models.install", ["path": JSON(path), "acknowledged": true, "inspectedModel": accepted.json])
    }
    static func removeDenoiseModel(_ id: String) -> Call { Call("denoise.models.remove", ["id": JSON(id)]) }
    /// `nil`: the built-in one.
    static func denoiseByDefault(with id: String?) -> Call { Call("denoise.models.select", ["id": JSON(id)]) }

    // MARK: Optics

    static func lensCorrections(_ on: Bool) -> Call { merge(["optics": ["lens_profile": JSON(on)]], label: "Lens Corrections") }
    static func removesFringes(_ on: Bool) -> Call { merge(["optics": ["remove_ca": JSON(on)]], label: "Remove Chromatic Aberration") }
    static let lensProfiles = Call("lens.profiles")
    static func lensProfile(_ name: String, for photo: UInt64) -> Call { Call("photo.chooseLensProfile", ["ids": JSON([photo]), "lens": JSON(name)]) }
    static let lensDatabase = Call("lens.databaseStatus")
    static let downloadLensDatabase = Call("lens.downloadDatabase")

    static func defringeStatus(_ photo: UInt64) -> Call { Call("aiDefringe.status", ["id": JSON(photo)]) }
    static func defringe(_ photo: UInt64, on: Bool) -> Call { Call("aiDefringe.toggle", ["id": JSON(photo), "enabled": JSON(on)]) }
    static func retryDefringe(_ photo: UInt64) -> Call { Call("aiDefringe.retry", ["id": JSON(photo)]) }
    static func inspectDefringeModel(_ path: String) -> Call { Call("aiDefringe.models.inspect", ["path": JSON(path)]) }
    static func installDefringeModel(_ path: String, _ accepted: ModelTerms) -> Call {
        Call("aiDefringe.models.install", ["path": JSON(path), "acknowledged": true, "model": accepted.json])
    }
    static let removeDefringeModel = Call("aiDefringe.models.remove")

    static func removesHotPixels(_ on: Bool) -> Call { merge(["detail": ["nr_outliers": JSON(on)]], label: "Remove Hot Pixels") }

    // MARK: Lens blur

    static func lensBlur(_ on: Bool) -> Call { merge(["lens_blur": ["enabled": JSON(on)]], label: "Lens Blur") }
    static func bokeh(_ shape: String) -> Call { Call("lensBlur.bokeh", ["bokeh": JSON(shape)]) }
    /// `nil`: the photo's subject.
    static func focus(on mask: Int?) -> Call { merge(["lens_blur": ["focus_mask": mask.map { JSON($0) } ?? .null]], label: "Lens Blur Focus") }
    static let findSubject = Call("lensBlur.findSubject")
    static let resetBlurBrush = Call("lensBlur.brushReset")
    /// `points`: of the photo.
    static func blurStroke(sharp: Bool, _ points: [Position], pressure: [Double]?, size: Double, erase: Bool) -> Call {
        var p: [String: JSON] = [
            "mode": sharp ? "focus" : "blur", "points": .array(points.map { .array([JSON($0.x), JSON($0.y)]) }), "size": JSON(size), "erase": JSON(erase),
        ]
        if let pressure { p["pressure"] = .array(pressure.map { JSON($0) }) }
        return Call("lensBlur.brushStroke", p)
    }
    static let maskModel = Call("segment.model.status")
}
