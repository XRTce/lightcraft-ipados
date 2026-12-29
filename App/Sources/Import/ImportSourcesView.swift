import SwiftUI
import UIKit

enum ImportSource {
    case camera(any Camera)
    case recent(SavedFolder)
    case files, photos
}

/// Where photos can come from, with what is plugged in on top. The first time it opens, the system asks whether the app
/// may use connected devices.
struct ImportSourcesView: View {
    let choose: (ImportSource) -> Void
    @Environment(ImportModel.self) private var importer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                connected
            } header: {
                Text("Cards and Cameras")
            } footer: {
                if importer.cameras.access == .allowed {
                    Text("A card or drive that does not appear here can be opened with “Choose a Folder or Files”. A camera may have to be turned on and set to photo transfer (PTP).").foregroundStyle(Design.quiet)
                }
            }
            Section("Other Sources") {
                row(Text("Choose a Folder or Files…"), "folder", .files)
                row(Text("Photos Library…"), "photo.on.rectangle.angled", .photos)
            }
            if !importer.sources.isEmpty {
                Section("Recent Folders") {
                    ForEach(importer.sources) { row(Text(verbatim: $0.name), "externaldrive", .recent($0)) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, Design.margin, for: .scrollContent)
        .frame(minWidth: 340, idealWidth: 380, minHeight: 420, idealHeight: 520)
        .task { await importer.cameras.ask() }
    }

    @ViewBuilder private var connected: some View {
        switch importer.cameras.access {
        case .unknown:
            Label("Looking…", systemImage: "cable.connector").foregroundStyle(.secondary)
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Label("LightCraft may not use connected cards and cameras.", systemImage: "cable.connector.slash")
                Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.frame(minHeight: Design.row)
            }
        case .allowed:
            if importer.cameras.all.isEmpty {
                Label("Nothing connected", systemImage: "cable.connector").foregroundStyle(.secondary)
            } else {
                ForEach(importer.cameras.all, id: \.objectID) { camera in
                    row(Text(verbatim: camera.name), camera.symbol, .camera(camera)).accessibilityIdentifier("camera-source")
                }
            }
        }
    }

    private func row(_ title: Text, _ symbol: String, _ source: ImportSource) -> some View {
        Button {
            choose(source)
            dismiss()
        } label: {
            Label { title } icon: { Image(systemName: symbol) }.frame(maxWidth: .infinity, minHeight: Design.row, alignment: .leading).contentShape(.rect)
        }
        .foregroundStyle(.primary)
    }
}

private extension Camera {
    var objectID: ObjectIdentifier { ObjectIdentifier(self) }
}
