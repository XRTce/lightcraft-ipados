import LightCraftBridge
import UIKit

/// One photo of the grid or the filmstrip with its marks.
final class PhotoCell: UICollectionViewCell {
    struct Contents: Equatable {
        var photo: GridPhoto
        var version: Int
        var stack: StackMark?
        var isMissing = false
        /// Missing, but its smart preview is here: it can be edited.
        var hasStandIn = false
        /// A symbol: on its way to the person's server, refused by it, or only there.
        var sync: String?
        /// Taps choose photos instead of opening them.
        var isSelecting = false
    }

    /// The stack the photo is in. An open one has a colour: a line along the top of all its photos, and their numbers.
    struct StackMark: Equatable {
        var position: Int
        var count: Int
        /// `nil`: closed.
        var tone: Int?
        /// The next photo, or the one before, is in it as well.
        var goesOn = false
        var cameBefore = false

        /// White text on each has a contrast of 4.5 or more.
        private static let colors: [UInt32] = [0x0B6BCB, 0xB3400A, 0x7A3DB8, 0x11773A, 0xB3266B, 0x0F7278]
        var color: UIColor? {
            tone.map { tone in
                let rgb = Self.colors[tone % Self.colors.count]
                return UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
    }

    private let picture = UIImageView()
    private let line = UIView()
    private let marks = MarksLabel()
    private let check = UIImageView()
    private let problem = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    private let stack = UIButton(type: .system)
    private var contents: Contents?
    private var loading: Task<Void, Never>?
    private var requested: (photo: UInt64, version: Int, edge: Int)?
    private var onStack: ((UInt64) -> Void)?
    /// `false`: the drag that begins on it carries nothing, so the photo does not look taken away.
    var dimsWhileDragged = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemBackground
        contentView.clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        problem.tintColor = .secondaryLabel
        problem.contentMode = .center
        check.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: .preferredFont(forTextStyle: .title2))
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, .tintColor]))
        check.layer.shadowOpacity = 0.4
        check.layer.shadowRadius = 2
        check.layer.shadowOffset = .zero
        var look = UIButton.Configuration.plain()
        look.image = UIImage(systemName: "square.stack.3d.up.fill")
        look.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        look.imagePadding = 4
        look.titleLineBreakMode = .byClipping
        look.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var text = $0
            text.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
            return text
        }
        look.baseForegroundColor = .white
        look.background.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        look.background.backgroundInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        look.background.cornerRadius = 7
        stack.configuration = look
        stack.addAction(UIAction { [weak self] _ in self?.toggleStack() }, for: .primaryActionTriggered)
        for view in [picture, problem, marks, stack, check] { contentView.addSubview(view) }
        line.layer.cornerRadius = 3
        line.isUserInteractionEnabled = false
        // (not in the content view, which would cut it off where it reaches over to the next photo)
        addSubview(line)
        isAccessibilityElement = true
        focusEffect = UIFocusHaloEffect()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        picture.frame = bounds
        problem.frame = bounds
        if let contents { marks.show(contents, in: bounds.width) }
        let (size, gap) = (marks.sizeThatFits(bounds.size), marks.gap)
        marks.frame = CGRect(x: gap, y: bounds.maxY - size.height - gap, width: min(size.width, bounds.width - 2 * gap), height: size.height)
        let badge = min(max(44, stack.sizeThatFits(bounds.size).width), bounds.width)
        stack.frame = CGRect(x: bounds.maxX - badge, y: 0, width: badge, height: 44)
        // (over the gap to the next photo, so the line of a stack is one)
        let mark = contents?.stack
        line.frame = CGRect(x: 0, y: 0, width: bounds.width + (mark?.goesOn == true ? 3 : 0), height: 6)
        line.layer.maskedCorners = [
            mark?.cameBefore == true ? [] : [.layerMinXMinYCorner, .layerMinXMaxYCorner], mark?.goesOn == true ? [] : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner],
        ]
        let tick = check.intrinsicContentSize
        // (at the top: the marks are at the bottom, and in a narrow photo they take its whole width)
        check.frame = CGRect(x: 6, y: line.isHidden ? 6 : 10, width: tick.width, height: tick.height)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        dimsWhileDragged = true
    }

    /// `onStack`: open or close the photo's stack.
    func show(_ contents: Contents, pixels: CGFloat, engine: Engine?, onStack: ((UInt64) -> Void)? = nil) {
        self.onStack = onStack
        if contents != self.contents {
            let isOther = contents.photo.id != self.contents?.photo.id
            self.contents = contents
            if isOther {
                picture.image = Thumbnails.shared.last(contents.photo.id)
                problem.isHidden = true
            }
            show(contents.stack)
            picture.alpha = contents.photo.flag == .reject ? 0.35 : 1
            describe()
            setNeedsLayout()
            setNeedsUpdateConfiguration()
        }
        let edge = Thumbnails.edge(for: pixels)
        if let requested, requested == (contents.photo.id, contents.version, edge) { return }
        loading?.cancel()
        guard let engine else { return }
        requested = (contents.photo.id, contents.version, edge)
        if let ready = Thumbnails.shared.current(contents.photo.id, version: contents.version, edge: edge) { return shown(ready) }
        loading = Task { [weak self] in
            do {
                let image = try await Thumbnails.shared.load(contents.photo.id, version: contents.version, edge: edge, from: engine)
                if !Task.isCancelled { self?.shown(image) }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self?.failed(error) }
            }
        }
    }

    /// The cell is off screen: whatever it waits for is no longer needed.
    func stop() {
        loading?.cancel()
        if loading != nil { requested = nil }
        loading = nil
    }

    private func shown(_ image: UIImage) {
        loading = nil
        picture.image = image
        problem.isHidden = true
        accessibilityIdentifier = "photo-cell"
    }

    private func failed(_ error: any Error) {
        loading = nil
        problem.isHidden = picture.image != nil
        accessibilityValue = text(of: error)
    }

    private func show(_ mark: StackMark?) {
        stack.isHidden = mark == nil
        line.isHidden = mark?.tone == nil
        guard let mark else { return }
        line.backgroundColor = mark.color
        stack.configuration?.title = mark.tone == nil ? "\(mark.count)" : "\(mark.position)/\(mark.count)"
        stack.configuration?.background.backgroundColor = mark.color ?? UIColor.black.withAlphaComponent(0.55)
    }

    private func toggleStack() { if let contents { onStack?(contents.photo.id) } }

    private func describe() {
        guard let contents else { return }
        let photo = contents.photo
        accessibilityIdentifier = picture.image == nil ? "photo-cell-empty" : "photo-cell"
        accessibilityLabel = photo.name
        var parts: [String] = []
        if photo.rating > 0 { parts.append(String(localized: "\(Int(photo.rating)) stars")) }
        if photo.flag == .pick { parts.append(String(localized: "Pick")) }
        if photo.flag == .reject { parts.append(String(localized: "Reject")) }
        if let label = photo.label { parts.append(PhotoActions.title(ofLabel: label)) }
        if photo.edited { parts.append(String(localized: "Edited")) }
        if photo.video { parts.append(String(localized: "Video")) }
        if let stack = contents.stack {
            parts.append(stack.tone == nil ? String(localized: "Closed stack of \(stack.count)") : String(localized: "Number \(stack.position) of \(stack.count) in a stack"))
        }
        if contents.isMissing { parts.append(contents.hasStandIn ? String(localized: "Original not connected, can be edited") : String(localized: "Original not found")) }
        if let sync = contents.sync { parts.append(SyncText.place(sync)) }
        accessibilityValue = parts.joined(separator: ", ")
        accessibilityCustomActions = contents.stack != nil
            ? [UIAccessibilityCustomAction(name: String(localized: "Expand or collapse the stack")) { [weak self] _ in self?.toggleStack(); return true }] : nil
    }

    /// (the collection view fades the cell itself, whatever `dragStateDidChange` does)
    override var alpha: CGFloat {
        get { super.alpha }
        set { super.alpha = dimsWhileDragged ? newValue : 1 }
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        let selecting = contents?.isSelecting == true
        check.isHidden = !selecting
        check.image = UIImage(systemName: state.isSelected ? "checkmark.circle.fill" : "circle")
        contentView.layer.borderColor = UIColor.tintColor.resolvedColor(with: traitCollection).cgColor
        contentView.layer.borderWidth = state.isSelected ? 3 : 0
        accessibilityTraits = state.isSelected ? [.button, .image, .selected] : [.button, .image]
    }

    nonisolated deinit {}
}

