import UIKit
import NibFormat

/// The text document's sidebar (`nexus-content`), in the boards sidebar's style: the same
/// 375 pt black column under the tool row, a centred title between `...` and the close button, two
/// icon segments. The first is the document's outline: every Heading 1 to 3, indented by level;
/// tapping one scrolls the text to it. The second is the recordings list (`KindRecordings`,
/// its rows and player), which before lived in a long-press popover on the microphone.
final class TextDocSidebar: UIView, UITableViewDataSource, UITableViewDelegate {
    static let width = BoardsSidebar.width
    var headings: () -> [(id: String, level: Int, text: String)] = { [] }
    var onSelect: ((String) -> Void)?
    var onClose: (() -> Void)?
    let segments = UISegmentedControl(items: [TextDocSidebar.outlineGlyph, BoardsSidebar.transcriptsGlyph])
    private let title = UILabel()
    private let table = UITableView(frame: .zero, style: .plain)
    private let empty = UILabel()
    /// The empty outline's drawing above the hint (the notebook outline's, same meaning; decorative).
    private let emptyArt = InkStillView(asset: "editor-outline-empty", accessibilityLabel: "")
    private var rows: [(id: String, level: Int, text: String)] = []
    private var recordings: KindRecordings?
    private var reloadTask: Task<Void, Never>?

    var isOutlineShown: Bool { segments.selectedSegmentIndex == 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorPalette.adaptive(dark: .black, light: UIColor(white: 0.957, alpha: 1))
        accessibilityIdentifier = "textdoc.sidebar"
        let close = ChromeButton.make(symbol: "xmark", id: "textdoc.sidebar.close", label: "Close", pointSize: 17) { [weak self] in
            self?.onClose?()
        }
        title.text = "Outline"
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .label
        title.accessibilityTraits = .header
        title.accessibilityIdentifier = "textdoc.sidebar.title"
        segments.selectedSegmentIndex = 0
        segments.accessibilityIdentifier = "textdoc.sidebar.segments"
        segments.addAction(UIAction { [weak self] _ in self?.segmentChanged() }, for: .valueChanged)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .singleLine
        table.separatorColor = EditorPalette.ink(0.18)
        table.separatorInset = UIEdgeInsets(top: 0, left: PopoverMetrics.sideInset, bottom: 0, right: PopoverMetrics.sideInset)
        table.rowHeight = InputStyleMode.isPointerFirst ? 36 : 44 // the Mac: 28 Mac points, a source list's row
        table.accessibilityIdentifier = "textdoc.outline"
        table.register(UITableViewCell.self, forCellReuseIdentifier: "heading")
        if InputStyleMode.isPointerFirst {
            table.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverRow(_:))))
        }
        empty.text = "Headings in this document show here. Type \u{201C}/\u{201D} and pick Heading 1, 2 or 3."
        empty.font = .systemFont(ofSize: PopoverMetrics.captionFont + 3)
        empty.textColor = .secondaryLabel
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.accessibilityIdentifier = "textdoc.outline.empty"
        emptyArt.accessibilityIdentifier = "textdoc.outline.emptyArt"
        for v in [close, title, segments, table, emptyArt, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        // The boards sidebar's geometry: header row 45 pt from 11 pt, segments from 70 pt, 33 pt tall.
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            close.widthAnchor.constraint(equalToConstant: 36), close.heightAnchor.constraint(equalToConstant: 45),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            title.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            segments.topAnchor.constraint(equalTo: topAnchor, constant: 70),
            segments.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            segments.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            segments.heightAnchor.constraint(equalToConstant: 33),
            table.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 16),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyArt.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 56),
            emptyArt.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyArt.widthAnchor.constraint(equalToConstant: OutlineListView.emptyArtSize.width),
            emptyArt.heightAnchor.constraint(equalToConstant: OutlineListView.emptyArtSize.height),
            empty.topAnchor.constraint(equalTo: emptyArt.bottomAnchor, constant: 14),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The recordings list as the second segment, as on boards.
    func installRecordings(_ recordings: KindRecordings) {
        self.recordings = recordings
        let tab = recordings.tab
        tab.backgroundColor = backgroundColor
        tab.isHidden = true
        tab.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tab)
        NSLayoutConstraint.activate([
            tab.topAnchor.constraint(equalTo: segments.bottomAnchor),
            tab.leadingAnchor.constraint(equalTo: leadingAnchor),
            tab.trailingAnchor.constraint(equalTo: trailingAnchor),
            tab.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func showRecordings() {
        segments.selectedSegmentIndex = 1
        segmentChanged()
    }

    private func segmentChanged() {
        let audio = !isOutlineShown
        recordings?.tab.isHidden = !audio
        table.isHidden = audio
        title.text = audio ? "Audio" : "Outline"
        if audio { recordings?.refresh() } else { reload() }
        updateEmpty()
    }

    func reload() {
        reloadTask?.cancel()
        rows = headings()
        table.reloadData()
        updateEmpty()
    }

    /// The text changed: the outline follows a moment later (typing does not rebuild it per key).
    func setNeedsReload() {
        guard !isHidden, isOutlineShown else { return }
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            reload()
        }
    }

    private func updateEmpty() {
        empty.isHidden = !isOutlineShown || !rows.isEmpty
        emptyArt.isHidden = empty.isHidden
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "heading", for: indexPath)
        let h = rows[indexPath.row]
        cell.backgroundColor = .clear
        var config = UIListContentConfiguration.cell()
        config.text = h.text
        // Heading 1 semibold, 2 and 3 regular and indented 16 pt per level (the notebook outline's look).
        // Levels count from the highest one in the document, so a document of
        // Heading 2s starts flush and its first heading no longer reads as the parent of the next; the
        // leading inset is the notebook outline's 20 pt (12 pt sat against the edge).
        let depth = h.level - topLevel
        config.textProperties.font = .systemFont(ofSize: PopoverMetrics.rowFont, weight: depth == 0 ? .semibold : .regular)
        config.textProperties.color = depth >= 2 ? .secondaryLabel : .label
        config.textProperties.numberOfLines = 1
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: Self.leadingInset + CGFloat(depth) * 16,
                                                                  bottom: 0, trailing: PopoverMetrics.sideInset)
        cell.contentConfiguration = config
        // A visible pressed state on the dark sidebar, a rounded row like the
        // notebook outline's selection.
        cell.selectedBackgroundView = Self.rowFill(EditorPalette.ink(0.12))
        cell.backgroundView = indexPath.row == hoveredRow ? Self.rowFill(PointerChrome.hoverFill) : nil
        cell.accessibilityIdentifier = "textdoc.outline.\(indexPath.row)"
        return cell
    }

    /// A rounded fill inset in the row (pressed, and hovered on the Mac).
    private static func rowFill(_ color: UIColor) -> UIView {
        let row = UIView()
        let fill = UIView()
        fill.backgroundColor = color
        fill.layer.cornerRadius = 10
        fill.layer.cornerCurve = .continuous
        fill.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(fill)
        NSLayoutConstraint.activate([
            fill.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
            fill.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
            fill.topAnchor.constraint(equalTo: row.topAnchor, constant: 2),
            fill.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -2),
        ])
        return row
    }

    /// The Mac: the row under the pointer, drawn with the shared hover tint.
    private var hoveredRow: Int?

    @objc private func hoverRow(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        let row = inside ? table.indexPathForRow(at: recognizer.location(in: table))?.row : nil
        guard row != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = row
        for r in [old, row].compactMap({ $0 }) {
            table.cellForRow(at: IndexPath(row: r, section: 0))?.backgroundView = r == row ? Self.rowFill(PointerChrome.hoverFill) : nil
        }
    }

    /// The highest heading level in the outline (1 to 3).
    private var topLevel: Int { rows.map(\.level).min() ?? 1 }
    static let leadingInset: CGFloat = 20

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onSelect?(rows[indexPath.row].id)
    }

    /// The outline segment's icon (a heading and its indented sections), on the 20 pt box the drawn
    /// glyph had.
    static let outlineGlyph: UIImage = NibIcon.glyph("list.bullet.indent", pointSize: 16) ?? UIImage()
}

