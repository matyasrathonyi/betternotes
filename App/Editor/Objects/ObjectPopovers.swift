import UIKit
import NibFormat
import NibEditing

/// Shared look of the object popovers: a near-black card.
private enum PopoverLook {
    static let background = UIColor(red: 0.11, green: 0.12, blue: 0.13, alpha: 1)
    static let field = UIColor(white: 1, alpha: 0.1)
}

/// Font Size, 401 x 82: a field, a continuous slider, a minus and plus stepper.
final class FontSizePopover: UIViewController, UITextFieldDelegate {
    private var size: Double
    private let onChange: (Double) -> Void
    private let field = UITextField()
    private let slider = UISlider()

    init(size: Double, onChange: @escaping (Double) -> Void) {
        self.size = size
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 401, height: 82)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PopoverLook.background
        overrideUserInterfaceStyle = .dark
        field.backgroundColor = PopoverLook.field
        field.layer.cornerRadius = 18.5
        field.textAlignment = .center
        field.keyboardType = .decimalPad
        field.font = .systemFont(ofSize: 17, weight: .medium)
        field.textColor = .white
        field.delegate = self
        field.accessibilityIdentifier = "font_size_picker_title"
        field.addAction(UIAction { [weak self] _ in
            guard let self, let v = Double(field.text?.replacingOccurrences(of: ",", with: ".") ?? "") else { return }
            set(v, fromField: true)
        }, for: .editingChanged)
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.accessibilityIdentifier = "font_size_picker_slider"
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            set(TextToolDefaults.size(forSlider: Double(slider.value)), fromSlider: true)
        }, for: .valueChanged)
        let stepper = UIStackView()
        stepper.backgroundColor = PopoverLook.field
        stepper.layer.cornerRadius = 9
        stepper.distribution = .fillEqually
        for (symbol, label, up) in [("minus", "Remove", false), ("plus", "Add", true)] {
            let b = UIButton(type: .system)
            b.setImage(NibIcon.image(symbol), for: .normal)
            b.tintColor = .white
            b.accessibilityLabel = label
            b.accessibilityIdentifier = "font_size_picker_\(up ? "add" : "remove")"
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                set(TextToolDefaults.stepped(size, up: up))
            }, for: .primaryActionTriggered)
            stepper.addArrangedSubview(b)
        }
        for v in [field, slider, stepper] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            field.centerYAnchor.constraint(equalTo: g.centerYAnchor),
            field.widthAnchor.constraint(equalToConstant: 53),
            field.heightAnchor.constraint(equalToConstant: 37),
            slider.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 8),
            slider.centerYAnchor.constraint(equalTo: g.centerYAnchor),
            slider.trailingAnchor.constraint(equalTo: stepper.leadingAnchor, constant: -8),
            stepper.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            stepper.centerYAnchor.constraint(equalTo: g.centerYAnchor),
            stepper.widthAnchor.constraint(equalToConstant: 95),
            stepper.heightAnchor.constraint(equalToConstant: 33),
        ])
        show()
    }

    private func show(field updateField: Bool = true, slider updateSlider: Bool = true) {
        if updateField { field.text = size == size.rounded() ? "\(Int(size))" : String(format: "%.1f", size) }
        if updateSlider { slider.value = Float(TextToolDefaults.sliderValue(for: size)) }
    }

    private func set(_ v: Double, fromField: Bool = false, fromSlider: Bool = false) {
        let r = TextToolDefaults.sizeRange
        let next = min(max(v, r.lowerBound), r.upperBound)
        guard next != size else { return }
        size = next
        show(field: !fromField, slider: !fromSlider)
        onChange(size)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        show()
        return true
    }
}

/// Font family, 221 x 268: Modern, Classic, Technical each in its own face with a
/// check, and a `More Fonts...` card (any system or installed font).
final class FontFamilyPopover: UIViewController {
    static let builtIn: [(id: String, title: String)] = [("modern", "Modern"), ("classic", "Classic"), ("technical", "Technical")]

    static func title(of family: String) -> String {
        builtIn.first { $0.id == family }?.title ?? (family == "system" ? "Modern" : family)
    }

    private let family: String
    private let onPick: (String) -> Void
    private let more: () -> Void

