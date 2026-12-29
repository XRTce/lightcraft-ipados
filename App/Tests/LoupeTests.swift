import LightCraftBridge
import Metal
import Testing
import UIKit
@testable import LightCraftPad

/// Where the photo lies in the loupe, and what Metal draws there.
struct LoupeTests {
    private let landscape = LoupeGeometry(bounds: CGSize(width: 800, height: 600), aspect: 1.5)
    private let portrait = LoupeGeometry(bounds: CGSize(width: 600, height: 800), aspect: 1.5)

    private func near(_ a: Double, _ b: Double, _ slack: Double = 1e-6) -> Bool { abs(a - b) <= slack }

    // MARK: Geometry

    @Test(arguments: [0.4, 0.75, 1.0, 1.5, 3.0]) func allOfThePhotoIsSeenAtZoomOne(aspect: Double) {
        for bounds in [CGSize(width: 800, height: 600), CGSize(width: 320, height: 900)] {
            let g = LoupeGeometry(bounds: bounds, aspect: aspect), size = g.fitted
            #expect(near(size.width / size.height, aspect, 1e-9))
            #expect(near(size.width, bounds.width) || near(size.height, bounds.height))
            #expect(size.width <= bounds.width + 1e-6 && size.height <= bounds.height + 1e-6)
        }
    }

    /// At actual size the picture is as many pixels as the photo, also where its long side lies along the loupe's short one.
    @Test func actualSizeIsAPixelForAPixelAndRendersAllOfThem() {
        for g in [landscape, portrait] {
            let zoom = g.actualSize(native: 6000, displayScale: 2)
            #expect(near(g.fitted.width * zoom * 2, 6000))
            // The engine is asked for this many times the loupe's pixels, into which it fits the photo.
            let sharp = g.sharpness(zoom: zoom, native: 6000, displayScale: 2)
            #expect(near(g.fitted.width * 2 * sharp, 6000), "no pixel of the photo is missing")
            #expect(near(g.sharpness(zoom: 16, native: 6000, displayScale: 2), sharp), "nor made up")
        }
        #expect(landscape.closeUp(native: 900, displayScale: 2) == 2, "a small photo is enlarged all the same")
    }

    @Test func thePartInViewComesBackToItsPlace() throws {
        for (zoom, middle) in [(1.5, CGPoint(x: 0.5, y: 0.5)), (4, CGPoint(x: 0, y: 1)), (9, CGPoint(x: 0.7, y: 0.2))] {
            let frame = landscape.frame(zoom: zoom, middle: middle)
            let part = try #require(landscape.part(of: frame))
            let place = LoupeGeometry.place(part, in: frame), seen = CGRect(origin: .zero, size: landscape.bounds).intersection(frame)
            #expect(near(place.minX, seen.minX) && near(place.maxX, seen.maxX) && near(place.minY, seen.minY) && near(place.maxY, seen.maxY))
        }
        #expect(landscape.part(of: CGRect(x: 900, y: 0, width: 100, height: 100)) == nil)
    }

    @Test func aZoomedPhotoLeavesNoGapAndASmallerOneIsCentred() {
        let far = landscape.frame(zoom: 3, middle: CGPoint(x: 0, y: 0))
        #expect(far.minX == 0 && far.minY == 0 && far.maxX > 800)
        let whole = landscape.frame(zoom: 1, middle: CGPoint(x: 0, y: 0))
        #expect(near(whole.midX, 400) && near(whole.midY, 300))
    }

    @Test func turningTheIPadKeepsThePlaceAndTheSizeOfThePhoto() {
        let place = CGPoint(x: 0.6, y: 0.4), before = landscape.frame(zoom: 5, middle: place)
        let zoom = portrait.zoom(keeping: 5, from: landscape), after = portrait.frame(zoom: zoom, middle: landscape.middle(of: before))
        #expect(near(before.width, after.width))
        #expect(near(portrait.middle(of: after).x, place.x) && near(portrait.middle(of: after).y, place.y))
        #expect(portrait.zoom(keeping: 1, from: landscape) == 1, "one that was seen whole still is")
    }

    // MARK: What Metal draws

    private static let red = Pixels(width: 2, height: 1, rgba: Data([255, 0, 0, 255, 0, 0, 255, 255]))

