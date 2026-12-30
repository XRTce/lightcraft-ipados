import ImageIO
import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// Where to, as what, how large: every setting of an export beside a picture of the result.
struct ExportSheet: View {
    let photos: [UInt64]
    @Environment(ExportModel.self) private var exporter
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss

    /// Names of the presets to run together; `nil` while the sheet's own settings are used.
    @State private var several: Set<String>?
    @State private var picture: CGImage?
    @State private var bytes: UInt64?
    /// Where the watermark is on `picture`.
    @State private var markBox: Part?
    @State private var problem: String?
    @State private var choosingFolder = false
    @State private var naming = false
    @State private var newName = ""
    @Environment(StorageModel.self) private var storage
    @Environment(SyncModel.self) private var sync

    private var jobs: [ExportModel.Job] {
        guard let several else { return [.init(settings: exporter.settings)] }
        return exporter.presets.filter { several.contains($0.name) }.map { .init(preset: $0.name, settings: $0.settings) }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { window in
                if window.size.width > 700 {
                    HStack(spacing: 0) {
                        preview.frame(maxWidth: .infinity, maxHeight: .infinity).background(Design.surround, ignoresSafeAreaEdges: .bottom)
                        form(withPreview: false).formBesidePreview().frame(width: 380)
                    }
                } else {
                    form(withPreview: true)
                }
            }
            .navigationTitle(photos.count == 1 ? "Export Photo" : "Export \(photos.count) Photos")
            .navigationBarTitleDisplayMode(.inline)
            .barAcrossPreviewAndForm()
            .toolbar { toolbar }
        }
        .task { await exporter.loadPresets() }
        .task(id: Look(settings: exporter.settings, several: several)) { await sample() }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { picked in
            guard case .success(let url) = picked else { return }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            exporter.folder = SavedFolder(url)
        }
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await exporter.savePreset(newName) } }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            Text("A preset of the same name is replaced.")
        }
    }

    private struct Look: Equatable { let settings: ExportSettings; let several: Set<String>? }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
            Button("Export") {
                exporter.start(photos, jobs, bytes: bytes ?? 0)
                dismiss()
            }
            .disabled(jobs.isEmpty || exporter.isRunning || (exporter.destination == .folder && exporter.folder == nil)
                || (exporter.destination == .immich && exporter.immich == nil))
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("export-start")
        }
    }

    // MARK: Preview

    private var preview: some View {
        ZStack {
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
                    .accessibilityElement().accessibilityLabel("Preview of the exported photo").accessibilityIdentifier("export-preview")
                    .overlay { if several == nil, exporter.settings.watermark != nil, let markBox { markHandle(markBox, on: picture) } }
                    .padding()
            } else if problem != nil || jobs.isEmpty || jobs.allSatisfy({ !$0.settings.format.isRendered }) {
                ContentUnavailableView("No Preview", systemImage: "photo")
            } else {
                ProgressView()
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func markHandle(_ box: Part, on picture: CGImage) -> some View {
        WatermarkHandle(box: CGRect(x: box.x, y: box.y, width: box.width, height: box.height)) { shift in
            exporter.settings.watermark?.move(
                CGRect(x: box.x, y: box.y, width: box.width, height: box.height), by: shift, picture: CGSize(width: picture.width, height: picture.height))
        }
        // (a new preview: the frame starts again from where the mark is now)
        .id("\(box.x) \(box.y) \(box.width)")
    }

    private func sample() async {
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let engine = library.engine else { return }
        var sum: UInt64 = 0
        var file: Data?
        var box: Part?
        do {
            for job in jobs {
                let sample = try await engine.exportSample(photos, options: .object(job.settings.parameters))
                guard !Task.isCancelled else { return }
                sum += sample.bytes
                if !sample.file.isEmpty { (file, box) = (sample.file, sample.watermark) }
            }
            let data = file
            picture = await Task.detached { data.flatMap(Self.decode) }.value
            (bytes, problem, markBox) = (jobs.isEmpty ? nil : sum, nil, box)
        } catch {
            guard !Task.isCancelled else { return }
            (picture, bytes, markBox, problem) = (nil, nil, nil, text(of: error))
        }
    }

    private nonisolated static func decode(_ file: Data) -> CGImage? {
        CGImageSourceCreateWithData(file as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    // MARK: Settings

    private func form(withPreview: Bool) -> some View {
        Form {
            if withPreview { Section { preview.frame(maxWidth: .infinity).frame(height: 220) } }
            let freed = photos.count(where: sync.isFreed)
            if freed > 0 { Label(counted("^[\(freed) original](inflect: true) will be fetched from Immich first."), systemImage: "icloud.and.arrow.down").font(.footnote) }
            if let away = storage.missingForExport(photos) { Label(away, systemImage: "externaldrive.badge.xmark").font(.footnote).accessibilityIdentifier("export-offline") }
            destination
            presets
            if several == nil {
                @Bindable var exporter = exporter
                FileSection(settings: $exporter.settings)
                if exporter.settings.format.isRendered { SizeSection(settings: $exporter.settings) }
                DetailSections(settings: $exporter.settings, photo: photos.first)
            }
        }
        .formStyle(.grouped)
    }

    private var destination: some View {
        @Bindable var exporter = exporter
        return Section {
            Picker("Export To", selection: $exporter.destination) {
                Text("Photos").tag(ExportModel.Destination.photos)
                Text("Folder").tag(ExportModel.Destination.folder)
                Text("Share").tag(ExportModel.Destination.share)
                Text(verbatim: "Immich").tag(ExportModel.Destination.immich)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("export-destination")
            switch exporter.destination {
            case .photos:
                TextField("Album (optional)", text: $exporter.album)
            case .folder:
                Button { choosingFolder = true } label: {
                    LabeledContent(exporter.folder?.name ?? String(localized: "No folder chosen")) { Text("Choose…") }
                }
                .accessibilityIdentifier("export-folder")
            case .share: EmptyView()
            case .immich: ImmichDestination(photos: photos, settings: several == nil ? $exporter.settings : nil)
            }
        } footer: {
            VStack(alignment: .leading) {
                if let bytes { Text("About \(size(bytes))").foregroundStyle(Design.quiet).accessibilityIdentifier("export-size") }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
    }

    private var presets: some View {
        Section("Presets") {
            Toggle("Several Presets at Once", isOn: Binding { several != nil } set: { several = $0 ? [] : nil })
                .accessibilityIdentifier("export-several")
            if let several {
                ForEach(exporter.presets) { preset in
                    Button {
                        if several.contains(preset.name) { self.several?.remove(preset.name) } else { self.several?.insert(preset.name) }
                    } label: {
                        HStack {
                            Text(preset.name).foregroundStyle(.primary)
                            Spacer()
                            if several.contains(preset.name) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .accessibilityAddTraits(several.contains(preset.name) ? .isSelected : [])
                }
            } else {
                RowMenu(title: "Use Preset") {
                    ForEach(exporter.presets) { preset in Button(preset.name) { exporter.settings = preset.settings } }
                }
                .accessibilityIdentifier("export-preset")
                Button("Save as Preset…") {
                    newName = ""
                    naming = true
                }
                let own = exporter.presets.filter { !$0.builtin }
                if !own.isEmpty {
                    RowMenu(title: "Delete Preset") {
                        ForEach(own) { preset in Button(preset.name, role: .destructive) { Task { await exporter.deletePreset(preset.name) } } }
                    }
                }
            }
        }
    }
}

// MARK: - File type

private struct FileSection: View {
    @Binding var settings: ExportSettings

    var body: some View {
        Section("File") {
            Picker("Format", selection: $settings.format) {
                ForEach(ExportSettings.Format.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("export-format")
            if settings.hasQuality { NumberSlider(title: "Quality", value: $settings[number: "quality", default: 90], range: 1...100) }
            if settings.format == .jpeg { limit }
            if settings.format.depths.count > 1 {
                Picker("Bit Depth", selection: $settings.bitDepth) {
                    ForEach(settings.format.depths, id: \.self) { depth in
                        Text(depth == 32 ? "32-bit float" : "\(depth)-bit").tag(depth)
                    }
                }
            }
            if settings.format.hasColorSpace {
                Picker("Color Space", selection: $settings[text: "colorSpace", default: "srgb"]) {
                    Text("sRGB").tag("srgb")
                    Text("Display P3").tag("displayP3")
                    Text("Adobe RGB").tag("adobeRgb")
                    Text("ProPhoto RGB").tag("proPhoto")
                    Text("Rec. 2020").tag("rec2020")
                }
            }
            compression
            if settings.format.canBeHDR { hdr }
        }
    }

    @ViewBuilder private var limit: some View {
        Toggle("Limit File Size", isOn: Binding { settings[whole: "limitKb", default: 0] > 0 } set: { settings[whole: "limitKb", default: 0] = $0 ? 2000 : 0 })
        if settings[whole: "limitKb", default: 0] > 0 {
            NumberField(title: "At Most (KB)", value: $settings[number: "limitKb", default: 0], range: 10...1_000_000)
        }
    }

    @ViewBuilder private var compression: some View {
        switch settings.format {
        case .tiff:
            Picker("Compression", selection: $settings[text: "tiffCompression", default: "deflate"]) {
                Text("None").tag("none")
                Text("LZW").tag("lzw")
                Text("ZIP").tag("deflate")
            }
        case .png:
            Picker("Compression", selection: $settings[text: "pngCompression", default: "fast"]) {
                Text("Fast").tag("fast")
                Text("Standard").tag("default")
                Text("Smallest File").tag("best")
            }
        case .dng:
            Picker("Compression", selection: $settings[text: "dngCompression", default: "lossless"]) {
                Text("Lossless").tag("lossless")
                Text("Lossless, Smaller").tag("deflate")
                Text("Lossy").tag("lossy")
                Text("None").tag("uncompressed")
            }
        case .jxl:
            Toggle("Lossless", isOn: $settings[flag: "jxlLossless", default: false])
        default: EmptyView()
        }
    }

    @ViewBuilder private var hdr: some View {
        Toggle(isOn: Binding { settings[flag: "hdr", default: false] } set: { on in
            settings[flag: "hdr", default: false] = on
            // (the one TIFF that holds it)
            if on, settings.format == .tiff { settings.bitDepth = 32 }
        }) {
            Text("HDR")
            Text("For photos edited in HDR. Others are exported as usual.")
        }
        if settings.format == .avif, settings[flag: "hdr", default: false] {
            Picker("HDR Curve", selection: $settings[text: "hdrTransfer", default: "pq"]) {
                Text("PQ").tag("pq")
                Text("HLG").tag("hlg")
            }
        }
    }
}

extension ExportSettings.Format {
    var title: LocalizedStringKey {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .tiff: "TIFF"
        case .psd: "PSD"
        case .webp: "WebP (lossless)"
        case .avif: "AVIF"
        case .jxl: "JPEG XL"
        case .rendereddng: "DNG with Edits Baked In"
        case .dng: "DNG of the Raw Data"
        case .original: "Original and Settings"
        }
    }
}

// MARK: - Size

private struct SizeSection: View {
    @Binding var settings: ExportSettings

    var body: some View {
        Section("Size") {
            Picker("Size", selection: Binding { settings.size.mode } set: { settings.size = .init(mode: $0, value: $0.standard, height: $0.standard) }) {
                ForEach(ExportSettings.SizeMode.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("export-size-mode")
            switch settings.size.mode {
            case .full: EmptyView()
            case .dimensions:
                NumberField(title: "Width (px)", value: $settings.size.value, range: 1...65_535)
                NumberField(title: "Height (px)", value: $settings.size.height, range: 1...65_535)
            case .megapixels: NumberField(title: "Megapixels", value: $settings.size.value, range: 0.1...512)
            case .percent: NumberField(title: "Percent", value: $settings.size.value, range: 1...1000)
            default: NumberField(title: "Pixels", value: $settings.size.value, range: 1...65_535)
            }
            if settings.size.mode != .full { Toggle("Enlarge Smaller Photos", isOn: $settings.enlarges) }
            NumberField(title: "Pixels per Inch", value: $settings[number: "ppi", default: 240], range: 1...2400)
            Picker("Sharpen For", selection: $settings[text: "sharpen", default: "none"]) {
                Text("Off").tag("none")
                Text("Screen").tag("screen")
                Text("Matte Paper").tag("matte")
                Text("Glossy Paper").tag("glossy")
            }
            if settings[text: "sharpen", default: "none"] != "none" {
                Picker("Sharpening", selection: $settings[text: "sharpenAmount", default: "standard"]) {
                    Text("Low").tag("low")
                    Text("Standard").tag("standard")
                    Text("High").tag("high")
                }
            }
        }
    }
}

extension ExportSettings.SizeMode {
    var title: LocalizedStringKey {
        switch self {
        case .full: "Full Size"
        case .longEdge: "Long Edge"
        case .shortEdge: "Short Edge"
        case .width: "Width"
        case .height: "Height"
        case .dimensions: "Fit Inside"
        case .megapixels: "Megapixels"
        case .percent: "Percent"
        }
    }
}

// MARK: - Watermark, metadata, names

private struct DetailSections: View {
    @Binding var settings: ExportSettings
    let photo: UInt64?

    var body: some View {
        if settings.format.isRendered {
            Section("Watermark") {
                Toggle("Watermark", isOn: Binding { settings.watermark != nil } set: { settings.watermark = $0 ? Watermark(values: ["text": "© {creator}", "photoTags": true]) : nil })
                    .accessibilityIdentifier("export-watermark")
                if let mark = settings.watermark {
                    WatermarkControls(mark: Binding { settings.watermark ?? mark } set: { settings.watermark = $0 })
                }
            }
        }
        Section("Metadata") {
            if settings.format.isRendered {
                Picker("Include", selection: $settings.metadata) {
                    Text("All").tag("all")
                    Text("All but Camera Info").tag("allExceptCamera")
                    Text("Copyright Only").tag("copyright")
                    Text("None").tag("none")
                }
            }
            Toggle("Remove Location", isOn: $settings[flag: "removeLocation", default: false])
            if settings.format != .original, settings.metadata != "none" {
                DisclosureGroup("Creator and Copyright") {
                    TextField("Creator", text: $settings[right: "creator"])
                    TextField("Copyright", text: $settings[right: "copyright"])
                    TextField("Usage Terms", text: $settings[right: "usageTerms"])
                    TextField("Copyright Web Page", text: $settings[right: "copyrightUrl"]).textInputAutocapitalization(.never).keyboardType(.URL)
                    Text("Empty fields keep what the photo says.").font(.footnote).foregroundStyle(Design.quiet)
                }
            }
        }
        Section("Names") {
            NameTemplateField(title: "File Name", template: $settings[text: "naming", default: "{name}"], photo: photo, start: settings[whole: "startNumber", default: 1])
            NumberField(title: "First Number", value: $settings[number: "startNumber", default: 1], range: 0...999_999)
            TextField("Subfolder (optional)", text: $settings[text: "subfolder", default: ""]).textInputAutocapitalization(.never)
            Picker("If a File Exists", selection: $settings[text: "conflict", default: "unique"]) {
                Text("Add a Number").tag("unique")
                Text("Replace It").tag("overwrite")
                Text("Skip the Photo").tag("skip")
            }
        }
    }
}

private struct WatermarkControls: View {
    @Binding var mark: Watermark
    @State private var choosing = false
    @State private var problem: String?

    var body: some View {
        if mark.usesImage {
            LabeledContent("Graphic") { Button("Use Text Instead") { mark[text: "image", default: ""] = "" } }
            NumberSlider(title: "Width", value: percent($mark[number: "imageWidth", default: 0.2]), range: 1...100, unit: "%")
        } else {
            TextField("Text", text: $mark[text: "text", default: ""]).accessibilityIdentifier("watermark-text")
            Toggle("Fill In Photo Details", isOn: $mark[flag: "photoTags", default: false])
            ColorPicker("Color", selection: Binding { Color(.sRGB, red: mark.color[0], green: mark.color[1], blue: mark.color[2]) } set: { new in
                let c = new.resolve(in: EnvironmentValues())
                mark.color = [Double(c.red), Double(c.green), Double(c.blue)]
            }, supportsOpacity: false)
            Toggle("Shadow", isOn: $mark[flag: "shadow", default: true])
            NumberSlider(title: "Size", value: percent($mark[number: "size", default: 0.035]), range: 0.5...50, unit: "%")
        }
        Button("Choose a Graphic…") { choosing = true }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.png, .jpeg, .tiff, .webP]) { picked in
                do {
                    let url = try picked.get()
                    let opened = url.startAccessingSecurityScopedResource()
                    defer { if opened { url.stopAccessingSecurityScopedResource() } }
                    try mark.use(url)
                    problem = nil
                } catch { problem = text(of: error) }
            }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        NumberSlider(title: "Opacity", value: percent($mark[number: "opacity", default: 0.7]), range: 1...100, unit: "%")
        Picker("Position", selection: $mark[text: "anchor", default: "bottomRight"]) {
            ForEach(Array(zip(Watermark.anchors, Watermark.anchorNames)), id: \.0) { Text($0.1).tag($0.0) }
        }
        NumberSlider(title: "Margin", value: percent($mark.inset), range: 0...40, unit: "%")
        Picker("Rotation", selection: $mark[whole: "rotation", default: 0]) {
            ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) }
        }
    }

    private func percent(_ value: Binding<Double>) -> Binding<Double> {
        Binding { value.wrappedValue * 100 } set: { value.wrappedValue = $0 / 100 }
    }
}
