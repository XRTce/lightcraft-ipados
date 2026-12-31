import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Photos on paper: one per page, as a contact sheet, in several sizes, or placed freely; to a printer or as a PDF.
struct PrintSheet: View {
    let photos: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var model: PrintModel?

    var body: some View {
        ZStack { if let model { PrintSetup(model: model) } }
            .task {
                let new = PrintModel(photos: photos, library: library)
                model = new
                await new.begin()
            }
            .onDisappear { model?.end() }
    }
}

private struct PrintSetup: View {
    @Bindable var model: PrintModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var shared: ExportModel.Shared?
    @State private var paperChoice = PaperChoice()
    @State private var naming = false
    @State private var newName = ""
    @State private var importing = false
    @State private var organizing = false
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            GeometryReader { window in
                let wide = window.size.width > 700
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    page.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .bottom)
                    form.formBesidePreview().frame(width: wide ? 340 : nil, height: wide ? nil : window.size.height * 0.5)
                }
            }
            .navigationTitle(model.photos.count == 1 ? "Print Photo" : "Print \(model.photos.count) Photos")
            .navigationBarTitleDisplayMode(.inline)
            .barAcrossPreviewAndForm()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { templates }
                ToolbarItem(placement: .primaryAction) {
                    Button("Share PDF", systemImage: "square.and.arrow.up") { model.prepare { shared = .init(files: [$0], folder: nil) } }
                        .disabled(!model.canPrint)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Print") { model.prepare(show) }
                        .disabled(!model.canPrint)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("print-start")
                }
            }
        }
        .sheet(item: $shared) { shared in ShareSheet(files: shared.files).onDisappear { Staging.remove(shared.folder) } }
        .alert("Save Print Template", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.saveTemplate(newName) }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: {
            Text("A template of the same name is replaced.")
        }
        .sheet(isPresented: $organizing) { PrintTemplates(model: model) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { if case .success(let file) = $0 { model.importTemplate(file) } }
        .background {
            // (a view of its own: one view presents one chooser)
            Color.clear.fileImporter(isPresented: $choosing, allowedContentTypes: [UTType("com.apple.colorsync-profile") ?? .data, .data]) {
                if case .success(let file) = $0 { model.use(profile: file) }
            }
        }
    }

    private var templates: some View {
        Menu("Templates", systemImage: "doc.on.doc") {
            ForEach(model.folders) { folder in
                let own = model.templates(in: folder)
                if folder.default {
                    ForEach(own) { template in Button(template.name) { model.apply(template) } }
                } else if !own.isEmpty {
                    Menu(folder.name, systemImage: "folder") { ForEach(own) { template in Button(template.name) { model.apply(template) } } }
                }
            }
            Divider()
            Button("Save as Template…", systemImage: "plus") {
                newName = ""
                naming = true
            }
            .accessibilityIdentifier("print-template-save")
            Button("Import a Template…", systemImage: "square.and.arrow.down") { importing = true }
            Button("Organize Templates…", systemImage: "folder") { organizing = true }.accessibilityIdentifier("print-templates-organize")
            if !model.templates.isEmpty {
                Menu("Share a Template", systemImage: "square.and.arrow.up") {
                    ForEach(model.templates) { template in Button(template.name) { model.share(template) { shared = $0 } } }
                }
                Menu("Delete a Template", systemImage: "trash") {
                    ForEach(model.templates) { template in Button(template.name, role: .destructive) { model.delete(template) } }
                }
            }
            Divider()
            Button("Reset Print Settings", systemImage: "arrow.counterclockwise", role: .destructive) { model.reset() }
        }
        .accessibilityIdentifier("print-templates")
    }

    private var page: some View {
        VStack(spacing: 0) {
            ZStack {
                PageCanvas(model: model) { id in library.photos.first { $0.id == id }?.name ?? "" }
                if let problem = model.problem {
                    ContentUnavailableView("No Preview", systemImage: "exclamationmark.triangle", description: Text(problem))
                } else if model.isEmpty {
                    ContentUnavailableView("An Empty Page", systemImage: "rectangle.dashed", description: Text("Add a size to place a photo."))
                } else if model.picture == nil {
                    ProgressView()
                }
                if model.isPreparing {
                    let task = library.tasks.first { $0.kind == "print" }
                    ProgressView(value: Double(task?.done ?? 0), total: Double(max(task?.total ?? 1, 1))) { Text("Preparing Pages…") }
                        .padding().frame(maxWidth: 280).background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
            if model.pageCount > 1 {
                HStack {
                    Button("Previous Page", systemImage: "chevron.left") { model.page -= 1 }.disabled(model.page == 0)
                        .frame(width: Design.row, height: Design.row)
                    Text("Page \(model.page + 1) of \(model.pageCount)").monospacedDigit()
                    Button("Next Page", systemImage: "chevron.right") { model.page += 1 }.disabled(model.page >= model.pageCount - 1)
                        .frame(width: Design.row, height: Design.row)
                }
                .labelStyle(.iconOnly)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: Settings

    private var form: some View {
        Form {
            Picker("Layout", selection: $model.settings.layout) {
                Text("One per Page").tag(PageSettings.Layout.photos)
                Text("Contact Sheet").tag(PageSettings.Layout.contactSheet)
                Text("One Photo in Several Sizes").tag(PageSettings.Layout.package)
                Text("Free Placement").tag(PageSettings.Layout.free)
            }
            .accessibilityIdentifier("print-layout")
            switch model.settings.layout {
            case .photos: EmptyView()
            case .contactSheet: contactSheet
            case .package, .free: frames
            }
            paper
            if !model.settings.hasCaptions {
                photo
                ink
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.settings.hasCaptions, initial: true) {
            if model.settings.hasCaptions, !PageSettings.sheetPapers.contains(model.settings.paper) { model.settings.paper = PageSettings.sheetPapers[0] }
        }
    }

    private var paper: some View {
        Section("Page") {
            Picker("Paper", selection: $model.settings.paper) {
                let all = model.pages?.papers ?? []
                ForEach(model.settings.hasCaptions ? all.filter { PageSettings.sheetPapers.contains($0.name) } : all) { paper in Text(title(paper)).tag(paper.name) }
            }
            Picker("Orientation", selection: $model.settings.landscape) {
                Text("Portrait Page").tag(false)
                Text("Landscape Page").tag(true)
            }
            if !model.settings.hasCaptions {
                Picker("Margins", selection: $model.settings.margin) { lengths([0, 0.125, 0.25, 0.5, 1, 1.5], and: model.settings.margin) }
            }
        }
    }

    private var contactSheet: some View {
        Section {
            Stepper("Columns: \(model.settings.columns)", value: $model.settings.columns, in: 1...8)
            Stepper("Rows: \(model.settings.rows)", value: $model.settings.rows, in: 1...10)
            Toggle("File Names", isOn: $model.settings.captions).accessibilityIdentifier("print-captions")
            if !model.settings.captions {
                spacing
                Toggle("Square Cells", isOn: $model.settings.squares)
            }
        } header: {
            Text("Contact Sheet")
        } footer: {
            if model.settings.captions { Text("Sheets with file names come in A4 and Letter. Without them, every paper and setting is there.").foregroundStyle(Design.quiet) }
        }
    }

    private var spacing: some View {
        Picker("Space Between", selection: $model.settings.spacing) { lengths([0, 0.05, 0.1, 0.25, 0.5], and: model.settings.spacing) }
    }

    @ViewBuilder private var frames: some View {
        Section {
            RowMenu(title: "Add a Size", symbol: "plus") {
                ForEach(PrintLength.sizes, id: \.width) { size in Button(PrintLength.text(size.width, size.height)) { model.add(size) } }
            }
            .accessibilityIdentifier("print-add-size")
            spacing
            if !model.isEmpty { Button("Arrange Automatically", systemImage: "square.grid.2x2") { model.packFrames() } }
            Button("Add a Page", systemImage: "doc.badge.plus") { model.addPage() }
            if !model.isEmpty { Button("Remove All", systemImage: "trash", role: .destructive) { model.removeAll() } }
        } footer: {
            if model.settings.layout == .package, model.photos.count > 1 { Text("Every size shows the first of your photos. Use Free Placement for different ones.").foregroundStyle(Design.quiet) }
        }
        if let frame = model.frame {
            Section("Chosen Photo") {
                if model.settings.layout == .free, model.photos.count > 1 { choice(frame) }
                length("Width", frame.rect.w) { model.resize(frame, width: $0, height: frame.rect.h) }
                length("Height", frame.rect.h) { model.resize(frame, width: frame.rect.w, height: $0) }
                length("From the Left", frame.rect.x) { model.move(frame, x: $0, y: frame.rect.y) }
                length("From the Top", frame.rect.y) { model.move(frame, x: frame.rect.x, y: $0) }
                Button("Turn", systemImage: "rotate.right") { model.resize(frame, width: frame.rect.h, height: frame.rect.w) }
                if model.pageCount > 1 {
                    Picker("Page", selection: Binding { frame.page } set: { model.put(frame, onPage: $0) }) {
                        ForEach(0..<model.pageCount, id: \.self) { Text(verbatim: "\($0 + 1)").tag($0) }
                    }
                }
                RowMenu(title: "Arrange", symbol: "square.2.layers.3d") {
                    Button("Bring to Front") { model.arrange(frame, "toFront") }
                    Button("Bring Forward") { model.arrange(frame, "forward") }
                    Button("Send Backward") { model.arrange(frame, "backward") }
                    Button("Send to Back") { model.arrange(frame, "toBack") }
                }
                Button("Remove", systemImage: "trash", role: .destructive) { model.remove(frame) }.accessibilityIdentifier("print-frame-remove")
            }
        } else if !model.isEmpty {
            Section { Text("Tap a photo on the page to move, size or change it.").font(.footnote).foregroundStyle(Design.quiet) }
        }
    }

    private func choice(_ frame: PrintPages.Frame) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(model.photos, id: \.self) { photo in
                    Button { model.use(photo, in: frame) } label: { SmallPhoto(photo: photo, isChosen: frame.photo == photo) }.buttonStyle(.plain)
                }
            }
        }
        .frame(height: 64)
    }

    private func length(_ title: LocalizedStringKey, _ inches: Double, _ set: @escaping (Double) -> Void) -> some View {
        LengthField(title: title, inches: inches, set: set)
    }

    private var photo: some View {
        Section("Photo") {
            Toggle(model.settings.layout == .photos ? "Fill the Page" : "Fill the Frame", isOn: $model.settings.fills)
            Toggle("Turn to Fit", isOn: $model.settings.turns)
            Picker("White Border", selection: $model.settings.border) { lengths([0, 0.125, 0.25, 0.5, 1], and: model.settings.border) }
            Picker("Line Around", selection: $model.settings.stroke) {
                Text("Off").tag(0.0)
                ForEach(Set([0.5, 1, 2, 4, model.settings.stroke]).subtracting([0]).sorted(), id: \.self) { Text("\($0.formatted()) pt").tag($0) }
            }
            if !model.settings.layout.hasFrames {
                Toggle("Crop Marks", isOn: $model.settings.cropMarks)
                Toggle("Page Numbers", isOn: $model.settings.pageNumbers)
            }
        }
    }

    private var ink: some View {
        Section {
            Picker("Sharpening", selection: $model.settings.sharpening) {
                Text("Off").tag("off")
                Text("Low").tag("low")
                Text("Standard").tag("standard")
                Text("High").tag("high")
            }
            if model.settings.sharpening != "off" {
                Picker("Paper Surface", selection: $model.settings.media) {
                    Text("Glossy").tag("glossy")
                    Text("Matte").tag("matte")
                }
            }
            NumberSlider(title: "Brightness", value: $model.settings.brightness, range: -100...100)
            NumberSlider(title: "Contrast", value: $model.settings.contrast, range: -100...100)
            if !model.settings.hasCaptions { colors }
        } header: {
            Text("Print Quality")
        } footer: {
            Text("Brightness and contrast change only the print, for a paper that comes out too dark.").foregroundStyle(Design.quiet)
        }
    }

    @ViewBuilder private var colors: some View {
        Picker("Color Space", selection: $model.settings.space) {
            Text("sRGB").tag("srgb")
            Text("Adobe RGB").tag("adobeRgb")
        }
        .disabled(model.settings.profile != nil)
        Menu {
            Picker("Printer and Paper", selection: $model.settings.profile) {
                Text("From the Printer").tag(String?.none)
                ForEach(model.profiles, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
            }
            Divider()
            Button("Choose Printer Profile…", systemImage: "folder") { choosing = true }
            if model.settings.profile != nil {
                Button("Remove This Profile", systemImage: "trash", role: .destructive) { model.removeProfile() }
            }
        } label: {
            LabeledContent("Printer and Paper") {
                HStack(spacing: 6) {
                    (model.settings.profile.map { Text(verbatim: $0) } ?? Text("From the Printer")).lineLimit(1)
                    // (as the pickers above)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .foregroundStyle(Design.quiet)
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("print-profile")
        if model.settings.profile != nil {
            Picker("Colors It Cannot Print", selection: Binding { model.settings.clips == true } set: { model.settings.clips = $0 ? true : nil }) {
                Text("Shift All Colors").tag(false)
                Text("Clip Only Those").tag(true)
            }
        }
    }

    private func title(_ paper: PrintPages.Paper) -> String {
        let name = switch paper.name {
        case "l", "2l", "kg", "a3", "a4", "a5": paper.name.uppercased()
        default: paper.name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "x", with: " × ").localizedCapitalized
        }
        return "\(name) (\(PrintLength.text(paper.width, paper.height)))"
    }

    /// The usual lengths, and the one that is set (a template may bring any).
    private func lengths(_ inches: [Double], and set: Double) -> some View {
        ForEach(Set(inches + [set]).sorted(), id: \.self) { Text($0 == 0 ? String(localized: "None") : PrintLength.text($0)).tag($0) }
    }

    // MARK: Printing

    private func show(_ file: URL) {
        let printer = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.jobName = "LightCraft"
        info.outputType = .photo
        info.orientation = model.settings.landscape ? .landscape : .portrait
        printer.printInfo = info
        printer.printingItem = file
        // (the printer's paper nearest to the page, not its standard one)
        paperChoice.page = CGPDFDocument(file as CFURL)?.page(at: 1)?.getBoxRect(.mediaBox).size ?? .zero
        printer.delegate = paperChoice
        guard let view = Self.frontView else { return }
        printer.present(from: CGRect(x: view.bounds.midX, y: view.bounds.minY + 44, width: 1, height: 1), in: view, animated: true) { _, _, error in
            if let error { library.failure = error.localizedDescription }
        }
    }

    private static var frontView: UIView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var controller = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = controller?.presentedViewController { controller = next }
        return controller?.view
    }
}

/// A length the person types in their own unit; sent when they are done.
private struct LengthField: View {
    let title: LocalizedStringKey
    let inches: Double
    let set: (Double) -> Void
    @State private var typed: Double?
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField(title, value: $typed, format: .number.precision(.fractionLength(0...2)).grouping(.never))
                    .multilineTextAlignment(.trailing).keyboardType(.decimalPad).focused($focused).onSubmit(take).frame(maxWidth: 80)
                Text(PrintLength.unit).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
        }
        .onChange(of: inches, initial: true) { typed = PrintLength.shown(inches) }
        .onChange(of: focused) { if !focused { take() } }
    }

    private func take() {
        // (what was shown was rounded: only a change is one)
        if let typed, typed >= 0, abs(typed - PrintLength.shown(inches)) > 0.004 { set(PrintLength.inches(typed)) }
        typed = PrintLength.shown(inches)
    }
}

private struct SmallPhoto: View {
    let photo: UInt64
    let isChosen: Bool
    @Environment(LibraryModel.self) private var library
    @State private var image: CGImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .frame(width: 60, height: 60)
            .clipShape(.rect(cornerRadius: 6))
            .overlay { if isChosen { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 3) } }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel(library.photos.first { $0.id == photo }?.name ?? "")
            .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
            .task { image = try? await library.engine?.thumbnail(photo, longEdge: 160) }
    }
}

private final class PaperChoice: NSObject, UIPrintInteractionControllerDelegate {
    /// In points.
    var page = CGSize.zero

    func printInteractionController(_ controller: UIPrintInteractionController, choosePaper papers: [UIPrintPaper]) -> UIPrintPaper {
        .bestPaper(forPageSize: page, withPapersFrom: papers)
    }

    nonisolated deinit {}
}
