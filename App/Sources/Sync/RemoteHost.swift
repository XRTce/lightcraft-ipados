import CoreGraphics
import ImageIO
import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// This window, controlled by a remote: does what is asked for there and tells how things are here.
struct RemoteHost: View {
    let router: Router
    @Environment(SyncModel.self) private var sync
    @Environment(LibraryModel.self) private var library
    @State private var teller = RemoteTeller()
    /// The remote holds a slider, not a finger here.
    @State private var isHeld = false

    private struct Step: Equatable { let remote: LinkRemote; let watchers: [String: Int]; let picture: ObjectIdentifier?; let isMoving: Bool }

    var body: some View {
        if router.isKey {
            Color.clear
                .onChange(of: sync.live.asks, initial: true) { for ask in sync.live.takeAsks() { perform(ask) } }
                .background { if !sync.live.watchers.isEmpty { telling } }
        }
    }

    private var telling: some View {
        let picture = router.editor?.picture
        let now = Step(remote: remote, watchers: sync.live.watchers, picture: picture.map(ObjectIdentifier.init), isMoving: library.isDragging)
        return Color.clear.onChange(of: now, initial: true) { old, new in
            // (who has just come has no picture yet)
            let isNew = old.picture != new.picture || old.watchers != new.watchers || old == new
            teller.tell(new.remote, isNew ? picture : nil, pixels: new.watchers.values.max() ?? 0, isMoving: new.isMoving, through: sync.live)
        }
    }

    private var isAllowed: Bool { sync.settings.isControllable ?? true }

    private var remote: LinkRemote {
        var remote = LinkRemote(isAllowed: isAllowed)
        guard let editor = router.editor, let photo = library.photos.first(where: { $0.id == editor.photo }) else { return remote }
        let marks = GridPhotoMarks(photo)
        (remote.name, remote.rating, remote.flag, remote.label) = (photo.name, marks.rating, marks.flag, marks.label)
        (remote.canUndo, remote.canRedo, remote.showsBefore) = (library.history.undo != nil, library.history.redo != nil, editor.showsBefore)
        if let develop = library.develop, develop.photo == editor.photo, !photo.video {
            remote.sliders = LinkRemote.sliderIDs.compactMap { id in
                develop.control(id).map {
                    .init(id: id, label: $0.label, value: $0.value, min: $0.min, max: $0.max, neutral: $0.defaultValue, step: $0.step, decimals: Int($0.decimals), works: $0.works)
                }
            }
        }
        return remote
    }

    private func perform(_ ask: LinkAsk) {
        // (also when it was forbidden meanwhile)
        if ask.what == LinkAsk.letGo {
            if isHeld { library.endDrag() }
            isHeld = false
            return
        }
        guard isAllowed else { return }
        guard let editor = router.editor, let photo = editor.photo else {
            if ask.what == LinkAsk.open, router.canLeave, let photo = library.state.selection.active ?? library.photos.first?.id { router.edit(photo) }
            return
        }
        switch ask.what {
        case LinkAsk.step: editor.step(ask.value ?? 0 < 0 ? -1 : 1)
        case LinkAsk.rate: library.run(.rate(Int((ask.value ?? 0).clamped(to: 0...5)), [photo]))
        case LinkAsk.flag: if let name = ask.name { library.run(.flag(name, [photo])) }
        case LinkAsk.label: if let name = ask.name { library.run(.label(name, [photo])) }
        case LinkAsk.undo: library.run(.undo)
        case LinkAsk.redo: library.run(.redo)
        case LinkAsk.auto: library.run(.autoSettings([photo]))
        case LinkAsk.before: editor.showsBefore = ask.value == 1
        case LinkAsk.hold:
            guard !library.isDragging else { return }
            isHeld = true
            library.beginDrag()
        case LinkAsk.set:
            // (of the photo before, when that was left meanwhile)
            guard let name = ask.name, LinkRemote.sliderIDs.contains(name), let value = ask.value, let control = library.develop?.control(name), library.develop?.photo == photo else { return }
            library.set(name, to: value.clamped(to: control.min...control.max))
        case LinkAsk.reset: if let name = ask.name, LinkRemote.sliderIDs.contains(name) { library.reset(name) }
        default: break
        }
    }
}

/// Makes the pictures for remote controls, one at a time: what is overtaken is left out, the last one never.
final class RemoteTeller {
    private struct Step { let remote: LinkRemote; let picture: LoupePicture?; let pixels: Int; let isMoving: Bool }
    private var next: Step?
    private var work: Task<Void, Never>?

    func tell(_ remote: LinkRemote, _ picture: LoupePicture?, pixels: Int, isMoving: Bool, through live: LiveLink) {
        next = Step(remote: remote, picture: picture ?? next?.picture, pixels: pixels, isMoving: isMoving)
        guard work == nil else { return }
        work = Task {
            while let step = next {
                next = nil
                var picture: Data?
                if let from = step.picture { picture = await Task.detached(priority: .userInitiated) { from.image.flatMap { Self.jpeg($0, pixels: step.pixels, quality: step.isMoving ? 0.6 : 0.8) } }.value }
                live.show(step.remote, isMoving: step.isMoving, picture: picture)
                try? await Task.sleep(for: .milliseconds(40))
            }
            work = nil
        }
    }

    nonisolated static func jpeg(_ image: CGImage, pixels: Int, quality: Double) -> Data? {
        let data = NSMutableData()
        guard pixels > 0, let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let options = [kCGImageDestinationImageMaxPixelSize: pixels, kCGImageDestinationLossyCompressionQuality: quality] as [CFString: Any]
        CGImageDestinationAddImage(to, image, options as CFDictionary)
        return CGImageDestinationFinalize(to) ? data as Data : nil
    }

    nonisolated deinit {}
}
