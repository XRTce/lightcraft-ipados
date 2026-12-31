import SwiftUI

/// Settings: what keeps the library quick and small, and the folder that is watched for new photos.
struct LibraryUpkeepView: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage(NewPhotosFolder.key) private var watches = false
    @State private var progress: Progress?
    @State private var looking = 0
    @State private var working: Work?
    @State private var clearing = false
    @State private var outcome: String?

    private enum Work { case compact, recheck, clear }

    nonisolated struct Progress: Decodable, Sendable, Equatable {
        let total: Int
        let done: Int
        let failed: Int
        let skipped: Int
        let running: Bool
        let cancelled: Bool
        let what: String
        let background: Bool
        let error: String?
        var isBuilding: Bool { running && what == "previews" && !background }
    }
    private nonisolated struct Rechecked: Decodable, Sendable { let checked: Int; let updated: [UInt64]; let cleared: [UInt64] }

    var body: some View {
        Form {
            previews
            Section {
                Button("Check Raw Photos Again") { Task { await recheck() } }.accessibilityIdentifier("upkeep-recheck")
            } footer: {
                Text("For raw photos that could only be shown from their small built-in picture. A newer version of LightCraft may read them in full.").foregroundStyle(Design.quiet)
            }
            Section {
                Button("Optimize Library") { Task { await compact() } }.accessibilityIdentifier("upkeep-compact")
            } footer: {
                Text("Writes the library's file anew, smaller and quicker to open. Photos and edits stay as they are.").foregroundStyle(Design.quiet)
            }
            Section {
                Toggle("Add Photos from “New Photos”", isOn: $watches).accessibilityIdentifier("upkeep-watch")
            } footer: {
                Text("Photos you put into this folder, in the Files app under On My \(Device.kind) › LightCraft, join the library while LightCraft is open. They stay in the folder.").foregroundStyle(Design.quiet)
            }
        }
        .disabled(working != nil)
        .overlay { if working != nil { ProgressView().controlSize(.large) } }
        .navigationTitle("Library Upkeep")
        .task(id: looking) { await follow() }
        .onChange(of: watches) { Task { await NewPhotosFolder.setWatching(watches, in: library) } }
        .confirmationDialog("Discard All Previews?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Discard Previews", role: .destructive) { Task { await clear() } }
        } message: {
            Text("They are made again when they are needed. Photos and edits stay as they are.")
        }
        .alert("Library Upkeep", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) {
            Button("OK") {}
        } message: {
            Text(outcome ?? "")
        }
    }

    private var previews: some View {
        Section {
            if let progress, progress.isBuilding {
                HStack {
                    ProgressView(value: Double(min(progress.done, progress.total)), total: Double(max(progress.total, 1))) {
                        Text("\(progress.done) of \(progress.total) previews").monospacedDigit()
                    }
                    Button("Stop") { library.run(.cancelPreviews) }.accessibilityIdentifier("upkeep-stop")
                }
            } else {
                Button("Build Previews") { build(full: false) }.accessibilityIdentifier("upkeep-build")
                Button("Build Full-Size Previews") { build(full: true) }
                if let progress, progress.what == "previews", !progress.background, !progress.cancelled {
                    LabeledContent("Ready", value: progress.done + progress.skipped, format: .number).accessibilityIdentifier("upkeep-ready")
                    if progress.failed > 0 { LabeledContent("Could not be made", value: progress.failed, format: .number) }
                    if let error = progress.error { Text(error).foregroundStyle(.red) }
                }
            }
            Button("Discard Previews…", role: .destructive) { clearing = true }.disabled(progress?.isBuilding == true)
        } header: {
            Text("Previews")
        } footer: {
            Text("Previews of the photos in the grid, or of the chosen ones, so that they open without waiting. Full-size previews take much more space.").foregroundStyle(Design.quiet)
        }
    }

    private func build(full: Bool) {
        Task {
            await library.run(.buildPreviews(full: full)).value
            looking += 1
        }
    }

    private func follow() async {
        repeat {
            progress = await library.ask(.previewProgress, as: Progress?.self) ?? nil
            guard progress?.running == true else { return }
            try? await Task.sleep(for: .milliseconds(400))
        } while !Task.isCancelled
    }

    private func work(_ kind: Work, _ call: Call) async -> JSON? {
        working = kind
        defer { working = nil }
        return await library.ask(call, as: JSON.self)
    }

    private func compact() async {
        if await work(.compact, .compactLibrary) != nil { outcome = String(localized: "The library is optimized.") }
    }

    private func clear() async {
        if await work(.clear, .clearPreviews) != nil { library.redrawAll(); looking += 1 }
    }

    private func recheck() async {
        working = .recheck
        defer { working = nil }
        guard let answer: Rechecked = await library.ask(.recheckRaws) else { return }
        outcome = answer.checked == 0
            ? String(localized: "All raw photos are read in full already.")
            : String(localized: "\(answer.checked) raw photos were checked, \(answer.cleared.count) are now read in full.")
        library.redrawAll()
    }
}
