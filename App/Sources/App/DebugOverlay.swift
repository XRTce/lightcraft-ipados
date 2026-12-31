import LightCraftBridge
import QuartzCore
import SwiftUI

/// Frame time, memory and where pictures are rendered, over the app. Switched on in Settings, for reports.
extension View {
    func debugOverlay() -> some View { modifier(DebugOverlay()) }
}

private struct DebugOverlay: ViewModifier {
    @AppStorage("debugOverlay") private var isOn = false

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) { if isOn { Measurements() } }
    }
}

private struct Measurements: View {
    @Environment(LibraryModel.self) private var library
    @State private var frames = FrameClock()
    @State private var renderer = ""
    @State private var memory = ""
    @State private var picture = ""

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: "frame \(frames.worst.formatted(.number.precision(.fractionLength(1)))) ms worst")
            Text(verbatim: picture)
            Text(verbatim: memory)
            Text(verbatim: renderer)
        }
        .font(.caption.monospaced())
        .padding(8)
        .background(.black.opacity(0.7), in: .rect(cornerRadius: 8))
        .foregroundStyle(.white)
        .padding()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { frames.start() }
        .onDisappear { frames.stop() }
        .task {
            while !Task.isCancelled {
                picture = "picture \((LoupeTiming.last ?? 0).formatted(.number.precision(.fractionLength(0)))) ms from request to screen"
                memory = "\(Memory.used.formatted(.byteCount(style: .memory))) used, \(Int64(os_proc_available_memory()).formatted(.byteCount(style: .memory))) left"
                renderer = (try? await library.engine?.ask(.gpuState, as: Renderer.self))?.text ?? "no library"
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

nonisolated enum Memory {
    /// What the app may use in all. (The simulator does not say.)
    static var limit: UInt64 {
        let left = UInt64(os_proc_available_memory())
        return left > 0 ? left + UInt64(max(used, 0)) : ProcessInfo.processInfo.physicalMemory
    }

    /// What the system counts against the app's limit.
    static var used: Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }
}

/// Asked by the engine before it loads a large photo. (0 in the simulator, which has no limit.)
nonisolated final class Meter: MemoryMeter {
    func available() -> UInt64 { UInt64(os_proc_available_memory()) }
}

nonisolated struct Renderer: Decodable, Sendable {
    let available: Bool?
    let adapter: String?
    let reason: String?
    let lastFallback: String?
    var text: String {
        let device = available == true ? "GPU \(adapter ?? "")" : "CPU: \(reason ?? "the GPU is not ready yet")"
        return lastFallback.map { "\(device)\nlast on the CPU: \($0)" } ?? device
    }
}

/// The longest time between two frames in the last second.
@Observable
private final class FrameClock: NSObject {
    private(set) var worst = 0.0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last = 0.0
    @ObservationIgnored private var since = 0.0
    @ObservationIgnored private var longest = 0.0

    func start() {
        guard link == nil else { return }
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last > 0 { longest = max(longest, (link.timestamp - last) * 1000) }
        last = link.timestamp
        if link.timestamp - since >= 1 {
            (worst, longest, since) = (longest, 0, link.timestamp)
        }
    }

    nonisolated deinit {}
}
