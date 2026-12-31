import Foundation
import LightCraftBridge

/// The iPad's own library, for the sync.
nonisolated struct EngineLibrary: SyncLibrary {
    let engine: Engine
    let engineVersion = LightCraftBridge.engineVersion()

    func photos() async throws -> [SyncEntry] { try await engine.syncPhotos().map { SyncEntry(id: $0.id, copyOf: $0.copyOf, copyName: $0.copyName) } }

    func stamps(_ photos: [UInt64]) async throws -> [UInt64: [SyncPart: UInt64]] {
        Dictionary(try await engine.syncStamps(photos).map { ($0.id, [.develop: $0.develop, .info: $0.info]) }) { $1 }
    }

    func payload(_ photo: UInt64, _ part: SyncPart) async throws -> String? {
        switch part {
        case .develop: try await engine.syncDevelop(photo)
        case .info: try await engine.syncInfo(photo)
        }
    }

    func defaults(for photo: UInt64) async throws -> String? { defaultSettings() }

    func edited(_ photo: UInt64) async throws -> Date? {
        guard let text = try await engine.syncEdited(photo) else { return nil }
        return Self.date(text)
    }

    /// The engine writes local times without a zone.
    static func date(_ text: String) -> Date? {
        if let exact = try? Date(text, strategy: .iso8601) { return exact }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return format.date(from: String(text.prefix(19)))
    }

    func take(_ payload: String, _ part: SyncPart, for photo: UInt64, label: String) async throws -> Bool {
        switch part {
        case .develop: return try await engine.takeDevelop(payload, for: photo, label: label)
        case .info:
            try await engine.takeInfo(payload, for: photo, label: label)
            return true
        }
    }

    func makeCopy(of photo: UInt64, name: String) async throws -> UInt64 { try await engine.takeCopy(of: photo, name: name) }
    func shelf() async throws -> JSON { try JSONDecoder().decode(JSON.self, from: Data(try await engine.shelf().utf8)) }

    func take(_ changes: [JSON], label: String) async throws -> (made: [JSON], shelf: JSON) {
        let answer = try JSONDecoder().decode(JSON.self, from: Data(try await engine.takeShelf(String(decoding: JSONEncoder().encode(changes), as: UTF8.self), label: label).utf8))
        return (answer["made"].array, answer["shelf"])
    }

    func deleteCopy(_ photo: UInt64) async throws { try await engine.run(.delete([photo])) }
}
