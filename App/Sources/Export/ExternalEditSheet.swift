import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// Sends a copy of a photo to another app, and takes the edited file back onto the photo's stack.
struct ExternalEditSheet: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("externalFormat") private var format = "tiff"
    @AppStorage("externalSpace") private var space = "displayP3"
    @AppStorage("externalDepth") private var depth = 16
    @State private var isBusy = false
    @State private var shared: ExportModel.Shared?
    @State private var choosing = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Format", selection: $format) {
                        Text("TIFF").tag("tiff")
                        Text("PSD").tag("psd")
                    }
                    Picker("Bit Depth", selection: $depth) {
                        Text("16-bit").tag(16)
                        Text("8-bit").tag(8)
                    }
                    Picker("Color Space", selection: $space) {
                        Text("sRGB").tag("srgb")
                        Text("Display P3").tag("displayP3")
                        Text("Adobe RGB").tag("adobeRgb")
                        Text("ProPhoto RGB").tag("proPhoto")
                    }
                    Button("Send a Copy…", systemImage: "square.and.arrow.up", action: send).accessibilityIdentifier("external-send")
                } header: {
                    Text("1. Send It")
                } footer: {
                    Text("The other app gets a full-size copy with your edits. The photo in your library stays as it is.").foregroundStyle(Design.quiet)
                }
                Section {
                    Button("Choose the Edited File…", systemImage: "square.and.arrow.down") { choosing = true }.accessibilityIdentifier("external-return")
                } header: {
                    Text("2. Bring It Back")
                } footer: {
                    Text("Save the result to Files in the other app, then choose it here, now or any time later. It becomes a new photo on top of this one, in a stack.").foregroundStyle(Design.quiet)
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(isBusy)
            .overlay { if isBusy { ProgressView().controlSize(.large) } }
            .navigationTitle("Edit in Another App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .sheet(item: $shared) { shared in ShareSheet(files: shared.files).onDisappear { Staging.remove(shared.folder) } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image, .rawImage]) { picked in
            work { try await library.takeBack(try picked.get(), onto: photo) } then: { dismiss() }
        }
    }

    private func send() {
        work {
            guard let engine = library.engine else { return }
            let folder = try Staging.make()
            let options: JSON = ["format": JSON(format), "bitDepth": JSON(depth), "colorSpace": JSON(space), "naming": "{name}-Edit"]
            let done = try await engine.export([photo], options: options, to: folder)
            if let failure = done.failed.first { throw Problem(failure.reason) }
            shared = .init(files: done.files.map { URL(filePath: $0) }, folder: folder)
        }
    }

    private func work(_ job: @escaping () async throws -> Void, then: @escaping () -> Void = {}) {
        isBusy = true
        problem = nil
        Task {
            do {
                try await job()
                then()
            } catch { problem = text(of: error) }
            isBusy = false
        }
    }
}

extension LibraryModel {
    /// Copy an edited file into the library and stack it on `photo`.
    func takeBack(_ file: URL, onto photo: UInt64) async throws {
        guard let engine else { return }
        let opened = file.startAccessingSecurityScopedResource()
        defer { if opened { file.stopAccessingSecurityScopedResource() } }
        try await ProviderFiles.fetch(file)
        let summary = try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"])
        if let failure = summary.failed.first { throw Problem(failure.reason) }
        if let stopped = summary.stopped { throw Problem(stopped) }
        guard let new = (summary.imported + summary.restored).first else { throw Problem(String(localized: "Your library has this file already.")) }
        // (the command works on a selection only)
        try await engine.run(.select([new, photo], active: new))
        try await engine.run(.stack([new, photo], top: new))
    }
}
