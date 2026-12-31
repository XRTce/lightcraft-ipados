import Foundation

/// One thing to do with photos. The context menu, the toolbar's menu and the keyboard all come from this list.
nonisolated struct PhotoAction: Identifiable, Equatable, Sendable {
    enum Effect: Equatable, Sendable {
        case run([Call])
        case edit(UInt64)
        case openWindow(UInt64)
        /// The selected photos side by side.
        case compare
        /// Ask for the settings first.
        case chooseSettings(SettingsPurpose)
        case deletePermanently([UInt64]?)
        case rename([UInt64]?)
        case moveFiles([UInt64]?)
        case duplicateFiles([UInt64]?)
        case convertToDNG([UInt64]?)
        /// Find the file of a photo that has lost it.
        case locate(UInt64)
        /// Into the target album or out of it.
        case toggleTarget([UInt64]?)
        /// Open the active photo; what is done to it is done to all chosen ones.
        case editTogether(UInt64)
        case sendToImmich([UInt64]?)
        /// Delete originals here that Immich has.
        case freeUp([UInt64]?)
        case downloadOriginals([UInt64]?)
    }

    let title: String
    let symbol: String
    let effect: Effect
    var isDestructive = false
    var isOn = false
    var id: String { title }
}

nonisolated enum SettingsPurpose: String, Identifiable, Sendable {
    case copy, sync
    var id: String { rawValue }
}

nonisolated struct PhotoActionSection: Identifiable, Equatable, Sendable {
    /// With a title it is a submenu.
    var title: String?
    var symbol = ""
    var actions: [PhotoAction]
    let id: String
}

/// The photos a menu is for, as far as the menu needs to know.
nonisolated struct PhotoTarget: Sendable {
    /// `nil`: the engine's selection.
    var ids: [UInt64]?
    var count: Int
    /// The one that others are matched to and copied from.
    var active: UInt64
    /// Of the active photo, to mark the choice.
    var rating = 0
    var flag = "none"
    var label: String?
    var isStacked = false
    var isRaw = false
    var isMissing = false
    /// Of look-alike shots, as culling found them.
    var isInBurst = false
    /// Where “Add to…” puts photos.
    var targetName: String?
    var canPaste = false
    var isDeleted = false
    /// Not all of them are in Immich, and the sync is on.
    var canSend = false
    /// Some have an original both here and in Immich, or in Immich only.
    var canFree = false
    var canDownload = false
    /// The ordinary album on screen.
    var album: UInt64?
    /// Every ordinary album: id and name.
    var albums: [(id: UInt64, name: String)] = []
}

