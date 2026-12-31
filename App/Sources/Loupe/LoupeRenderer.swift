import LightCraftBridge
import Metal
import QuartzCore
import UIKit

/// Draws pictures into the loupe's layer, or into any texture (tests). Pictures are display-encoded Display P3, HDR ones linear.
nonisolated final class LoupeRenderer: @unchecked Sendable {
    // (`@unchecked`: Metal's device, queue and pipelines are thread-safe, and nothing here changes)
    static let shared = LoupeRenderer()

    struct Quad {
        let picture: LoupePicture
        let place: CGRect
    }

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let ordinary: any MTLRenderPipelineState
    private let extended: any MTLRenderPipelineState

    /// The layer's format for pictures without and with HDR. The first is what the screen has, so nothing is converted and a
    /// drawable takes half the memory.
    static func format(hdr: Bool) -> MTLPixelFormat { hdr ? .rgba16Float : .bgra8Unorm }
    static func space(hdr: Bool) -> CGColorSpace? { CGColorSpace(name: hdr ? CGColorSpace.extendedLinearDisplayP3 : CGColorSpace.displayP3) }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            // (compiled here, in a few milliseconds, so building the app needs no Metal toolchain)
            let library = try? device.makeLibrary(source: Self.shaders, options: nil)
        else { return nil }
        func pipeline(_ hdr: Bool) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "corner")
            descriptor.fragmentFunction = library.makeFunction(name: hdr ? "extended" : "ordinary")
            descriptor.colorAttachments[0].pixelFormat = Self.format(hdr: hdr)
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let ordinary = pipeline(false), let extended = pipeline(true) else { return nil }
        (self.device, self.queue, self.ordinary, self.extended) = (device, queue, ordinary, extended)
    }

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;
        struct Corner { float4 position [[position]]; float2 at; };

        vertex Corner corner(uint i [[vertex_id]], constant float4 &place [[buffer(0)]]) {
            float2 at = float2(i & 1, i >> 1);
            return { float4(mix(place.x, place.z, at.x), mix(place.y, place.w, at.y), 0, 1), at };
        }
        constexpr sampler smooth_sampler(filter::linear, address::clamp_to_edge);

        fragment float4 ordinary(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]]) {
            return float4(picture.sample(smooth_sampler, in.at).rgb, 1);
        }
        fragment float4 extended(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]], constant bool &is_linear [[buffer(0)]]) {
            float3 c = picture.sample(smooth_sampler, in.at).rgb;
            if (!is_linear) { c = select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
            return float4(c, 1);
        }
        """

    /// Draw the pictures over each other, the last on top. Where there is none the target is clear.
    func draw(_ quads: [Quad], in geometry: LoupeGeometry, displayScale: Double, hdr: Bool, to target: any MTLTexture) -> (any MTLCommandBuffer)? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(hdr ? extended : ordinary)
        for quad in quads {
            var place = geometry.clip(LoupeGeometry.onPixels(quad.place, texture: quad.picture.size, displayScale: displayScale))
            encoder.setVertexBytes(&place, length: MemoryLayout.size(ofValue: place), index: 0)
            var isLinear = quad.picture.isHDR
            encoder.setFragmentBytes(&isLinear, length: 1, index: 0)
            encoder.setFragmentTexture(quad.picture.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return buffer
    }
}

/// The layer the photo is on. It covers the loupe and stands still; the photo moves in it.
final class PictureLayerView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer? { layer as? CAMetalLayer }

    private(set) var whole: LoupePicture?
    private(set) var detail: (image: LoupePicture, part: Part)?
    /// Where the whole picture lies.
    private(set) var place = CGRect.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        metal?.device = LoupeRenderer.shared?.device
        metal?.isOpaque = false
        metal?.framebufferOnly = true
        // (so the photo moves in the same frame as the handles SwiftUI draws over it)
        metal?.presentsWithTransaction = true
        NotificationCenter.default.addObserver(self, selector: #selector(setNeedsLayout), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func show(_ whole: LoupePicture?, detail: (image: LoupePicture, part: Part)?) {
        guard whole !== self.whole || detail?.image !== self.detail?.image else { return }
        (self.whole, self.detail) = (whole, detail)
        setNeedsLayout()
    }

    func move(to place: CGRect) {
        guard place != self.place else { return }
        self.place = place
        setNeedsLayout()
    }

    /// Once per frame at most, whatever changed in it.
    override func layoutSubviews() {
        super.layoutSubviews()
        draw()
    }

    private func draw() {
        // (iPadOS ends an app that draws in the background)
        guard let metal, let renderer = LoupeRenderer.shared, UIApplication.shared.applicationState != .background else { return }
        let scale = traitCollection.displayScale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 0, size.height > 0, window != nil else { return }
        let hdr = whole?.isHDR == true || detail?.image.isHDR == true
        if metal.drawableSize != size || metal.contentsScale != scale { (metal.drawableSize, metal.contentsScale) = (size, scale) }
        if metal.pixelFormat != LoupeRenderer.format(hdr: hdr) || metal.colorspace == nil {
            metal.pixelFormat = LoupeRenderer.format(hdr: hdr)
            metal.colorspace = LoupeRenderer.space(hdr: hdr)
            metal.preferredDynamicRange = hdr ? .high : .standard
        }
        var quads: [LoupeRenderer.Quad] = []
        if let whole { quads.append(.init(picture: whole, place: place)) }
        if let detail { quads.append(.init(picture: detail.image, place: LoupeGeometry.place(detail.part, in: place))) }
        guard let drawable = metal.nextDrawable(),
            let buffer = renderer.draw(quads, in: LoupeGeometry(bounds: bounds.size, aspect: 1), displayScale: scale, hdr: hdr, to: drawable.texture)
        else { return }
        let timings = quads.compactMap(\.picture.timing)
        #if targetEnvironment(simulator)
        // (its drawables do not tell when they are shown)
        buffer.addCompletedHandler { _ in timings.forEach { $0.shown() } }
        #else
        drawable.addPresentedHandler { _ in timings.forEach { $0.shown() } }
        #endif
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
    }

    nonisolated deinit {}
}
