import Foundation
import LightCraftBridge
import Observation

/// The person's other devices while they are in use: what is open there, shown here as it is edited, and the other way round.
@Observable
final class LiveLink {
    /// What another device shows at the moment.
    struct Shown: Equatable { var place: SyncPlace; var develop: String?; var isMoving = false }

    private(set) var shown: [String: Shown] = [:]
    /// Devices on this network that answer.
    private(set) var near: Set<String> = []
    /// The person tapped “Continue” over there.
    var wanted: SyncPlace?

    @ObservationIgnored private let link: DirectLink
    @ObservationIgnored private var last = LinkMessage()
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private var isDue = false
    @ObservationIgnored private var sent: String?
    @ObservationIgnored private var sentPlace: SyncPlace?

    init(me: String) {
        link = DirectLink(me: me)
        link.received = { [weak self] id, message in self?.take(message, from: id) }
        link.changed = { [weak self] in
            guard let self else { return }
            let new = link.connected.subtracting(near)
            near = link.connected
            for id in shown.keys where !near.contains(id) { shown[id] = nil }
            // (who has just come hears where we are)
            if last.place != nil { for id in new { link.send(last, to: id) } }
        }
    }

    func use(_ devices: [SyncDevice]) { link.use(Dictionary(devices.compactMap { device in device.publicKey.map { (device.id, $0) } }) { $1 }) }
    func stop() { link.stop(); (shown, near) = ([:], []) }

    private func take(_ message: LinkMessage, from id: String) {
        guard let place = message.place else { shown[id] = nil; return }
        let before = shown[id].flatMap { $0.place.asset == place.asset ? $0.develop : nil }
        shown[id] = Shown(place: place, develop: message.develop ?? before, isMoving: message.isMoving)
        if message.goesOn { wanted = place }
    }

    /// Tell the others. Called for every step of a slider; what they cannot follow is left out, never the last one.
    func tell(_ place: SyncPlace?, isMoving: Bool, develop: @escaping () async -> String?) {
        guard !near.isEmpty else { last = LinkMessage(place: place); return }
        guard telling == nil else { isDue = true; next = (place, isMoving, develop); return }
        telling = Task {
            var now: (place: SyncPlace?, isMoving: Bool, develop: () async -> String?)? = (place, isMoving, develop)
            while let step = now {
                (isDue, next) = (false, nil)
                let settings = step.place == nil ? nil : await step.develop()
                var message = LinkMessage(place: step.place, isMoving: step.isMoving)
                if settings != sent || step.place?.asset != sentPlace?.asset { message.develop = settings }
                (sent, sentPlace) = (settings, step.place)
                last = LinkMessage(place: step.place, develop: settings)
                link.send(message)
                try? await Task.sleep(for: .milliseconds(40))
                now = isDue ? next : nil
            }
            telling = nil
        }
    }
    @ObservationIgnored private var next: (SyncPlace?, Bool, () async -> String?)?

    /// “Continue on …”: the other device opens what is open here.
    func handOver(to id: String) {
        var message = last
        message.goesOn = true
        link.send(message, to: id)
    }

    nonisolated deinit {}
}
