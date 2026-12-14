import UIKit
import NibFormat
import NibEditing

/// What the page grid needs from the notebook editor (`EditorViewController+PageGrid`).
@MainActor
protocol PageGridHost: AnyObject {
    var gridPages: [EditorPage] { get }
    var gridCurrentPage: Int { get }
    var gridCanEdit: Bool { get }
    var gridAssetRoot: URL? { get }
    var gridThumbnails: PageThumbnailCache { get }
    var gridUndoManager: UndoManager? { get }
    func gridRevision(of page: PageID) -> UInt64
    /// The grid shows page `index`: load its ink for the thumbnail.
    func gridNeedsPage(_ index: Int)
    func gridOpen(page index: Int)
    func gridReorder(_ order: [PageID], actionName: String)
    func gridDuplicate(_ ids: [PageID])
    func gridDelete(_ ids: [PageID])
    func gridClose()
}

/// The Mac notebook's page grid (an overview grid of pages for reordering by drag; Mac notebooks are a
/// reader and arranger). It covers the pages while it is open (View > Page
/// Grid, Control-Command-G, Escape closes it):
/// - a click selects a page, Shift-click a range, Command-click adds or removes one (`PageGridSelection`);
/// - the arrows move the selection, with Shift they extend it; Option-Command-Up and Down move the selected pages one
///   place earlier or later; Return or a double click opens a page; Delete and Command-Delete delete the selection;
///   Command-D duplicates it; Command-A selects every page; Command-Z undoes (each step is one undo step);
/// - dragging a page (or the selection it belongs to) and dropping it between others reorders the pages;
/// - a right click opens the page menu (Open, Duplicate, Move Earlier, Move Later, Delete).
/// Thumbnails come from the pages sidebar's cache; every change goes through the notebook session's undoable page
/// operations, so the sidebar, the pages and the file follow. Mac only (the iPad has its pages sidebar).
final class PageGridView: UIView, UICollectionViewDataSource, UICollectionViewDelegate,
                          UICollectionViewDragDelegate, UICollectionViewDropDelegate, UIGestureRecognizerDelegate {
    static let thumbWidth: CGFloat = 150
    static let thumbHeight: CGFloat = 200
    private static let labelHeight: CGFloat = 22

    weak var host: PageGridHost?
    private(set) var selection = PageGridSelection()
    /// The page ids as last shown, so the selection follows the same pages through a change (`reload`).
    private var shownIDs: [PageID] = []
    /// A one-page drop is moving its cell: the page list change it makes does not reload the cells under it.
    private var isApplyingDrop = false

    private let header = UIView()
    private let titleLabel = UILabel()
    /// The pages sidebar's violet Done capsule.
    private let doneButton = PagesSidebar.doneCapsule()
    let collection: UICollectionView
    private let layout = UICollectionViewFlowLayout()

    init(host: PageGridHost) {
        self.host = host
        layout.itemSize = CGSize(width: Self.thumbWidth, height: Self.thumbHeight + Self.labelHeight)
        layout.minimumInteritemSpacing = 24
        layout.minimumLineSpacing = 28
        layout.sectionInset = UIEdgeInsets(top: 20, left: 28, bottom: 28, right: 28)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        accessibilityIdentifier = "pagegrid"
        // The app's violet for the selection ring and the selected page numbers.
        tintColor = NibPalette.accent
        backgroundColor = .systemGroupedBackground
        collection.backgroundColor = .clear
        collection.register(PageGridCell.self, forCellWithReuseIdentifier: PageGridCell.reuse)
        collection.dataSource = self
        collection.delegate = self
        collection.dragDelegate = self
        collection.dropDelegate = self
        collection.dragInteractionEnabled = true
        collection.reorderingCadence = .immediate
        // The grid's own clicks decide the selection (Shift and Command), not UIKit's.
        collection.allowsSelection = false
        collection.accessibilityIdentifier = "pagegrid.collection"
        // The arrows are the grid's own (`pressesBegan`): no keyboard focus moving between cells.
        collection.allowsFocus = false
        collection.allowsKeyboardScrolling = false

        let click = UITapGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delegate = self
        collection.addGestureRecognizer(click)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = self
        collection.addGestureRecognizer(double)

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.accessibilityIdentifier = "pagegrid.title"
        doneButton.accessibilityIdentifier = "pagegrid.done"
        doneButton.addTarget(self, action: #selector(doneTapped), for: .primaryActionTriggered)
        for v in [header, collection, titleLabel, doneButton] as [UIView] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(collection)
        addSubview(header)
        header.addSubview(titleLabel)
        header.addSubview(doneButton)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 56),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 28),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24),
            doneButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            doneButton.heightAnchor.constraint(equalToConstant: 34),
            collection.topAnchor.constraint(equalTo: header.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Data

    private var pages: [EditorPage] { host?.gridPages ?? [] }

    /// Opens on the current page, selected and scrolled into view.
    func showCurrent() {
        reload()
        guard let host, pages.indices.contains(host.gridCurrentPage) else { return }
        selection.click(host.gridCurrentPage, shift: false, command: false)
        applySelection()
        collection.layoutIfNeeded()
        collection.scrollToItem(at: IndexPath(item: host.gridCurrentPage, section: 0), at: .centeredVertically, animated: false)
    }

    /// The page list changed (a move, a delete, a duplicate, an undo, another device): the same pages stay selected.
    func reload() {
        let ids = pages.map(\.id)
        // Under a one-page drop's cell move only the reorder it made is left alone; any other change reloads.
        let reorderOnly = ids.count == shownIDs.count && Set(ids) == Set(shownIDs)
        if ids != shownIDs {
            selection.follow(from: shownIDs, to: ids)
            shownIDs = ids
        }
        titleLabel.text = ids.count == 1 ? "1 Page" : "\(ids.count) Pages"
        if !(isApplyingDrop && reorderOnly) { collection.reloadData() }
    }

    /// One page's ink or thumbnail changed.
    func reloadPage(_ index: Int) {
        guard pages.indices.contains(index), shownIDs.indices.contains(index), shownIDs[index] == pages[index].id else {
            return reload()
        }
        if let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) as? PageGridCell {
            configure(cell, index)
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { pages.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PageGridCell.reuse, for: indexPath) as! PageGridCell
        configure(cell, indexPath.item)
        return cell
    }

    private func configure(_ cell: PageGridCell, _ index: Int) {
        guard let host, pages.indices.contains(index) else { return }
        let page = pages[index]
        cell.pageID = page.id
        cell.label.text = "\(index + 1)"
        cell.accessibilityIdentifier = "pagegrid.page.\(index)"
        cell.accessibilityLabel = "Page \(index + 1)"
        cell.isChosen = selection.selected.contains(index)
        cell.pageAspect = page.size.w > 0 ? CGFloat(page.size.h / page.size.w) : 1.3
        let key = ThumbnailKey(page: page.id, revision: host.gridRevision(of: page.id),
                               pixelWidth: ThumbnailKey.pixelWidth(pointWidth: Self.thumbWidth,
                                                                   screenScale: traitCollection.displayScale))
        let thumbnails = host.gridThumbnails
        if let image = thumbnails.image(for: key) { return cell.setImage(image) }
        cell.setImage(thumbnails.placeholder(for: page.id))
        if page.ink == nil {
            if page.state == .notLoaded { host.gridNeedsPage(index) }
            if page.state == .notLoaded || page.isLoading { return }
        }
        let id = page.id
        thumbnails.request(key, paper: page.paper, size: page.size, rotation: page.rotation, drawing: page.ink,
                           objects: page.objects, assetRoot: host.gridAssetRoot, stillWanted: { [weak cell] in
            cell?.pageID == id
        }) { [weak self] key, image in
            guard let self else { return }
            for case let c as PageGridCell in collection.visibleCells where c.pageID == key.page { c.setImage(image) }
        }
    }

    private func applySelection() {
        for case let cell as PageGridCell in collection.visibleCells {
            guard let ip = collection.indexPath(for: cell) else { continue }
            cell.isChosen = selection.selected.contains(ip.item)
        }
    }

    private var selectedIDs: [PageID] {
        selection.ordered.compactMap { pages.indices.contains($0) ? pages[$0].id : nil }
    }

    // MARK: Pointer

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The first click selects at once; the second of a double click opens (Finder).
        true
    }

    @objc private func clicked(_ g: UITapGestureRecognizer) {
        becomeFirstResponder()
        guard let ip = collection.indexPathForItem(at: g.location(in: collection)) else {
            // A click between pages clears the selection, as in Finder.
            if !g.modifierFlags.contains(.shift), !g.modifierFlags.contains(.command) {
                selection.clear()
                applySelection()
            }
            return
        }
        selection.click(ip.item, shift: g.modifierFlags.contains(.shift), command: g.modifierFlags.contains(.command))
        applySelection()
    }

    @objc private func doubleClicked(_ g: UITapGestureRecognizer) {
        guard let ip = collection.indexPathForItem(at: g.location(in: collection)) else { return }
        host?.gridOpen(page: ip.item)
    }

    @objc private func doneTapped() { host?.gridClose() }

    // MARK: Keys

    override var canBecomeFirstResponder: Bool { true }

    override var undoManager: UndoManager? { host?.gridUndoManager }

    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, _ mods: UIKeyModifierFlags = [], _ action: Selector, _ title: String? = nil) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: mods, action: action)
            if let title { c.discoverabilityTitle = title }
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        return [
            key(UIKeyCommand.inputUpArrow, [.command, .alternate], #selector(moveEarlierKey), "Move Pages Earlier"),
            key(UIKeyCommand.inputDownArrow, [.command, .alternate], #selector(moveLaterKey), "Move Pages Later"),
            key("\r", [], #selector(openKey), "Open Page"),
            key(UIKeyCommand.inputDelete, [], #selector(deleteKey), "Delete Pages"),
            key(UIKeyCommand.inputDelete, .command, #selector(deleteKey)),
            key(UIKeyCommand.inputEscape, [], #selector(doneTapped), "Close Page Grid"),
        ]
    }

    /// How many pages one row holds now (the up and down arrows move by a row).
    private var columns: Int {
        let width = collection.bounds.width - layout.sectionInset.left - layout.sectionInset.right
        return max(1, Int((width + layout.minimumInteritemSpacing) / (Self.thumbWidth + layout.minimumInteritemSpacing)))
    }

    /// The arrows, with or without Shift, as presses: plain arrow key commands lost to the presses the notebook
    /// editor behind takes for turning pages (`readerPageKey`), so the grid takes them first here.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty {
            let delta: Int? = switch key.keyCode {
            case .keyboardLeftArrow: -1
            case .keyboardRightArrow: 1
            case .keyboardUpArrow: -columns
            case .keyboardDownArrow: columns
            default: nil
            }
            if let delta { return arrow(delta, extend: key.modifierFlags.contains(.shift)) }
        }
        super.pressesBegan(presses, with: event)
    }

    private func arrow(_ delta: Int, extend: Bool) {
        selection.move(by: delta, extend: extend, count: pages.count)
        applySelection()
        if let f = selection.focus {
            collection.scrollToItem(at: IndexPath(item: f, section: 0), at: [], animated: true)
        }
    }

    @objc private func moveEarlierKey() { nudge(-1) }
    @objc private func moveLaterKey() { nudge(1) }

    private func nudge(_ delta: Int) {
        guard let host, host.gridCanEdit, !selection.selected.isEmpty else { return }
        let ids = pages.map(\.id)
        let order = PageReorder.nudge(ids, moving: Set(selectedIDs), by: delta)
        guard order != ids else { return }
        host.gridReorder(order, actionName: selection.selected.count == 1 ? "Move Page" : "Move Pages")
        if let f = selection.focus { collection.scrollToItem(at: IndexPath(item: f, section: 0), at: [], animated: true) }
    }

    @objc private func openKey() {
        guard let f = selection.focus ?? selection.ordered.first else { return }
        host?.gridOpen(page: f)
    }

    @objc private func deleteKey() { deleteSelection() }

    func deleteSelection() {
        guard let host, host.gridCanEdit else { return }
        let ids = selectedIDs
        guard !ids.isEmpty, ids.count < pages.count else { return }
        host.gridDelete(ids)
    }

    func duplicateSelection() {
        guard let host, host.gridCanEdit, !selectedIDs.isEmpty else { return }
        host.gridDuplicate(selectedIDs)
    }

    var canDelete: Bool { (host?.gridCanEdit ?? false) && !selection.selected.isEmpty && selection.selected.count < pages.count }
    var canDuplicate: Bool { (host?.gridCanEdit ?? false) && !selection.selected.isEmpty }

    override func selectAll(_ sender: Any?) {
        selection.selectAll(count: pages.count)
        applySelection()
    }

    /// The Edit menu's actions stop here while the grid is open: they never reach an object on the page behind it.
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        let edit = [#selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:)), #selector(delete(_:)),
                    #selector(selectAll(_:))]
        if edit.contains(action) { return canPerformAction(action, withSender: sender) ? self : nil }
        return super.target(forAction: action, withSender: sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(selectAll(_:)) { return !pages.isEmpty }
        if action == #selector(delete(_:)) { return canDelete }
        if [#selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:))].contains(action) { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Edit > Delete.
    override func delete(_ sender: Any?) { deleteSelection() }

    // MARK: Right click

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let ip = indexPaths.first else { return nil }
        if !selection.selected.contains(ip.item) {
            selection.click(ip.item, shift: false, command: false)
            applySelection()
        }
        let editable = host?.gridCanEdit ?? false
        // The Mac's own menu (`PointerMenu`), as the pages sidebar's.
        return UIContextMenuConfiguration.nib(from: collectionView, at: point, identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let several = selection.selected.count > 1
            let first = selection.ordered.first ?? ip.item, last = selection.ordered.last ?? ip.item
            let id = pages.indices.contains(ip.item) ? pages[ip.item].id : nil
            let open = UIAction(title: "Open Page", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                // The page by id: the list may have changed while the menu was open.
                guard let self, let id, let i = pages.firstIndex(where: { $0.id == id }) else { return }
                host?.gridOpen(page: i)
            }
            open.accessibilityIdentifier = "pagegrid.menu.open"
            func editing(_ title: String, _ symbol: String, _ id: String, enabled: Bool,
                         destructive: Bool = false, _ run: @escaping @MainActor @Sendable () -> Void) -> UIAction {
                var attributes: UIMenuElement.Attributes = []
                if !(enabled && editable) { attributes.insert(.disabled) }
                if destructive { attributes.insert(.destructive) }
                let a = UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in run() }
                a.accessibilityIdentifier = "pagegrid.menu.\(id)"
                return a
            }
            return UIMenu(children: [
                open,
                UIMenu(options: .displayInline, children: [
                    editing(several ? "Duplicate Pages" : "Duplicate Page", "plus.square.on.square", "duplicate",
                            enabled: true) { [weak self] in self?.duplicateSelection() },
                    editing("Move Earlier", "arrow.left", "earlier", enabled: first > 0) { [weak self] in self?.nudge(-1) },
                    editing("Move Later", "arrow.right", "later", enabled: last < pages.count - 1) { [weak self] in self?.nudge(1) },
                ]),
                UIMenu(options: .displayInline, children: [
                    editing(several ? "Delete Pages" : "Delete Page", "trash", "delete",
                            enabled: canDelete, destructive: true) { [weak self] in self?.deleteSelection() },
                ]),
            ])
        }
    }

    // MARK: Drag to reorder

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard host?.gridCanEdit == true, pages.indices.contains(indexPath.item) else { return [] }
        // A page outside the selection is dragged alone (and becomes the selection), as in Finder.
        if !selection.selected.contains(indexPath.item) {
            selection.click(indexPath.item, shift: false, command: false)
            applySelection()
        }
        // The dragged page first, then the rest of the selection, so its preview leads.
        let others = selection.ordered.filter { $0 != indexPath.item }
        return ([indexPath.item] + others).map { i in
            let item = UIDragItem(itemProvider: NSItemProvider())
            item.localObject = pages[i].id
            return item
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        // Only this grid's own pages; files and other drags are not taken here.
        guard session.localDragSession != nil, session.items.allSatisfy({ $0.localObject is PageID }) else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        // One page: the collection view opens a gap where it will land. Several: it does not finish a gap drop with
        // more than one item, so they drop as a block before the page nearest the pointer (`insertionIndex`).
        return UICollectionViewDropProposal(operation: .move,
                                            intent: session.items.count == 1 ? .insertAtDestinationIndexPath : .unspecified)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let host, host.gridCanEdit else { return }
        let moving = Set(coordinator.items.compactMap { $0.dragItem.localObject as? PageID })
        guard !moving.isEmpty else { return }
        let ids = pages.map(\.id)
        let order: [PageID]
        if moving.count == 1 {
            // The destination counts the dragged page out (it is where the page lands); nothing under the pointer:
            // after the last page.
            order = PageReorder.order(ids, moving: moving, insertingAt: coordinator.destinationIndexPath?.item ?? ids.count)
        } else {
            order = PageReorder.order(ids, moving: moving, before: insertionIndex(at: coordinator.session.location(in: collectionView)))
        }
        guard order != ids else { return }
        if moving.count == 1, let item = coordinator.items.first, let source = item.sourceIndexPath,
           let id = moving.first, let to = order.firstIndex(of: id),
           // The cells still show this list and the page is where the drag began: otherwise just reload.
           shownIDs == ids, ids.firstIndex(of: id) == source.item {
            // As the pages sidebar does: the cell moves to where the page went, then the drop ends there (a reload
            // under a gap drop is not shown until the drop is over).
            let dest = IndexPath(item: to, section: 0)
            isApplyingDrop = true
            host.gridReorder(order, actionName: "Move Page")
            collectionView.performBatchUpdates {
                collectionView.moveItem(at: source, to: dest)
            } completion: { [weak self] _ in
                guard let self else { return }
                isApplyingDrop = false
                reload()
                // A reload inside the drop is not shown: the moved cells keep their numbers until configured again.
                reconfigureVisible()
            }
            coordinator.drop(item.dragItem, toItemAt: dest)
        } else {
            host.gridReorder(order, actionName: moving.count == 1 ? "Move Page" : "Move Pages")
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) {
        // The numbers and selection rings as the pages are now, once the drop is over.
        DispatchQueue.main.async { [weak self] in self?.reconfigureVisible() }
    }

    private func reconfigureVisible() {
        for case let cell as PageGridCell in collection.visibleCells {
            if let ip = collection.indexPath(for: cell) { configure(cell, ip.item) }
        }
    }

    /// The visible cells' numbers in grid order (MacProbe `pagegrid`).
    var shownNumbers: [String] {
        collection.indexPathsForVisibleItems.sorted().compactMap {
            (collection.cellForItem(at: $0) as? PageGridCell)?.label.text
        }
    }

    /// The page a block drop at `point` goes before (no gap moves the pages during such a drag): the nearest page in
    /// the nearest row, or the one after it when the point is past its middle; `count` after the last.
    private func insertionIndex(at point: CGPoint) -> Int {
        let attributes = (0..<pages.count).compactMap { collection.layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
        guard let nearestRow = attributes.min(by: { abs($0.center.y - point.y) < abs($1.center.y - point.y) })?.center.y
        else { return pages.count }
        let row = attributes.filter { abs($0.center.y - nearestRow) < 1 }
        guard let target = row.min(by: { abs($0.center.x - point.x) < abs($1.center.x - point.x) }) else { return pages.count }
        return point.x > target.center.x ? target.indexPath.item + 1 : target.indexPath.item
    }
}

/// One page of the grid: the thumbnail on a sheet with a hairline edge, the selection ring and the page number.
final class PageGridCell: UICollectionViewCell {
    static let reuse = "PageGridCell"
    var pageID: PageID?
    let label = UILabel()
    private let imageView = UIImageView()
    private let ring = UIView()
    /// Height over width of the page, so the sheet has its shape before the image comes.
    var pageAspect: CGFloat = 1.3 { didSet { setNeedsLayout() } }
    var isChosen = false {
        didSet {
            ring.isHidden = !isChosen
            label.textColor = isChosen ? NibPalette.accentText : .secondaryLabel
            accessibilityTraits = isChosen ? [.button, .selected] : .button
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        imageView.layer.borderWidth = 1 / max(UIScreen.main.scale, 1)
        imageView.layer.borderColor = UIColor.separator.cgColor
        ring.isHidden = true
        ring.isUserInteractionEnabled = false
        ring.layer.borderWidth = 3
        ring.layer.cornerRadius = 4
        ring.layer.borderColor = NibPalette.accent.cgColor
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        contentView.addSubview(imageView)
        contentView.addSubview(ring)
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.image = nil
        pageID = nil
    }

    func setImage(_ image: UIImage?) { imageView.image = image }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        imageView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = CGRect(x: 0, y: 0, width: bounds.width, height: PageGridView.thumbHeight)
        // The sheet at the page's shape, centred in its box.
        var w = box.width, h = w * pageAspect
        if h > box.height { h = box.height; w = h / max(pageAspect, 0.01) }
        imageView.frame = CGRect(x: box.midX - w / 2, y: box.maxY - h, width: w, height: h)
        ring.frame = imageView.frame.insetBy(dx: -5, dy: -5)
        label.frame = CGRect(x: 0, y: box.maxY + 4, width: bounds.width, height: 18)
    }
}
