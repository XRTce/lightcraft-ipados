nonisolated extension Call {
    static func merge(_ kind: MergeKind, _ options: MergeOptions, preview: Bool = false) -> Call {
        var p: [String: JSON] = ["autoSettings": JSON(options.autoSettings)]
        if kind != .panorama {
            p["align"] = JSON(options.align)
            p["deghost"] = JSON(options.deghost.rawValue)
            // (the overlay marks where the finished photo comes from one frame only)
            if preview, options.showsDeghosting, options.deghost != .none { p["showOverlay"] = true }
        }
        if kind != .hdr {
            p["projection"] = JSON(options.projection.rawValue)
            p["boundaryWarp"] = JSON(options.boundaryWarp.rounded())
            p["autoCrop"] = JSON(options.autoCrop)
            p["fillEdges"] = JSON(options.fillEdges)
        }
        if kind == .panorama, let most = options.maxMegapixels { p["maxMegapixels"] = JSON(most) }
        if !preview { p["stack"] = JSON(options.stack) }
        return switch kind {
        case .hdr: Call("merge.hdr", p)
        case .panorama: Call("merge.panorama", p)
        case .hdrPanorama: Call("merge.hdrPanorama", p)
        }
    }
}
