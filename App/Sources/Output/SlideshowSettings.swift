import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// How the show looks and runs, over the show itself: every change is seen behind it.
struct SlideshowSettings: View {
    @Binding var playback: SlideshowPlayback
    /// On screen now.
    let photo: UInt64?
    let photos: [UInt64]
    /// A title screen to show behind the settings.
    @Binding var preview: SlideOrder.Item?
    let restyled: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var style: SlideStyle?

    var body: some View {
        NavigationStack {
            Form {
                Section("Playback") {
                    Toggle("Advance by Hand", isOn: setting(\.manual, "manual"))
                    if !playback.manual { NumberSlider(title: "Seconds per Slide", value: setting(\.slideDuration, "slideDuration"), range: 1...30) }
                    NumberSlider(title: "Fade (Seconds)", value: setting(\.fadeDuration, "fadeDuration"), range: 0...5)
                    Toggle("Fade Through a Color", isOn: Binding { playback.fadeColor != nil } set: { setFade($0 ? "#000000" : nil) })
                    if let color = playback.fadeColor {
                        ColorPicker("Color", selection: Binding { hexColor(color) } set: { setFade(hexText($0)) }, supportsOpacity: false)
                    }
                    if !playback.manual {
                        Toggle("Pan and Zoom", isOn: setting(\.panAndZoom, "panAndZoom"))
                        if playback.panAndZoom {
                            NumberSlider(title: "Movement", value: percent(setting(\.panAndZoomAmount, "panAndZoomAmount")), range: 0...100, unit: "%")
                        }
                    }
                    Toggle("Shuffle", isOn: setting(\.randomOrder, "randomOrder"))
                    Toggle("Repeat", isOn: setting(\.repeat, "repeat"))
                }
                if let style {
                    Section("Look") {
                        NavigationLink("Templates") { SlideshowTemplates(photo: photo, applied: applied) }.accessibilityIdentifier("slideshow-templates")
                        NavigationLink("Layout and Background") { SlideLayoutPage(style: style, photo: photo) }.accessibilityIdentifier("slideshow-layout")
                        NavigationLink("Text and Ratings") { SlideOverlaysPage(style: style) }.accessibilityIdentifier("slideshow-overlays")
                        NavigationLink("Intro and Ending") { SlideTitlesPage(style: style, repeats: playback.repeat, preview: $preview) }
                            .accessibilityIdentifier("slideshow-titles")
                    }
                }
                SlideshowSharing(photos: photos)
            }
            .formStyle(.grouped)
            .navigationTitle("Slideshow")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            let new = SlideStyle(library: library, changed: restyled)
            await new.load()
            style = new
        }
    }

    /// A template brings its own times.
    private func applied() async {
        playback = await library.ask(.slideshowPlayback()) ?? playback
        await style?.load()
        restyled()
    }

    private func setFade(_ color: String?) {
        playback.fadeColor = color
        library.run(.slideshowPlayback(["fadeColor": JSON(color)]))
    }

    private func setting<T: JSONValue>(_ path: WritableKeyPath<SlideshowPlayback, T>, _ key: String) -> Binding<T> {
        Binding { playback[keyPath: path] } set: { new in
            playback[keyPath: path] = new
            library.run(.slideshowPlayback([key: new.json]))
        }
    }
}

private protocol JSONValue { var json: JSON { get } }
extension Bool: JSONValue { fileprivate var json: JSON { JSON(self) } }
extension Double: JSONValue { fileprivate var json: JSON { JSON(self) } }

/// Parts of the slide's shorter side, shown in percent.
private func percent(_ value: Binding<Double>) -> Binding<Double> {
    Binding { value.wrappedValue * 100 } set: { value.wrappedValue = $0 / 100 }
}

// MARK: - Sharing

private struct SlideshowSharing: View {
    let photos: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var shared: ExportModel.Shared?
    @State private var running: UInt64?
    @State private var isExporting = false

