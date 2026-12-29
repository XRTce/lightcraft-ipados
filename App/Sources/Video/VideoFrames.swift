import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures and clips taken from a video, by the system. The original is only read.
nonisolated enum VideoFrames {
    static func image(of file: URL, at time: CMTime = .zero, longEdge: Int? = nil) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        if let longEdge {
            generator.maximumSize = CGSize(width: longEdge, height: longEdge)
        } else {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        return try await generator.image(at: time).image
    }

    /// The frame at `time` as a HEIC in a folder of its own, dated when it was filmed.
    static func saveFrame(of file: URL, at time: CMTime, name: String) async throws -> URL {
        let image = try await image(of: file, at: time)
        let to = try temporary(name, "heic")
        guard let target = CGImageDestinationCreateWithURL(to as CFURL, UTType.heic.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        var exif: [CFString: Any] = [:]
        if let start = try? await AVURLAsset(url: file).load(.creationDate)?.load(.dateValue) {
            exif[kCGImagePropertyExifDateTimeOriginal] = text(start.addingTimeInterval(time.seconds), "yyyy:MM:dd HH:mm:ss")
        }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyExifDictionary: exif] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        return to
    }

    /// The part `range` as a new clip, without compressing it again.
    static func saveClip(of file: URL, range: CMTimeRange, name: String) async throws -> URL {
        let asset = AVURLAsset(url: file)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileReadUnsupportedScheme) }
        session.timeRange = range
        let to = try temporary(name, "mov")
        try await session.export(to: to, as: .mov)
        return to
    }

    static func isVideo(_ file: URL) -> Bool { UTType(filenameExtension: file.pathExtension)?.conforms(to: .audiovisualContent) == true }

    /// Import `options` with the videos of `paths` in `videos`, and with what the system knows of them.
    static func apart(_ options: JSON) async -> JSON {
        guard case .object(var all) = options, case .array(let paths)? = all["paths"] else { return options }
        let isVideo = { (path: JSON) in path.string.map { Self.isVideo(URL(filePath: $0)) } == true }
        var videos: [JSON] = []
        for path in paths.filter(isVideo).compactMap(\.string) { videos.append(await facts(of: URL(filePath: path))) }
        guard !videos.isEmpty else { return options }
        all["paths"] = .array(paths.filter { !isVideo($0) })
        all["videos"] = .array(videos)
        return .object(all)
    }

    /// (a video the system cannot read is kept like any other, only without these)
    static func facts(of file: URL) async -> JSON {
        var facts: [String: JSON] = ["path": JSON(file.path(percentEncoded: false))]
        let asset = AVURLAsset(url: file)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
            let (size, turn) = try? await track.load(.naturalSize, .preferredTransform)
        {
            let shown = size.applying(turn)
            (facts["width"], facts["height"]) = (JSON(abs(shown.width).rounded()), JSON(abs(shown.height).rounded()))
        }
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite { facts["duration"] = JSON(seconds) }
        if let date = try? await asset.load(.creationDate)?.load(.dateValue) {
            facts["captured"] = JSON(text(date, "yyyy-MM-dd'T'HH:mm:ss"))
        }
        return .object(facts)
    }

    private static func text(_ date: Date, _ pattern: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = pattern
        return format.string(from: date)
    }

    private static func temporary(_ name: String, _ type: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name).appendingPathExtension(type)
    }
}