    init(family: String, onPick: @escaping (String) -> Void, more: @escaping () -> Void) {
        self.family = family == "system" ? "modern" : family
        self.onPick = onPick
        self.more = more
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 221, height: 268)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PopoverLook.background
        overrideUserInterfaceStyle = .dark
        let card = UIStackView()
        card.axis = .vertical
        card.backgroundColor = PopoverLook.field
        card.layer.cornerRadius = 12
        card.clipsToBounds = true
        for (k, f) in Self.builtIn.enumerated() {
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.plain()
            var t = AttributedString(f.title)
            t.font = TextAttributes.font(family: f.id, size: 17, bold: false, italic: false)
            c.attributedTitle = t
            c.baseForegroundColor = .white
            c.image = family == f.id ? NibIcon.image("checkmark") : nil
            c.imagePlacement = .trailing
            c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 14)
            b.configuration = c
            // Every row is left-aligned. `.fill` centred the
            // titles of rows without the trailing check.
            b.contentHorizontalAlignment = family == f.id ? .fill : .leading
            b.tintColor = NibPalette.accent
            b.accessibilityIdentifier = "font.\(f.id)"
            b.accessibilityTraits = family == f.id ? [.button, .selected] : [.button]
            b.addAction(UIAction { [weak self] _ in
                self?.onPick(f.id)
                self?.dismiss(animated: true)
            }, for: .primaryActionTriggered)
            b.heightAnchor.constraint(equalToConstant: 54).isActive = true
            card.addArrangedSubview(b)
            if k < Self.builtIn.count - 1 {
                let line = UIView()
                line.backgroundColor = UIColor(white: 1, alpha: 0.1)
                line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                card.addArrangedSubview(line)
            }
        }
        let moreButton = UIButton(type: .system)
        var mc = UIButton.Configuration.filled()
        mc.title = "More Fonts..."
        mc.baseBackgroundColor = PopoverLook.field
        mc.baseForegroundColor = .white
        mc.background.cornerRadius = 12
        // `More Fonts...` starts where the family names do.
        mc.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 14)
        moreButton.configuration = mc
        moreButton.contentHorizontalAlignment = .leading
        moreButton.accessibilityIdentifier = "font.more"
        // `More Fonts...`: the popover goes at once and the font picker comes up from that non-animated dismissal's
        // completion (act before dismiss; before, it waited for UIKit's animated close).
        moreButton.addAction(UIAction { [weak self] _ in
            guard let self, !isBeingDismissed, presentingViewController != nil else { return }
            let more = self.more
            ActTiming.tap("font.more")
            if ActTiming.oldLogic {
                return dismiss(animated: true) {
                    ActTiming.acted("font.more")
                    more()
                }
            }
            ActTiming.dismissAtOnce(self, place: "font.more", using: { self.dismiss(animated: false, completion: $0) },
                                    then: more)
        }, for: .primaryActionTriggered)
        for v in [card, moreButton] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: g.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            moreButton.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 11),
            moreButton.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            moreButton.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            moreButton.heightAnchor.constraint(equalToConstant: 51),
        ])
    }
}

/// Text Box Style, 390 x 256: `Presets` (ten tiles) and `Advanced` (fill, border,
/// rounded corners, shadow).
final class TextBoxStylePopover: UIViewController {
    private var style: TextStyle
    private let onChange: ((inout TextStyle) -> Void) -> Void
    private let segments = UISegmentedControl(items: ["Presets", "Advanced"])
    private let presets = UIView()
    private let advanced = UIStackView()

