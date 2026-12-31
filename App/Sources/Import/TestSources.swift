import Foundation
import ImageIO

extension ConnectedCameras {
    static var systemFinder: any CameraFinder {
        #if DEBUG
        if let folder = UserDefaults.standard.string(forKey: "testCamera") { return FolderCameraFinder(URL(filePath: folder, directoryHint: .isDirectory)) }
        #endif
        return USBCameraFinder()
    }
}

#if DEBUG
import SwiftUI

/// A folder that behaves like a camera on a slow cable (`-testCamera <path>`): the simulator has no USB port.
private final class FolderCameraFinder: CameraFinder {
    private let camera: FolderCamera
    init(_ folder: URL) { camera = FolderCamera(folder) }
    var access: CameraAccess { .allowed }
    func ask() async {}
    func start(_ found: @escaping (any Camera) -> Void, _ lost: @escaping (any Camera) -> Void) { found(camera) }

    nonisolated deinit {}
}

private final class FolderCamera: Camera {
    private let folder: URL
    let isCard = false
    init(_ folder: URL) { self.folder = folder }
    var name: String { folder.lastPathComponent }

    func open(_ added: @escaping ([CameraFile]) -> Void) async throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        for (id, file) in files.sorted(by: { $0.path() < $1.path() }).enumerated() {
            try await Task.sleep(for: .milliseconds(40))
            let facts = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            added([CameraFile(id: id, name: file.lastPathComponent, folder: "", bytes: UInt64(facts.fileSize ?? 0), taken: facts.contentModificationDate)])
        }
    }

    func thumbnail(_ file: CameraFile) async -> CGImage? {
        try? await Task.sleep(for: .milliseconds(200))
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
        return CGImageSourceCreateWithURL(folder.appending(path: file.name) as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
    }

    func url(of file: CameraFile) async -> URL? { nil }

    func download(_ file: CameraFile, to: URL) async throws {
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.copyItem(at: folder.appending(path: file.name), to: to)
    }

    func close() {}

    nonisolated deinit {}
}

/// What UI tests cannot reach through the system: a folder as if it had been picked (`-importFrom <path>`), and a file to
/// drag as if from another app (`-dragFile <path>`).
struct TestSources: ViewModifier {
    @Environment(ImportModel.self) private var importer
    @Environment(LibraryModel.self) private var library

    private static var opened = false
    private var folder: String? { UserDefaults.standard.string(forKey: "importFrom") }
    private var file: String? { UserDefaults.standard.string(forKey: "dragFile") }

    func body(content: Content) -> some View {
        content
            .task(id: library.engine == nil) {
                guard library.engine != nil, let folder, !Self.opened else { return }
                Self.opened = true
                await importer.open([URL(filePath: folder, directoryHint: .isDirectory)])
            }
            .toolbar {
                if let folder {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Test Card", systemImage: "sdcard") { Task { await importer.open([URL(filePath: folder, directoryHint: .isDirectory)]) } }
                            .accessibilityIdentifier("test-card")
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let file {
                    Image(systemName: "photo.fill").font(.largeTitle).padding().background(.regularMaterial).padding(.bottom, 200)
                        .onDrag { NSItemProvider(contentsOf: URL(filePath: file)) ?? NSItemProvider() }
                        .accessibilityElement().accessibilityLabel("Test File").accessibilityIdentifier("test-file")
                }
            }
    }
}
#endif