    var body: some View {
        Section {
            if isExporting {
                let task = library.tasks.first { $0.id == running }
                HStack(spacing: 16) {
                    ProgressView(value: Double(task?.done ?? 0), total: Double(max(task?.total ?? 1, 1))) { Text("Exporting…") }
                    Button("Stop") {
                        guard let running, let engine = library.engine else { return }
                        Task { await library.report { try await engine.cancelTask(running) } }
                    }
                    .disabled(task == nil)
                }
            } else {
                Button("Share as PDF") { export("pdf", "Slideshow.pdf") }
                Button("Share as Video") { export("video", "Slideshow.mp4") }
            }
        } footer: {
            Text("Videos are AV1. iPads and iPhones with an M3, M4 or A17 Pro chip and later play them; older ones may not.").foregroundStyle(Design.quiet)
        }
        .sheet(item: $shared) { shared in ShareSheet(files: shared.files).onDisappear { Staging.remove(shared.folder) } }
    }

    private func export(_ format: String, _ name: String) {
        isExporting = true
        Task {
            await library.report {
                guard let engine = library.engine else { return }
                let folder = try Staging.make()
                let file = folder.appending(path: name)
                let started = try await engine.ask(.exportSlideshow(format, to: file.path(percentEncoded: false), photos), as: JSON.self)
                running = started["taskId"].double.map { UInt64($0) }
                var status: JSON
                repeat {
                    try await Task.sleep(for: .milliseconds(500))
                    status = try await engine.ask(.slideshowExportStatus)
                } while status["running"].bool == true
                if let why = status["error"].string { throw Problem(why) }
                guard status["cancelled"].bool != true else { return Staging.remove(folder) }
                shared = .init(files: [file], folder: folder)
                let skipped = status["result"]["skipped"].double ?? 0
                if skipped > 0 { library.failure = String(localized: "\(Int(skipped)) photos could not be shown and are missing.") }
            }
            (running, isExporting) = (nil, false)
        }
    }
}

// MARK: - Templates

private struct SlideshowTemplates: View {
    let photo: UInt64?
    let applied: () async -> Void
    @Environment(LibraryModel.self) private var library
    @State private var templates: [Template] = []
    @State private var canGoBack = false
    @State private var naming: Naming?
    @State private var name = ""
    @State private var importing = false
    @State private var shared: ExportModel.Shared?

    private nonisolated struct Listing: Decodable { let templates: [Template]; let previous: Bool; let problems: [String]? }
    fileprivate nonisolated struct Template: Decodable, Identifiable { let id: String; let name: String; let builtin: Bool }
    private enum Naming: Equatable { case new, rename(String) }

