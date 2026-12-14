import UIKit
import NibFormat
import NibEditing

/// Saved pen styles in the pen popover: a `Saved Styles` section under Settings with a tile per
/// saved style (tap: that pen back, the popover stays open), `Save Current Style`, and `Edit Saved Styles`, a pushed
/// system list to delete and reorder them. Every change goes through the popover's change callback, so the editor and
/// the whiteboard both take it.
extension ToolPopoverController {
    /// Tiles per row of the Saved Styles grid.
    static let savedStyleColumns = 4

    func addSavedStylesSection() {
        stack.addArrangedSubview(section("Saved Styles"))
        let styles = state.savedPenStyles
        var tiles: [SavedStyleTile] = []
        if !styles.isEmpty {
            let grid = UIStackView()
            grid.axis = .vertical
            grid.spacing = 9
            for start in stride(from: 0, to: styles.count, by: Self.savedStyleColumns) {
                var row: [UIButton] = []
                for i in start..<min(start + Self.savedStyleColumns, styles.count) {
                    let style = styles[i]
                    let tile = SavedStyleTile(style: style, index: i, state: state) { [weak self] in
                        self?.change { $0 = $0.applying(style) }
                    }
                    tiles.append(tile)
                    row.append(tile)
                }
                // A short last row keeps the tiles' width: empty places fill it.
                while row.count < Self.savedStyleColumns {
                    let spacer = UIButton()
                    spacer.isUserInteractionEnabled = false
                    spacer.isAccessibilityElement = false
                    row.append(spacer)
                }
                grid.addArrangedSubview(tileCard(row))
            }
            stack.addArrangedSubview(grid)
        }
        let block = state.savePenStyleBlock
        var save = UIButton.Configuration.plain()
        var t = AttributedString("Save Current Style")
        t.font = .systemFont(ofSize: Self.rowFont)
        save.attributedTitle = t
        save.contentInsets = .zero
        let saveButton = UIButton(configuration: save, primaryAction: UIAction { [weak self] _ in
            guard let self, let saved = state.savingCurrentPenStyle() else { return }
            onChange?(saved)
        })
        saveButton.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseForegroundColor = b.isEnabled ? NibPalette.accentText : .tertiaryLabel
            b.configuration = c
        }
        saveButton.contentHorizontalAlignment = .leading
        saveButton.isEnabled = block == nil
        saveButton.accessibilityIdentifier = "pen.saveStyle"
        saveButton.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        var rows: [UIView] = [saveButton]
        if !styles.isEmpty {
            rows.append(drillRow(title: "Edit Saved Styles", id: "pen.savedStyles") { [weak self] in self?.push(.savedStyles) })
        }
        let saveCard = card(rows)
        stack.addArrangedSubview(saveCard)
        if let block {
            stack.setCustomSpacing(8, after: saveCard)
            let note = footnote(block == .alreadySaved
                ? "This pen is already saved."
                : "You have \(ToolState.maxSavedPenStyles) saved styles. Remove one to save another.")
            note.accessibilityIdentifier = "pen.saveStyle.note"
            stack.addArrangedSubview(note.padded(top: 0, bottom: 0, leading: 15, trailing: 15))
        }
        // The pen's width and colour change in place (`preview`): the selected tile follows, and the page is built
        // again when Save Current Style turns on or off (its footnote comes or goes).
        bind({ [weak self] s in
            guard let self else { return }
            if s.savePenStyleBlock != block { rebuild(); return }
            let selected = s.selectedPenStyleID
            for tile in tiles { tile.isChosen = tile.styleID == selected }
        }, neutral: { _ in })
    }

    /// Edit Saved Styles: a system list in editing mode, delete and drag to reorder.
    func buildSavedStylesPage() {
        title = "Saved Styles"
        let styles = state.savedPenStyles
        guard !styles.isEmpty else {
            // Identity drawings (panels lot): a pen over an empty tile, one list row tall, so the popover keeps the
            // height it had with one style when the last one is deleted.
            let picture = InkStillView(asset: "panels-saved-styles-empty", accessibilityLabel: "")
            picture.heightAnchor.constraint(equalToConstant: SavedStylesList.rowHeight).isActive = true
            stack.addArrangedSubview(picture)
            let note = footnote("No saved styles. Save Current Style in the pen menu adds one.")
            note.accessibilityIdentifier = "savedStyles.empty"
            // Measured at its padded width (15 pt each side), or the page fits one line and cuts the second off.
            note.preferredMaxLayoutWidth -= 30
            stack.addArrangedSubview(note.padded(top: 0, bottom: 0, leading: 15, trailing: 15))
            return
        }
        let list = SavedStylesList(styles: styles, state: state)
        list.onEdit = { [weak self] edit in
            // After the list's own update: the change rebuilds this page.
            DispatchQueue.main.async { self?.change(edit) }
        }
        stack.addArrangedSubview(list)
        stack.addArrangedSubview(footnote("Drag to reorder. The pen menu and the Pencil squeeze palette show them in this order."))
    }
}

/// One saved style in the pen popover: its picture on a white card, ringed when it is the current pen.
final class SavedStyleTile: UIButton {
    let styleID: UUID
    private let swatch = SavedStylePreview.Swatch()

