import Foundation

/// Photos shared into LightCraft from another app. The share window (App/Share) may use little memory and cannot open the
/// library, so it only puts the files here, one after the other, and the app offers them for import when it is in front.
nonisolated struct ShareInbox: Sendable {
    let root: URL

    init(root: URL) { self.root = root }

    /// In the storage both share. `nil` when this copy was signed without the right to it.
    static let shared: ShareInbox? = {
        let bundle = Bundle.main
        // (the share window lies in the app: LightCraftPad.app/PlugIns/LightCraftShare.appex)
        let places = [bundle.bundleURL, bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()]
        let profile = places.lazy.compactMap { try? Data(contentsOf: $0.appending(path: "embedded.mobileprovision")) }.first
        for group in groups(info: bundle.infoDictionary ?? [:], bundleID: bundle.bundleIdentifier ?? "", profile: profile) {
            // (iPadOS gives nothing for a group this copy has no right to)
            if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return ShareInbox(root: container.appending(path: "Inbox", directoryHint: .isDirectory))
            }
        }
        return nil
    }()

    /// What the common storage may be called, the likeliest first. Whoever signs this copy with an account of their own has to give
    /// the group a new name: SideStore and AltStore write it into the Info.plist, iloader only adds the team, as to the bundle's name.
    static func groups(info: [String: Any], bundleID: String, profile: Data?) -> [String] {
        let own = info["AppGroup"] as? String ?? "", app = own.replacing("group.", with: "", maxReplacements: 1)
        var all = info["ALTAppGroups"] as? [String] ?? []
        // (a property list inside a signed envelope)
        if let profile, let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
           let list = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
           let rights = list["Entitlements"] as? [String: Any], let groups = rights["com.apple.security.application-groups"] as? [String] {
            all += groups.filter { $0.contains(app) }.sorted()
        }
        if bundleID.hasPrefix(app + ".") {
            all += bundleID.dropFirst(app.count + 1).split(separator: ".").filter { $0 != "Share" }.map { "\(own).\($0)" }
        }
        var seen: Set<String> = []
        return (all + [own]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static let unfinished = "partial"

    /// A folder for one share. The app does not see it before ``finish(_:)``.
    func begin() throws -> URL {
        let folder = root.appending(path: "\(UUID().uuidString).\(Self.unfinished)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func finish(_ folder: URL) throws { try FileManager.default.moveItem(at: folder, to: folder.deletingPathExtension()) }

    /// What waits to be imported, the oldest first.
    func ready() -> [URL] { folders().filter { $0.pathExtension != Self.unfinished } }

    /// Put everything that waits into `folder`. It moves, so 100 raw photos take no time and no space.
    func empty(into folder: URL) throws {
        for share in ready() { try FileManager.default.moveItem(at: share, to: folder.appending(path: share.lastPathComponent)) }
    }

    /// What a share window left that was ended in the middle. The photos are still where they were shared from.
    func removeAbandoned(before date: Date = .now.addingTimeInterval(-86400)) {
        for folder in folders() where folder.pathExtension == Self.unfinished && created(folder) < date { try? FileManager.default.removeItem(at: folder) }
    }

    private func folders() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return all.sorted { created($0) < created($1) }
    }
    private func created(_ folder: URL) -> Date { (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast }

    /// One value now, and one whenever something is put in or taken out: the share window may be open beside the app.
    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            continuation.yield()
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let folder = open(root.path(percentEncoded: false), O_EVTONLY)
            guard folder >= 0 else { return continuation.finish() }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write)
            source.setEventHandler { @Sendable in continuation.yield() }
            source.setCancelHandler { @Sendable in Darwin.close(folder) }
            continuation.onTermination = { _ in source.cancel() }
            source.resume()
        }
    }
}
