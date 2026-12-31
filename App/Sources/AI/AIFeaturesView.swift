import SwiftUI

/// Everything that works with trained models: what each does for a photo, what is ready, and one button for what is missing.
struct AIFeaturesView: View {
    @Environment(LibraryModel.self) private var library
    @State private var asks: Asked?
    private var features: AIFeatures { library.features }

    struct Asked: Identifiable { let features: [AIFeatures.Feature]; var id: String { features.map(\.rawValue).joined() } }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("All of it happens on this device: no photo leaves it, and it works without a network.").foregroundStyle(Design.quiet)
                    let missing = features.missing.filter(offered.contains)
                    if missing.count > 1 {
                        Button("Get Everything · \(AIFeatures.size(missing.reduce(0) { $0 + features.bytes($1) }))") { asks = Asked(features: missing) }
                            .buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent).controlSize(.large)
                            .accessibilityIdentifier("ai-get-all")
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                ForEach(offered) { feature in
                    FeatureText(symbol: feature.symbol, title: feature.title, about: feature.about) { GetFeature(feature: feature, isRow: true) }
                }
            } header: { Text("Better with a Download").foregroundStyle(Design.quiet) }
            if !Device.isPhone {
                Section {
                    ready("person.and.background.dotted", "Masks That Find Things", "Select people, the subject, the background, or tap an object. Edit › Masks.")
                    ready("bandage", "Remove", "Paint over something, and the photo closes behind it. Edit › Remove.")
                    ready("camera.aperture", "AI Defringe", "Takes purple and green rims off branches, hair and bright edges. Edit › Optics.")
                    ready("sparkles", "AI Denoise, Built In", "Cleans raw photos without any download. The download above keeps more fine detail when there is much noise. Edit › Detail.")
                } header: { Text("Ready to Use").foregroundStyle(Design.quiet) }
                Section {
                    NavigationLink { DenoiseModelsView(isPushed: true) } label: { Label("Denoising: Storage and Models", systemImage: "internaldrive") }.accessibilityIdentifier("ai-denoising")
                    NavigationLink { OwnDefringeView() } label: { Label("AI Defringe: Another Model", systemImage: "camera.aperture") }
                } header: { Text("More").foregroundStyle(Design.quiet) } footer: {
                    Text("Nothing here has to be set up. It is for people who bring models of their own.").foregroundStyle(Design.quiet)
                }
            }
        }
        .navigationTitle("AI Features")
        .navigationBarTitleDisplayMode(.inline)
        .task { await features.refresh() }
        .sheet(item: $asks) { GetTerms(asked: $0.features) }
    }

    /// (denoising with a model is not among the iPhone's tools)
    private var offered: [AIFeatures.Feature] { Device.isPhone ? [.people] : AIFeatures.Feature.allCases }

    private func ready(_ symbol: String, _ title: LocalizedStringKey, _ about: LocalizedStringKey) -> some View {
        FeatureText(symbol: symbol, title: title, about: about) { ReadyMark() }
    }
}

private struct ReadyMark: View {
    var body: some View { Label("Ready", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(Design.quiet) }
}

private struct FeatureText<End: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    let about: LocalizedStringKey
    @ViewBuilder let end: End

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(title).font(.headline); Spacer(minLength: 16); end }
                    VStack(alignment: .leading, spacing: 6) { Text(title).font(.headline); end }
                }
                Text(about).font(.subheadline).foregroundStyle(Design.quiet).fixedSize(horizontal: false, vertical: true)
            }
        } icon: { Image(systemName: symbol) }
        .padding(.vertical, 4)
    }
}

extension AIFeatures.Feature {
    var symbol: String { self == .denoise ? "moon.stars" : "person.2.crop.square.stack" }
    var title: LocalizedStringKey { self == .denoise ? "Detail in Low Light" : "Find People" }
    var about: LocalizedStringKey {
        switch self {
        case .denoise: "A trained model for AI Denoise. In raw photos taken at high ISO it tells noise from fine detail better than the built-in method."
        case .people: "Finds the faces in your photos and groups those that look alike. Name a person once, and LightCraft suggests the name from then on."
        }
    }
}

/// A feature's one button: get it, how far it is, what went wrong, or that it is ready.
struct GetFeature: View {
    let feature: AIFeatures.Feature
    /// Denoised with the new model as soon as it is there.
    var photo: UInt64?
    var isRow = false
    @Environment(LibraryModel.self) private var library
    @State private var asks = false
    private var features: AIFeatures { library.features }

