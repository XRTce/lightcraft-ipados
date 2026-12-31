import LightCraftBridge
import SwiftUI
import UIKit

/// Facts about the iPad and the engine for a bug report: no names, places, file names or pictures.
struct ReportView: View {
    @Environment(LibraryModel.self) private var library
    @State private var report = ""

    var body: some View {
        ScrollView {
            Text(verbatim: report).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .overlay { if report.isEmpty { ProgressView() } }
        .safeAreaInset(edge: .bottom) {
            Text("Nothing is sent. Share it yourself where you report the problem.").font(.footnote).foregroundStyle(Design.quiet).padding()
        }
        .navigationTitle("Report for Developers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !report.isEmpty { ShareLink(item: report) } }
        .task {
            let renderer = (try? await library.engine?.ask(.gpuState, as: Renderer.self))?.text ?? "no library"
            report = Self.text(library: library, renderer: renderer)
        }
    }

    static func text(library: LibraryModel, renderer: String) -> String {
        let process = ProcessInfo.processInfo
        let state = switch process.thermalState { case .nominal: "nominal"; case .fair: "fair"; case .serious: "serious"; default: "critical" }
        return """
            LightCraft for \(Device.kind) \(Bundle.main.version)
            \(model), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
            memory: \(Memory.used / 1_048_576) MB used, \(os_proc_available_memory() / 1_048_576) MB left, \(process.physicalMemory / 1_048_576) MB in all
            renderer: \(renderer)
            thermal state: \(state), low power mode: \(process.isLowPowerModeEnabled ? "on" : "off")
            photos in view: \(library.photos.count), raw: \(library.photos.count { $0.raw }), videos: \(library.photos.count { $0.video })
            running: \(library.tasks.map(\.kind).joined(separator: ", "))
            windows: \(UIApplication.shared.connectedScenes.count), text size: \(UIApplication.shared.preferredContentSizeCategory.rawValue)
            language: \(Bundle.main.preferredLocalizations.first ?? "")
            """
    }

    /// `iPad15,7`
    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "\(simulated) (simulator)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
