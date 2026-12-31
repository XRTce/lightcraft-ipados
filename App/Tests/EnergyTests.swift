import LightCraftBridge
import SwiftUI
import Testing
@testable import LightCraftPad

/// What the editor costs while nothing changes and while a slider moves. Counts pictures, not time: every picture made for
/// nothing warms the iPad.
@Suite(.serialized) @MainActor
final class EnergyTests {
    private let library = LibraryModel(folder: nil)
    private let editor: EditorModel
    private var window: UIWindow?

    init() async throws {
        // (`-photos`: the demo library many times over, for the test that asks for it)
        // (registered, so it is never written to disk: the app of the UI tests has the same settings)
        UserDefaults.standard.register(defaults: ["photos": Test.current?.name.contains("LargeLibrary") == true ? 10_000 : 0])
        defer { UserDefaults.standard.register(defaults: ["photos": 0]) }
        editor = EditorModel(library: library)
        library.start()
        for _ in 0..<1500 where library.photos.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let photo = try #require(library.photos.first).id
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1300)
        window.rootViewController = UIHostingController(
            rootView: EditorView(photo: photo, editor: editor).environment(library).environment(ExportModel(library: library))
                .environment(StorageModel(library: library)).environment(TestMedia.sync(library)).environment(Router()))
        window.isHidden = false
        self.window = window
        for _ in 0..<1500 where editor.picture == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(editor.picture != nil)
        try await rest()
    }

    /// Until no picture was made for a while.
    private func rest() async throws {
        var last = -1
        while last != editor.work.renders || library.isDragging {
            last = editor.work.renders
            try await Task.sleep(for: .milliseconds(800))
        }
    }

    /// Until the app has done what it does after its start: kernels for the GPU, thumbnails, looking for faces and focus.
    private func warmUp() async throws {
        for _ in 0..<60 {
            let start = cpu
            try await Task.sleep(for: .seconds(1))
            if cpu - start < 0.1 { return }
        }
    }

    /// Seconds the main thread worked: what SwiftUI and following the engine cost.
    private var mainCPU: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    /// Of all threads.
    private var cpu: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Keeps what `work` costs with the results, for comparing by hand, and returns how many pictures it took.
    @discardableResult
    private func cost(_ name: String, of work: () async throws -> Void) async throws -> Int {
        let (before, start, mainStart) = (editor.work, cpu, mainCPU)
        try await work()
        let made = editor.work.renders - before.renders
        let digits = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
        let time = "\((cpu - start).formatted(digits)) s CPU, \((mainCPU - mainStart).formatted(digits)) s of it on the main thread"
        let text = "\(name): \(made) pictures, \((editor.work.pixels - before.pixels) / 1000) kpx, \(time)"
        print("ENERGY", text)
        Attachment.record(text, named: "energy \(name).txt")
        return made
    }

    private func drag(_ control: String, from: Double, by step: Double, steps: Int = 60) async throws {
        library.beginDrag()
        for i in 1...steps {
            library.set(control, to: from + Double(i) * step)
            try await Task.sleep(for: .milliseconds(16))
        }
        await library.endDrag().value
        try await rest()
    }

    /// One edit must not cost more the more photos there are.
    @Test func anEditInALargeLibrary() async throws {
        #expect(library.photos.count == 10_000)
        try await warmUp()
        try await cost("large library, idle 10 s") { try await Task.sleep(for: .seconds(10)) }
        try await cost("large library, exposure") { try await drag("light.exposure", from: 0, by: 0.01) }
        try await cost("large library, 10 short drags") {
            for i in 1...10 {
                library.beginDrag()
                library.set("light.contrast", to: Double(i))
                await library.endDrag().value
                try await Task.sleep(for: .milliseconds(300))
            }
            try await rest()
        }
        #expect(library.photos.first { $0.id == editor.photo }?.edited == true)
    }

    @Test func nothingIsDrawnWhileNothingChanges() async throws {
        try await warmUp()
        #expect(try await cost("idle 10 s") { try await Task.sleep(for: .seconds(10)) } == 0)
        let rated = try await cost("rating") {
            await library.run(.rate(4, [library.photos[0].id])).value
            try await rest()
        }
        #expect(rated == 0, "stars are not in the picture")
        let held = try await cost("holding a slider") {
            library.beginDrag()
            try await Task.sleep(for: .seconds(1))
            await library.endDrag().value
            try await rest()
        }
        #expect(held == 0, "a slider that was not moved changes nothing")
    }

    @Test func aDragDrawsEachValueOnceAtMost() async throws {
        let steps = 60
        // (each value once, and the picture that stays)
        let most = steps + 1
        #expect(try await cost("exposure") { try await drag("light.exposure", from: 0, by: 0.01) } <= most)
        await library.run(.blackAndWhite(true)).value
        #expect(try await cost("grain in black and white") { try await drag("grain.amount", from: 0, by: 1) } <= most)
        await library.run(Call("mask.add", ["kind": "radial"])).value
        try await rest()
        #expect(try await cost("exposure with a mask") { try await drag("light.exposure", from: 0, by: 0.01) } <= most)
        editor.tool = .mask
        try await rest()
        #expect(try await cost("a mask's own slider") {
            editor.masks.drag(true)
            for i in 1...steps {
                editor.masks.adjust("exposure", Double(i) * 0.02)
                try await Task.sleep(for: .milliseconds(16))
            }
            editor.masks.drag(false)
            try await rest()
        } <= most)
        #expect(editor.masks.mask?.adjust["exposure"]?.double == Double(steps) * 0.02)
        editor.tool = .adjust
        try await rest()
        editor.overlay = .mask(id: nil, view: .color, tint: 0xFF2828, opacity: 50)
        try await rest()
        #expect(try await cost("exposure under the mask's tint") { try await drag("light.exposure", from: 0, by: 0.01) } <= most)
        editor.overlay = .none
        try await rest()
        editor.loupeChanged(pixels: CGSize(width: 1300, height: 2000), visible: Part(x: 0.3, y: 0.3, width: 0.4, height: 0.4))
        try await rest()
        // (zoomed in, the histogram has a small picture of its own, and the whole one follows at the end)
        #expect(try await cost("exposure, zoomed in") { try await drag("light.exposure", from: 0, by: 0.01) } <= 2 * most)
    }

    nonisolated deinit {}
}

@Suite struct DraftTests {
    @Test func draftsGetSmallerAndFewerAsTheDeviceWarmsUp() {
        let cool = DeviceLimit.drafts(heat: .nominal, isSaving: false)
        #expect(cool.scale == 1)
        var last = cool
        for heat in [ProcessInfo.ThermalState.fair, .serious] {
            let now = DeviceLimit.drafts(heat: heat, isSaving: false)
            #expect(now.scale < last.scale && now.perSecond < last.perSecond)
            last = now
        }
        #expect(DeviceLimit.drafts(heat: .nominal, isSaving: true).scale < cool.scale)
    }
}
