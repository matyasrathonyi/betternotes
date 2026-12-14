import UIKit
import NibFormat
import NibSearch

/// Colours of the in-document search.
enum SearchPalette {
    /// The search panel is near-black, darker than the pages sidebar.
    static let panel = EditorPalette.adaptive(dark: UIColor(red: 0x17 / 255, green: 0x15 / 255, blue: 0x14 / 255, alpha: 1),
                                              light: UIColor(white: 0.957, alpha: 1))
    static let field = EditorPalette.ink(0.1)
    /// Orange tint behind matches, in snippets and on the page.
    static let match = UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 1)
    static let findBar = EditorPalette.adaptive(dark: UIColor(red: 0x2A / 255, green: 0x2B / 255, blue: 0x2C / 255, alpha: 0.96),
                                                light: UIColor(white: 0.98, alpha: 0.96))
    static let secondaryText = EditorPalette.ink(0.55)
}

/// The left search panel: header, search field, Notes / Outlines, results by page.
final class NotebookSearchPanel: UIView {
    let field = UISearchTextField()
    let scope = UISegmentedControl(items: ["Notes", "Outlines"])
    let table = UITableView(frame: .zero, style: .plain)
    let status = UILabel()
    let empty = UILabel()
    /// The empty search's Line and wash drawing (a written page under a magnifying glass), shown while nothing is
    /// typed; decorative, so VoiceOver reads only the hint under it.
    let emptyArt = InkStillView(asset: "editor-search-empty", accessibilityLabel: "")
    let closeButton: UIButton
    /// "..." at the header's left, as far in as the X on the right. Hidden
    /// until a host gives it a menu (`moreMenu`); boards set it.
    let moreButton = ChromeButton.make(symbol: "ellipsis", id: "search.more", label: "More", pointSize: 17)
    var moreMenu: UIMenu? {
        didSet {
            moreButton.menu = moreMenu
            moreButton.isHidden = moreMenu == nil
        }
    }
    /// The hint's place without the drawing; it gives way (priority below required) when the keyboard leaves
    /// less room, so the hint stays above the keyboard.
    private lazy var emptyTopToScope: NSLayoutConstraint = {
        let c = empty.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: 80)
        c.priority = .defaultHigh - 50
        return c
    }()
    private lazy var emptyTopToArt = empty.topAnchor.constraint(equalTo: emptyArt.bottomAnchor, constant: 16)
    /// Nothing is typed: the drawing is wanted, and shows when the room above the keyboard allows it.
    private var wantsEmptyArt = false

    /// The drawing shows while nothing is typed; the hint then sits under it.
    func setEmptyArt(_ shown: Bool) {
        wantsEmptyArt = shown
        applyEmptyArt()
    }

    /// With the keyboard up the hint stays whole above it (the constraints to `keyboardLayoutGuide`); the
    /// drawing first moves up, then scales down (aspect kept) to the room left, and is left out below
    /// `emptyArtMinHeight`, so it is never cut off.
    private func applyEmptyArt() {
        let shown = wantsEmptyArt && emptyArtFits
        emptyArt.isHidden = !shown
        guard emptyTopToArt.isActive != shown else { return }
        emptyTopToScope.isActive = !shown
        emptyTopToArt.isActive = shown
    }

    /// The room between the segments and the keyboard (or the panel's bottom) holds the drawing at its smallest,
    /// the gaps and the hint.
    private var emptyArtFits: Bool {
        guard bounds.height > 0 else { return true }
        let hint = empty.sizeThatFits(CGSize(width: max(bounds.width - 64, 1), height: .greatestFiniteMagnitude)).height
        let bottom = min(bounds.maxY, keyboardLayoutGuide.layoutFrame.minY)
        let room = bottom - scope.frame.maxY
        return room >= Self.emptyArtMinTop + Self.emptyArtMinHeight + 16 + hint + Self.emptyBottomMargin
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let before = emptyArt.isHidden
        applyEmptyArt()
        if emptyArt.isHidden != before { super.layoutSubviews() }
    }

    init(onClose: @escaping () -> Void) {
        closeButton = ChromeButton.make(symbol: "xmark", id: "search.close", label: "Close Search", pointSize: 14,
                                        action: onClose)
        super.init(frame: .zero)
        backgroundColor = SearchPalette.panel
        accessibilityIdentifier = "search.panel"

        let title = UILabel()
        title.text = "Search"
        // At 2x: title 15 pt semibold centred 20.5 pt under the
        // panel's top, a 14 pt X centred 42 pt from the right, field text 15.5 pt, segments 28 tall, 12 pt.
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .label
        title.textAlignment = .center

        field.placeholder = "Search"
        field.accessibilityIdentifier = "search.field"
        field.returnKeyType = .default
        // No shortcut or suggestion bar over the keyboard.
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.inlinePredictionType = .no
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.clearButtonMode = .whileEditing
        field.backgroundColor = SearchPalette.field
        field.textColor = .label
        field.tintColor = SearchPalette.match
        field.font = .systemFont(ofSize: 15.5)

        scope.selectedSegmentIndex = 0
        scope.accessibilityIdentifier = "search.scope"
        scope.selectedSegmentTintColor = EditorPalette.adaptive(dark: UIColor(white: 1, alpha: 0.22), light: .white)
        scope.backgroundColor = EditorPalette.ink(0.08)
        scope.setTitleTextAttributes([.foregroundColor: UIColor.label, .font: UIFont.systemFont(ofSize: 12)], for: .normal)
        scope.setTitleTextAttributes([.foregroundColor: UIColor.label, .font: UIFont.systemFont(ofSize: 12)], for: .selected)

        status.font = .systemFont(ofSize: 12)
        status.textColor = SearchPalette.secondaryText
        status.numberOfLines = 2
        status.accessibilityIdentifier = "search.status"

        empty.font = .systemFont(ofSize: 15)
        empty.textColor = SearchPalette.secondaryText
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.accessibilityIdentifier = "search.empty"

        table.backgroundColor = .clear
        table.separatorColor = EditorPalette.ink(0.12)
        table.separatorInset = UIEdgeInsets(top: 0, left: 20, bottom: 0, right: 16)
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 129
        table.keyboardDismissMode = .onDrag
        table.register(SearchResultCell.self, forCellReuseIdentifier: SearchResultCell.reuseID)
        table.accessibilityIdentifier = "search.results"

        emptyArt.accessibilityIdentifier = "search.emptyArt"
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.isHidden = true
        for v in [title, closeButton, moreButton, field, scope, status, table, emptyArt, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 23.5),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            closeButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
            moreButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            moreButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            moreButton.widthAnchor.constraint(equalToConstant: 36),
            moreButton.heightAnchor.constraint(equalToConstant: 36),

            field.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 20.5),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            field.heightAnchor.constraint(equalToConstant: 41),

            scope.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 17),
            scope.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            scope.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            scope.heightAnchor.constraint(equalToConstant: 28),

            status.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: 8),
            status.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 4),
            status.trailingAnchor.constraint(equalTo: field.trailingAnchor),

            table.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyArtTop,
            emptyArt.topAnchor.constraint(greaterThanOrEqualTo: scope.bottomAnchor, constant: Self.emptyArtMinTop),
            emptyArt.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyArt.heightAnchor.constraint(lessThanOrEqualToConstant: Self.emptyArtSize.height),
            emptyArtHeight,
            emptyArt.widthAnchor.constraint(equalTo: emptyArt.heightAnchor,
                                            multiplier: Self.emptyArtSize.width / Self.emptyArtSize.height),
            // Never past 16 pt from the panel's edges (a narrow window's board column); the aspect above then
            // shrinks the height too.
            emptyArt.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),

            emptyTopToScope,
            empty.topAnchor.constraint(greaterThanOrEqualTo: scope.bottomAnchor, constant: Self.emptyArtMinTop),
            emptyAboveKeyboard,
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),
        ])
    }

    /// The drawing's box (its aspect, about 200 pt wide in the 375 pt panel).
    static let emptyArtSize = CGSize(width: 200, height: 188)
    /// Below this height the drawing is left out rather than shown as a speck.
    static let emptyArtMinHeight: CGFloat = 80
    /// The drawing's and the hint's closest approach to the segments (clear of the status line under them), and the
    /// hint's to the keyboard.
    static let emptyArtMinTop: CGFloat = 36
    static let emptyBottomMargin: CGFloat = 16

    /// The hint stays above the keyboard, at 999: it gives way when it cannot be met. The keyboard guide follows the
    /// window, and the editor's slide down to the library (Home) puts the editor's frame below the window at its first
    /// frame: the guide's top was then at the panel's top or above it, and this constraint, required, squeezed the
    /// panel's column and with it the editor's top bar (in the frame before the slide moved, the tool row rose into
    /// the tab row and the page grew). The panel is built into
    /// every notebook editor after its slide up, hidden or not.
    private lazy var emptyAboveKeyboard: NSLayoutConstraint = {
        let c = empty.bottomAnchor.constraint(lessThanOrEqualTo: keyboardLayoutGuide.topAnchor, constant: -Self.emptyBottomMargin)
        c.priority = .required - 1
        return c
    }()

    /// 72 pt under the segments when there is room; this gives way first, then the drawing's height.
    private lazy var emptyArtTop: NSLayoutConstraint = {
        let c = emptyArt.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: 72)
        c.priority = .defaultHigh - 20
        return c
    }()
    private lazy var emptyArtHeight: NSLayoutConstraint = {
        let c = emptyArt.heightAnchor.constraint(equalToConstant: Self.emptyArtSize.height)
        c.priority = .defaultHigh - 10
        return c
    }()

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// One page of results: "Page N", the matched snippets with the matches on an orange tint, and the
/// page thumbnail on the right.
final class SearchResultCell: UITableViewCell {
    static let reuseID = "SearchResultCell"
    static let thumbBox = CGSize(width: 110, height: 110)