extension TextDocumentViewController {
    /// Scrolls so the heading sits just under the undo capsule; the caret and keyboard stay as they are.
    func scrollToHeading(_ id: String) {
        let s = textView.textStorage
        var target: Int?
        s.enumerateAttribute(.nibBlockID, in: NSRange(location: 0, length: s.length)) { v, r, stop in
            if v as? String == id { target = r.location; stop.pointee = true }
        }
        guard let target, let pos = textView.position(from: textView.beginningOfDocument, offset: target) else { return }
        // TextKit 2 lays out lazily: without this the caret rect of a heading far down is an estimate.
        if let tlm = textView.textLayoutManager, let cm = tlm.textContentManager,
           let end = cm.location(cm.documentRange.location, offsetBy: min(target + 1, s.length)),
           let range = NSTextRange(location: cm.documentRange.location, end: end) {
            tlm.ensureLayout(for: range)
        }
        let rect = textView.caretRect(for: pos)
        guard !rect.isNull, !rect.isInfinite else { return jumpToBlock(id) }
        let maxY = max(0, textView.contentSize.height - textView.bounds.height + textView.contentInset.bottom)
        // 64 pt: under the undo capsule (12 pt down, 44 pt tall), which otherwise covers the heading.
        // In window points: divided by the page view's scale in a narrow window.
        let y = min(max(0, rect.minY - 64 / pageScale), maxY)
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    }
}
