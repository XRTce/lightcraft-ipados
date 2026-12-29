import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// What the photo is proofed against, over the photo while the proof is on.
struct ProofBar: View {
    let editor: EditorModel
    @AppStorage("proof.space") private var space = "srgb"
    @AppStorage("proof.warnsOutput") private var warnsOutput = true
    @AppStorage("proof.warnsScreen") private var warnsScreen = false
    @AppStorage("proof.usesPrinter") private var usesPrinter = false
    @AppStorage("proof.relative") private var isRelative = false
    @AppStorage("proof.paper") private var showsPaper = true
    /// As the profile calls itself; empty: none was chosen.
    @AppStorage("proof.printer") private var printer = ""
    @State private var isChoosing = false
    private var library: LibraryModel { editor.library }

    private static let spaces = [("srgb", "sRGB"), ("displayP3", "Display P3"), ("adobeRgb", "Adobe RGB"), ("proPhoto", "ProPhoto RGB"), ("rec2020", "Rec. 2020")]
    /// The app's own copy: the person's file can be gone the next time.
    private static let file = URL.applicationSupportDirectory.appending(path: "Proof Profile.icc")

    private struct Choice: Equatable { let space, printer: String; let flags: [Bool] }
    private var choice: Choice { Choice(space: space, printer: printer, flags: [warnsOutput, warnsScreen, usesPrinter, isRelative, showsPaper]) }
    private var isPrinter: Bool { usesPrinter && !printer.isEmpty }
    private var name: String { isPrinter ? printer : Self.spaces.first { $0.0 == space }?.1 ?? space }

    var body: some View {
        HStack(spacing: 4) {
            Menu { choices } label: {
                HStack(spacing: 6) {
                    Text("Proof: \(name)").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .frame(minHeight: Design.row)
                .contentShape(.rect)
            }
            .menuOrder(.fixed)
            .accessibilityIdentifier("proof-options")
            Button("Close", systemImage: "xmark") { editor.isProofing = false }
                .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
                .accessibilityIdentifier("proof-close")
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .padding(.leading, 16)
        .background(.regularMaterial, in: .capsule)
        .padding(8)
        .task(id: choice) { await proof() }
        .onDisappear { editor.proof = nil }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [UTType("com.apple.colorsync-profile") ?? .data, .data]) { result in
            Task { await library.report { try await use(result.get()) } }
        }
    }

    @ViewBuilder private var choices: some View {
        Picker("Color Space", selection: Binding { isPrinter ? "" : space } set: { space = $0; usesPrinter = false }) {
            ForEach(Self.spaces, id: \.0) { Text(verbatim: $0.1).tag($0.0) }
        }
        Section("Printer and Paper") {
            if !printer.isEmpty { Toggle(printer, isOn: $usesPrinter) }
            Button("Choose Printer Profile…", systemImage: "folder") { isChoosing = true }
            if isPrinter {
                Picker("Colors It Cannot Print", selection: $isRelative) {
                    Text("Shift All Colors").tag(false)
                    Text("Clip Only Those").tag(true)
                }
                .pickerStyle(.menu)
                Toggle("Show Paper and Ink", isOn: $showsPaper)
            }
        }
        Section {
            Toggle("Mark Colors Out of Range in Red", isOn: $warnsOutput)
            Toggle("Mark Colors This Screen Can't Show in Blue", isOn: $warnsScreen)
        }
        Section { Button("Make a Copy for This Output", systemImage: "plus.square.on.square", action: copy) }
    }

    private func proof() async {
        var profile: UInt64 = 0
        if isPrinter {
            do {
                profile = try await library.engine?.loadProofProfile(Self.file, relative: isRelative, paper: showsPaper).id ?? 0
            } catch {
                // (say what is shown instead, not a proof that is none)
                (usesPrinter, printer) = (false, "")
                library.failure = String(localized: "The printer profile can't be read any more. Choose it again.")
                return
            }
        }
        guard !Task.isCancelled, editor.isProofing else { return }
        editor.proof = SoftProof(space: space, profile: profile, warnsOutput: warnsOutput, warnsScreen: warnsScreen)
    }

    private func use(_ url: URL) async throws {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        // (read it first, so a file that is no profile replaces nothing)
        guard let profile = try await library.engine?.loadProofProfile(url, relative: isRelative, paper: showsPaper) else { return }
        try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try Data(contentsOf: url).write(to: Self.file, options: .atomic)
        (printer, usesPrinter) = ("", false)
        (printer, usesPrinter) = (profile.name, true)
    }

    private nonisolated struct Copies: Decodable, Sendable { let ids: [UInt64] }

    /// A virtual copy to edit for this output; the photo itself stays as it is.
    private func copy() {
        guard let photo = editor.photo else { return }
        Task {
            let made = await library.ask(.proofCopy(photo, name: String(localized: "Proof: \(name)")), as: Copies.self)
            if let copy = made?.ids.first { editor.show(copy) }
        }
    }
}

/// The frame the camera focused on.
struct FocusOverlay: View {
    let editor: EditorModel
    @State private var area: Part?
    @State private var isRead = false

    private struct Key: Equatable { let photo: UInt64?; let version: Int; let geometry: Edits.Crop?; let orientation: String? }
    private var key: Key {
        let library = editor.library
        return Key(photo: editor.photo, version: editor.photo.map(library.version(of:)) ?? 0, geometry: library.edits?.crop, orientation: library.edits?.orientation)
    }

    var body: some View {
        let frame = editor.frame
        ZStack(alignment: .bottom) {
            Color.clear
            if let area {
                Canvas { context, _ in
                    let width = max(area.width * frame.width, 16), height = max(area.height * frame.height, 16)
                    let middle = CGPoint(x: frame.minX + (area.x + area.width / 2) * frame.width, y: frame.minY + (area.y + area.height / 2) * frame.height)
                    let box = CGRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
                    let path = Path(roundedRect: box, cornerRadius: 2)
                    context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: 4)
                    context.stroke(path, with: .color(.green), lineWidth: 2)
                }
            } else if isRead {
                Text("No focus point in this photo's file").badge()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) {
            guard let photo = editor.photo else { return }
            area = try? await editor.library.engine?.focusArea(photo)
            isRead = true
        }
    }
}