    let pageLabel = UILabel()
    let snippets = UILabel()
    let thumb = UIImageView()
    /// The page this cell shows, so a late thumbnail does not land on a reused cell.
    var pageId: PageID?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = EditorPalette.ink(0.08)
        selectedBackgroundView = selected
        // "Page 2" 17.5 pt regular, snippets 15 pt without a source tag.
        pageLabel.font = .systemFont(ofSize: 17.5)
        pageLabel.textColor = .label
        snippets.numberOfLines = 5
        snippets.lineBreakMode = .byTruncatingTail
        thumb.contentMode = .scaleAspectFit
        thumb.backgroundColor = .clear
        for v in [pageLabel, snippets, thumb] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 129)
        minHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            minHeight,
            thumb.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9.5),
            thumb.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            thumb.widthAnchor.constraint(equalToConstant: Self.thumbBox.width),
            thumb.heightAnchor.constraint(equalToConstant: Self.thumbBox.height),
            thumb.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10),

            pageLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            pageLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            pageLabel.trailingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: -10),

            snippets.topAnchor.constraint(equalTo: pageLabel.bottomAnchor, constant: 32),
            snippets.leadingAnchor.constraint(equalTo: pageLabel.leadingAnchor),
            snippets.trailingAnchor.constraint(equalTo: pageLabel.trailingAnchor),
            snippets.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ page: DocumentSearch.PageResult) {
        pageId = page.pageId
        pageLabel.text = "Page \(page.pageNumber)"
        let text = NSMutableAttributedString()
        for (i, hit) in page.hits.prefix(3).enumerated() {
            if i > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(Self.attributed(hit.snippet, source: hit.source))
        }
        snippets.attributedText = text
        accessibilityIdentifier = "search.result.\(page.pageNumber)"
        accessibilityLabel = "Page \(page.pageNumber), " + page.hits.map(\.snippet.text).joined(separator: ", ")
        thumb.image = nil
    }

    static func sourceName(_ source: SearchSource) -> String {
        switch source {
        case .text: "Text"
        case .handwriting: "Handwriting"
        case .pdf: "PDF"
        case .outline: "Outline"
        case .title: "Title"
        }
    }

    static func attributed(_ snippet: Snippet, source: SearchSource) -> NSAttributedString {
        // The snippet shows alone; the source stays in the VoiceOver label.
        let out = NSMutableAttributedString()
        for part in snippet.parts {
            var attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.label]
            if part.highlighted { attrs[.backgroundColor] = SearchPalette.match.withAlphaComponent(0.45) }
            out.append(NSAttributedString(string: part.text, attributes: attrs))
        }
        return out
    }
}

