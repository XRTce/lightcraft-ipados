import LightCraftBridge
import SwiftUI

struct DetailSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    private var library: LibraryModel { editor.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DenoiseView(editor: editor, develop: develop, isOn: edits.isDenoised)
            ControlList(editor: editor, develop: develop, section: .detail, part: .sharpening, title: "Sharpening")
            ControlList(editor: editor, develop: develop, section: .detail, part: .noise, title: "Noise Reduction")
            if library.photos.first(where: { $0.id == develop.photo })?.raw == true {
                Toggle("Remove Hot Pixels", isOn: Binding { edits.removesHotPixels } set: { library.run(.removesHotPixels($0)) })
                    .font(.subheadline).frame(minHeight: Design.row)
            }
        }
    }
}

/// AI Denoise of one raw photo: on or off, how much, with which model, and how far it is.
private struct DenoiseView: View {
    let editor: EditorModel
    let develop: Develop
    let isOn: Bool
    @State private var status: DenoiseStatus?
    @State private var methods: DenoiseMethods?
    @State private var showsModels = false
    private var library: LibraryModel { editor.library }

    /// `nil` until known.
    private var applies: Bool? { status.map { $0.photo?.state != "notApplicable" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("AI Denoise", isOn: Binding { isOn } set: { library.run(.denoise(develop.photo, on: $0)) })
                .font(.subheadline).frame(minHeight: Design.row)
                .disabled(applies != true && !isOn)
                .accessibilityIdentifier("ai-denoise")
            if applies == false {
                Text("AI Denoise works on raw photos.").font(.footnote).foregroundStyle(Design.quiet)
            }
            if isOn {
                ControlList(editor: editor, develop: develop, section: .detail, part: .denoise)
                method
                progress
                if applies == true, library.features.state(.denoise) != .ready, library.features.state(.denoise) != .unknown {
                    VStack(alignment: .leading, spacing: 8) {
                        note("Much noise? A trained model keeps more fine detail.")
                        GetFeature(feature: .denoise, photo: develop.photo).controlSize(.small)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .task(id: [develop.photo, isOn ? 1 : 0]) { await watch() }
        .task(id: isOn) { if isOn { await library.features.refresh() } }
        .onChange(of: library.features.finished) { Task { methods = await library.ask(.denoiseMethods(develop.photo)) } }
        .sheet(isPresented: $showsModels, onDismiss: { Task { methods = await library.ask(.denoiseMethods(develop.photo)) } }) {
            DenoiseModelsView()
        }
    }

    /// Ask as long as this part of the panel is open: often while something is made, else rarely.
    private func watch() async {
        methods = await library.ask(.denoiseMethods(develop.photo))
        while !Task.isCancelled {
            status = await library.ask(.denoiseStatus(develop.photo))
            guard isOn else { return }
            let isBusy = ["queued", "running", "idle"].contains(status?.photo?.state)
            try? await Task.sleep(for: isBusy ? .milliseconds(500) : .seconds(3))
        }
    }

    private var method: some View {
        PanelRow(title: "Method") {
            Menu {
                if let methods {
                    Picker("Method", selection: Binding { methods.model.id } set: { choose($0) }) {
                        ForEach(methods.models) { Text(translated($0.title)).tag($0.id) }
                    }
                }
                Button("Models…", systemImage: "square.and.arrow.down") { showsModels = true }
            } label: {
                HStack(spacing: 4) {
                    Text(translated(methods?.model.title ?? "…")).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .frame(minHeight: Design.row)
            }
            .font(.subheadline)
        }
    }

    private func choose(_ model: String) {
        Task {
            await library.run(.denoise(develop.photo, with: model)).value
            methods = await library.ask(.denoiseMethods(develop.photo))
        }
    }

    @ViewBuilder private var progress: some View {
        if methods?.model.available == false {
            note("The method this photo was denoised with is not installed. Choose another one or install it again.")
        } else {
            switch status?.photo?.state {
            case "running":
                HStack {
                    let running = status?.running
                    ProgressView(value: Double(running?.done ?? 0), total: Double(max(running?.total ?? 1, 1))) {
                        Text("Denoising…")
                    } currentValueLabel: {
                        if let seconds = status?.remaining {
                            Text("About \(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide, maximumUnitCount: 1))) left")
                        }
                    }
                    cancel
                }
                .font(.footnote)
            case "queued":
                HStack {
                    note(status?.photo?.ahead ?? 0 == 0 ? "Next to be denoised." : "\(status?.photo?.ahead ?? 0) photos are denoised first.")
                    Spacer()
                    cancel
                }
            case "failed":
                note("\(translated(status?.photo?.why ?? "")) The photo is shown without AI Denoise.")
                if status?.photo?.unsupported != true { Button("Try Again") { library.run(.makeDenoised(develop.photo)) }.frame(minHeight: Design.row) }
            case "idle":
                HStack {
                    note(status?.auto == true ? "Waiting to start." : "Not denoised yet.")
                    Spacer()
                    Button("Denoise Now") { library.run(.makeDenoised(develop.photo)) }.frame(minHeight: Design.row)
                }
            default: EmptyView()
            }
        }
    }

    private var cancel: some View {
        Button("Cancel", systemImage: "xmark.circle.fill") { library.run(.denoise(develop.photo, on: false)); library.run(.cancelDenoise(develop.photo)) }
            .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.footnote).foregroundStyle(Design.quiet) }
}
