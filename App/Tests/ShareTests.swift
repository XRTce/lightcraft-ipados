import Foundation
import Testing
@testable import LightCraftPad

/// Photos shared from other apps: into the inbox, and from there to the import.
struct ShareTests {
    private let home = URL.temporaryDirectory.appending(path: "Share \(UUID().uuidString)", directoryHint: .isDirectory)
    private var inbox: ShareInbox { ShareInbox(root: home.appending(path: "Inbox", directoryHint: .isDirectory)) }

    /// `count` raw files as large as a camera's, which take no space on the disk.
    private func raws(_ count: Int, bytes: UInt64) throws -> [NSItemProvider] {
        let from = home.appending(path: "DCIM", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: from, withIntermediateDirectories: true)
        return try (0..<count).map {
            let file = from.appending(path: "P\($0).RW2")
            #expect(FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil))
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: bytes)
            try handle.close()
            return try #require(NSItemProvider(contentsOf: file))
        }
    }

    private static func memory() -> UInt64 {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return info.phys_footprint
    }

    @Test func aHundredRawsArriveUnderTheirOwnNames() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let delivery = ShareDelivery(try raws(100, bytes: 1 << 20), inbox: inbox)
        await delivery.start()
        #expect(delivery.state == .waiting(100) && delivery.problems.isEmpty)
        let place = home.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try inbox.empty(into: place)
        let files = try #require(FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }
        #expect(Set(files.map(\.lastPathComponent)) == Set((0..<100).map { "P\($0).RW2" }))
        #expect(try files.allSatisfy { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize == 1 << 20 })
        #expect(inbox.ready().isEmpty)
    }

    /// iPadOS ends a share window at about 120 MB. (1 GB, so that a file read whole stands out from the tests that run beside this one.)
    @Test func aLargeFileIsNotReadIntoMemory() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let size: UInt64 = 1 << 30, before = Self.memory(), delivery = ShareDelivery(try raws(1, bytes: size), inbox: inbox)
        var most = before
        let watch = Task {
            while !Task.isCancelled {
                most = max(most, Self.memory())
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await delivery.start()
        watch.cancel()
        #expect(delivery.state == .waiting(1))
        #expect(most - before < size / 2, "\((most - before) >> 20) MB more")
    }

    @Test func aStoppedOrEmptyShareLeavesNothingToImport() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let stopped = ShareDelivery(try raws(20, bytes: 1 << 20), inbox: inbox)
        let work = Task { await stopped.start() }
        while stopped.state == .copying(0) { await Task.yield() }
        stopped.cancel()
        await work.value
        #expect(inbox.ready().isEmpty)

        let words = ShareDelivery([NSItemProvider(object: "only words" as NSString)], inbox: inbox)
        await words.start()
        guard case .failed = words.state else { Issue.record("\(words.state)"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.root.path(percentEncoded: false)).isEmpty)
    }

    /// A window iPadOS ended leaves a part: it is never offered, and goes after a day.
    @Test func anUnfinishedShareIsNotOffered() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let part = try inbox.begin()
        #expect(inbox.ready().isEmpty)
        inbox.removeAbandoned()
        #expect(FileManager.default.fileExists(atPath: part.path(percentEncoded: false)))
        inbox.removeAbandoned(before: .now.addingTimeInterval(60))
        #expect(!FileManager.default.fileExists(atPath: part.path(percentEncoded: false)))
    }

    /// Each of the signing tools gives the common storage another name, and the app and the share window must find the same.
    @Test func theStorageIsFoundHoweverThisCopyWasSigned() throws {
        let own = "group.io.github.xrtce.LightCraftPad", app = "io.github.xrtce.LightCraftPad", team = "ABCDE12345"
        func first(_ info: [String: Any], _ id: String, _ profile: Data? = nil) -> String? {
            ShareInbox.groups(info: info.merging(["AppGroup": own]) { $1 }, bundleID: id, profile: profile).first
        }
        #expect(first([:], app) == own)
        #expect(first([:], "\(app).Share") == own)
        #expect(first(["ALTAppGroups": ["\(own).side"]], "\(app).\(team)") == "\(own).side", "SideStore and AltStore")
        for id in ["\(app).\(team)", "\(app).\(team).Share", "\(app).Share.\(team)"] { #expect(first([:], id) == "\(own).\(team)", "iloader") }
        let rights = ["Entitlements": ["com.apple.security.application-groups": ["group.other", "\(own).new"]]]
        let list = try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0)
        #expect(first([:], "com.example.renamed", Data([0x30, 0x82, 0xFF]) + list + Data([0xA0, 0x00])) == "\(own).new", "what the profile allows")
    }

    @Test func whatWasSharedIsOfferedForImport() async throws {
        let (library, folder) = try await TestMedia.library()
        defer { for place in [home, folder] { try? FileManager.default.removeItem(at: place) } }
        #expect(ShareInbox.shared != nil, "the app and the share window have storage in common")
        let share = try inbox.begin(), importer = ImportModel(library: library)
        let photo = try TestMedia.photo(1, in: share)
        try inbox.finish(share)
        importer.takeShared(from: inbox)
        for _ in 0..<200 where importer.shots.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(importer.shots.map(\.name) == [photo.lastPathComponent] && importer.chosen.count == 1 && importer.isStaged)
        importer.close()
        #expect(inbox.ready().isEmpty)
    }
}
