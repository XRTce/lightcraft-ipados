import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Files to test with, made when they are needed. Also part of the UI tests, so without the app's own types.
enum TestMedia {
    static func folder(_ name: String = "Test") throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "\(name) \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A picture with something in it. `n` makes them differ.
    static func picture(_ n: Int, size: CGSize = CGSize(width: 600, height: 400)) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = [UIColor(hue: Double(n % 10) / 10, saturation: 0.6, brightness: 0.9 - 0.1 * Double(n / 10), alpha: 1).cgColor, UIColor.black.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 40 + 30 * (n % 10), y: 60, width: 120, height: 120))
        }.cgImage!
    }

    @discardableResult
    static func photo(_ n: Int, in folder: URL, type: UTType = .jpeg) throws -> URL {
        let file = folder.appending(path: "IMG_\(1000 + n)").appendingPathExtension(for: type)
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        let taken = DateComponents(calendar: .init(identifier: .gregorian), year: 2026, month: 5, day: 10 + n % 2, hour: 10, minute: n % 10)
        let exif = [kCGImagePropertyExifDateTimeOriginal: "2026:05:\(10 + n % 2) 10:0\(n % 10):00"]
        CGImageDestinationAddImage(target, picture(n), [kCGImagePropertyExifDictionary: exif, kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        try date(file, taken)
        return file
    }

    /// As a camera dates its files.
    private static func date(_ file: URL, _ taken: DateComponents) throws {
        guard let date = taken.date else { return }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
    }

    static func video(_ codec: AVVideoCodecType, seconds: Double = 2, in folder: URL) async throws -> URL {
        let file = folder.appending(path: "CLIP_\(codec.rawValue).mov")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let (width, height) = (640, 360)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let frames = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.5, alpha: 1))
            context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context?.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.2, alpha: 1))
            context?.fill(CGRect(x: frame * 5, y: 120, width: 100, height: 100))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return file
    }

    /// Three shots of one scene, 2 EV apart, taken in the same second; `times` over.
    static func bracket(in folder: URL, times: Int = 1) throws -> [URL] {
        let (width, height) = (900, 600)
        let shots = [(-2.0, "1/500"), (0, "1/125"), (2, "1/30")]
        return try Array(repeating: shots, count: times).joined().enumerated().map { index, shot in
            // (no two files are the same)
            let gain = pow(2, shot.0) * (1 - 0.02 * Double(index / 3))
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    // (a bright sky over dark ground with detail in both)
                    let (u, v) = (Double(x) / Double(width), Double(y) / Double(height))
                    let texture = 1 + 0.35 * sin(u * 60) * cos(v * 45) + 0.2 * sin((u + v) * 140)
                    let light = (v < 0.5 ? 0.9 - v : 0.03 + 0.04 * u) * texture
                    for (channel, tint) in [v < 0.5 ? 0.6 : 1.0, 0.8, v < 0.5 ? 1.0 : 0.5].enumerated() {
                        let linear = min(1, light * tint * gain)
                        let coded = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
                        bytes[(y * width + x) * 4 + channel] = UInt8((coded * 255).rounded())
                    }
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
                let image = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false,
                    intent: .defaultIntent)
            else { throw CocoaError(.fileWriteUnknown) }
            let parts = shot.1.split(separator: "/").compactMap { Double($0) }
            let exif: [CFString: Any] = [
                kCGImagePropertyExifDateTimeOriginal: "2026:05:12 18:30:00", kCGImagePropertyExifExposureTime: parts[0] / parts[1],
                kCGImagePropertyExifFNumber: 8.0, kCGImagePropertyExifISOSpeedRatings: [100],
            ]
            let file = folder.appending(path: "HDR_\(index).jpg")
            guard let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(target, image, [kCGImagePropertyExifDictionary: exif, kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
            try date(file, DateComponents(calendar: .init(identifier: .gregorian), year: 2026, month: 5, day: 12, hour: 18, minute: 30))
            return file
        }
    }
}
