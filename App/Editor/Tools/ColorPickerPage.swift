import UIKit
import NibFormat
import NibEditing

/// The colour picker, built from native controls (Nib's own picker, not the
/// system one). Round `settings` left of the title, `Edit` (Presets)
/// or the eyedropper (Custom) right of it, segments `Presets` / `Custom` / `History`; Presets is
/// the 21 built-in colours plus the ones added; Custom is the 12 by 10 grid or the wheel, with
/// `Add to Presets`, the hex field and the wheel toggle. Used for the pen, pencil and highlighter
/// (`Pen Color`...) and, as `Change Color`, for lasso selections and text.
class ColorPickerPage: PopoverPage, UITextFieldDelegate {
    struct Model: Equatable {
        var current: RGBA
        var presets: [RGBA]
        var recents: [RGBA]
    }

    /// A colour was chosen. `final` is false while the wheel is dragged (apply it live, record it once).
    var onPick: ((_ color: RGBA, _ final: Bool) -> Void)?
    /// `Add to Presets`; nil hides the button.
    var onAddPreset: ((RGBA) -> Void)?
    /// Settings > `Restore color sets to original`; nil disables the settings button.
    var onRestore: (() -> Void)?
    /// Edit mode: remove the preset at this index (the built-in 21 come first and stay); nil
    /// disables `Edit`.
    var onRemovePreset: ((Int) -> Void)?
    /// Edit mode: move an added preset (indices count the built-in 21 first); nil, no reorder.
    var onMovePreset: ((Int, Int) -> Void)?
    /// The eyedropper; the picker closes and the next touch on the page picks a colour.
    var onDropper: (() -> Void)?
    /// Presets in Edit mode: no segments, `done` replaces the eyedropper.
    private var editingPresets = false
    private(set) var model: Model
    private let pageTitle: String
    private let showsDropper: Bool
    private(set) var colorTab = 0
    /// Wheel mode on the Custom colorTab, remembered for the session.
    private static var wheelMode = false
    private weak var hexField: UITextField?
    private weak var wheel: ColorWheelView?
    override var pageWidth: CGFloat { 411 }
    /// The segments start 8.5 pt higher than a caption-first page's content.
    override var stackMargins: NSDirectionalEdgeInsets {
        var m = super.stackMargins
        m.top = 9.5
        return m
    }

    init(title: String, model: Model, showsDropper: Bool = true) {
        self.pageTitle = title
        self.model = model
        self.showsDropper = showsDropper
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        title = pageTitle
        view.accessibilityIdentifier = "popover.color"
        super.viewDidLoad()
    }

    func update(_ new: Model) {
        guard new != model else { return }
        let old = model
        model = new
        // A new current colour (a swatch tap, a wheel drag or lift) shows in place; the page
        // rebuilt every row for it before. Rows change only when the presets, or the history on its tab, change.
        if !Self.oldRebuilds, !editingPresets, new.presets == old.presets, new.recents == old.recents || colorTab != 2 {
            grid?.show(current: new.current)
            if let wheel, !wheel.isTracking { wheel.set(new.current) }
            if let hexField, !hexField.isEditing { hexField.text = ColorPalette.hexField(new.current) }
            if let add = addPresetButton {
                add.configuration?.image = Self.addPresetGlyph(new.current.uiColor)
                add.isEnabled = !new.presets.contains(new.current)
            }
            #if DEBUG
            PopoverProbe.inPlace += 1
            #endif
            return
        }
        // While the wheel is dragged only its swatch follows; a rebuild would end the drag.
        if let wheel, wheel.isTracking { return }
        rebuild()
    }

    /// The swatch grid and the Add to Presets button as built (in-place updates).
    private weak var grid: SwatchGridView?
    private weak var addPresetButton: UIButton?

