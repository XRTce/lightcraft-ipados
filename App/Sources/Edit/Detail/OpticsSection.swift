import LightCraftBridge
import SwiftUI

struct OpticsSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    @State private var isChoosingLens = false
    private var library: LibraryModel { editor.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Lens Corrections", isOn: Binding { develop.lensCorrections } set: { library.run(.lensCorrections($0)) })
                .font(.subheadline).frame(minHeight: Design.row)
            if develop.lensCorrections {
                PanelRow(title: "Lens") {
                    Button(develop.embeddedLensProfile ? "From the File" : "Choose…") { isChoosingLens = true }.font(.subheadline)
                        .frame(minHeight: Design.row)
                }
                ControlList(editor: editor, develop: develop, section: .optics, part: .lensProfile)
            }
            Toggle("Remove Color Fringes", isOn: Binding { develop.removeChromaticAberration } set: { library.run(.removesFringes($0)) })
                .font(.subheadline).frame(minHeight: Design.row)
            ControlList(editor: editor, develop: develop, section: .optics, part: .fringes)
            DefringeView(editor: editor, develop: develop, isOn: edits.isDefringed)
            ControlList(editor: editor, develop: develop, section: .optics, title: "Manual")
        }
        .sheet(isPresented: $isChoosingLens) { LensChooser(photo: develop.photo) }
    }
}

/// Which lens took the photo, for lenses the file does not name. The data comes from the lensfun project.
private struct LensChooser: View {
    let photo: UInt64
    @State private var lenses: LensProfiles?
    @State private var database: Database?
    @State private var search = ""
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss

    private nonisolated struct Database: Decodable, Equatable, Sendable {
        nonisolated struct Download: Decodable, Equatable, Sendable { let state: String; var error: String? }
        let download: Download
    }
    private nonisolated struct Choice: Decodable, Sendable {
        nonisolated struct Skipped: Decodable, Sendable { let why: String }
        let skipped: [Skipped]
    }

    private var isDownloading: Bool { database?.download.state == "running" }

    var body: some View {
        NavigationStack {
            List {
                if lenses?.database == false {
                    Section {
                        if isDownloading {
                            HStack { ProgressView(); Text("Downloading lens data…") }
                        } else {
                            Button("Download Lens Data", systemImage: "arrow.down.circle") { Task { await download() } }
                        }
                        if let error = database?.download.error { Text(error).font(.footnote).foregroundStyle(.red) }
                    } footer: {
                        Text("Lens data by the lensfun project, licensed CC BY-SA 3.0. Photos with corrections in their file do not need it.").foregroundStyle(Design.quiet)
                    }
                }
                ForEach(shown, id: \.self) { lens in
                    Button { Task { await choose(lens) } } label: {
                        HStack {
                            Text(verbatim: lens)
                            Spacer()
                            if lens == lenses?.chosen { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .searchable(text: $search, prompt: "Search Lenses")
            .navigationTitle("Lens")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task { await load() }
        .task(id: isDownloading) {
            while isDownloading, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await load()
            }
        }
    }

    private var shown: [String] {
        let all = lenses?.profiles ?? []
        return search.isEmpty ? all : all.filter { $0.localizedStandardContains(search) }
    }

    private func load() async {
        lenses = await library.ask(.lensProfiles)
        database = await library.ask(.lensDatabase)
    }

    private func download() async {
        await library.run(.downloadLensDatabase).value
        await load()
    }

    private func choose(_ lens: String) async {
        let result = await library.ask(.lensProfile(lens, for: photo), as: Choice.self)
        if let why = result?.skipped.first?.why { library.failure = why } else if result != nil { dismiss() }
    }
}

/// AI Defringe, which needs a model of the person's own.
private struct DefringeView: View {
    let editor: EditorModel
    let develop: Develop
    let isOn: Bool
    @State private var status: Status?
    @State private var isRemoving = false
    private var library: LibraryModel { editor.library }

    private nonisolated struct Status: Decodable, Equatable, Sendable {
        nonisolated struct Photo: Decodable, Equatable, Sendable { let state: String; var done: Double?; var total: Double?; var error: String? }
        let model: JSON?
        let photo: Photo?
        var hasModel: Bool { model != nil && model != .null }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PartTitle("Defringe")
            Toggle("AI Defringe", isOn: Binding { isOn } set: { library.run(.defringe(develop.photo, on: $0)) })
                .font(.subheadline).frame(minHeight: Design.row)
                .disabled(!isOn && status?.hasModel != true)
            if let status, !status.hasModel {
                Text("AI Defringe needs a model file (ONNX), which this app does not come with.").font(.footnote).foregroundStyle(Design.quiet)
                InstallModelButton(inspect: Call.inspectDefringeModel, install: Call.installDefringeModel) { await load() }.font(.subheadline).frame(minHeight: Design.row)
            }
            ForEach(develop.controls(.optics, .defringe).filter { isOn || $0.id != "optics.aiDefringe" }, id: \.id) {
                ControlSlider(editor: editor, control: $0, title: $0.id == "optics.aiDefringe" ? String(localized: "AI Defringe Amount") : nil)
            }
            if isOn { progress }
            if status?.hasModel == true {
                Button("Remove AI Defringe Model…", role: .destructive) { isRemoving = true }.font(.subheadline).frame(minHeight: Design.row)
            }
        }
        .confirmationDialog("Remove the AI Defringe Model?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    await library.run(.removeDefringeModel).value
                    await load()
                }
            }
        } message: {
            Text("Photos that use it are shown without AI Defringe until a model is installed again.")
        }
        .task(id: [develop.photo, isOn ? 1 : 0]) {
            repeat {
                await load()
                try? await Task.sleep(for: .seconds(1))
            } while !Task.isCancelled && isOn
        }
    }

    @ViewBuilder private var progress: some View {
        switch status?.photo?.state {
        case "running", "waiting":
            ProgressView(value: status?.photo?.done ?? 0, total: max(status?.photo?.total ?? 1, 1)) { Text("Finding color fringes…").font(.footnote) }
        case "failed":
            Text(status?.photo?.error ?? "").font(.footnote).foregroundStyle(.red)
            Button("Try Again") { library.run(.retryDefringe(develop.photo)) }.frame(minHeight: Design.row)
        default: EmptyView()
        }
    }

    private func load() async { status = await library.ask(.defringeStatus(develop.photo)) }
}
