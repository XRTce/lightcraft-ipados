import CoreImage
import LightCraftBridge
import Vision

/// Finds the subject, the people or a tapped object of a photo with the system's own models: nothing to download, nothing
/// leaves the iPad.
nonisolated enum FindSubject {
    struct NothingFound: LocalizedError {
        let kind: FoundKind
        var errorDescription: String? {
            switch kind {
            case .people: String(localized: "No people were found in this photo.")
            case .object: String(localized: "Nothing stands out there. Tap the middle of an object, or paint it with the brush.")
            case .subject, .background: String(localized: "No clear subject was found in this photo.")
            }
        }
    }

    /// What is selected of `image`, soft at the edges. `point`: where an object was tapped, 0 to 1 from the top left.
    static func coverage(of image: CGImage, _ kind: FoundKind, at point: Position? = nil) async throws -> Coverage {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try find(image, kind, point) }) }
        }
    }

    private static func find(_ image: CGImage, _ kind: FoundKind, _ point: Position?) throws -> Coverage {
        let handler = VNImageRequestHandler(cgImage: image)
        if kind == .people {
            // (the segmentation marks something in photos without people, too: dandelions, eagles)
            guard hasPeople(handler) else { throw NothingFound(kind: kind) }
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try handler.perform([request])
            guard let mask = request.results?.first?.pixelBuffer else { throw NothingFound(kind: kind) }
            return try read(CIImage(cvPixelBuffer: mask), kind)
        }
        if let point {
            // One person of a group first: as a foreground, people who touch are one object.
            let people = VNGeneratePersonInstanceMaskRequest()
            if (try? handler.perform([people])) != nil, let found = people.results?.first, let one = instance(of: found, at: point) {
                return try read(CIImage(cvPixelBuffer: try found.generateScaledMaskForImage(forInstances: one, from: handler)), kind)
            }
        }
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { throw NothingFound(kind: kind) }
        var instances = found.allInstances
        if let point {
            guard let one = instance(of: found, at: point) else { throw NothingFound(kind: kind) }
            instances = one
        }
        return try read(CIImage(cvPixelBuffer: try found.generateScaledMaskForImage(forInstances: instances, from: handler)), kind)
    }

    /// Whether a person or a face is seen at all.
    private static func hasPeople(_ handler: VNImageRequestHandler) -> Bool {
        let bodies = VNDetectHumanRectanglesRequest(), faces = VNDetectFaceRectanglesRequest()
        bodies.upperBodyOnly = true
        // (if neither runs, the segmentation has the say)
        guard (try? handler.perform([bodies, faces])) != nil else { return true }
        return bodies.results?.isEmpty == false || faces.results?.isEmpty == false
    }

    /// The instance a point lies on: the mask holds its number there, and 0 where there is none.
    private static func instance(of found: VNInstanceMaskObservation, at p: Position) -> IndexSet? {
        let labels = found.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        let (width, height) = (CVPixelBufferGetWidth(labels), CVPixelBufferGetHeight(labels))
        guard let start = CVPixelBufferGetBaseAddress(labels), width > 0, height > 0, (0...1).contains(p.x), (0...1).contains(p.y) else { return nil }
        let (x, y) = (min(width - 1, Int(p.x * Double(width))), min(height - 1, Int(p.y * Double(height))))
        let label = Int(start.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(labels) + x, as: UInt8.self))
        return label > 0 && found.allInstances.contains(label) ? [label] : nil
    }

    private static func read(_ mask: CIImage, _ kind: FoundKind) throws -> Coverage {
        let width = Int(mask.extent.width), height = Int(mask.extent.height)
        var values = Data(count: width * height)
        // (a mask is numbers, not colours: no colour management)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        values.withUnsafeMutableBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            context.render(mask, toBitmap: start, rowBytes: width, bounds: mask.extent, format: .R8, colorSpace: nil)
        }
        guard values.contains(where: { $0 > 127 }) else { throw NothingFound(kind: kind) }
        return Coverage(width: UInt32(width), height: UInt32(height), values: values)
    }
}
