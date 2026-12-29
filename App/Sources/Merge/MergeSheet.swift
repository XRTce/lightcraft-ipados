import LightCraftBridge
import SwiftUI

/// A merge's options beside a small version of what it gives.
struct MergeSheet: View {
    let kind: MergeKind
    let photos: [UInt64]
    @Environment(MergeModel.self) private var merger
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var picture: CGImage?
    @State private var problem: String?
    @State private var isPreviewing = false
    /// Exposure brackets found among the photos.
    @State private var brackets: [[UInt64]] = []
    @State private var each = false

    private var sets: [[UInt64]] { each ? brackets : [photos] }

    /// What the preview shows.
    private struct Look: Equatable { let call: Call; let photos: [UInt64] }
    private var look: Look { Look(call: .merge(kind, merger.options, preview: true), photos: sets.first ?? photos) }

    var body: some View {
        NavigationStack {
            GeometryReader { window in
                // (a merged photo is wide, and the options are few: below it, unless the window is wide, too)
                let beside = window.size.width > 700 && window.size.width > window.size.height
                let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    preview.frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.colorScheme, .dark)
                        // (not below the bar: it would swallow the title)
                        .background(Design.surround, ignoresSafeAreaEdges: .bottom)
                    form.formBesidePreview().frame(width: beside ? 340 : nil, height: beside ? nil : min(300, window.size.height * 0.5))
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .barAcrossPreviewAndForm()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") {
                        merger.cancelTask()
                        merger.start(kind, sets)
                        dismiss()
                    }
                    .disabled(merger.isRunning)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("merge-start")
                }
            }
        }
        .task {
            guard kind == .hdr else { return }
            await library.report { brackets = try await library.engine?.bracketSets(photos) ?? [] }
            each = brackets.count > 1
        }
        .task(id: look) { await show(look) }
        .onDisappear { if isPreviewing, !merger.isRunning { merger.cancelTask() } }
    }

    private var preview: some View {
        ZStack {
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit().padding().opacity(isPreviewing ? 0.5 : 1)
                    .accessibilityElement().accessibilityLabel("Preview of the merged photo").accessibilityIdentifier("merge-preview")
            }
            if isPreviewing {
                ProgressView("Preparing Preview…")
            } else if let problem {
                ContentUnavailableView("These Photos Can't Be Merged", systemImage: "exclamationmark.triangle", description: Text(problem))
                    .accessibilityIdentifier("merge-problem")
            }
        }
    }

    private func show(_ look: Look) async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let engine = library.engine else { return }
        isPreviewing = true
        do {
            let image = try await engine.mergePreview(look.call, photos: look.photos)
            guard !Task.isCancelled else { return }
            (picture, problem) = (image, nil)
        } catch {
            guard !Task.isCancelled else { return }
            (picture, problem) = (nil, text(of: error))
        }
        isPreviewing = false
    }

    private var form: some View {
        @Bindable var merger = merger
        return Form {
            if brackets.count > 1 {
                Section {
                    Picker("Merge", selection: $each) {
                        Text("Each Bracket (\(brackets.count))").tag(true)
                        Text("All \(photos.count) Photos into One").tag(false)
                    }
                } footer: {
                    Text("Your selection holds several exposure brackets. The preview shows the first.").foregroundStyle(Design.quiet)
                }
            }
            if kind != .panorama {
                Section("Exposures") {
                    Toggle("Align Photos", isOn: $merger.options.align)
                    Picker("Remove Movement", selection: $merger.options.deghost) {
                        Text("Off").tag(MergeOptions.Deghost.none)
                        Text("Low").tag(MergeOptions.Deghost.low)
                        Text("Medium").tag(MergeOptions.Deghost.medium)
                        Text("High").tag(MergeOptions.Deghost.high)
                    }
                    if merger.options.deghost != .none { Toggle("Show Where in the Preview", isOn: $merger.options.showsDeghosting) }
                }
            }
            if kind != .hdr {
                Section("Panorama") {
                    Picker("Projection", selection: $merger.options.projection) {
                        Text("Automatic").tag(MergeOptions.Projection.auto)
                        Text("Spherical").tag(MergeOptions.Projection.spherical)
                        Text("Cylindrical").tag(MergeOptions.Projection.cylindrical)
                        Text("Perspective").tag(MergeOptions.Projection.perspective)
                    }
                    NumberSlider(title: "Bend Edges to Fill", value: $merger.options.boundaryWarp, range: 0...100)
                    Toggle("Fill Empty Edges", isOn: $merger.options.fillEdges)
                    Toggle("Crop Empty Edges", isOn: $merger.options.autoCrop)
                    if kind == .panorama {
                        Picker("Largest Result", selection: $merger.options.maxMegapixels) {
                            Text("Full Size").tag(Double?.none)
                            ForEach([25.0, 50, 100, 200], id: \.self) { Text("\(Int($0)) Megapixels").tag(Double?.some($0)) }
                        }
                    }
                }
            }
            Section {
                Toggle("Adjust Light Automatically", isOn: $merger.options.autoSettings)
                Toggle("Stack with Its Photos", isOn: $merger.options.stack)
            } footer: {
                Text("The result is a new DNG beside the first photo. Your photos stay as they are.").foregroundStyle(Design.quiet)
            }
        }
        .formStyle(.grouped)
    }
}

extension MergeKind {
    var title: LocalizedStringKey {
        switch self {
        case .hdr: "HDR"
        case .panorama: "Panorama"
        case .hdrPanorama: "HDR Panorama"
        }
    }
}