nonisolated enum PhotoActions {
    static let labels = ["red", "yellow", "green", "blue", "purple"]

    /// The person's name for it, else the colour's.
    static func title(ofLabel label: String) -> String { LabelNames.own(label) ?? colorName(ofLabel: label) }

    static func colorName(ofLabel label: String) -> String {
        switch label {
        case "red": String(localized: "Red")
        case "yellow": String(localized: "Yellow")
        case "green": String(localized: "Green")
        case "blue": String(localized: "Blue")
        case "purple": String(localized: "Purple")
        default: String(localized: "No Label")
        }
    }

    static func sections(for t: PhotoTarget) -> [PhotoActionSection] {
        if t.isDeleted {
            return [
                PhotoActionSection(
                    actions: [
                        PhotoAction(title: String(localized: "Restore"), symbol: "arrow.uturn.backward", effect: .run([.restore(t.ids)])),
                        PhotoAction(
                            title: String(localized: "Delete Permanently…"), symbol: "trash.slash", effect: .deletePermanently(t.ids), isDestructive: true),
                    ], id: "deleted")
            ]
        }
        return [open(t), immich(t), culling(t), settings(t), picture(t), stack(t), burst(t), album(t), files(t), delete(t)].flatMap { $0 }
    }

    /// Commands that work on the selection or the active photo need `t` to be that first.
    private static func selected(_ t: PhotoTarget, _ call: Call) -> [Call] {
        t.ids.map { [.select($0, active: t.active), call] } ?? [call]
    }

    private static func open(_ t: PhotoTarget) -> [PhotoActionSection] {
        let actions = t.count > 1
            ? [
                PhotoAction(title: String(localized: "Compare"), symbol: "rectangle.split.2x1", effect: .compare),
                PhotoAction(title: String(localized: "Edit Together"), symbol: "slider.horizontal.2.square.on.square", effect: .editTogether(t.active)),
            ]
            : [
                PhotoAction(title: String(localized: "Edit"), symbol: "slider.horizontal.3", effect: .edit(t.active)),
                Device.isPhone ? nil : PhotoAction(title: String(localized: "Open in New Window"), symbol: "macwindow.badge.plus", effect: .openWindow(t.active)),
            ].compactMap(\.self)
        return [PhotoActionSection(actions: actions, id: "open")]
    }

    private static func immich(_ t: PhotoTarget) -> [PhotoActionSection] {
        let actions = [
            t.canSend ? PhotoAction(title: String(localized: "Send to Immich"), symbol: "icloud.and.arrow.up", effect: .sendToImmich(t.ids)) : nil,
            t.canDownload ? PhotoAction(title: String(localized: "Download Originals"), symbol: "icloud.and.arrow.down", effect: .downloadOriginals(t.ids)) : nil,
            t.canFree ? PhotoAction(title: String(localized: "Free Up Space…"), symbol: "externaldrive.badge.icloud", effect: .freeUp(t.ids)) : nil,
        ].compactMap(\.self)
        return actions.isEmpty ? [] : [PhotoActionSection(actions: actions, id: "immich")]
    }

    private static func culling(_ t: PhotoTarget) -> [PhotoActionSection] {
        let ratings = (0...5).map { stars in
            PhotoAction(
                title: stars == 0 ? String(localized: "No Rating") : String(repeating: "★", count: stars), symbol: stars == 0 ? "star.slash" : "star.fill",
                effect: .run([.rate(stars, t.ids)]), isOn: t.rating == stars)
        }
        let flags = [("pick", String(localized: "Pick"), "flag.fill"), ("reject", String(localized: "Reject"), "flag.slash.fill"), ("none", String(localized: "No Flag"), "flag")]
            .map { PhotoAction(title: $1, symbol: $2, effect: .run([.flag($0, t.ids)]), isOn: t.flag == $0) }
        let labels = (labels + ["none"]).map {
            PhotoAction(title: title(ofLabel: $0), symbol: $0 == "none" ? "circle" : "circle.fill", effect: .run([.label($0, t.ids)]), isOn: (t.label ?? "none") == $0)
        }
        return [
            PhotoActionSection(title: String(localized: "Rating"), symbol: "star", actions: ratings, id: "rating"),
            PhotoActionSection(title: String(localized: "Flag"), symbol: "flag", actions: flags, id: "flag"),
            PhotoActionSection(title: String(localized: "Color Label"), symbol: "circle.hexagongrid", actions: labels, id: "label"),
        ]
    }

    private static func settings(_ t: PhotoTarget) -> [PhotoActionSection] {
        var actions = [
            PhotoAction(
                title: String(localized: "Copy Settings"), symbol: "doc.on.doc", effect: .run(selected(t, .copySettings()))),
        ]
        // (the sheet copies from the active photo, so a menu for another photo has to select it first)
        if t.ids == nil {
            actions.append(
                PhotoAction(
                    title: String(localized: "Copy Chosen Settings…"), symbol: "checklist", effect: .chooseSettings(.copy)))
        }
        if t.canPaste {
            actions.append(
                PhotoAction(title: String(localized: "Paste Settings"), symbol: "doc.on.clipboard", effect: .run([.pasteSettings(t.ids)])))
        }
        if t.count > 1, t.ids == nil {
            actions += [
                PhotoAction(title: String(localized: "Sync Settings…"), symbol: "arrow.triangle.2.circlepath", effect: .chooseSettings(.sync)),
                PhotoAction(title: String(localized: "Match Exposure"), symbol: "sun.max", effect: .run([.matchExposure(t.ids)])),
            ]
        }
        actions += [
            PhotoAction(
                title: String(localized: "Auto Adjust"), symbol: "wand.and.sparkles", effect: .run([.autoSettings(t.ids)])),
            PhotoAction(
                title: String(localized: "Reset Settings"), symbol: "arrow.counterclockwise", effect: .run([.resetSettings(t.ids)]), isDestructive: true),
        ]
        return [PhotoActionSection(title: String(localized: "Settings"), symbol: "slider.horizontal.3", actions: actions, id: "settings")]
    }

    private static func picture(_ t: PhotoTarget) -> [PhotoActionSection] {
        [
            PhotoActionSection(
                title: String(localized: "Rotate and Flip"), symbol: "rotate.right",
                actions: [
                    PhotoAction(title: String(localized: "Rotate Left"), symbol: "rotate.left", effect: .run([.rotate(right: false, t.ids)])),
                    PhotoAction(title: String(localized: "Rotate Right"), symbol: "rotate.right", effect: .run([.rotate(right: true, t.ids)])),
                    PhotoAction(
                        title: String(localized: "Flip Horizontal"), symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                        effect: .run([.flip(vertically: false, t.ids)])),
                    PhotoAction(
                        title: String(localized: "Flip Vertical"), symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                        effect: .run([.flip(vertically: true, t.ids)])),
                ], id: "rotate"),
            PhotoActionSection(
                actions: [
                    PhotoAction(
                        title: String(localized: "Create Virtual Copy"), symbol: "plus.square.on.square", effect: .run([.virtualCopy(t.ids)]))
                ], id: "copy"),
        ]
    }

    private static func stack(_ t: PhotoTarget) -> [PhotoActionSection] {
        var actions: [PhotoAction] = []
        if t.count > 1 {
            actions.append(
                PhotoAction(
                    title: String(localized: "Group into Stack"), symbol: "square.stack.3d.up", effect: .run(selected(t, .stack(t.ids)))))
        }
        if t.isStacked {
            actions += [
                PhotoAction(
                    title: String(localized: "Expand or Collapse"), symbol: "rectangle.expand.vertical", effect: .run([.toggleStack(t.ids)])),
                PhotoAction(title: String(localized: "Move to Top"), symbol: "arrow.up.to.line", effect: .run(selected(t, .topOfStack))),
                PhotoAction(title: String(localized: "Move Up"), symbol: "arrow.up", effect: .run(selected(t, .moveUpInStack))),
                PhotoAction(title: String(localized: "Move Down"), symbol: "arrow.down", effect: .run(selected(t, .moveDownInStack))),
                PhotoAction(title: String(localized: "Split Here"), symbol: "scissors", effect: .run(selected(t, .splitStack))),
                PhotoAction(title: String(localized: "Remove from Stack"), symbol: "minus.square", effect: .run([.takeOutOfStack(t.ids)])),
                PhotoAction(
                    title: String(localized: "Ungroup"), symbol: "square.stack.3d.up.slash", effect: .run([.unstack(t.ids)])),
            ]
        }
        return actions.isEmpty ? [] : [PhotoActionSection(title: String(localized: "Stack"), symbol: "square.stack.3d.up", actions: actions, id: "stack")]
    }

    /// To put right what culling grouped.
    private static func burst(_ t: PhotoTarget) -> [PhotoActionSection] {
        guard t.isInBurst else { return [] }
        return [
            PhotoActionSection(
                title: String(localized: "Similar Shots"), symbol: "square.on.square.dashed",
                actions: [
                    PhotoAction(title: String(localized: "Best of Its Group"), symbol: "crown", effect: .run([.makeBestOfBurst(t.ids)])),
                    PhotoAction(title: String(localized: "New Group"), symbol: "plus.square.dashed", effect: .run([.newBurst(t.ids)])),
                    PhotoAction(title: String(localized: "Take Out of Group"), symbol: "minus.square.fill", effect: .run([.takeOutOfBurst(t.ids)])),
                ], id: "burst")
        ]
    }

    private static func files(_ t: PhotoTarget) -> [PhotoActionSection] {
        var actions: [PhotoAction] = []
        if t.isMissing, t.count == 1 {
            actions.append(PhotoAction(title: String(localized: "Locate Original…"), symbol: "questionmark.folder", effect: .locate(t.active)))
        }
        actions += [
            PhotoAction(title: String(localized: "Rename…"), symbol: "pencil", effect: .rename(t.ids)),
            PhotoAction(title: String(localized: "Move to Folder…"), symbol: "folder", effect: .moveFiles(t.ids)),
            PhotoAction(title: String(localized: "Duplicate File"), symbol: "doc.on.doc.fill", effect: .duplicateFiles(t.ids)),
            PhotoAction(title: String(localized: "Read File Again"), symbol: "arrow.clockwise", effect: .run([.reload(t.ids)])),
        ]
        if t.isRaw {
            actions.append(PhotoAction(title: String(localized: "Convert to DNG"), symbol: "arrow.triangle.2.circlepath.doc.on.clipboard", effect: .convertToDNG(t.ids)))
        }
        return [PhotoActionSection(title: String(localized: "File"), symbol: "doc", actions: actions, id: "files")]
    }

    private static func album(_ t: PhotoTarget) -> [PhotoActionSection] {
        var sections: [PhotoActionSection] = []
        let target = t.targetName ?? String(localized: "Quick Collection")
        sections.append(
            PhotoActionSection(
                actions: [PhotoAction(title: String(localized: "Add to or Remove from “\(target)”"), symbol: "tray.and.arrow.down", effect: .toggleTarget(t.ids))],
                id: "target"))
        let others = t.albums.filter { $0.id != t.album }
        if !others.isEmpty {
            sections.append(
                PhotoActionSection(
                    title: String(localized: "Add to Album"), symbol: "rectangle.stack.badge.plus",
                    actions: others.map { PhotoAction(title: $0.name, symbol: "rectangle.stack", effect: .run([.add(t.ids, toAlbum: $0.id)])) }, id: "album"))
        }
        if let album = t.album {
            sections.append(
                PhotoActionSection(
                    actions: [
                        PhotoAction(title: String(localized: "Use as Album Cover"), symbol: "photo.on.rectangle", effect: .run([.cover(t.active, ofAlbum: album)])),
                        PhotoAction(
                            title: String(localized: "Move Earlier"), symbol: "arrow.left", effect: .run([.moveInAlbum(earlier: true, t.ids)])),
                        PhotoAction(
                            title: String(localized: "Move Later"), symbol: "arrow.right", effect: .run([.moveInAlbum(earlier: false, t.ids)])),
                        PhotoAction(title: String(localized: "Remove from Album"), symbol: "rectangle.stack.badge.minus", effect: .run([.remove(t.ids, fromAlbum: album)])),
                    ], id: "this-album"))
        }
        return sections
    }

    private static func delete(_ t: PhotoTarget) -> [PhotoActionSection] {
        [
            PhotoActionSection(
                actions: [
                    PhotoAction(
                        title: String(localized: "Delete"), symbol: "trash", effect: .run(t.ids == nil ? Call.deleteChosen : [.delete(t.ids)]), isDestructive: true)
                ], id: "delete")
        ]
    }
}
