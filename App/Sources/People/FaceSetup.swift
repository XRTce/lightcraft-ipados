import SwiftUI

/// Switching face recognition on: what it does, which models it needs, and their terms before anything is downloaded.
struct FaceSetup: View {
    let models: FaceModels
    @Environment(PeopleModel.self) private var people
    @Environment(LibraryModel.self) private var library
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Find People", systemImage: "person.2.crop.square.stack").font(.title3.bold())
            Text("LightCraft can find the faces in your photos and group those that look alike. All of this happens on this device: no photo and no face leaves it.")
            if let download = people.downloads.first(where: { $0.state == "running" }) {
                ProgressView(value: download.total.map { min(1, Double(download.bytes ?? 0) / Double(max($0, 1))) }) { Text("Downloading…") }
                Button("Stop") { people.cancelDownload() }
            } else if case .getting = library.features.state(.people) {
                GetFeature(feature: .people)
            } else if models.models.contains(where: { !$0.isDetector && $0.installed && $0.selected }), models.models.contains(where: { $0.isDetector && $0.installed }) {
                Button("Turn On") {
                    Task {
                        await library.run(.recognizeFaces(true)).value
                        await people.refresh()
                    }
                }
                .buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent)
            } else {
                GetFeature(feature: .people)
                Button("Choose Another Model…") { choosing = true }.font(.subheadline).accessibilityIdentifier("faces-setup")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 16))
        .task { await library.features.refresh() }
        .onChange(of: library.features.finished) { Task { await people.refresh() } }
        .sheet(isPresented: $choosing) { FaceModelTerms(models: models).environment(people) }
    }
}

/// A model file the person has: what it is and its terms, before it is installed.
struct FaceModelFile: View {
    let file: URL
    let inspected: PeopleModel.Inspected
    let people: PeopleModel
    @Environment(\.dismiss) private var dismiss
    @State private var accepted = false
    @State private var installs = false

    var body: some View {
        NavigationStack {
            Form {
                if let model = inspected.model, inspected.reason == nil {
                    Section(inspected.fileName) {
                        LabeledContent("Model", value: model.name)
                        LabeledContent("License", value: model.licence.name)
                        if let notice = model.licence.notice, !notice.isEmpty { Text(notice).font(.footnote) }
                        if let link = model.licence.url.flatMap(URL.init(string:)) { Link("Read the License", destination: link) }
                    }
                    if !inspected.assumptions.isEmpty {
                        Section("Not Known for Certain") { ForEach(inspected.assumptions, id: \.self) { Text($0).font(.footnote) } }
                    }
                    if inspected.alreadyInstalled {
                        Text("This model is on this device already.")
                    } else {
                        Section { Toggle("I accept these terms", isOn: $accepted) }
                    }
                } else {
                    ContentUnavailableView("This File Can’t Be Used", systemImage: "exclamationmark.triangle", description: Text(inspected.reason ?? ""))
                }
            }
            .navigationTitle("Face Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Install") {
                        installs = true
                        Task { await people.install(file) }
                        dismiss()
                    }
                    .disabled(!accepted || inspected.model == nil || inspected.alreadyInstalled)
                }
            }
        }
        // (a copy that is not installed would stay behind)
        .onDisappear { if !installs { PeopleModel.discard(file) } }
    }
}

struct FaceModelTerms: View {
    let models: FaceModels
    @Environment(PeopleModel.self) private var people
    @Environment(\.dismiss) private var dismiss
    @State private var recognizer: String?
    @State private var accepted = false

    private var detector: FaceModels.Model? { models.models.first { $0.isDetector && ($0.installed || $0.downloadHost != nil) } }
    private var recognizers: [FaceModels.Model] { models.models.filter { !$0.isDetector && ($0.installed || $0.downloadHost != nil) } }
    private var wanted: [FaceModels.Model] {
        [detector, recognizers.first { $0.id == recognizer }].compactMap { $0 }.filter { !$0.installed }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Recognition Model", selection: $recognizer) {
                        ForEach(recognizers) { model in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(model.name) (\(model.sizeBytes.formatted(.byteCount(style: .file))))")
                                if let about = model.about { Text(about).font(.footnote).foregroundStyle(Design.quiet) }
                            }
                            .tag(Optional(model.id))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Recognition Model")
                } footer: {
                    Text("You can change the model later; the names you gave stay. Models are made by others and have their own terms.").foregroundStyle(Design.quiet)
                }
                ForEach(wanted) { model in
                    Section(model.name) {
                        LabeledContent("License", value: model.licence.name)
                        if let notice = model.licence.notice, !notice.isEmpty { Text(notice).font(.footnote) }
                        if let link = model.licence.url.flatMap(URL.init(string:)) { Link("Read the License", destination: link) }
                        LabeledContent("Download", value: "\(model.sizeBytes.formatted(.byteCount(style: .file))), \(model.downloadHost ?? "")")
                    }
                }
                if !wanted.isEmpty { Section { Toggle("I accept these terms", isOn: $accepted).accessibilityIdentifier("faces-accept") } }
            }
            .navigationTitle("Find People")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: recognizer) { accepted = false }
            .onAppear { recognizer = (recognizers.first { $0.installed && $0.selected } ?? recognizers.first)?.id }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    // (a model that is here already is only chosen)
                    Button(wanted.isEmpty ? "Use" : "Download") {
                        let (models, chosen) = (wanted, recognizers.first { $0.id == recognizer && $0.installed })
                        Task {
                            if let chosen { await people.use(chosen) }
                            if !models.isEmpty { await people.download(models) } else { await people.recognize(true) }
                        }
                        dismiss()
                    }
                    .disabled(wanted.isEmpty ? recognizer == nil : !accepted)
                }
            }
        }
    }
}