    private func draw(_ quads: [LoupeRenderer.Quad], hdr: Bool) throws -> [Float] {
        let renderer = try #require(LoupeRenderer.shared)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: LoupeRenderer.format(hdr: hdr), width: 8, height: 4, mipmapped: false)
        (descriptor.usage, descriptor.storageMode) = ([.renderTarget, .shaderRead], .shared)
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let buffer = try #require(
            renderer.draw(quads, in: LoupeGeometry(bounds: CGSize(width: 8, height: 4), aspect: 1), displayScale: 1, hdr: hdr, to: target))
        buffer.commit()
        buffer.waitUntilCompleted()
        #expect(buffer.error == nil)
        let all = MTLRegionMake2D(0, 0, 8, 4)
        if hdr {
            var half = [UInt16](repeating: 0, count: 8 * 4 * 4)
            target.getBytes(&half, bytesPerRow: 8 * 8, from: all, mipmapLevel: 0)
            return half.map { Float(Float16(bitPattern: $0)) }
        }
        var bytes = [UInt8](repeating: 0, count: 8 * 4 * 4)
        target.getBytes(&bytes, bytesPerRow: 8 * 4, from: all, mipmapLevel: 0)
        // (as red, green, blue: the layer has blue first)
        for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }
        return bytes.map { Float($0) / 255 }
    }

    @Test func aPictureIsDrawnUprightInItsPlaceAndNowhereElse() throws {
        let picture = try LoupePicture(Self.red)
        let pixels = try draw([.init(picture: picture, place: CGRect(x: 2, y: 1, width: 4, height: 2))], hdr: false)
        func pixel(_ x: Int, _ y: Int) -> [Float] { Array(pixels[(y * 8 + x) * 4..<(y * 8 + x) * 4 + 4]) }
        #expect(pixel(2, 1) == [1, 0, 0, 1] && pixel(5, 2) == [0, 0, 1, 1])
        #expect(pixel(0, 0) == [0, 0, 0, 0] && pixel(2, 0)[3] == 0 && pixel(6, 1)[3] == 0)
    }

    /// The same photo is as bright on the layer for HDR, whose numbers are linear, as on the ordinary one.
    @Test func anOrdinaryPictureKeepsItsTonesAmongHDROnes() throws {
        let gray = try LoupePicture(Pixels(width: 1, height: 1, rgba: Data([128, 128, 128, 255])))
        let linear = try draw([.init(picture: gray, place: CGRect(x: 0, y: 0, width: 8, height: 4))], hdr: true)
        #expect(abs(linear[0] - 0.2159) < 0.003)
    }

    /// From an HDR edit in the engine to the numbers the screen gets: some are brighter than white.
    @Test func anHDREditReachesTheScreenBrighterThanWhite() async throws {
        let engine = try await Engine.open()
        let photo = try #require(try await engine.grid().first)
        try await engine.run(.select([photo.id]))
        try await engine.run(Call("develop.hdr", ["enabled": true]))
        try await engine.setControl("light.exposure", to: 3)
        let request = ViewRequest(photo: photo.id, maxWidth: 256, maxHeight: 256, draft: false, cropped: true, before: false, overlay: .none, part: nil)
        let place = CGRect(x: 0, y: 0, width: 8, height: 4)
        let bright = try await engine.frame(request, hdr: true).picture
        #expect(bright.isHDR)
        let most = try draw([.init(picture: bright, place: place)], hdr: true).max() ?? 0
        #expect(most > 1.2)
        let ordinary = try await engine.frame(request, hdr: false).picture
        #expect(!ordinary.isHDR)
        let white = try draw([.init(picture: ordinary, place: place)], hdr: true).max() ?? 9
        #expect(white <= 1.001)
    }

    /// The loupe's picture and the copy that SwiftUI draws are the same.
    @Test func theCopyShowsWhatTheTextureShows() async throws {
        let engine = try await Engine.open()
        let photo = try #require(try await engine.grid().first)
        let request = ViewRequest(photo: photo.id, maxWidth: 300, maxHeight: 300, draft: false, cropped: true, before: false, overlay: .none, part: nil)
        let picture = try await engine.frame(request, hdr: false).picture
        let copy = try #require(picture.image), direct = try await engine.view(request).image
        #expect(picture.size == CGSize(width: copy.width, height: copy.height) && copy.width == direct.width)
        let (a, b) = (try #require(copy.dataProvider?.data as Data?), try #require(direct.dataProvider?.data as Data?))
        #expect(a.count == b.count && zip(a, b).filter { abs(Int($0) - Int($1)) > 3 }.count < a.count / 100)
    }
}

