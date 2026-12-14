import UIKit
import NibEditing

/// A command menu at macOS menu density for pointer-first devices (`InputStyleMode`): rows the height of a macOS menu
/// row, one selected row filled with the accent colour, moved by hover and by the arrow keys of the owner, picked by
/// a click or Return. It never takes first responder, so the text view keeps typing into the query
/// (`CommandMenuModel`). No arrow, no inset cards, no focus ring. The owner places it (`frame`) and forwards keys.
/// Its rows are the app's menu rows (`PointerMenuRowView`, shared with `PointerMenu`).
final class PointerMenuView: UIView {
    private(set) var model: CommandMenuModel
    let metrics: MenuMetrics
    var onPick: ((CommandMenuModel.Index) -> Void)?

    private let icon: (CommandMenuModel.Index) -> UIImage?
    private let identifier: (CommandMenuModel.Index) -> String
    private let scroll = UIScrollView()
    private let content = UIView()
    private var rowViews: [CommandMenuModel.Index: PointerMenuRowView] = [:]
    /// Width of the menu (the owner may use it to place it).
    let width: CGFloat

    init(model: CommandMenuModel, metrics: MenuMetrics = InputStyleMode.style.menu, width: CGFloat, background: UIColor,
         icon: @escaping (CommandMenuModel.Index) -> UIImage?, identifier: @escaping (CommandMenuModel.Index) -> String) {
        self.model = model
        self.metrics = metrics
        self.width = width
        self.icon = icon
        self.identifier = identifier
        super.init(frame: .zero)
        backgroundColor = background
        layer.cornerRadius = metrics.corner
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 6)
        scroll.layer.cornerRadius = metrics.corner
        scroll.layer.cornerCurve = .continuous
        scroll.clipsToBounds = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        addSubview(scroll)
        scroll.addSubview(content)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(click(_:))))
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    /// The height of all shown rows and headers.
    var contentHeight: CGFloat {
        metrics.height(sections: model.shown.map { (showsHeader($0.section), $0.rows.count) })
    }

    /// Section titles show while nothing is typed; an untitled section (a completion list) has none.
    private func showsHeader(_ section: Int) -> Bool { model.showsHeaders && !model.sections[section].title.isEmpty }

    /// The leading edge of row titles, from the menu's left edge (the owner lines titles up with the typed text).
    var titleInset: CGFloat { metrics.inset + Self.rowPadding + Self.iconWidth + Self.iconGap }

    static let rowPadding = PointerMenuRowView.padding
    static let iconWidth = PointerMenuRowView.iconWidth
    static let iconGap = PointerMenuRowView.iconGap

    // MARK: Model

    func setQuery(_ text: String) {
        guard text != model.query else { return }
        model.setQuery(text)
        rebuild()
    }

    /// New rows (a completion list whose matches come from elsewhere): the first row is selected.
    func setModel(_ new: CommandMenuModel) {
        model = new
        rebuild()
    }

    func move(_ step: Int) {
        model.move(step)
        updateSelection()
        revealSelection()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        scroll.contentSize = content.frame.size
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: metrics.corner).cgPath
    }

    private func rebuild() {
        content.subviews.forEach { $0.removeFromSuperview() }
        rowViews = [:]
        var y = metrics.inset
        for shown in model.shown {
            if showsHeader(shown.section) {
                let header = UILabel(frame: CGRect(x: metrics.inset + Self.rowPadding, y: y, width: width - 2 * (metrics.inset + Self.rowPadding),
                                                   height: metrics.headerHeight))
                header.text = model.sections[shown.section].title
                header.font = .systemFont(ofSize: metrics.headerSize, weight: .semibold)
                header.textColor = .secondaryLabel
                content.addSubview(header)
                y += metrics.headerHeight
            }
            for index in shown.rows {
                let row = model.row(index)
                let view = PointerMenuRowView(frame: CGRect(x: metrics.inset, y: y, width: width - 2 * metrics.inset, height: metrics.rowHeight),
                                              title: row.title, image: icon(index), enabled: row.enabled, metrics: metrics)
                view.accessibilityIdentifier = identifier(index)
                content.addSubview(view)
                rowViews[index] = view
                y += metrics.rowHeight
            }
        }
        updateSelection()
        setNeedsLayout()
        scroll.contentOffset = .zero
    }

    private func updateSelection() {
        for (index, view) in rowViews { view.isHighlighted = index == model.selected }
    }

    private func revealSelection() {
        guard let index = model.selected, let view = rowViews[index] else { return }
        layoutIfNeeded()
        scroll.scrollRectToVisible(view.frame.insetBy(dx: 0, dy: -metrics.inset), animated: false)
    }

    // MARK: Pointer

    private func index(at point: CGPoint) -> CommandMenuModel.Index? {
        let p = convert(point, to: content)
        return rowViews.first { $0.value.frame.contains(p) }?.key
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed, let i = index(at: g.location(in: self)) else { return }
        model.select(i)
        updateSelection()
    }

    @objc private func click(_ g: UITapGestureRecognizer) {
        guard let i = index(at: g.location(in: self)), model.row(i).enabled else { return }
        model.select(i)
        updateSelection()
        onPick?(i)
    }
}
