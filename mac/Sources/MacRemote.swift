import Foundation

/// LightCraft on this Mac, controlled by the iPhone: does what is asked for there and tells how things are here.
final class MacRemote {
    private let app: AppDriver
    /// Who watches, with a picture of how many pixels.
    private(set) var watchers: [String: Int] = [:]
    /// Tells them: how it is, and the photo when it looks different.
    var send: (LinkRemote, Data?, _ to: [String]) -> Void = { _, _, _ in }
    var isAllowed = true
    private var asks: [LinkAsk] = []
    private var work: Task<Void, Never>?
    private var isHeld = false
    /// Not a raw: its temperature is told as a shift.
    private var isRelative = false
    /// What was told last, and who has a picture of what.
    private var told: LinkRemote?
    private var pictured: [String: String] = [:]

    init(app: AppDriver) { self.app = app }

    func take(_ new: [LinkAsk], from id: String) {
        for ask in new {
            if ask.what == LinkAsk.watch {
                let pixels = Int(min(max(ask.value ?? 0, 0), 4096))
                if pixels > 0 { (watchers[id], pictured[id], told) = (pixels, nil, nil) } else { leave(id) }
            } else if watchers[id] != nil {
                // (the steps of a slider that were overtaken before the app could answer)
                if ask.what == LinkAsk.set, let last = asks.last, last.what == LinkAsk.set, last.name == ask.name { asks.removeLast() }
                asks.append(ask)
            }
        }
        go()
    }

    /// Those that are still connected.
    func keep(_ near: Set<String>) { for id in watchers.keys where !near.contains(id) { leave(id) } }

    /// A slider it held is let go.
    private func leave(_ id: String) {
        (watchers[id], pictured[id]) = (nil, nil)
        if watchers.isEmpty, isHeld { asks.append(LinkAsk(LinkAsk.letGo)); go() }
    }

    /// Do what is asked for, and look what became of it. Also called now and then, as the person may do something here.
    func go() {
        guard work == nil, !watchers.isEmpty || !asks.isEmpty else { return }
        work = Task {
            repeat {
                let now = asks
                asks = []
                var steps: [(String, JSON)] = []
                for ask in now { steps += await self.steps(for: ask) }
                if !steps.isEmpty { _ = try? await app.batch(steps) }
                if !watchers.isEmpty { try? await look() }
            } while !asks.isEmpty
            work = nil
        }
    }
    /// For tests.
    func settle() async { while let work { await work.value } }

    private func steps(for ask: LinkAsk) async -> [(String, JSON)] {
        if ask.what == LinkAsk.letGo {
            defer { isHeld = false }
            return isHeld ? [("develop.endInteraction", [:])] : []
        }
        guard isAllowed else { return [] }
        switch ask.what {
        case LinkAsk.open:
            let first = try? await app.tool("query_photos", ["filter": [:], "limit": 1, "offset": 0])["photos"].array.first?["id"].double
            guard told?.name == nil, let first else { return [] }
            return [("library.select", ["ids": [.number(first)]]), ("view.detail", [:])]
        case LinkAsk.step: return [(ask.value ?? 0 < 0 ? "library.previous" : "library.next", [:])]
        case LinkAsk.rate: return [("photo.rate", ["rating": .number(min(max(ask.value ?? 0, 0), 5))])]
        case LinkAsk.flag: return ask.name.map { [("photo.flag", ["flag": .string($0)])] } ?? []
        case LinkAsk.label: return ask.name.map { [("photo.label", ["label": .string($0)])] } ?? []
        case LinkAsk.undo: return [("edit.undo", [:])]
        case LinkAsk.redo: return [("edit.redo", [:])]
        case LinkAsk.auto: return [("develop.auto", [:])]
        case LinkAsk.hold:
            guard !isHeld else { return [] }
            isHeld = true
            return [("develop.beginInteraction", ["label": .string(String(localized: "Edited with the remote"))])]
        case LinkAsk.set:
            guard let name = ask.name, LinkRemote.sliderIDs.contains(name), let value = ask.value else { return [] }
            return [("develop.set", name == Shift.id ? ["control": "wb.temp", "value": .number(Shift.kelvin(value))] : ["control": .string(name), "value": .number(value)])]
        case LinkAsk.reset:
            guard let name = ask.name, LinkRemote.sliderIDs.contains(name) else { return [] }
            return [("develop.resetControl", ["control": .string(name == Shift.id ? "wb.temp" : name)])]
        default: return []
        }
    }

    private func look() async throws {
        let state = try await app.run("library.state")
        var remote = LinkRemote(isAllowed: isAllowed), look = ""
        if let id = state["selection"]["active"].double {
            let answers = try await app.batch([("photo.inspect", ["id": .number(id)]), ("develop.controls", [:])])
            guard answers.count == 2, let photo = answers[0], let controls = answers[1] else { return }
            (remote.name, remote.rating, remote.label) = (photo["file_name"].string ?? "", Int(photo["rating"].double ?? 0), photo["label"].string)
            remote.flag = photo["flag"].string?.lowercased() ?? "none"
            (remote.canUndo, remote.canRedo) = (state["undo"].string != nil, state["redo"].string != nil)
            isRelative = photo["kind"].string.map { $0.lowercased() != "raw" } ?? false
            remote.sliders = sliders(controls)
            look = "\(id) \(photo["orientation"].text) \(photo["develop"].text)"
        }
        // (a picture takes the app some time: only for a photo that looks different, and small while a slider is held)
        for (id, pixels) in watchers where !look.isEmpty && pictured[id] != look + (isHeld ? "" : " done") {
            pictured[id] = look + (isHeld ? "" : " done")
            guard let picture = try await app.picture(pixels: isHeld ? min(pixels, 1000) : pixels) else { continue }
            // (it may have left meanwhile)
            if watchers[id] != nil { send(remote, picture, [id]) }
        }
        if remote != told { send(remote, nil, Array(watchers.keys)) }
        told = remote
    }

    private func sliders(_ controls: JSON) -> [LinkRemote.Slider] {
        let all = Dictionary(controls.array.compactMap { c in c["id"].string.map { ($0, c) } }) { $1 }
        return LinkRemote.sliderIDs.compactMap { id in
            guard id != Shift.id, let c = all[id], let value = c["value"].double, let min = c["min"].double, let max = c["max"].double else { return nil }
            var slider = LinkRemote.Slider(
                id: id, label: c["label"].string ?? id, value: value, min: min, max: max, neutral: c["default"].double ?? 0, step: c["step"].double ?? 1, decimals: Int(c["decimals"].double ?? 0))
            if isRelative, id == "wb.temp" { slider = .init(id: Shift.id, label: slider.label, value: Shift.of(value), min: -100, max: 100, neutral: 0, step: 1, decimals: 0) }
            return slider
        }
    }

    /// The temperature of photos that are not raw, from -100 to 100, as the app on the iPad counts it (`bridge/src/develop.rs`).
    private enum Shift {
        static let id = "wb.tempRel"
        private static let neutral = 6500.0, mireds = 0.8
        static func of(_ kelvin: Double) -> Double { min(max(((1e6 / neutral - 1e6 / kelvin) / mireds).rounded(), -100), 100) }
        static func kelvin(_ shift: Double) -> Double { 1e6 / (1e6 / neutral - min(max(shift, -100), 100) * mireds) }
    }

    nonisolated deinit {}
}