/// The find bar at the bottom of the page area: Close, the query, the match
/// count and previous / next.
final class FindBar: UIView {
    let closeButton = UIButton(type: .system)
    let queryLabel = UILabel()
    let countLabel = UILabel()
    let previousButton: UIButton
    let nextButton: UIButton

    init(onClose: @escaping () -> Void, onPrevious: @escaping () -> Void, onNext: @escaping () -> Void) {
        previousButton = ChromeButton.make(symbol: "chevron.left", id: "find.previous", label: "Previous Match",
                                           pointSize: 15, action: onPrevious)
        nextButton = ChromeButton.make(symbol: "chevron.right", id: "find.next", label: "Next Match",
                                       pointSize: 15, action: onNext)
        super.init(frame: .zero)
        backgroundColor = SearchPalette.findBar
        accessibilityIdentifier = "find.bar"
        closeButton.setTitle("Close", for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 17)
        closeButton.tintColor = EditorPalette.currentPageRing
        closeButton.accessibilityIdentifier = "find.close"
        closeButton.addAction(UIAction { _ in onClose() }, for: .primaryActionTriggered)
        queryLabel.font = .systemFont(ofSize: 17)
        queryLabel.textColor = .label
        queryLabel.backgroundColor = SearchPalette.match.withAlphaComponent(0.25)
        queryLabel.layer.cornerRadius = 6 // the term chip read as square at 4
        queryLabel.layer.masksToBounds = true
        queryLabel.accessibilityIdentifier = "find.query"
        countLabel.font = .systemFont(ofSize: 15)
        countLabel.textColor = SearchPalette.secondaryText
        countLabel.textAlignment = .right
        countLabel.accessibilityIdentifier = "find.count"
        for b in [previousButton, nextButton] {
            var c = b.configuration
            c?.background.backgroundColor = EditorPalette.ink(0.12)
            c?.background.cornerRadius = 15
            b.configuration = c
            b.configurationUpdateHandler = { b in
                var c = b.configuration
                c?.baseForegroundColor = b.isEnabled ? EditorPalette.currentPageRing : EditorPalette.disabledIcon
                b.configuration = c
            }
        }
        for v in [closeButton, queryLabel, countLabel, previousButton, nextButton] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            queryLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 20),
            queryLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            queryLabel.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -12),
            nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            nextButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 30),
            nextButton.heightAnchor.constraint(equalToConstant: 30),
            previousButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -8),
            previousButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            previousButton.widthAnchor.constraint(equalToConstant: 30),
            previousButton.heightAnchor.constraint(equalToConstant: 30),
            countLabel.trailingAnchor.constraint(equalTo: previousButton.leadingAnchor, constant: -14),
            countLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            heightAnchor.constraint(equalToConstant: 50),
        ])
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // A phone's bar (375 pt) has no room for every piece: Close keeps its word (it read "..."), and the query chip
        // gives way, hidden when it would show less than a few letters (it showed a sliver of its fill).
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        queryLabel.isHidden = queryLabel.bounds.width + 0.5 < min(queryLabel.intrinsicContentSize.width, 64)
    }

    func update(query: String, count: String, canMove: Bool) {
        queryLabel.text = " \(query) "
        countLabel.text = count
        countLabel.accessibilityValue = count
        previousButton.isEnabled = canMove
        nextButton.isEnabled = canMove
    }
}