    var body: some View {
        Group {
            switch features.state(feature) {
            case .unknown: if isRow { Text("Not Available").font(.subheadline).foregroundStyle(Design.quiet) }
            case .missing: button("Get · \(AIFeatures.size(features.bytes(feature)))")
            case .getting(let part):
                HStack(spacing: 12) {
                    ProgressView(value: part).frame(minWidth: 80, maxWidth: 160).accessibilityLabel("Download")
                    Text(part.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline.monospacedDigit()).foregroundStyle(Design.quiet)
                    Button("Stop", systemImage: "xmark.circle.fill") { features.cancel(feature) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            case .failed(let why):
                VStack(alignment: .leading, spacing: 6) {
                    Text(why).font(.footnote).foregroundStyle(Design.quiet).fixedSize(horizontal: false, vertical: true)
                    button("Try Again")
                }
            case .ready: if isRow { ReadyMark() }
            }
        }
        .sheet(isPresented: $asks) { GetTerms(asked: [feature], photo: photo) }
    }

    private func button(_ title: LocalizedStringKey) -> some View {
        Button(title) { asks = true }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent).accessibilityIdentifier("ai-get-\(feature.rawValue)")
    }
}

/// Who made the models and what may be done with them. One tap accepts, downloads, installs and switches on.
struct GetTerms: View {
    let asked: [AIFeatures.Feature]
    var photo: UInt64?
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var left: Set<AIFeatures.Feature> = []
    private var features: AIFeatures { library.features }
    private var chosen: [AIFeatures.Feature] { asked.filter { !left.contains($0) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("These models were made by others and have their own terms. They are downloaded once, and everything then happens on this device.")
                }
                ForEach(asked) { feature in
                    Section {
                        if asked.count > 1 {
                            Toggle(isOn: Binding { !left.contains(feature) } set: { if $0 { left.remove(feature) } else { left.insert(feature) } }) {
                                Label(feature.title, systemImage: feature.symbol).font(.headline)
                            }
                        } else { Label(feature.title, systemImage: feature.symbol).font(.headline) }
                        if !left.contains(feature) { models(feature) }
                    }
                }
            }
            .navigationTitle("Before the Download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Accept and Get · \(AIFeatures.size(chosen.reduce(0) { $0 + features.bytes($1) }))") {
                        features.get(chosen, for: photo)
                        dismiss()
                    }
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("ai-accept")
                }
            }
        }
    }

    @ViewBuilder private func models(_ feature: AIFeatures.Feature) -> some View {
        switch feature {
        case .denoise:
            if let model = features.denoiser {
                terms(model.name, model.licence, model.url, model.downloadBytes ?? 0, model.downloadHost, [model.notice])
            }
        case .people:
            ForEach(features.faces) { model in
                terms(model.name, model.licence.name, model.licence.url.flatMap(URL.init(string:)), model.sizeBytes, model.downloadHost, [model.isDetector ? nil : model.about, model.licence.notice])
            }
        }
    }

    private func terms(_ name: String, _ licence: String, _ link: URL?, _ bytes: Int64, _ host: String?, _ notes: [String?]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: name).font(.subheadline.bold())
            Text("\(licence) · \(AIFeatures.size(bytes)) from \(host ?? "")").font(.footnote)
            ForEach(notes.compactMap { $0 }.filter { !$0.isEmpty }, id: \.self) { Text($0).font(.footnote).foregroundStyle(Design.quiet) }
            if let link { Link("Read the License", destination: link).font(.footnote) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 2)
    }
}

/// AI Defringe with a model of the person's own in place of the app's.
private struct OwnDefringeView: View {
    @Environment(LibraryModel.self) private var library
    @State private var model: ModelTerms?

    var body: some View {
        Form {
            Section {
                if let model { LabeledContent("In Use", value: "\(model.name) \(model.version)") }
                InstallModelButton(inspect: Call.inspectDefringeModel, install: Call.installDefringeModel) { await load() }
                if let model, model.id != AIFeatures.ownDefringe {
                    Button("Use the Built-In Model Again") {
                        Task {
                            await library.run(.removeDefringeModel).value
                            await library.features.installDefringe()
                            await load()
                        }
                    }
                }
            } footer: {
                Text("For ONNX files made for LightCraft’s AI Defringe. Photos that use AI Defringe are corrected again with the other model.").foregroundStyle(Design.quiet)
            }
        }
        .navigationTitle("AI Defringe")
        .task { await load() }
    }

    private func load() async {
        guard let json = await library.ask(Call("aiDefringe.status"), as: JSON.self)?["model"] else { return }
        model = json == .null ? nil : ModelTerms(json: json)
    }
}