    override func build() {
        if editingPresets { return buildEditing() }
        // Header buttons: Settings, Edit and the eyedropper.
        navigationItem.leftBarButtonItem = roundBarItem(
            symbol: "sliders", id: "color.settings", label: "Settings", canvas: true,
            action: onRestore == nil ? nil : { [weak self] in self?.pushSettings() })
        switch colorTab {
        case 0: navigationItem.rightBarButtonItem = roundBarItem(
            symbol: nil, title: "Edit", id: "color.edit", label: "Edit",
            action: onRemovePreset == nil ? nil : { [weak self] in
                self?.editingPresets = true
                self?.rebuild()
            })
        case 1 where showsDropper:
            navigationItem.rightBarButtonItem = roundBarItem(
                symbol: "eyedropper", id: "color.dropper", label: "Eyedropper",
                action: onDropper == nil ? nil : { [weak self] in
                    guard let self else { return }
                    let action = onDropper
                    PopoverMotion.dismiss(self) { action?() }
                })
        default: navigationItem.rightBarButtonItem = nil
        }
        let tabs = UISegmentedControl(items: ["Presets", "Custom", "History"])
        tabs.selectedSegmentIndex = colorTab
        tabs.accessibilityIdentifier = "color.tabs"
        tabs.addAction(UIAction { [weak self, weak tabs] _ in
            guard let self, let tabs else { return }
            colorTab = tabs.selectedSegmentIndex
            rebuild()
        }, for: .valueChanged)
        // 11.5 pt labels, 33 pt tall, 24 pt in from the popover's edges.
        let segmentFont = UIFont.systemFont(ofSize: PopoverMetrics.segmentFont, weight: .medium)
        tabs.setTitleTextAttributes([.font: segmentFont], for: .normal)
        tabs.setTitleTextAttributes([.font: segmentFont], for: .selected)
        tabs.heightAnchor.constraint(equalToConstant: PopoverMetrics.segmentHeight).isActive = true
        let tabsRow = tabs.padded(top: 0, bottom: 0, leading: 8, trailing: 8)
        stack.addArrangedSubview(tabsRow)
        stack.setCustomSpacing(20, after: tabsRow)
        switch colorTab {
        case 0:
            let grid = SwatchGridView(colors: model.presets, columns: ColorPalette.presetColumns, style: .round,
                                      current: model.current, idPrefix: "color.preset", addButton: true)
            grid.onPick = { [weak self] c in self?.onPick?(c, true) }
            self.grid = grid
            grid.onAdd = { [weak self] in
                // The dashed Add: pick a colour on Custom, then Add to Presets.
                self?.colorTab = 1
                self?.rebuild()
            }
            stack.addArrangedSubview(grid)
        case 1:
            if Self.wheelMode {
                let wheel = ColorWheelView()
                wheel.set(model.current)
                wheel.onChange = { [weak self] c, ended in
                    self?.hexField?.text = ColorPalette.hexField(c)
                    self?.onPick?(c, ended)
                }
                self.wheel = wheel
                let holder = UIView()
                wheel.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(wheel)
                NSLayoutConstraint.activate([
                    wheel.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                    wheel.topAnchor.constraint(equalTo: holder.topAnchor),
                    wheel.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    wheel.widthAnchor.constraint(equalToConstant: 220),
                    wheel.heightAnchor.constraint(equalToConstant: 220),
                ])
                stack.addArrangedSubview(holder)
            } else {
                let grid = SwatchGridView(colors: ColorPalette.customGrid.flatMap { $0 }, columns: ColorPalette.customColumns,
                                          style: .square, current: model.current, idPrefix: "color.custom")
                grid.onPick = { [weak self] c in self?.onPick?(c, true) }
                self.grid = grid
                let holder = UIView()
                grid.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(grid)
                NSLayoutConstraint.activate([
                    grid.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                    grid.topAnchor.constraint(equalTo: holder.topAnchor),
                    grid.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                ])
                stack.addArrangedSubview(holder)
            }
            // The footer's centre 42 pt under the grid, the popover's end 41.5 pt under it.
            if let grid = stack.arrangedSubviews.last { stack.setCustomSpacing(21, after: grid) }
            stack.addArrangedSubview(customFooter())
        default:
            if model.recents.isEmpty {
                // A 12 pt caption 15 pt under the segments, the popover ending 14 pt under it.
                let empty = footnote("The last used colors will be shown here")
                empty.font = .systemFont(ofSize: PopoverMetrics.emptyCaptionFont)
                empty.textAlignment = .center
                stack.setCustomSpacing(12, after: tabsRow)
                empty.accessibilityIdentifier = "color.historyEmpty"
                stack.addArrangedSubview(empty)
            } else {
                let grid = SwatchGridView(colors: model.recents, columns: ColorPalette.presetColumns, style: .round,
                                          current: model.current, idPrefix: "color.recent")
                grid.onPick = { [weak self] c in self?.onPick?(c, true) }
                self.grid = grid
                stack.addArrangedSubview(grid)
            }
        }
    }