/// Match highlights over the pages. Lives inside the page stack's zoom content (above the slots,
/// `zPosition`), so it follows scrolling and a live pinch without extra work. One small layer per
/// box (the content can be very tall; a drawn view would need a huge backing store). Never takes
/// touches.
final class SearchHighlightView: UIView {
    struct Box: Hashable {
        /// In the content view's coordinates.
        var rect: CGRect
        var isCurrent: Bool
    }

    private var layers: [CALayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.zPosition = 50
        accessibilityIdentifier = "search.highlights"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ boxes: [Box]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while layers.count < boxes.count {
            let l = CALayer()
            l.cornerRadius = 3
            layer.addSublayer(l)
            layers.append(l)
        }
        for (i, l) in layers.enumerated() {
            guard i < boxes.count else {
                l.isHidden = true
                continue
            }
            let b = boxes[i]
            l.isHidden = false
            l.frame = b.rect.insetBy(dx: -2, dy: -1)
            l.backgroundColor = SearchPalette.match.withAlphaComponent(b.isCurrent ? 0.5 : 0.3).cgColor
            l.borderWidth = b.isCurrent ? 2 : 0
            l.borderColor = SearchPalette.match.cgColor
        }
        CATransaction.commit()
        accessibilityValue = "\(boxes.count) boxes, current \(boxes.filter(\.isCurrent).count)"
    }
}