    var isChosen: Bool = false {
        didSet { showChosen() }
    }

    private func showChosen() {
        swatch.edgeWidth = isChosen ? 2.5 : nil
        swatch.layer.borderColor = isChosen ? NibPalette.accent.cgColor : UIColor(white: 0, alpha: 0.15).cgColor
        accessibilityValue = isChosen ? "1" : "0"
        if isChosen { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
    }

    init(style: SavedPenStyle, index: Int, state: ToolState, action: @escaping () -> Void) {
        styleID = style.id
        super.init(frame: .zero)
        swatch.show(style, in: state)
        swatch.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swatch)
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor),
            swatch.trailingAnchor.constraint(equalTo: trailingAnchor),
            swatch.topAnchor.constraint(equalTo: topAnchor),
            swatch.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 46),
        ])
        addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        accessibilityIdentifier = "savedStyle.\(index)"
        accessibilityLabel = SavedStylePreview.label(style, in: state)
        isChosen = state.selectedPenStyleID == style.id
        showChosen()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet { swatch.alpha = isHighlighted ? 0.6 : 1 }
    }
}

/// Edit Saved Styles' list: `UICollectionView` with a list layout, always editing, a preview and a name per row,
/// the system delete and reorder. Its height fits its rows, inside the popover's scrolling page.
final class SavedStylesList: UIView {
    /// The preview (28 pt) with 16 pt above and below.
    static let rowHeight: CGFloat = 60
    static let imageSize = CGSize(width: 62, height: 28)
    /// A change to the saved styles (delete, reorder), applied to the popover's state.
    var onEdit: ((@escaping (inout ToolState) -> Void) -> Void)?

    private var styles: [SavedPenStyle]
    private let collection: UICollectionView
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!

    /// Reaches the list from the layout's swipe provider, which is made before the list exists.
    private final class Box { weak var list: SavedStylesList? }

    init(styles: [SavedPenStyle], state: ToolState) {
        self.styles = styles
        let box = Box()
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.backgroundColor = .clear
        config.separatorConfiguration.color = UIColor(white: 0.5, alpha: 0.25)
        config.trailingSwipeActionsConfigurationProvider = { path in
            guard let list = box.list, list.styles.indices.contains(path.item) else { return nil }
            let id = list.styles[path.item].id
            let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak list] _, _, done in
                list?.delete(id)
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [delete])
        }
        collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        super.init(frame: .zero)
        box.list = self
        backgroundColor = PopoverPage.cardColor
        layer.cornerRadius = PopoverPage.cardCorner
        layer.cornerCurve = .continuous
        clipsToBounds = true
        collection.backgroundColor = .clear
        collection.isScrollEnabled = false
        collection.accessibilityIdentifier = "savedStyles.list"
        collection.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collection)
        NSLayoutConstraint.activate([
            collection.leadingAnchor.constraint(equalTo: leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: trailingAnchor),
            collection.topAnchor.constraint(equalTo: topAnchor),
            collection.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.rowHeight * CGFloat(styles.count)),
        ])
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, UUID> { [weak self] cell, path, id in
            guard let self, let style = self.styles.first(where: { $0.id == id }) else { return }
            var content = UIListContentConfiguration.cell()
            content.image = SavedStylePreview.cardImage(style, in: state, size: Self.imageSize)
            content.imageProperties.reservedLayoutSize = Self.imageSize
            content.imageProperties.maximumSize = Self.imageSize
            content.text = SavedStylePreview.label(style, in: state)
            content.textProperties.font = .systemFont(ofSize: 14)
            content.textProperties.numberOfLines = 1
            content.textProperties.adjustsFontSizeToFitWidth = true
            content.textProperties.minimumScaleFactor = 0.8
            let v = (Self.rowHeight - Self.imageSize.height) / 2
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: v, leading: 0, bottom: v, trailing: 0)
            cell.contentConfiguration = content
            cell.backgroundConfiguration = .clear()
            cell.accessories = [.delete(displayed: .always), .reorder(displayed: .always)]
            cell.accessibilityIdentifier = "savedStyles.row.\(path.item)"
        }
        dataSource = UICollectionViewDiffableDataSource<Int, UUID>(collectionView: collection) { view, path, id in
            view.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        dataSource.reorderingHandlers.canReorderItem = { _ in true }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let byID = Dictionary(uniqueKeysWithValues: self.styles.map { ($0.id, $0) })
            self.styles = transaction.finalSnapshot.itemIdentifiers.compactMap { byID[$0] }
            let order = self.styles.map(\.id)
            onEdit? { s in
                let mine = Dictionary(uniqueKeysWithValues: s.savedPenStyles.map { ($0.id, $0) })
                s.savedPenStyles = order.compactMap { mine[$0] }
            }
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(styles.map(\.id))
        dataSource.apply(snapshot, animatingDifferences: false)
        collection.isEditing = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func delete(_ id: UUID) {
        styles.removeAll { $0.id == id }
        var snapshot = dataSource.snapshot()
        snapshot.deleteItems([id])
        dataSource.apply(snapshot, animatingDifferences: true)
        onEdit? { $0 = $0.removingPenStyle(id: id) }
    }
}
