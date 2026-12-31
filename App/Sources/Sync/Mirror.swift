import Foundation

/// What Immich does after this library: albums, and photos that were deleted here. Never the other way.
extension SyncModel {
    /// Into Immich's trash what was deleted here, and out of it what the person brought back.
    func mirrorDeleted(_ immich: Immich, _ edits: EditSync) async throws {
        guard let store else { return }
        // (a virtual copy that is still here has the file of its original)
        let copied = Set(present.values.compactMap(\.copyOf)), out = store.all("toTrash", as: UInt64.self).filter { !copied.contains($0.value) }, back = store.all("toRestore", as: UInt64.self)
        if out.isEmpty && back.isEmpty || isMissing(Immich.rightToReplace) { return }
        if settings.deletes == true {
            for some in Array(out.keys).split(every: 200) {
                try await each(some) { try await immich.trash($0) }
                try store.together {
                    for asset in some {
                        guard let id = out[asset] else { continue }
                        try store.set("trashed", asset, true)
                        if var was: SyncedPhoto = store.get("was", "\(id)"), was.asset == asset {
                            was.state = .trashed
                            try store.set("was", "\(id)", was)
                        }
                        try store.remove("toTrash", asset)
                    }
                }
            }
        } else { try store.removeAll("toTrash") }
        for (asset, id) in back {
            do {
                try await immich.restore([asset])
                change(id) { ($0.state, $0.asset) = (.there, asset) }
                try await edits.link(id, to: asset)
                edited(id)
            } catch ImmichError.notFound {
                // (its trash was emptied: a photo whose original is here is sent once more)
                if photos[id]?.isFreed == true { change(id) { ($0.state, $0.asset) = (.gone, nil) } } else { try await forget(id) }
            }
            try store.remove("trashed", asset)
            try store.remove("toRestore", asset)
        }
    }

    /// Immich refuses all of them when it does not know one.
    private func each(_ assets: [String], _ work: ([String]) async throws -> Void) async throws {
        do { try await work(assets) } catch ImmichError.notFound {
            if assets.count == 1 { return }
            for asset in assets { do { try await work([asset]) } catch ImmichError.notFound {} }
        }
    }

    /// Albums go by their name. Only photos this device knows to be in one are taken out there: what other people and apps put in stays.
    func matchAlbums(_ immich: Immich) async throws {
        guard let store else { return }
        var member: [UInt64: Set<String>] = [:]
        // (a copy has the file of its original, and in Immich both are one photo)
        for photo in present.values where !photo.albums.isEmpty { member[photo.copyOf ?? photo.id, default: []].formUnion(photo.albums) }
        let known = store.all("album", as: String.self), names = Set(ownAlbums.values)
        let renamed = ownAlbums.compactMap { id, name in known["\(id)"].flatMap { $0 == name || names.contains($0) ? nil : (old: $0, new: name) } }
        let synced = photos.filter { $0.value.asset != nil && [.there, .trashed].contains($0.value.state) }
        let isDone = renamed.isEmpty && synced.allSatisfy { ($0.value.albums ?? []) == member[$0.key, default: []] }
        if !isDone {
            var there = Dictionary(try await immich.albums().map { ($0.name, $0.id) }) { first, _ in first }
            for (old, new) in renamed {
                if settings.albums.contains(old) { settings.albums = settings.albums.subtracting([old]).union([new]) }
                guard let album = there[old], there[new] == nil, !isMissing("album.update") else { continue }
                try await immich.rename(album, to: new)
                (there[old], there[new]) = (nil, album)
                try store.together { for (id, photo) in photos where photo.albums?.contains(old) == true { change(id) { $0.albums = ($0.albums ?? []).subtracting([old]).union([new]) } } }
            }
            var add: [String: [(id: UInt64, asset: String)]] = [:], take = add
            for (id, _) in synced {
                guard let photo = photos[id], let asset = photo.asset else { continue }
                // (an album somebody deleted there is made again)
                let was = (photo.albums ?? []).filter { there[$0] != nil }, own = member[id, default: []]
                if photo.state == .there { for name in own.subtracting(was) { add[name, default: []].append((id, asset)) } }
                for name in (photo.albums ?? []).subtracting(own) { take[name, default: []].append((id, asset)) }
            }
            for (name, members) in add {
                let album: String
                if let known = there[name] { album = known } else {
                    album = try await immich.makeAlbum(name).id
                    try store.set("madeAlbum", album, true)
                }
                for some in members.split(every: 500) {
                    try await immich.add(some.map(\.asset), to: album)
                    try store.together { for (id, _) in some { change(id) { $0.albums = ($0.albums ?? []).union([name]) } } }
                }
            }
            for (name, members) in take {
                if let album = there[name] {
                    if isMissing("albumAsset.delete") { continue }
                    for some in members.split(every: 500) { try await immich.take(some.map(\.asset), outOf: album) }
                    // (one that this app made, and that nobody uses for anything else)
                    if !names.contains(name), store.get("madeAlbum", album, as: Bool.self) == true, !isMissing("album.delete"), try await immich.count(in: album) == 0 {
                        try await immich.deleteAlbum(album)
                        try store.remove("madeAlbum", album)
                    }
                }
                try store.together { for (id, _) in members { change(id) { $0.albums?.remove(name) } } }
            }
        }
        if known != Dictionary(uniqueKeysWithValues: ownAlbums.map { ("\($0)", $1) }) {
            try store.together {
                try store.removeAll("album")
                for (id, name) in ownAlbums { try store.set("album", "\(id)", name) }
            }
        }
        albumsDue = false
    }
}

private extension Array {
    func split(every count: Int) -> [[Element]] { stride(from: 0, to: self.count, by: count).map { Array(self[$0..<Swift.min($0 + count, self.count)]) } }
}
