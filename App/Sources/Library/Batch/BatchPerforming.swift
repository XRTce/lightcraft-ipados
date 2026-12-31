import Foundation

extension LibraryModel {
    /// Run commands one after another. What an engine answer says was left out is told to the person.
    func perform(_ calls: [Call]) {
        Task {
            for call in calls {
                guard let after = await beforeDeleting(call) else { return }
                guard let answer = await ask(call, as: JSON.self) else { return }
                if call.id == "photo.delete", let count = answer["changed"].double { notice = Self.deleted(Int(count)) }
                if let text = leftOut(by: call, answer) { failure = text }
                await after()
            }
        }
    }

    /// Asks where photos are to be deleted, if they can be in more than one place. `nil`: not here. Else what is to be done after it.
    func beforeDeleting(_ call: Call) async -> (() async -> Void)? {
        guard call.id == "photo.delete", let asksWhere else { return {} }
        return await asksWhere(call.parameters["ids"]?.array.compactMap(\.double).map { UInt64($0) } ?? [])
    }

    static func deleted(_ count: Int) -> String {
        // (apart from the rest: what is counted is read as markdown)
        let photos = counted("^[\(count) photo](inflect: true)")
        return String(localized: "Deleted: \(photos)")
    }

    /// `ids` `nil`: the engine's selection.
    func target(_ ids: [UInt64]?, active: UInt64, isMissing: Bool = false, _ sync: SyncModel? = nil) -> PhotoTarget {
        var target = PhotoTarget(ids: ids, count: ids?.count ?? state.selection.ids.count, active: active)
        if let photo = photos.first(where: { $0.id == active }) {
            target.rating = Int(photo.rating)
            target.flag = photo.flag == .pick ? "pick" : photo.flag == .reject ? "reject" : "none"
            target.label = photo.label
            target.isStacked = photo.stack != nil
            target.isInBurst = photo.burst != nil
            target.isRaw = photo.raw
        }
        target.isMissing = isMissing
        target.targetName = targetAlbum.flatMap { albums.find($0)?.name }
        target.canPaste = state.clipboard
        target.canSend = sync?.canSend(ids ?? state.selection.ids) == true
        target.canFree = sync?.canFree(ids ?? state.selection.ids) == true
        target.canDownload = sync?.canDownload(ids ?? state.selection.ids) == true
        target.isDeleted = PhotoSource(state) == .recentlyDeleted
        target.album = ordinaryAlbum
        target.albums = albums.flattened.filter(\.isOrdinary).map { ($0.id, $0.name) }
        return target
    }

    /// The album on screen, unless it is a smart one or a folder.
    var ordinaryAlbum: UInt64? {
        guard case .album(let id) = PhotoSource(state), albums.find(id)?.isOrdinary == true else { return nil }
        return id
    }
}

nonisolated func leftOut(by call: Call, _ answer: JSON) -> String? {
    func count(_ key: String) -> Int { answer[key].double.map { Int($0) } ?? answer[key].array.count }
    switch call.id {
    case "develop.matchExposure" where count("skipped") > 0:
        return counted("Not changed: ^[\(count("skipped")) photo](inflect: true) without exposure data.")
    case "develop.paste", "develop.sync", "develop.pastePrevious":
        var parts: [String] = []
        if count("notMeasured") > 0 { parts.append(counted("Not measured: ^[\(count("notMeasured")) film negative](inflect: true).")) }
        if count("keptOwnProfile") > 0 {
            parts.append(counted("Own profile kept: ^[\(count("keptOwnProfile")) photo](inflect: true). The copied profile is made for another camera."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    case "album.addPhotos" where count("skipped") > 0:
        return counted("Not added, because not in the library yet: ^[\(count("skipped")) photo](inflect: true).")
    case "folder.synchronize" where count("failed") > 0:
        return counted("Not read: ^[\(count("failed")) file](inflect: true).")
    case "folder.synchronize" where ["imported", "relinked", "removed", "read"].allSatisfy { count($0) == 0 }:
        return String(localized: "Nothing has changed in this folder.")
    case "photo.reload" where count("failed") > 0:
        return counted("Not read: ^[\(count("failed")) file](inflect: true).")
    default: return nil
    }
}