    var body: some View {
        Form {
            Section {
                ForEach(templates) { template in row(template) }
            } footer: {
                Text("Tap a template to use it. It replaces the look and the times; the photos stay the same.").foregroundStyle(Design.quiet)
            }
            Section {
                Button("Go Back to the Look Before", systemImage: "arrow.uturn.backward") { act { try await $0.run(.applySlideshowTemplate("previous")) } }.disabled(!canGoBack)
                Button("Save the Look as a Template…", systemImage: "plus") {
                    name = ""
                    naming = .new
                }
                .accessibilityIdentifier("template-save")
                Button("Import a Template…", systemImage: "square.and.arrow.down") { importing = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Templates")
        .navigationBarTitleDisplayMode(.inline)
        .task { await list() }
        .alert(naming == .new ? "Save Template" : "Rename Template", isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }, presenting: naming) { naming in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                act(restyles: false) { engine in
                    switch naming {
                    case .new: try await engine.run(.saveSlideshowTemplate(name))
                    case .rename(let id): try await engine.run(.renameSlideshowTemplate(id, name))
                    }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { picked in
            act(restyles: false) { engine in
                let file = try picked.get()
                let opened = file.startAccessingSecurityScopedResource()
                defer { if opened { file.stopAccessingSecurityScopedResource() } }
                try await engine.run(.importSlideshowTemplate(file.path(percentEncoded: false)))
            }
        }
        .sheet(item: $shared) { shared in ShareSheet(files: shared.files).onDisappear { Staging.remove(shared.folder) } }
    }

    private func row(_ template: Template) -> some View {
        HStack {
            Button { act { try await $0.run(.applySlideshowTemplate(template.id)) } } label: {
                HStack(spacing: 12) {
                    TemplatePicture(photo: photo, template: template.id)
                    Text(template.name).foregroundStyle(Color.primary)
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Menu("Actions for \(template.name)", systemImage: "ellipsis.circle") {
                Button("Share…", systemImage: "square.and.arrow.up") { share(template) }
                if !template.builtin {
                    Button("Replace with the Look Now", systemImage: "arrow.triangle.2.circlepath") {
                        act(restyles: false) { try await $0.run(.updateSlideshowTemplate(template.id)) }
                    }
                    Button("Rename…", systemImage: "pencil") {
                        name = template.name
                        naming = .rename(template.id)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { act(restyles: false) { try await $0.run(.deleteSlideshowTemplate(template.id)) } }
                }
            }
            .labelStyle(.iconOnly)
            .frame(minWidth: Design.row, minHeight: Design.row)
        }
    }

    private func list() async {
        guard let all = await library.ask(.slideshowTemplates, as: Listing.self) else { return }
        (templates, canGoBack) = (all.templates, all.previous)
        if let problems = all.problems, !problems.isEmpty { library.failure = problems.joined(separator: "\n") }
    }

    private func act(restyles: Bool = true, _ work: @escaping (Engine) async throws -> Void) {
        guard let engine = library.engine else { return }
        Task {
            await library.report { try await work(engine) }
            if restyles { await applied() }
            await list()
        }
    }

    private func share(_ template: Template) {
        act(restyles: false) { engine in
            let folder = try Staging.make()
            let file = folder.appending(path: template.name.replacingOccurrences(of: "/", with: "-") + ".json")
            try await engine.run(.exportSlideshowTemplate(template.id, to: file.path(percentEncoded: false)))
            shared = .init(files: [file], folder: folder)
        }
    }
}

/// The photo on screen with a template, small.
private struct TemplatePicture: View {
    let photo: UInt64?
    let template: String
    @Environment(LibraryModel.self) private var library
    @State private var image: CGImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .frame(width: 96, height: 60)
            .clipShape(.rect(cornerRadius: 6))
            .task(id: template) {
                guard let photo, let engine = library.engine else { return }
                // (without a picture the name is enough)
                image = try? await engine.slide(photo, width: 288, height: 180, template: template).image
            }
    }
}

// MARK: - Layout

private struct SlideLayoutPage: View {
    @Bindable var style: SlideStyle
    let photo: UInt64?

    var body: some View {
        Form {
            Section("Photo") {
                Toggle("Fill the Area", isOn: $style[.layout][flag: "zoomToFill", default: false])
                Toggle("Same Margin on All Sides", isOn: $style[.layout][flag: "linkMargins", default: true])
                if style[.layout][flag: "linkMargins", default: true] {
                    // (the engine moves the other three)
                    NumberSlider(title: "Margin", value: percent($style[.layout][number: "marginLeft", default: 0]), range: 0...45, unit: "%")
                } else {
                    NumberSlider(title: "Left", value: percent($style[.layout][number: "marginLeft", default: 0]), range: 0...45, unit: "%")
                    NumberSlider(title: "Right", value: percent($style[.layout][number: "marginRight", default: 0]), range: 0...45, unit: "%")
                    NumberSlider(title: "Top", value: percent($style[.layout][number: "marginTop", default: 0]), range: 0...45, unit: "%")
                    NumberSlider(title: "Bottom", value: percent($style[.layout][number: "marginBottom", default: 0]), range: 0...45, unit: "%")
                }
            }
            Section("Border and Shadow") {
                Toggle("Border", isOn: $style[.layout][flag: "strokeBorder", default: false])
                if style[.layout][flag: "strokeBorder", default: false] {
                    ColorPicker("Border Color", selection: $style[.layout][color: "strokeColor"], supportsOpacity: false)
                    NumberSlider(title: "Border Width", value: percent($style[.layout][number: "strokeWidth", default: 0]), range: 0...5, unit: "%")
                }
                Toggle("Shadow", isOn: $style[.layout][flag: "castShadow", default: false])
                if style[.layout][flag: "castShadow", default: false] {
                    NumberSlider(title: "Shadow Opacity", value: percent($style[.layout][number: "shadowOpacity", default: 0]), range: 0...100, unit: "%")
                    NumberSlider(title: "Shadow Distance", value: percent($style[.layout][number: "shadowOffset", default: 0]), range: 0...10, unit: "%")
                    NumberSlider(title: "Shadow Softness", value: percent($style[.layout][number: "shadowRadius", default: 0]), range: 0...10, unit: "%")
                    NumberSlider(title: "Shadow Direction", value: $style[.layout][number: "shadowAngle", default: -45], range: -180...180, unit: "°")
                }
            }
            Section("Background") {
                ColorPicker("Background Color", selection: $style[.layout][color: "backdropColor"], supportsOpacity: false)
                Toggle("Second Color", isOn: $style[.layout][flag: "colorWash", default: false])
                if style[.layout][flag: "colorWash", default: false] {
                    ColorPicker("Color", selection: $style[.layout][color: "washColor"], supportsOpacity: false)
                    NumberSlider(title: "Strength", value: percent($style[.layout][number: "washOpacity", default: 1]), range: 0...100, unit: "%")
                    NumberSlider(title: "Direction", value: $style[.layout][number: "washAngle", default: 0], range: -180...180, unit: "°")
                }
                if style[.layout].values["backgroundImage"]?.double != nil {
                    NumberSlider(title: "Background Photo Strength", value: percent($style[.layout][number: "backgroundOpacity", default: 1]), range: 0...100, unit: "%")
                    Button("Remove the Background Photo", role: .destructive) { style[.layout].values["backgroundImage"] = JSON.null }
                } else if let photo {
                    Button("Use This Photo as the Background") { style[.layout].values["backgroundImage"] = JSON(photo) }
                }
            }
            Warnings(texts: style.warnings[.layout])
        }
        .formStyle(.grouped)
        .navigationTitle("Layout and Background")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Warnings: View {
    let texts: [String]?

    var body: some View {
        if let texts, !texts.isEmpty {
            Section { ForEach(texts, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) } }
        }
    }
}

// MARK: - Overlays

private struct SlideOverlaysPage: View {
    @Bindable var style: SlideStyle
    @State private var choosing = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Name or Logo", isOn: $style[.overlays][part: "identityPlate"][flag: "enabled", default: false])
                if style[.overlays][part: "identityPlate"][flag: "enabled", default: false] { plate }
            } footer: {
                Text("Your name or a graphic on every slide. The title screens can show it, too.").foregroundStyle(Design.quiet)
            }
            Section {
                Toggle("Rating", isOn: $style[.overlays][part: "ratingStars"][flag: "enabled", default: false])
                if style[.overlays][part: "ratingStars"][flag: "enabled", default: false] {
                    ColorPicker("Color", selection: $style[.overlays][part: "ratingStars"][color: "color"], supportsOpacity: false)
                    NumberSlider(title: "Size", value: percent($style[.overlays][part: "ratingStars"][number: "size", default: 0.03]), range: 0.5...15, unit: "%")
                    SlidePlacePicker(place: $style[.overlays][part: "ratingStars"])
                }
            }
            texts
            Section {
                Toggle("Watermark", isOn: $style[.overlays][flag: "showWatermark", default: false])
                if style[.overlays][flag: "showWatermark", default: false] {
                    TextField("Text", text: $style[.overlays][part: "watermark"][text: "text", default: ""])
                    NumberSlider(title: "Size", value: percent($style[.overlays][part: "watermark"][number: "size", default: 0.035]), range: 0.5...50, unit: "%")
                    NumberSlider(title: "Opacity", value: percent($style[.overlays][part: "watermark"][number: "opacity", default: 0.7]), range: 0...100, unit: "%")
                    AnchorPicker(anchor: $style[.overlays][part: "watermark"][text: "anchor", default: "bottomRight"])
                }
            }
            Warnings(texts: style.warnings[.overlays])
        }
        .formStyle(.grouped)
        .navigationTitle("Text and Ratings")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var plate: some View {
        if style[.overlays][part: "identityPlate"][text: "image", default: ""].isEmpty {
            TextField("Text", text: $style[.overlays][part: "identityPlate"][text: "text", default: ""])
            ColorPicker("Color", selection: $style[.overlays][part: "identityPlate"][color: "color"], supportsOpacity: false)
        } else {
            LabeledContent("Graphic") { Button("Use Text Instead") { style[.overlays][part: "identityPlate"][text: "image", default: ""] = "" } }
        }
        Button("Choose a Graphic…") { choosing = true }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.png, .jpeg]) { picked in
                do {
                    let url = try picked.get()
                    let opened = url.startAccessingSecurityScopedResource()
                    defer { if opened { url.stopAccessingSecurityScopedResource() } }
                    // (kept like a watermark's: the person may delete the file it came from)
                    var graphic = Watermark()
                    try graphic.use(url)
                    style[.overlays][part: "identityPlate"][text: "image", default: ""] = graphic[text: "image", default: ""]
                    problem = nil
                } catch { problem = text(of: error) }
            }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        NumberSlider(title: "Size", value: percent($style[.overlays][part: "identityPlate"][number: "size", default: 0.05]), range: 0.5...50, unit: "%")
        NumberSlider(title: "Opacity", value: percent($style[.overlays][part: "identityPlate"][number: "opacity", default: 1]), range: 0...100, unit: "%")
        Toggle("Behind the Photo", isOn: $style[.overlays][part: "identityPlate"][flag: "behind", default: false])
        SlidePlacePicker(place: $style[.overlays][part: "identityPlate"])
    }

    @ViewBuilder private var texts: some View {
        let list = style[.overlays][list: "texts"]
        ForEach(list.indices, id: \.self) { index in
            Section("Text \(index + 1)") {
                // (a row can be asked once more after it was removed)
                let one = Binding { style[.overlays][list: "texts"].indices.contains(index) ? style[.overlays][list: "texts"][index] : SlideValues() } set: { new in
                    if style[.overlays][list: "texts"].indices.contains(index) { style[.overlays][list: "texts"][index] = new }
                }
                HStack {
                    TextField("Text", text: one[text: "text", default: ""]).textInputAutocapitalization(.never)
                    Menu("Insert", systemImage: "plus.circle") {
                        ForEach(Self.tags, id: \.tag) { tag in Button(tag.title) { one.wrappedValue[text: "text", default: ""] += tag.tag } }
                    }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: Design.row, minHeight: Design.row)
                }
                ColorPicker("Color", selection: one[color: "color"], supportsOpacity: false)
                NumberSlider(title: "Size", value: percent(one[number: "size", default: 0.03]), range: 0.5...30, unit: "%")
                NumberSlider(title: "Opacity", value: percent(one[number: "opacity", default: 1]), range: 0...100, unit: "%")
                Toggle("Shadow", isOn: one[flag: "shadow", default: false])
                SlidePlacePicker(place: one)
                Button("Remove This Text", role: .destructive) { style[.overlays][list: "texts"].remove(at: index) }
            }
        }
        if list.count < 16 {
            Section {
                Button("Add Text", systemImage: "plus") { style[.overlays][list: "texts"].append(SlideValues(values: ["text": "{file}"])) }
                    .accessibilityIdentifier("slide-add-text")
            }
        }
    }

    private static let tags: [(tag: String, title: LocalizedStringKey)] = [
        ("{file}", "File Name"), ("{title}", "Title"), ("{caption}", "Caption"), ("{date}", "Date"), ("{exposure}", "Exposure"), ("{focal}", "Focal Length"),
        ("{iso}", "ISO"), ("{camera}", "Camera"), ("{lens}", "Lens"), ("{rating}", "Rating"), ("{creator}", "Creator"), ("{copyright}", "Copyright"),
    ]
}

private struct AnchorPicker: View {
    @Binding var anchor: String

    var body: some View {
        Picker("Position", selection: $anchor) {
            ForEach(Array(zip(Watermark.anchors, Watermark.anchorNames)), id: \.0) { Text($0.1).tag($0.0) }
        }
    }
}

/// Where an overlay is: a corner, edge or the middle, of the slide or the photo, and how far from there.
private struct SlidePlacePicker: View {
    @Binding var place: SlideValues

    var body: some View {
        AnchorPicker(anchor: $place[text: "anchor", default: "bottomLeft"])
        Picker("Placed On", selection: $place[text: "relativeTo", default: "slide"]) {
            Text("Slide").tag("slide")
            Text("Photo").tag("photo")
        }
        NumberSlider(title: "Move Right", value: percent($place[number: "offsetX", default: 0]), range: -50...50, unit: "%")
        NumberSlider(title: "Move Down", value: percent($place[number: "offsetY", default: 0]), range: -50...50, unit: "%")
    }
}

// MARK: - Titles

private struct SlideTitlesPage: View {
    @Bindable var style: SlideStyle
    let repeats: Bool
    @Binding var preview: SlideOrder.Item?
    @State private var shown = SlideOrder.Item.intro

    private var key: String { shown == .intro ? "intro" : "ending" }

    var body: some View {
        Form {
            Picker("Screen", selection: $shown) {
                Text("Intro").tag(SlideOrder.Item.intro)
                Text("Ending").tag(SlideOrder.Item.ending)
            }
            .pickerStyle(.segmented)
            Section {
                Toggle(shown == .intro ? "Show Before the First Slide" : "Show After the Last Slide", isOn: $style[.titles][part: key][flag: "enabled", default: false])
                    .accessibilityIdentifier("title-enabled")
                Picker("Content", selection: $style[.titles][part: key][text: "content", default: "none"]) {
                    Text("Only the Color").tag("none")
                    Text("Text").tag("text")
                    Text("Name or Logo").tag("identityPlate")
                }
                let content = style[.titles][part: key][text: "content", default: "none"]
                if content == "text" { TextField("Text", text: $style[.titles][part: key][text: "text", default: ""]) }
                ColorPicker("Background Color", selection: $style[.titles][part: key][color: "color"], supportsOpacity: false)
                if content != "none" {
                    Toggle("Own Text Color", isOn: $style[.titles][part: key][flag: "overrideColor", default: false])
                    if style[.titles][part: key][flag: "overrideColor", default: false] {
                        ColorPicker("Text Color", selection: $style[.titles][part: key][color: "textColor"], supportsOpacity: false)
                    }
                    NumberSlider(title: "Size", value: percent($style[.titles][part: key][number: "scale", default: 0.1]), range: 0.5...50, unit: "%")
                }
                Toggle("As Long as a Slide", isOn: Binding { style[.titles][part: key].values["duration"]?.double == nil } set: {
                    style[.titles][part: key].values["duration"] = $0 ? JSON.null : JSON(4)
                })
                if style[.titles][part: key].values["duration"]?.double != nil {
                    NumberSlider(title: "Seconds", value: $style[.titles][part: key][number: "duration", default: 4], range: 1...30)
                }
            } footer: {
                if shown == .ending, repeats { Text("A show that repeats has no ending. Turn off Repeat to see it.").foregroundStyle(Design.quiet) }
            }
            Warnings(texts: style.warnings[.titles])
        }
        .formStyle(.grouped)
        .navigationTitle("Intro and Ending")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { preview = shown }
        .onChange(of: shown) { preview = shown }
        .onDisappear { preview = nil }
    }
}