    init(style: TextStyle, onChange: @escaping ((inout TextStyle) -> Void) -> Void) {
        self.style = style
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 390, height: 256)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PopoverLook.background
        overrideUserInterfaceStyle = .dark
        let title = UILabel()
        title.text = "Text Box Style"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        segments.selectedSegmentIndex = 0
        segments.accessibilityIdentifier = "textBoxStyle.tabs"
        segments.addAction(UIAction { [weak self] _ in self?.showTab() }, for: .valueChanged)
        buildPresets()
        buildAdvanced()
        for v in [title, segments, presets, advanced] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            title.topAnchor.constraint(equalTo: g.topAnchor, constant: 17),
            segments.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 22),
            segments.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 24),
            segments.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -24),
            segments.heightAnchor.constraint(equalToConstant: 34),
            presets.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 16),
            presets.leadingAnchor.constraint(equalTo: segments.leadingAnchor),
            presets.trailingAnchor.constraint(equalTo: segments.trailingAnchor),
            presets.heightAnchor.constraint(equalToConstant: 97),
            advanced.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 12),
            advanced.leadingAnchor.constraint(equalTo: segments.leadingAnchor),
            advanced.trailingAnchor.constraint(equalTo: segments.trailingAnchor),
        ])
        showTab()
    }

    private func showTab() {
        presets.isHidden = segments.selectedSegmentIndex != 0
        advanced.isHidden = segments.selectedSegmentIndex != 1
    }

    private func apply(_ change: @escaping (inout TextStyle) -> Void) {
        change(&style)
        onChange(change)
        refreshPresets()
    }

    private var tiles: [UIButton] = []

    private func buildPresets() {
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 8
        rows.distribution = .fillEqually
        rows.translatesAutoresizingMaskIntoConstraints = false
        presets.addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: presets.leadingAnchor), rows.trailingAnchor.constraint(equalTo: presets.trailingAnchor),
            rows.topAnchor.constraint(equalTo: presets.topAnchor), rows.bottomAnchor.constraint(equalTo: presets.bottomAnchor),
        ])
        for r in 0..<2 {
            let row = UIStackView()
            row.distribution = .equalSpacing
            for k in 0..<5 {
                let i = r * 5 + k
                let p = TextBoxPresets.all[i]
                let b = UIButton(type: .custom)
                b.accessibilityLabel = p.name
                b.accessibilityIdentifier = "textBoxStyle.preset.\(i)"
                b.setImage(Self.tileImage(p), for: .normal)
                b.layer.cornerRadius = 10
                b.addAction(UIAction { [weak self] _ in self?.apply { TextBoxPresets.apply(p, to: &$0) } }, for: .primaryActionTriggered)
                b.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 44), b.heightAnchor.constraint(equalToConstant: 44)])
                row.addArrangedSubview(b)
                tiles.append(b)
            }
            rows.addArrangedSubview(row)
        }
        refreshPresets()
    }

    private func refreshPresets() {
        let current = TextBoxPresets.index(of: style)
        for (i, b) in tiles.enumerated() {
            b.layer.borderWidth = i == current ? 2 : 0
            b.layer.borderColor = NibPalette.accent.cgColor
            b.accessibilityValue = i == current ? "1" : "0"
        }
    }

    /// The preset drawn small: no fill is a dark tile with a slash.
    static func tileImage(_ p: TextBoxPresets.Preset) -> UIImage {
        let size = CGSize(width: 44, height: 44)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let r = CGRect(x: 8, y: 8, width: 28, height: 28)
            let path = UIBezierPath(roundedRect: r, cornerRadius: p.cornerRadius > 0 ? 6 : 0)
            if let bg = p.background {
                if p.shadow {
                    ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.5).cgColor)
                }
                bg.uiColor.setFill()
                path.fill()
                ctx.cgContext.setShadow(offset: .zero, blur: 0)
                UIColor(white: 0.55, alpha: 1).setStroke()
                path.lineWidth = 0.75
                path.stroke()
            } else {
                UIColor(white: 0.08, alpha: 1).setFill()
                path.fill()
                UIColor(white: 0.3, alpha: 1).setStroke()
                path.stroke()
                let slash = UIBezierPath()
                slash.move(to: CGPoint(x: 13, y: 13))
                slash.addLine(to: CGPoint(x: 31, y: 31))
                slash.lineWidth = 2
                slash.lineCapStyle = .round
                UIColor.white.setStroke()
                slash.stroke()
            }
        }
    }

    private func buildAdvanced() {
        advanced.axis = .vertical
        advanced.spacing = 6
        func row(_ title: String, _ id: String, _ on: Bool, _ change: @escaping (Bool) -> (inout TextStyle) -> Void) -> UIView {
            let label = UILabel()
            label.text = title
            label.textColor = .white
            let toggle = UISwitch()
            toggle.isOn = on
            toggle.accessibilityIdentifier = id
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, let toggle else { return }
                apply(change(toggle.isOn))
            }, for: .valueChanged)
            let s = UIStackView(arrangedSubviews: [label, toggle])
            s.distribution = .equalSpacing
            return s
        }
        let white = RGBA(hex: "#FFFFFFFF")!
        advanced.addArrangedSubview(row("Fill", "textBoxStyle.fill", style.background != nil) { on in
            { s in s.background = on ? (s.background ?? white) : nil }
        })
        advanced.addArrangedSubview(row("Border", "textBoxStyle.border", style.border != nil) { on in
            { s in s.border = on ? TextBorder(rgba: RGBA(hex: "#8E8E93FF")!, width: 1) : nil }
        })
        advanced.addArrangedSubview(row("Rounded Corners", "textBoxStyle.rounded", style.cornerRadius > 0) { on in
            { s in s.cornerRadius = on ? 8 : 0 }
        })
        advanced.addArrangedSubview(row("Shadow", "textBoxStyle.shadow", style.shadow) { on in { s in s.shadow = on } })
    }
}