/// The tools on a photo that is cropped, turned and zoomed. The editor is a real one, without its views.
struct ToolPlacementTests {
    private func editor() async throws -> (EditorModel, UInt64) {
        let library = LibraryModel(folder: nil)
        library.start()
        try await wait { !library.photos.isEmpty }
        let editor = EditorModel(library: library), photo = try #require(library.photos.first?.id)
        editor.show(photo)
        editor.frame = CGRect(x: 0, y: 50, width: 800, height: 500)
        editor.loupeChanged(pixels: CGSize(width: 400, height: 300), visible: nil)
        try await wait { editor.map != nil && library.develop?.photo == photo }
        return (editor, photo)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    /// Zoomed by `zoom` around the middle of the loupe.
    private func frame(_ zoom: Double) -> CGRect {
        CGRect(x: 400 - 400 * zoom, y: 300 - 250 * zoom, width: 800 * zoom, height: 500 * zoom)
    }

    @Test func handlesStayOnThePhotoWhenItIsCroppedTurnedAndZoomed() async throws {
        let (editor, photo) = try await editor()
        let library = editor.library, tool = editor.masks
        await library.run(.addMask(.radial(.init(center: Position(x: 0.45, y: 0.5), rx: 0.15, ry: 0.1)), op: nil)).value
        try await wait { tool.gradient != nil }

        func check(_ what: String) throws {
            let gradient = try #require(tool.gradient), scale = try #require(tool.scale)
            for zoom in [1.0, 3, 16] {
                editor.frame = frame(zoom)
                let handles = tool.handles(of: gradient)
                #expect(handles.count > 3, "\(what)")
                for (handle, at) in handles {
                    // Where it is drawn is where the photo has it…
                    let there = try #require(editor.onPhoto([editor.onPicture(at)], .mask).first)
                    let expected = try #require(gradient.position(handle, on: scale, gap: 32 / editor.longEdgeOnScreen))
                    #expect(hypot(there.x - expected.x, there.y - expected.y) < 0.002, "\(what), zoom \(zoom), \(handle)")
                    // …and where a finger takes hold of it.
                    #expect(tool.grabs(CGPoint(x: at.x + 8, y: at.y - 8)))
                }
            }
        }
        try check("as it was")
        func middle() throws -> CGPoint {
            let gradient = try #require(tool.gradient), body = tool.handles(of: gradient).first { $0.handle == .body }
            return try #require(body).at
        }
        let body = try middle()

        func change(_ call: Call, _ what: String) async throws {
            let before = editor.map
            await library.run(call).value
            editor.invalidate()
            try await wait { editor.map !== before && editor.map != nil }
            try check(what)
        }
        try await change(.crop(Edits.Rect(x0: 0.1, y0: 0.15, x1: 0.8, y1: 0.9), angle: 0), "cropped")
        let cropped = try middle()
        #expect(hypot(cropped.x - body.x, cropped.y - body.y) > 10, "it moved along with the photo")
        let geometry = try #require(library.edits?.crop.geometry)
        try await change(.straighten(12, from: geometry), "straightened")
        try await change(.rotateRight(photo), "turned")
        try await change(.flipHorizontal(photo), "mirrored")
    }

    /// Pulled by its pin, a painted mask moves with all its strokes, and that is one undo step.
    @Test func aBrushMaskMovesByItsPin() async throws {
        let (editor, _) = try await editor()
        let library = editor.library, tool = editor.masks
        await library.run(.addMask(.brush, op: nil)).value
        try await wait { tool.mask != nil }
        let mask = try #require(tool.mask).id
        let dabs = (0..<5).map { StrokeRecorder.Dab(position: Position(x: 0, y: 0), pressure: Double($0) / 5) }
        let points = (0..<5).map { Position(x: 0.3 + 0.05 * Double($0), y: 0.4) }
        await library.run(.brushStroke(mask: mask, dabs, at: points, brush: Brush(), erase: false)).value
        try await wait { !tool.pins.isEmpty }
        let before = try #require(tool.mask?.components.first?.shape), pin = try #require(tool.pins.first).at
        #expect(tool.grabs(pin))

        func touch(_ phase: LoupeTouch.Phase, _ at: CGPoint) {
            tool.touch(LoupeTouch(phase: phase, location: at, samples: [.init(position: editor.onPicture(at), pressure: nil, altitude: 1, azimuth: 0, roll: 0)], predicted: [], isPencil: false))
        }
        touch(.began, pin)
        for step in 1...6 { touch(.moved, CGPoint(x: pin.x + 20 * Double(step), y: pin.y)) }
        touch(.ended, CGPoint(x: pin.x + 120, y: pin.y))
        try await wait { (tool.pins.first?.at.x ?? 0) > pin.x + 119 && !library.isDragging }
        let after = try #require(tool.mask?.components.first?.shape)
        let (was, now) = (before["strokes"].array[0], after["strokes"].array[0])
        #expect(now["pressure"] == was["pressure"] && now["size"] == was["size"])
        let ways = zip(was["points"].array, now["points"].array).map { ($1["x"].double ?? 0) - ($0["x"].double ?? 0) }
        #expect(ways.count == was["points"].array.count && ways.allSatisfy { abs($0 - ways[0]) < 1e-6 && $0 > 0.05 })
        await library.run(Call("edit.undo")).value
        try await wait { tool.mask?.components.first?.shape == before }
    }

    /// Seen on screen, a mask turns the way the barrel is rolled, also where the photo is shown turned or mirrored.
    @Test func aMaskTurnsWithThePencil() async throws {
        let (editor, photo) = try await editor()
        let library = editor.library, tool = editor.masks
        await library.run(.addMask(.linear(start: Position(x: 0.45, y: 0.4), end: Position(x: 0.55, y: 0.6)), op: nil)).value
        try await wait { tool.gradient != nil }

        /// Degrees clockwise on screen from the gradient's start to its end.
        func direction() throws -> Double {
            let gradient = try #require(tool.gradient), handles = tool.handles(of: gradient)
            let a = try #require(handles.first { $0.handle == .start }).at, b = try #require(handles.first { $0.handle == .end }).at
            return atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        }
        func check(_ what: String) async throws {
            // (angles are only right in the picture's own proportions)
            editor.frame = CGRect(x: 20, y: 30, width: 500 * (try #require(editor.map).aspect()), height: 500)
            for rolled in [40.0, -40] {
                try await wait { !library.isDragging }
                let gradient = try #require(tool.gradient), before = try direction()
                let at = try #require(tool.handles(of: gradient).first { $0.handle == .body }).at
                func touch(_ phase: LoupeTouch.Phase, _ degrees: Double) {
                    let sample = LoupeTouch.Sample(position: editor.onPicture(at), pressure: 0.3, altitude: 1, azimuth: 0, roll: degrees * .pi / 180)
                    tool.touch(LoupeTouch(phase: phase, location: at, samples: [sample], predicted: [], isPencil: true))
                }
                touch(.began, 170) // (over the seam)
                for part in 1...4 { touch(.moved, remainder(170 + rolled * Double(part) / 4, 360)) }
                let turned = remainder(try direction() - before, 360)
                #expect(turned * rolled > 0 && abs(turned) > 25 && abs(turned) < 45, "\(what): \(turned) for \(rolled)")
                touch(.ended, remainder(170 + rolled, 360))
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        func change(_ call: Call) async throws {
            let before = editor.map
            await library.run(call).value
            editor.invalidate()
            try await wait { editor.map !== before && editor.map != nil }
        }
        try await check("as it was")
        try await change(.flipHorizontal(photo))
        try await check("mirrored")
        try await change(.rotateRight(photo))
        try await check("mirrored and turned")
        try await change(.flipHorizontal(photo))
        try await check("turned")
    }

    /// While a slider changes where a mask works, one sees where; afterwards only if one wants to.
    @Test func theSelectionShowsWhileItIsChanged() async throws {
        let (editor, _) = try await editor()
        let library = editor.library, tool = editor.masks
        await library.run(.addMask(.radial(.init(center: Position(x: 0.45, y: 0.5), rx: 0.15, ry: 0.1)), op: nil)).value
        try await wait { tool.gradient != nil }
        tool.showsTint = true
        let shown = tool.overlay
        #expect(shown != .none)
        tool.showsTint = false
        #expect(tool.overlay == .none)
        tool.drag(true, tintStays: true)
        tool.set("feather", 80)
        #expect(tool.overlay == shown)
        try await Task.sleep(for: .seconds(1.5))
        #expect(tool.overlay == shown, "as long as the finger is down")
        tool.drag(false, tintStays: true)
        #expect(tool.overlay == shown)
        try await wait { tool.overlay == .none }
        // A typed number has no drag around it.
        tool.set("feather", 20)
        #expect(tool.overlay == shown)
        // What the mask does is judged without the colour.
        tool.drag(true)
        #expect(tool.overlay == .none)
        tool.drag(false)
        tool.showsTint = true
        tool.drag(true, tintStays: true)
        tool.drag(false, tintStays: true)
        try await Task.sleep(for: .seconds(1.5))
        #expect(tool.overlay == shown, "who has it on keeps it")
    }

    @Test func aBrushShowsItselfWhileItsSettingsChange() async throws {
        let (editor, _) = try await editor()
        let tool = editor.masks
        tool.hand = .brush
        #expect(!tool.preview.isShown)
        tool.preview.hold(true)
        tool.brush.size = tool.brush.size == 0.1 ? 0.05 : 0.1
        try await Task.sleep(for: .seconds(1.5))
        #expect(tool.preview.isShown, "as long as the finger is down")
        tool.preview.hold(false)
        #expect(tool.preview.isShown)
        try await wait { !tool.preview.isShown }
        tool.brush.feather = tool.brush.feather == 10 ? 20 : 10
        #expect(tool.preview.isShown, "also for a key or a typed number")
        editor.remover.brush.size = 0.03
        #expect(editor.remover.preview.isShown)
    }

    @Test func aSpotsSourceCanBeGrabbedAtEveryZoom() async throws {
        let (editor, _) = try await editor()
        let tool = editor.remover
        for size in [0.003, 0.03] {
            let had = tool.spots.count
            await editor.library.run(.addSpot(.heal, [Position(x: 0.5, y: 0.5)], size: size, feather: 50, opacity: 100)).value
            try await wait { tool.spots.count > had && tool.selected != nil }
            let index = try #require(tool.selected)
            // (near the spot, as the engine puts it: small ones close together are the hard case)
            await editor.library.run(.spotSource(index, size * 2.5, 0)).value
            try await wait { abs((tool.spots[index].source_offset?.x ?? 0) - size * 2.5) < 1e-4 }
            for zoom in [1.0, 2, 4, 8, 16] {
                editor.frame = frame(zoom)
                let places = tool.places(of: index)
                let source = try #require(places.source?.first), spot = try #require(places.target.first)
                #expect(tool.grip(at: source) == .source(index), "size \(size), zoom \(zoom)")
                #expect(tool.grip(at: spot) == .spot(index), "size \(size), zoom \(zoom)")
                // A finger is not exact: a few points further out it still has it.
                #expect(tool.grip(at: CGPoint(x: source.x + 14, y: source.y)) == .source(index), "size \(size), zoom \(zoom)")
            }
        }
    }

    /// Only what is new is drawn: a frame late in a long stroke costs what one at its beginning does.
    @Test func aLongStrokeAddsNoWorkPerFrame() {
        let view = StrokeUIView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.begin(radius: 20, core: 0.5, color: .red, frame: view.bounds)
        var most = 0
        for i in 0..<4000 {
            let p = Position(x: 0.5 + 0.4 * cos(Double(i) / 60), y: 0.5 + 0.4 * sin(Double(i) / 47))
            view.draw([StrokeRecorder.Dab(position: p, pressure: 0.7)][...], predicted: [])
            most = max(most, view.pointsInChangingPieces)
        }
        #expect(most < 3000)
    }

    // MARK: Pencil

    /// The person's choice in the system's settings, in this app's terms; what has no meaning here does nothing.
    @Test(arguments: [
        (UIPencilPreferredAction.switchEraser, PencilAction.toggleEraser), (.switchPrevious, .previousTool), (.showColorPalette, .showPalette),
        (.showInkAttributes, .showPalette), (.showContextualPalette, .showPalette), (.ignore, .nothing), (.runSystemShortcut, .nothing),
    ])
    func theSystemsPencilSettingIsFollowed(preferred: UIPencilPreferredAction, action: PencilAction) { #expect(PencilAction(preferred) == action) }

    /// What squeeze and double-tap can do, a finger can do as well: the same calls the panel's buttons make.
    @Test func thePencilsActionsChangeWhatThePanelsButtonsChange() async throws {
        let (editor, _) = try await editor()
        let masks = editor.masks, remover = editor.remover
        masks.hand = .brush
        #expect(masks.act(.toggleEraser, at: nil) && masks.erases)
        #expect(masks.act(.toggleEraser, at: nil) && !masks.erases)
        #expect(masks.act(.showPalette, at: CGPoint(x: 5, y: 6)))
        #expect(masks.palette == CGPoint(x: 5, y: 6))
        #expect(masks.act(.showPalette, at: nil))
        #expect(masks.palette == nil)
        #expect(masks.act(.previousTool, at: nil) && masks.hand == nil)
        // Without a brush there is nothing to erase with: the photo's edits go off and on, in every tool.
        editor.pencil.onAction = { masks.act($0, at: $1) }
        editor.pencil.act(.toggleEraser, at: nil)
        #expect(!masks.erases && editor.showsBefore)
        editor.pencil.onAction = nil
        editor.pencil.act(.toggleEraser, at: nil)
        #expect(!editor.showsBefore)
        editor.pencil.act(.nothing, at: nil)
        #expect(!editor.showsBefore)
        (editor.tool, editor.tool) = (.crop, .remove)
        editor.pencil.onAction = { remover.act($0, at: $1) }
        editor.pencil.act(.previousTool, at: nil)
        #expect(editor.tool == .crop)
    }
}
