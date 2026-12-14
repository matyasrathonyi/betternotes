import UIKit
import NibFormat
import NibEditing

/// The sidebar Outlines tab: one row per item with a small
/// page thumbnail, the title (indented by level) and `p.N`. Tap goes to the page; a long press opens
/// Rename... and Delete. The sidebar's `...` menu holds Select Outlines, Add Page to
/// Outline..., View Options (Show Thumbnail, Show PDF Outline, Show Custom Outlines) and Sort by Page
/// Number. Select mode puts a circle before each row and a blue pencil after its
/// title; the sidebar header shows Select All, `Edit outlines` / `N Selected`, Delete and the check.
/// Items of an imported PDF's own outline are listed too and are read only.
final class OutlineListView: UIView, UITableViewDataSource, UITableViewDelegate,
                             UITableViewDragDelegate, UITableViewDropDelegate {
    weak var marks: NotebookMarks?
    /// Draws the small thumbnail of page `index` into a row.
    var thumbnail: ((_ index: Int, _ cell: OutlineCell) -> Void)?
    /// The notebook's pages with their paper (PDF outline items lead to PDF pages).
    var pageList: (() -> [(id: PageID, paper: Paper)])?
    /// Outlines of the notebook's imported PDFs, by asset path (read once per asset).
    var pdfOutlines: [String: [PDFOutlineItem]] = [:] { didSet { reload() } }
    var options = OutlineViewOptions.load() {
        didSet {
            options.save()
            reload()
        }
    }
    var currentPage: PageID?
    /// Select mode changed the selection: the sidebar header updates its count and Delete.
    var onSelectionChange: (() -> Void)?

    private(set) var rows: [OutlineListRow] = []
    private(set) var isSelecting = false
    private(set) var selected = Set<String>()
    let table = UITableView(frame: .zero, style: .plain)
    private let empty = UILabel()
    /// The empty outline's Line and wash drawing above the hint (decorative; the text document's sidebar shows the
    /// same drawing).
    private let emptyArt = InkStillView(asset: "editor-outline-empty", accessibilityLabel: "")
    /// The drawing's box: its aspect, small for the 375 pt sidebar.
    static let emptyArtSize = CGSize(width: 140, height: 108)

    override init(frame: CGRect) {
        super.init(frame: frame)
        table.backgroundColor = .clear
        table.separatorColor = EditorPalette.ink(0.1)
        table.separatorInset = .zero
        table.rowHeight = OutlineCell.height
        table.dataSource = self
        table.delegate = self
        table.dragDelegate = self
        table.dropDelegate = self
        table.dragInteractionEnabled = true
        table.accessibilityIdentifier = "sidebar.outline"
        table.register(OutlineCell.self, forCellReuseIdentifier: "row")
        table.tableFooterView = UIView()

        empty.text = "No outlines yet.\nUse Add Page to Outline in a page's menu."
        empty.textColor = EditorPalette.ink(0.55)
        empty.font = .preferredFont(forTextStyle: .subheadline)
        empty.numberOfLines = 0
        empty.textAlignment = .center
        empty.accessibilityIdentifier = "outline.empty"

        emptyArt.accessibilityIdentifier = "outline.emptyArt"
        for v in [table, emptyArt, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: topAnchor),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyArt.topAnchor.constraint(equalTo: topAnchor, constant: 32),
            emptyArt.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyArt.widthAnchor.constraint(equalToConstant: Self.emptyArtSize.width),
            emptyArt.heightAnchor.constraint(equalToConstant: Self.emptyArtSize.height),
            empty.topAnchor.constraint(equalTo: emptyArt.bottomAnchor, constant: 14),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func reload() {
        rows = OutlineList.rows(custom: marks?.outline ?? [], pdfOutlines: pdfOutlines,
                                pages: pageList?() ?? [], options: options)
        selected.formIntersection(rows.filter { $0.source == .custom }.map(\.id))
        empty.isHidden = !rows.isEmpty
        emptyArt.isHidden = empty.isHidden
        table.dragInteractionEnabled = !options.sortByPageNumber && !isSelecting && (marks?.isEditable ?? false)
        table.reloadData()
    }

    /// Custom rows that Select mode can select.
    var selectableIDs: [String] { rows.filter { $0.source == .custom }.map(\.id) }

    func setSelecting(_ on: Bool) {
        isSelecting = on
        selected.removeAll()
        reload()
        onSelectionChange?()
    }

    func selectAll(_ on: Bool) {
        selected = on ? Set(selectableIDs) : []
        for case let cell as OutlineCell in table.visibleCells { refreshSelection(cell) }
        onSelectionChange?()
    }

    /// Select mode > Delete: the selected custom items go (their children move up).
    func deleteSelected() {
        guard !selected.isEmpty else { return }
        marks?.delete(ids: selected)
        selected.removeAll()
        onSelectionChange?()
    }

    /// Page `index` has a new thumbnail or number: redraw its rows.
    func reloadRows(forPage id: PageID) {
        for case let cell as OutlineCell in table.visibleCells where cell.pageID == id {
            if let ip = table.indexPath(for: cell) { configure(cell, at: ip.row) }
        }
    }

    func updateCurrent(_ page: PageID?) {
        guard page != currentPage else { return }
        currentPage = page
        for case let cell as OutlineCell in table.visibleCells { cell.isCurrent = cell.pageID == page && !isSelecting }
    }

    // MARK: Data source

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! OutlineCell
        configure(cell, at: indexPath.row)
        return cell
    }

    private func configure(_ cell: OutlineCell, at i: Int) {
        guard rows.indices.contains(i), let marks else { return }
        let row = rows[i]
        let index = marks.index(of: row.pageId)
        cell.rowID = row.id
        cell.pageID = row.pageId
        cell.level = row.level
        cell.showsThumbnail = options.showThumbnail
        cell.titleLabel.text = row.title
        cell.pageLabel.text = index.map { "p.\($0 + 1)" } ?? ""
        cell.isCurrent = row.pageId == currentPage && !isSelecting
        cell.isSelecting = isSelecting
        cell.isEditableRow = row.source == .custom && marks.isEditable
        refreshSelection(cell)
        cell.onRename = { [weak self] id in self?.marks?.promptRename(id) }
        cell.accessibilityIdentifier = "outline.row.\(i)"
        cell.accessibilityLabel = "\(row.title), \(index.map { "page \($0 + 1)" } ?? "")"
        cell.setThumbnail(nil)
        if options.showThumbnail, let index { thumbnail?(index, cell) }
    }

    private func refreshSelection(_ cell: OutlineCell) {
        cell.isChosen = cell.rowID.map(selected.contains) ?? false
    }

    // MARK: Delegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard rows.indices.contains(indexPath.row), let marks else { return }
        let row = rows[indexPath.row]
        if isSelecting {
            guard row.source == .custom else { return }
            if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) }
            if let cell = tableView.cellForRow(at: indexPath) as? OutlineCell { refreshSelection(cell) }
            onSelectionChange?()
            return
        }
        guard let index = marks.index(of: row.pageId) else { return }
        marks.onShowPage?(index)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isSelecting, rows.indices.contains(indexPath.row), rows[indexPath.row].source == .custom else { return nil }
        let id = rows[indexPath.row].id
        return UIContextMenuConfiguration.nib(from: tableView, at: point, identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.marks?.itemMenu(id)
        }
    }

    // MARK: Drag to reorder

    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession,
                   at indexPath: IndexPath) -> [UIDragItem] {
        guard marks?.isEditable == true, !isSelecting, !options.sortByPageNumber, rows.indices.contains(indexPath.row),
              rows[indexPath.row].source == .custom else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = rows[indexPath.row].id
        return [item]
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession,
                   withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard session.localDragSession != nil, tableView.hasActiveDrag else {
            return UITableViewDropProposal(operation: .forbidden)
        }
        return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        guard let item = coordinator.items.first, let source = item.sourceIndexPath,
              let id = item.dragItem.localObject as? String else { return }
        let dest = coordinator.destinationIndexPath?.row ?? rows.count - 1
        guard dest != source.row else { return }
        // Where the row lands among the other custom rows: before the row that is there now, or at the end.
        var others = rows
        others.remove(at: source.row)
        let target = others[min(dest, others.count)...].first { $0.source == .custom }?.id
        marks?.move(id, before: target)
    }
}