    // MARK: Edit mode

    /// The presets as a grid ending in Add; `settings` and the segments go, a blue round `done`
    /// check closes it. The built-in 21 colours stay; the ones added with `Add to Presets` carry a
    /// red minus and go when tapped.
    private func buildEditing() {
        navigationItem.leftBarButtonItem = nil
        var done = UIButton.Configuration.filled()
        done.image = NibIcon.native("checkmark", configuration: UIImage.SymbolConfiguration(pointSize: 15))
        done.baseBackgroundColor = NibPalette.confirm
        done.baseForegroundColor = .white
        done.cornerStyle = .capsule
        done.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        let doneButton = UIButton(configuration: done, primaryAction: UIAction { [weak self] _ in
            self?.editingPresets = false
            self?.rebuild()
        })
        doneButton.accessibilityIdentifier = "color.done"
        doneButton.accessibilityLabel = "Done"
        let item = UIBarButtonItem(customView: doneButton)
        item.hidesSharedBackground = true
        navigationItem.rightBarButtonItem = item
        let builtIn = ColorPalette.presets.count
        // The edit grid has no check on the current colour
        // and no footnote under it.
        let grid = SwatchGridView(colors: model.presets, columns: ColorPalette.presetColumns, style: .round,
                                  current: nil, idPrefix: "color.preset", addButton: true,
                                  removable: Set(builtIn..<max(builtIn, model.presets.count)))
        grid.onPickIndex = { [weak self] i in
            guard let self, i >= builtIn else { return }
            onRemovePreset?(i)
        }
        if let move = onMovePreset { grid.onMove = { from, to in move(from, to) } }
        grid.onAdd = { [weak self] in
            self?.editingPresets = false
            self?.colorTab = 1
            self?.rebuild()
        }
        // The first row's centre sits 73 pt under the title's (it was 65).
        stack.addArrangedSubview(grid.padded(top: 8, bottom: 0))
    }

    // MARK: Settings