/// Stroke Settings for shapes, 400 x 291: None, Solid, Dashed, Dotted tiles and WIDTH.
/// In points: title centre 32 from the top, 83 x 92 tiles centred 123 down at a
/// 92 pt pitch with 11 pt labels on one line (so "Dashed" does not wrap), WIDTH centre
/// 205, the slider row centre 248.
final class StrokeSettingsPopover: UIViewController {
    /// The outline, or nil for None.
    private var stroke: ShapeStroke?
    private var width: Double
    private let onChange: (ShapeStroke?) -> Void
    private var tiles: [UIButton] = []
    private let widthLabel = UILabel()

    init(stroke: ShapeStroke?, onChange: @escaping (ShapeStroke?) -> Void) {
        self.stroke = stroke
        width = stroke?.width ?? ShapeToolState.defaultWidth
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 400, height: 291)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static let kinds: [(String, String, ShapeDash?)] = [("None", "nosign", nil), ("Solid", "lineSolid", .solid),
                                                                 ("Dashed", "lineDashed", .dashed), ("Dotted", "lineDotted", .dotted)]

    /// A style tile's picture: Nib's solid, dashed or dotted line icon on a 22 pt square (the box the
    /// old drawn samples had), solid while chosen; None is the system `nosign`.
    static func kindImage(_ symbol: String, selected: Bool) -> UIImage? {
        NibIcon.isIcon(symbol) ? NibIcon.glyph(symbol, pointSize: 17.5, selected: selected) : NibIcon.image(symbol)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PopoverLook.background
        overrideUserInterfaceStyle = .dark
        let title = UILabel()
        title.text = "Stroke Settings"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        let row = UIStackView()
        row.distribution = .fillEqually
        row.spacing = 9
        for (name, symbol, dash) in Self.kinds {
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.plain()
            c.image = Self.kindImage(symbol, selected: false)
            c.title = name
            c.imagePlacement = .top
            c.imagePadding = 14
            c.baseForegroundColor = .white
            c.titleLineBreakMode = .byClipping
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var a = a
                a.font = .systemFont(ofSize: 11)
                return a
            }
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
            b.configuration = c
            b.accessibilityIdentifier = "stroke.\(name.lowercased())"
            b.tintColor = NibPalette.accent
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                stroke = dash.map { ShapeStroke(rgba: stroke?.rgba ?? RGBA(hex: "#1E1B1BFF")!, width: width, dash: $0) }
                onChange(stroke)
                refresh()
            }, for: .primaryActionTriggered)
            b.heightAnchor.constraint(equalToConstant: 92).isActive = true
            tiles.append(b)
            row.addArrangedSubview(b)
        }
        let header = UILabel()
        header.text = "WIDTH"
        header.font = .systemFont(ofSize: 11)
        header.textColor = UIColor(white: 1, alpha: 0.55)
        widthLabel.font = .systemFont(ofSize: 11)
        widthLabel.textColor = .white
        // A tapered wedge track, as the pen's thickness slider.
        let slider = WedgeSlider()
        slider.minimumValue = 0.1
        slider.maximumValue = 5
        slider.value = Float(ShapeStyling.mm(points: width))
        slider.accessibilityIdentifier = "stroke.width"
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            width = ShapeStyling.points(mm: (Double(slider.value) * 10).rounded() / 10)
            if var s = stroke { s.width = width; stroke = s; onChange(s) }
            refresh()
        }, for: .valueChanged)
        let widthRow = UIStackView(arrangedSubviews: [widthLabel, slider])
        widthRow.spacing = 24
        widthLabel.widthAnchor.constraint(equalToConstant: 70).isActive = true
        for v in [title, row, header, widthRow] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.centerXAnchor.constraint(equalTo: g.centerXAnchor),
            title.centerYAnchor.constraint(equalTo: g.topAnchor, constant: 32),
            row.centerYAnchor.constraint(equalTo: g.topAnchor, constant: 123),
            row.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 22),
            row.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -22),
            header.centerYAnchor.constraint(equalTo: g.topAnchor, constant: 205),
            header.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 56),
            widthRow.centerYAnchor.constraint(equalTo: g.topAnchor, constant: 248),
            widthRow.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 64),
            widthRow.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -56),
        ])
        refresh()
    }

    private func refresh() {
        let current = stroke.map { s in Self.kinds.firstIndex { $0.2 == s.dash } ?? 1 } ?? 0
        for (i, b) in tiles.enumerated() {
            var c = b.configuration
            c?.image = Self.kindImage(Self.kinds[i].1, selected: i == current)
            c?.background.backgroundColor = i == current ? UIColor(white: 1, alpha: 0.1) : .clear
            c?.background.cornerRadius = 14
            b.configuration = c
            b.accessibilityValue = i == current ? "1" : "0"
        }
        widthLabel.text = String(format: "%.1f mm", ShapeStyling.mm(points: width))
    }
}