/// One outline row, at 2x (sidebar 375 pt): 61.5 pt rows, a 36 by 46 thumbnail at
/// x 32, the title at x 82 (16 pt semibold), `p.N` 15 pt grey ending at x 333. Select mode: a
/// 21 pt circle centred at x 15 and a blue pencil 14 pt after the title.
final class OutlineCell: UITableViewCell {
    static let height: CGFloat = 61.5
    static let thumbBox = CGSize(width: 36, height: 46)

    let thumb = UIImageView()
    let titleLabel = UILabel()
    let pageLabel = UILabel()
    let disc = UIImageView()
    let pencil = UIButton(type: .system)
    var rowID: String?
    var pageID: PageID?
    var pageSize = Size.letter
    var level = 0 { didSet { setNeedsLayout() } }
    var showsThumbnail = true { didSet { thumb.isHidden = !showsThumbnail; setNeedsLayout() } }
    var isCurrent = false { didSet { updateBackground() } }
    var isSelecting = false { didSet { updateSelectionLook(); setNeedsLayout() } }
    var isChosen = false { didSet { updateSelectionLook() } }
    /// A custom item in an editable notebook (PDF outline items are read only).
    var isEditableRow = true { didSet { updateSelectionLook() } }
    var onRename: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = EditorPalette.ink(0.12)
        selectedBackgroundView = selected
        thumb.backgroundColor = .white
        thumb.contentMode = .scaleToFill
        thumb.layer.cornerRadius = 2
        thumb.clipsToBounds = true
        titleLabel.textColor = .label
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        pageLabel.textColor = EditorPalette.ink(0.5)
        pageLabel.font = .systemFont(ofSize: 15)
        pageLabel.textAlignment = .right
        disc.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 21, weight: .light)
        disc.contentMode = .center
        var p = UIButton.Configuration.plain()
        p.image = NibIcon.image("character.cursor.ibeam")
        p.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        p.baseForegroundColor = EditorPalette.currentPageRing
        p.contentInsets = .zero
        pencil.configuration = p
        pencil.accessibilityLabel = "Rename"
        pencil.addAction(UIAction { [weak self] _ in
            if let self, let id = rowID { onRename?(id) }
        }, for: .primaryActionTriggered)
        for v in [thumb, titleLabel, pageLabel, disc, pencil] { contentView.addSubview(v) }
        updateSelectionLook()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateBackground() {
        // No highlight for the current page's row; only a chosen row in Select mode.
        backgroundColor = isChosen && isSelecting ? EditorPalette.currentPageRing.withAlphaComponent(0.16) : .clear
    }

    private func updateSelectionLook() {
        disc.isHidden = !isSelecting
        pencil.isHidden = !isSelecting || !isEditableRow
        disc.image = NibIcon.image(isChosen ? "checkmark.circle.fill" : "circle")
        disc.tintColor = isChosen ? EditorPalette.currentPageRing : EditorPalette.ink(isEditableRow ? 0.55 : 0.2)
        titleLabel.alpha = isSelecting && !isEditableRow ? 0.4 : 1
        accessibilityValue = isSelecting && isChosen ? "selected" : nil
        pencil.accessibilityIdentifier = rowID.map { "outline.rename.\($0)" }
        updateBackground()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // In Select mode the circle's edge sits 8.5 pt in (centre x 19) and the row
        // moves 8 pt right, so circle and thumbnail are 10 pt apart; at x 15 the circle touched the
        // sidebar's edge and sat 4 pt from the thumbnail.
        let indent = CGFloat(level) * 20 + (isSelecting ? 8 : 0)
        let h = contentView.bounds.height
        disc.frame = CGRect(x: 19 - 13, y: (h - 26) / 2, width: 26, height: 26)
        let box = CGRect(x: 32 + indent, y: (h - Self.thumbBox.height) / 2, width: Self.thumbBox.width,
                         height: Self.thumbBox.height)
        let fit = ThumbnailGeometry.frame(page: pageSize, in: Self.thumbBox)
        thumb.frame = fit.offsetBy(dx: box.minX, dy: box.minY)
        pageLabel.frame = CGRect(x: contentView.bounds.width - 42 - 60, y: 0, width: 60, height: h)
        let x = showsThumbnail ? box.maxX + 14 : 32 + indent
        let maxTitle = max(0, pageLabel.frame.minX - 8 - x - (pencil.isHidden ? 0 : 32))
        let fitted = min(ceil(titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: h)).width), maxTitle)
        titleLabel.frame = CGRect(x: x, y: 0, width: fitted, height: h)
        pencil.frame = CGRect(x: titleLabel.frame.maxX + 6, y: (h - 32) / 2, width: 32, height: 32)
    }

    func setThumbnail(_ image: UIImage?) {
        thumb.image = image
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumb.image = nil
        pageID = nil
        rowID = nil
        isChosen = false
        // A reused cell kept hidden by the table must not answer to its old row's identifier.
        accessibilityIdentifier = nil
    }
}