    private func pushSettings() {
        let page = ColorSettingsPage()
        // The popover keeps the picker's height;
        // fitted to its one row it shrank by about 200 pt as the page slid in.
        page.keptHeight = contentHeight
        page.onRestore = { [weak self, weak page] in
            let alert = UIAlertController(title: "Restore Color Sets?",
                                          message: "Every tool's colour slots go back to the original colours, and the colours you added to Presets are removed.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Restore", style: .destructive) { _ in
                self?.onRestore?()
                page?.navigationController?.popViewController(animated: true)
            })
            page?.present(alert, animated: true)
        }
        navigationController?.pushViewController(page, animated: true)
    }

    /// `Add to Presets`, the `HEX` field and the `Color wheel mode` toggle.
    private func customFooter() -> UIView {
        var items: [UIView] = []
        if onAddPreset != nil {
            var config = UIButton.Configuration.plain()
            config.image = Self.addPresetGlyph(model.current.uiColor)
            var t = AttributedString("Add to Presets")
            // 12 pt (158 px against 198 at 15 pt).
            t.font = .systemFont(ofSize: 12)
            config.attributedTitle = t
            config.imagePadding = 8
            config.baseForegroundColor = .label
            config.contentInsets = .zero
            let already = model.presets.contains(model.current)
            let add = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                onAddPreset?(model.current)
            })
            add.isEnabled = !already
            add.accessibilityIdentifier = "color.addPreset"
            addPresetButton = add
            add.heightAnchor.constraint(equalToConstant: 45).isActive = true
            items.append(add)
        }
        items.append(UIView())
        let pill = UIView()
        pill.backgroundColor = Self.pillColor
        pill.layer.cornerRadius = 20.5
        let label = UILabel()
        label.text = "HEX"
        // The HEX pill is 105 by 41.5 with 11.5 pt text.
        label.font = .systemFont(ofSize: PopoverMetrics.segmentFont)
        label.textColor = .label
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        let field = UITextField()
        field.text = ColorPalette.hexField(model.current)
        field.font = .systemFont(ofSize: PopoverMetrics.segmentFont)
        field.textColor = .label
        field.autocapitalizationType = .allCharacters
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .done
        field.delegate = self
        field.accessibilityIdentifier = "color.hex"
        field.accessibilityLabel = "Hex colour"
        hexField = field
        let inner = UIStackView(arrangedSubviews: [label, field])
        inner.spacing = 6
        inner.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(inner)
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: 41.5),
            pill.widthAnchor.constraint(equalToConstant: 105),
            inner.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            inner.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
        items.append(pill)
        var config = UIButton.Configuration.plain()
        config.image = Self.wheelMode ? Self.gridGlyph() : Self.wheelGlyph()
        config.contentInsets = .zero
        let toggle = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            Self.wheelMode.toggle()
            self?.rebuild()
        })
        toggle.accessibilityIdentifier = "color.wheelMode"
        toggle.accessibilityLabel = "Color wheel mode"
        toggle.accessibilityValue = Self.wheelMode ? "1" : "0"
        ChromeButton.size(toggle, 31, 31)
        items.append(toggle)
        let row = UIStackView(arrangedSubviews: items)
        row.spacing = 10
        row.alignment = .center
        // The footer spans the grid (54.5 pt to 51.5 pt from the popover's edges).
        return row.padded(top: 0, bottom: 0, leading: 38.5, trailing: 35.5)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard let color = ColorPalette.parseHexField(textField.text ?? "") else {
            textField.text = ColorPalette.hexField(model.current)
            return
        }
        onPick?(color, true)
    }

    // MARK: Glyphs

    /// The current colour as a dot with an accent plus badge (`Add to Presets`).
    static func addPresetGlyph(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: 2, y: 6, width: 22, height: 22)).fill()
            NibPalette.accent.setFill()
            UIBezierPath(ovalIn: CGRect(x: 16, y: 0, width: 13, height: 13)).fill()
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(x: 19.5, y: 5.75, width: 6, height: 1.5)).fill()
            UIBezierPath(rect: CGRect(x: 21.75, y: 3.5, width: 1.5, height: 6)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    static func wheelGlyph() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 31, height: 31)).image { ctx in
            let c = CGPoint(x: 15.5, y: 15.5)
            for i in 0..<36 {
                let a0 = CGFloat(i) / 36 * .pi * 2, a1 = CGFloat(i + 1) / 36 * .pi * 2 + 0.02
                ColorPalette.hsb(hue: 1 - Double(i) / 36, saturation: 1, brightness: 1).uiColor.setFill()
                let p = UIBezierPath()
                p.move(to: c)
                p.addArc(withCenter: c, radius: 15, startAngle: a0, endAngle: a1, clockwise: true)
                p.close()
                p.fill()
            }
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 4.5, y: 4.5, width: 22, height: 22)).fill()
            UIColor(white: 0.25, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 9.5, y: 9.5, width: 12, height: 12)).fill()
            _ = ctx
        }.withRenderingMode(.alwaysOriginal)
    }

    static func gridGlyph() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 31, height: 31)).image { ctx in
            ctx.cgContext.addEllipse(in: CGRect(x: 0.5, y: 0.5, width: 30, height: 30))
            ctx.cgContext.clip()
            for row in 0..<5 {
                for col in 0..<5 {
                    ColorPalette.customColor(column: col * 2 + 1, row: row * 2 + 2).uiColor.setFill()
                    UIRectFill(CGRect(x: CGFloat(col) * 6.2, y: CGFloat(row) * 6.2, width: 6.3, height: 6.3))
                }
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// A grid of colour swatches drawn in one view (120 cells would be 120 buttons otherwise): round
/// presets with a check on the current colour, or the square custom grid with rounded
/// outer corners. Each cell is an accessibility element with its colour's name.
final class SwatchGridView: UIView {
    enum Style { case round, square }
    var onPick: ((RGBA) -> Void)?
    var onAdd: (() -> Void)?
    /// Edit mode: the index tapped (instead of `onPick`).
    var onPickIndex: ((Int) -> Void)?
    /// Edit mode: cells that show a red minus badge.
    private let removable: Set<Int>
    /// Edit mode: an added preset was held and dragged onto another added one's place.
    var onMove: ((Int, Int) -> Void)? {
        didSet {
            guard onMove != nil, moveRecognizer == nil else { return }
            let g = UILongPressGestureRecognizer(target: self, action: #selector(dragged(_:)))
            g.minimumPressDuration = 0.3
            addGestureRecognizer(g)
            moveRecognizer = g
            // Pointer first (the Mac): a right click on an added preset moves or removes it from a menu.
            if InputStyleMode.isPointerFirst { addInteraction(UIContextMenuInteraction(delegate: self)) }
        }
    }
    private var moveRecognizer: UILongPressGestureRecognizer?
    private var lifted: (index: Int, dot: UIView)?
    private let colors: [RGBA]
    private let columns: Int
    private let style: Style
    /// The colour that gets the check; nil in edit mode (a plain grid).
    /// A colour a hair off a swatch (text boxes' #1C1C1E against the #1E1B1B preset)
    /// marks that swatch, so the dark preset is checked for the default text colour.
    private var current: RGBA?
    private let idPrefix: String
    private let addButton: Bool
    /// Presets: 45 point cells at 48 pitch with 33 point circles. Custom: 24 by 22.
    private var cell: CGSize { style == .round ? CGSize(width: 48, height: 48) : CGSize(width: 24, height: 22) }
    private var count: Int { colors.count + (addButton ? 1 : 0) }
    private var rows: Int { (count + columns - 1) / columns }

    init(colors: [RGBA], columns: Int, style: Style, current: RGBA?, idPrefix: String, addButton: Bool = false,
         removable: Set<Int> = []) {
        self.removable = removable
        self.colors = colors
        self.columns = columns
        self.style = style
        self.current = Self.mark(current, in: colors)
        self.idPrefix = idPrefix
        self.addButton = addButton
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Within 6 of 255 on every channel: the same colour to the eye.
    private static func close(_ a: RGBA, _ b: RGBA) -> Bool {
        func parts(_ c: RGBA) -> [CGFloat] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
            c.uiColor.getRed(&r, green: &g, blue: &b, alpha: &al)
            return [r, g, b, al]
        }
        return zip(parts(a), parts(b)).allSatisfy { abs($0 - $1) <= 6 / 255 }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: CGFloat(style == .round ? columns : columns) * cell.width, height: CGFloat(rows) * cell.height)
    }

    private func rect(_ i: Int) -> CGRect {
        CGRect(x: CGFloat(i % columns) * cell.width, y: CGFloat(i / columns) * cell.height,
               width: cell.width, height: cell.height)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        if style == .square {
            let all = CGRect(origin: .zero, size: intrinsicContentSize)
            ctx.addPath(UIBezierPath(roundedRect: all, cornerRadius: 14).cgPath)
            ctx.clip()
        }
        for (i, color) in colors.enumerated() {
            let r = self.rect(i)
            color.uiColor.setFill()
            switch style {
            case .round:
                // Preset dots are 24 pt across on the same 48 pt pitch (they were 33 pt).
                let dot = r.insetBy(dx: (r.width - 24) / 2, dy: (r.height - 24) / 2)
                UIBezierPath(ovalIn: dot).fill()
                if color.uiColor.isDark || color.uiColor.isLight && color != current {
                    UIColor(white: 1, alpha: 0.12).setStroke()
                    let ring = UIBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
                    ring.lineWidth = 1
                    ring.stroke()
                }
                if color == current, removable.isEmpty { drawCheck(in: dot, on: color) }
                if removable.contains(i) { drawMinus(at: CGPoint(x: dot.maxX - 4, y: dot.minY + 4)) }
            case .square:
                UIRectFill(r)
            }
        }
        if style == .square, let current, let i = colors.firstIndex(of: current) {
            ctx.resetClip()
            UIColor.white.setStroke()
            let ring = UIBezierPath(rect: self.rect(i).insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            ring.stroke()
        }
        if addButton {
            let r = self.rect(colors.count)
            let dot = r.insetBy(dx: (r.width - 23) / 2, dy: (r.height - 23) / 2)
            UIColor(white: 1, alpha: 0.6).setStroke()
            let ring = UIBezierPath(ovalIn: dot)
            ring.lineWidth = 1.5
            ring.setLineDash([3, 3], count: 2, phase: 0)
            ring.stroke()
            let plus = UIBezierPath()
            plus.move(to: CGPoint(x: dot.midX - 4.5, y: dot.midY))
            plus.addLine(to: CGPoint(x: dot.midX + 4.5, y: dot.midY))
            plus.move(to: CGPoint(x: dot.midX, y: dot.midY - 4.5))
            plus.addLine(to: CGPoint(x: dot.midX, y: dot.midY + 4.5))
            plus.lineWidth = 1.5
            plus.stroke()
        }
    }

    private func drawMinus(at c: CGPoint) {
        UIColor.systemRed.setFill()
        UIBezierPath(ovalIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)).fill()
        UIColor.white.setFill()
        UIBezierPath(rect: CGRect(x: c.x - 4.5, y: c.y - 1, width: 9, height: 2)).fill()
    }

    private func drawCheck(in dot: CGRect, on color: RGBA) {
        let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        guard let check = UIImage(systemName: "checkmark", withConfiguration: config)?
            .withTintColor(color.uiColor.isLight ? .black : .white, renderingMode: .alwaysOriginal) else { return }
        check.draw(at: CGPoint(x: dot.midX - check.size.width / 2, y: dot.midY - check.size.height / 2))
    }

    private func index(at p: CGPoint) -> Int? {
        let col = Int(p.x / cell.width), row = Int(p.y / cell.height)
        guard col >= 0, col < columns, row >= 0 else { return nil }
        return row * columns + col
    }

    /// Hold an added preset, drag it, let go on another added preset's place: it moves there.
    @objc private func dragged(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard let i = index(at: p), removable.contains(i), i < colors.count else {
                g.state = .cancelled
                return
            }
            let dot = UIView(frame: CGRect(x: 0, y: 0, width: 38, height: 38))
            dot.backgroundColor = colors[i].uiColor
            dot.layer.cornerRadius = 19
            dot.layer.borderColor = UIColor.white.cgColor
            dot.layer.borderWidth = 2
            dot.layer.shadowOpacity = 0.4
            dot.layer.shadowRadius = 6
            dot.center = p
            addSubview(dot)
            lifted = (i, dot)
            UISelectionFeedbackGenerator().selectionChanged()
        case .changed:
            lifted?.dot.center = p
        case .ended, .cancelled, .failed:
            guard let lift = lifted else { return }
            lifted = nil
            lift.dot.removeFromSuperview()
            guard g.state == .ended, let target = index(at: p) else { return }
            let to = min(max(target, removable.min() ?? target), (removable.max() ?? target))
            if to != lift.index { onMove?(lift.index, to) }
        default:
            break
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let col = Int(p.x / cell.width), row = Int(p.y / cell.height)
        guard col >= 0, col < columns, row >= 0 else { return }
        let i = row * columns + col
        if i < colors.count {
            if let onPickIndex { onPickIndex(i) } else { onPick?(colors[i]) }
        } else if addButton, i == colors.count { onAdd?() }
    }

    // MARK: Accessibility

    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    private lazy var cells: [UIAccessibilityElement] = {
        var out = colors.enumerated().map { i, color -> UIAccessibilityElement in
            let e = SwatchCell(accessibilityContainer: self)
            e.accessibilityLabel = ColorPalette.spoken(color)
            e.accessibilityHint = removable.contains(i) ? "Removes this color" : nil
            e.index = i
            e.accessibilityIdentifier = "\(idPrefix).\(i)"
            e.accessibilityValue = color == current ? "1" : "0"
            e.accessibilityTraits = color == current ? [.button, .selected] : .button
            e.accessibilityFrameInContainerSpace = rect(i)
            e.color = color
            e.grid = self
            return e
        }
        if addButton {
            let e = SwatchCell(accessibilityContainer: self)
            e.accessibilityLabel = "Add"
            e.accessibilityIdentifier = "\(idPrefix).add"
            e.accessibilityTraits = .button
            e.accessibilityFrameInContainerSpace = rect(colors.count)
            e.grid = self
            out.append(e)
        }
        return out
    }()

    /// The colour that carries the check (or ring): the exact one, else a close one on the grid.
    private static func mark(_ c: RGBA?, in colors: [RGBA]) -> RGBA? {
        c.map { c in colors.contains(c) ? c : colors.first { close($0, c) } ?? c }
    }

    /// Moves the check to a new current colour without rebuilding the page.
    func show(current new: RGBA?) {
        let mark = Self.mark(new, in: colors)
        guard mark != current else { return }
        current = mark
        for (i, e) in cells.enumerated() where i < colors.count {
            e.accessibilityTraits = colors[i] == mark ? [.button, .selected] : .button
        }
        setNeedsDisplay()
    }

    override var accessibilityElements: [Any]? {
        get { cells }
        set {}
    }

    fileprivate func activate(_ cell: SwatchCell) {
        if let c = cell.color {
            if let onPickIndex { onPickIndex(cell.index) } else { onPick?(c) }
        } else { onAdd?() }
    }
}

private final class SwatchCell: UIAccessibilityElement {
    var color: RGBA?
    var index = 0
    weak var grid: SwatchGridView?
    override func accessibilityActivate() -> Bool {
        grid?.activate(self)
        return true
    }
}

/// The colour picker's `Settings` page: one row, `Restore color sets to original`.
final class ColorSettingsPage: PopoverPage {
    var onRestore: (() -> Void)?
    /// The picker's content height, kept so the popover does not shrink on the push.
    var keptHeight: CGFloat?
    override var pageWidth: CGFloat { 411 }
    override var fixedContentHeight: CGFloat? { keptHeight }

    override func viewDidLoad() {
        title = "Settings"
        view.accessibilityIdentifier = "popover.colorSettings"
        super.viewDidLoad()
    }

    override func build() {
        var config = UIButton.Configuration.plain()
        var t = AttributedString("Restore color sets to original")
        t.font = .systemFont(ofSize: PopoverPage.rowFont)
        config.attributedTitle = t
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onRestore?() })
        b.contentHorizontalAlignment = .leading
        b.accessibilityIdentifier = "color.restore"
        b.heightAnchor.constraint(equalToConstant: 51).isActive = true
        stack.addArrangedSubview(card([b]))
    }
}

extension SwatchGridView: UIContextMenuInteractionDelegate {
    /// Edit mode on the Mac: Move Left, Move Right and Remove for an added preset (the iPad holds and drags it, and
    /// taps its minus badge).
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let i = index(at: location), removable.contains(i), i < colors.count,
              let first = removable.min(), let last = removable.filter({ $0 < colors.count }).max() else { return nil }
        return UIContextMenuConfiguration.nib(from: interaction.view, at: location, actionProvider: { [weak self] _ in
            var items: [UIMenuElement] = []
            if i > first {
                items.append(UIAction(title: "Move Left", image: NibIcon.native("arrow.left")) { _ in self?.onMove?(i, i - 1) })
            }
            if i < last {
                items.append(UIAction(title: "Move Right", image: NibIcon.native("arrow.right")) { _ in self?.onMove?(i, i + 1) })
            }
            let remove = UIAction(title: "Remove", image: NibIcon.native("minus.circle"), attributes: .destructive) { _ in
                self?.onPickIndex?(i)
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: items), remove])
        })
    }
}
