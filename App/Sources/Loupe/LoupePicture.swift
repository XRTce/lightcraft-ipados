import CoreGraphics
import LightCraftBridge
import Metal
import Synchronization
import os

/// How long a picture takes from being asked for to being on the glass: the intervals "Picture" in Instruments, under the
/// app's name and *Loupe*, and in the debug overlay.
nonisolated final class LoupeTiming: Sendable {
    private static let signposter = OSSignposter(subsystem: "io.github.xrtce.LightCraftPad", category: "Loupe")
    private static let latest = Mutex<Double?>(nil)
    /// Milliseconds, of the newest picture that was shown.
    static var last: Double? { latest.withLock { $0 } }

    private let start = ContinuousClock.now
    private let interval: Mutex<OSSignpostIntervalState?>

    /// `what`: the kind of picture, for Instruments.
    init(_ what: StaticString) { interval = Mutex(Self.signposter.beginInterval("Picture", id: Self.signposter.makeSignpostID(), "\(what)")) }

    func rendered() { Self.signposter.emitEvent("Rendered") }

    /// On the glass. Only the first time counts.
    func shown() {
        guard let state = interval.withLock({ state in defer { state = nil }; return state }) else { return }
        Self.signposter.endInterval("Picture", state)
        let time = ContinuousClock.now - start
        Self.latest.withLock { $0 = Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1000 }
    }
}

/// A rendered picture as Metal draws it. The engine's own texture where it rendered on the GPU, else one upload.
nonisolated final class LoupePicture: @unchecked Sendable {
    // (`@unchecked`: the texture is never written again once this exists)
    let texture: any MTLTexture
    /// Linear, and brighter than white in places.
    let isHDR: Bool
    let timing: LoupeTiming?
    /// Keeps the engine's texture alive.
    private let frame: Frame?
    private let copy = Mutex<CGImage?>(nil)

    var size: CGSize { CGSize(width: texture.width, height: texture.height) }

    init(_ frame: Frame, timing: LoupeTiming? = nil) throws {
        let (width, height) = (Int(frame.width()), Int(frame.height()))
        switch frame.source() {
        case .texture(let object):
            guard let raw = UnsafeRawPointer(bitPattern: UInt(object)),
                let texture = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? any MTLTexture
            else { throw LoupeError.noPicture }
            (self.texture, isHDR) = (texture, false)
        case .rgba8(let address): (texture, isHDR) = (try Self.upload(address, width, height, .rgba8Unorm), false)
        case .halfFloat(let address): (texture, isHDR) = (try Self.upload(address, width, height, .rgba16Float), true)
        }
        self.frame = frame
        self.timing = timing
        timing?.rendered()
    }

    init(_ pixels: Pixels) throws {
        texture = try pixels.rgba.withUnsafeBytes {
            guard let start = $0.baseAddress else { throw LoupeError.noPicture }
            return try Self.texture(start, Int(pixels.width), Int(pixels.height), .rgba8Unorm)
        }
        (isHDR, timing, frame) = (false, nil, nil)
        copy.withLock { $0 = try? pixels.cgImage(space: CGColorSpace.displayP3) }
    }

    /// For what is drawn by SwiftUI: the crop tool's stage, the magnifier. Reads the picture back the first time, so ask for
    /// it away from the main actor where it is known to be needed.
    var image: CGImage? {
        copy.withLock { image in
            if image == nil { image = try? frame?.pixels().cgImage(space: CGColorSpace.displayP3) }
            return image
        }
    }

    private static func upload(_ address: UInt64, _ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> any MTLTexture {
        guard let start = UnsafeRawPointer(bitPattern: UInt(address)) else { throw LoupeError.noPicture }
        return try texture(start, width, height, format)
    }

    private static func texture(_ start: UnsafeRawPointer, _ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard width > 0, height > 0, let texture = LoupeRenderer.shared?.device.makeTexture(descriptor: descriptor) else { throw LoupeError.noPicture }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: start, bytesPerRow: width * (format == .rgba16Float ? 8 : 4))
        return texture
    }
}

nonisolated enum LoupeError: LocalizedError {
    case noPicture
    var errorDescription: String? { String(localized: "The picture could not be brought to the screen.") }
}