/// Flag, stars, colour label and so on in one line over the photo: one label is much cheaper than a view for each.
private final class MarksLabel: UILabel {
    private static var made: [String: NSAttributedString] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.55)
        textAlignment = .center
        lineBreakMode = .byClipping
        layer.cornerRadius = 7
        clipsToBounds = true
        // (the cell says all of it in words)
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        adjustsFontForContentSizeCategory = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (label: MarksLabel, _) in
            if let (contents, width) = label.shown { label.show(contents, in: width) }
            label.superview?.setNeedsLayout()
        }
    }

    private var shown: (PhotoCell.Contents, Double)?

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    /// Around it and in it; less where there is little room.
    private(set) var gap = 6.0

    /// Where a star for each does not fit, as in the filmstrip, one star and a number say the rating.
    func show(_ contents: PhotoCell.Contents, in width: Double) {
        shown = (contents, width)
        gap = 6
        show(contents, isShort: false)
        guard !isHidden, sizeThatFits(.zero).width > width - 2 * gap else { return }
        gap = 4
        show(contents, isShort: true)
    }

    private func show(_ contents: PhotoCell.Contents, isShort: Bool) {
        let photo = contents.photo
        var symbols: [(String, UIColor)] = []
        if photo.flag == .pick { symbols.append(("flag.fill", .white)) }
        if photo.flag == .reject { symbols.append(("flag.slash.fill", .systemRed)) }
        let stars = Int(min(photo.rating, 5))
        symbols += Array(repeating: ("star.fill", .white), count: isShort ? min(stars, 1) : stars)
        if let label = photo.label { symbols.append(("circle.fill", UIColor.label(label))) }
        if photo.edited, !isShort { symbols.append(("slider.horizontal.3", .white)) }
        if photo.video { symbols.append(("video.fill", .white)) }
        if contents.isMissing { symbols.append(contents.hasStandIn ? ("externaldrive.badge.xmark", .white) : ("questionmark.folder.fill", .systemYellow)) }
        if let sync = contents.sync { symbols.append((sync, sync.hasPrefix("exclamation") ? .systemYellow : .white)) }
        isHidden = symbols.isEmpty
        guard !symbols.isEmpty else { return }
        let key = symbols.map(\.0).joined() + (photo.label ?? "") + (isShort ? "\(stars)" : "") + traitCollection.preferredContentSizeCategory.rawValue
        // (as large as the person reads, up to where it would hide the photo)
        let font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .bold), maximumPointSize: 20, compatibleWith: traitCollection)
        self.font = font
        attributedText = Self.made[key] ?? {
            let text = NSMutableAttributedString()
            let size = UIImage.SymbolConfiguration(font: font)
            for (name, color) in symbols {
                guard let image = UIImage(systemName: name, withConfiguration: size)?.withTintColor(color, renderingMode: .alwaysOriginal) else { continue }
                if text.length > 0 { text.append(NSAttributedString(string: "\u{2009}", attributes: [.font: font])) }
                text.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
                if isShort, stars > 1, name == "star.fill" {
                    text.append(NSAttributedString(string: "\(stars)", attributes: [.font: font, .foregroundColor: UIColor.white]))
                }
            }
            Self.made[key] = text
            return text
        }()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = super.sizeThatFits(size)
        return CGSize(width: text.width + 2 * gap, height: text.height + 6)
    }

    nonisolated deinit {}
}

extension UIColor {
    /// Of a colour label, by the engine's name.
    static func label(_ name: String) -> UIColor {
        switch name {
        case "red": .systemRed
        case "yellow": .systemYellow
        case "green": .systemGreen
        case "blue": .systemBlue
        case "purple": .systemPurple
        default: .clear
        }
    }
}

/// A date over its photos; while photos are chosen, with a button that takes all of them.
final class PhotoHeader: UICollectionReusableView {
    private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let title = UILabel()
    private let all = UIButton(configuration: .glass())
    private var onAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        glass.cornerConfiguration = .capsule()
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        all.configuration?.title = String(localized: "Select")
        all.configuration?.buttonSize = .small
        all.addAction(UIAction { [weak self] _ in self?.onAll?() }, for: .primaryActionTriggered)
        glass.contentView.addSubview(title)
        addSubview(glass)
        addSubview(all)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func show(_ text: String, isSelecting: Bool, onAll: @escaping () -> Void) {
        title.text = text
        all.isHidden = !isSelecting
        all.accessibilityLabel = String(localized: "Select \(text)")
        self.onAll = onAll
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let button = all.sizeThatFits(bounds.size)
        let text = title.sizeThatFits(bounds.size)
        let width = min(text.width + 24, bounds.width - 28 - (all.isHidden ? 0 : button.width))
        let height = min(text.height + 10, bounds.height)
        glass.frame = CGRect(x: 8, y: (bounds.height - height) / 2, width: width, height: height)
        title.frame = CGRect(x: 12, y: 0, width: width - 24, height: height)
        all.frame = CGRect(x: bounds.maxX - button.width - 8, y: (bounds.height - button.height) / 2, width: button.width, height: button.height)
    }

    /// Only the text and the button take touches; the photos between them stay reachable.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    nonisolated deinit {}
}
