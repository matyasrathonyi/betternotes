import UIKit
import NibFormat
import NibEditing

/// The Shapes tool's Stroke Settings, the panel from the shapes bar's "=" button:
/// Solid, Dashed and
/// Dotted tiles, WIDTH, CORNERS with a Rounded switch, and ARROWHEADS, a 2 by 3 grid of start (left)
/// and end (right) heads: none, open, filled. All on one screen, no scrolling.
///
/// Measured in Nib on the iPad (2 px per point): panel 320 wide and 629
/// tall; style tiles 84 x 93.5 starting 43.75 pt under the title's centre, 98.5 pt apart; glyphs
/// 17 x 2 pt in blue (#3896DF) 33.75 pt into the tile, captions 36.75 pt under them; WIDTH 34.5 pt under the tiles, the
/// slider 37.75 pt under its centre (27 pt knob), CORNERS 50.25 pt lower, the Rounded card 52 tall
/// 18 pt under its centre, ARROWHEADS 38.5 pt under the card, head tiles 100 x 67 at a 68 pt pitch
/// 22 pt under its centre, 36 and 185 pt from the panel's left edge, reaching the panel's bottom.
/// Checked on the iPad after the change: every row within 1 pt of these values.
///
/// Every change applies at once: the tool keeps it for new shapes, and with a shape selected
/// under the Shapes tool (the sub-bar stays up) the selection takes it too.
final class ShapeStrokeSettingsPage: PopoverPage {
    private(set) var tool: ShapeToolState
    private let onChange: (ShapeToolState, _ actionName: String) -> Void
    private weak var widthValue: UILabel?
    private weak var widthSlider: WedgeSlider?

    init(tool: ShapeToolState, onChange: @escaping (ShapeToolState, String) -> Void) {
        self.tool = tool
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var pageWidth: CGFloat { 320 }

    override var stackMargins: NSDirectionalEdgeInsets {
        NSDirectionalEdgeInsets(top: 13, leading: 11.5, bottom: 0, trailing: 11.5)
    }

    override func viewDidLoad() {
        view.accessibilityIdentifier = "popover.shapeStroke"
        super.viewDidLoad()
    }

    private func change(_ actionName: String, _ edit: (inout ShapeToolState) -> Void) {
        var t = tool
        edit(&t)
        guard t != tool else { return }
        tool = t
        onChange(t, actionName)
    }

    override func build() {
        title = "Stroke Settings"
        buildStyles()
        buildWidth()
        buildCorners()
        buildArrowheads()
    }

    // MARK: Solid, Dashed, Dotted

    private func buildStyles() {
        let styles: [(String, String, ShapeDash)] = [("Solid", "lineSolid", .solid), ("Dashed", "lineDashed", .dashed),
                                                     ("Dotted", "lineDotted", .dotted)]
        let tiles = styles.map { name, symbol, dash in
            let b = tile(symbol: symbol, title: name, id: "shapeStroke.\(name.lowercased())", selected: tool.dash == dash,
                         tint: Self.blue, canvas: true) { [weak self] in
                self?.change("Stroke") { $0.dash = dash }
                self?.rebuild()
            }
            // 17 x 2 pt line glyphs, not the 20 pt symbols of the pen tiles.
            b.configuration?.image = Self.lineGlyph(dash)
            b.configuration?.imagePadding = 20
            b.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 23.75, leading: 2, bottom: 16.5, trailing: 2)
            b.configuration?.background.cornerRadius = 16
            return b
        }
        let row = UIStackView(arrangedSubviews: tiles)
        row.distribution = .fillEqually
        row.spacing = 14.5
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        row.heightAnchor.constraint(equalToConstant: 93.5).isActive = true
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(32, after: row)
    }

    // MARK: Width

    private func buildWidth() {
        let header = capsHeader("Width")
        header.textColor = .secondaryLabel
        let headerRow = header.padded(top: 0, bottom: 0, leading: 15)
        stack.addArrangedSubview(headerRow)
        stack.setCustomSpacing(12.5, after: headerRow)
        let slider = WedgeSlider()
        slider.minimumValue = 0.1
        slider.maximumValue = 5
        slider.value = Float(ShapeStyling.mm(points: tool.width))
        slider.accessibilityIdentifier = "shapeStroke.width"
        slider.accessibilityLabel = "Width"
        // Live while dragging.
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            change("Thickness") { $0.width = ShapeStyling.points(mm: (Double(slider.value) * 10).rounded() / 10) }
            refreshWidth()
        }, for: .valueChanged)
        let value = UILabel()
        value.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        value.textColor = .label
        value.accessibilityIdentifier = "shapeStroke.widthValue"
        value.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = UIStackView(arrangedSubviews: [value, slider])
        row.spacing = 13
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 19.5, bottom: 0, trailing: 9.5)
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(27.5, after: row)
        widthValue = value
        widthSlider = slider
        refreshWidth()
    }

    private func refreshWidth() {
        let mm = ShapeStyling.mm(points: tool.width)
        widthValue?.text = String(format: "%.1f mm", mm)
        widthSlider?.millimetres = mm
    }

    // MARK: Corners

    private func buildCorners() {
        let header = capsHeader("Corners")
        header.textColor = .secondaryLabel
        let headerRow = header.padded(top: 0, bottom: 0, leading: 15)
        stack.addArrangedSubview(headerRow)
        stack.setCustomSpacing(10.75, after: headerRow)
        let rounded = switchRow(title: "Rounded", id: "shapeStroke.rounded", isOn: tool.rounded) { [weak self] on in
            self?.change("Corners") { $0.rounded = on }
        }
        // The card is 52 tall here (the popover rows are 50).
        rounded.constraints.first { $0.firstAttribute == .height && $0.secondItem == nil }?.constant = 52
        let c = card([rounded])
        stack.addArrangedSubview(c)
        stack.setCustomSpacing(31.25, after: c)
    }

    // MARK: Arrowheads

    private func buildArrowheads() {
        let header = capsHeader("Arrowheads")
        header.textColor = .secondaryLabel
        let headerRow = header.padded(top: 0, bottom: 0, leading: 15)
        stack.addArrangedSubview(headerRow)
        stack.setCustomSpacing(14.25, after: headerRow)
        let heads: [ArrowHead?] = [nil, .open, .filled]
        func column(start: Bool) -> UIStackView {
            let buttons = heads.map { head in
                headButton(head, start: start, selected: (start ? tool.startHead : tool.endHead) == head)
            }
            let col = UIStackView(arrangedSubviews: buttons)
            col.axis = .vertical
            col.spacing = 1.5
            return col
        }
        let grid = UIStackView(arrangedSubviews: [column(start: true), column(start: false)])
        grid.distribution = .fillEqually
        grid.spacing = 49
        grid.isLayoutMarginsRelativeArrangement = true
        grid.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 24.5, bottom: 0, trailing: 23.5)
        stack.addArrangedSubview(grid)
    }

    private func headButton(_ head: ArrowHead?, start: Bool, selected: Bool) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = Self.headGlyph(head, start: start)
        config.background.backgroundColor = selected ? EditorPalette.dynamic(Self.cardColor, light: .white) : .clear
        // Concentric with nothing (the tile stands alone on the panel); 16 like the style tiles.
        config.background.cornerRadius = 16
        let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.change("Arrowheads") { if start { $0.startHead = head } else { $0.endHead = head } }
            self?.rebuild()
        })
        b.tintColor = Self.blue
        let side = start ? "start" : "end"
        b.accessibilityIdentifier = "shapeStroke.\(side).\(head?.rawValue ?? "none")"
        b.accessibilityLabel = "\(start ? "Start" : "End"): \(head.map { $0 == .open ? "open arrow" : "filled arrow" } ?? "none")"
        b.accessibilityValue = selected ? "1" : "0"
        if selected { b.accessibilityTraits.insert(.selected) }
        b.heightAnchor.constraint(equalToConstant: 66.5).isActive = true
        return b
    }

    /// The selected style and arrowhead glyphs of this panel: the accent (it was
    /// #3896DF).
    static let blue = NibPalette.accent

    /// The style tiles' glyphs: a 17 x 2 pt line with round ends; dashes 4 pt every 6.5 pt,
    /// dots 2 pt every 3.875 pt; dash-dot (Nib's own) a dash, a dot and a dash.
    static func lineGlyph(_ dash: ShapeDash) -> UIImage {
        let size = CGSize(width: 21, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            UIColor.black.setStroke()
            g.setLineWidth(2)
            g.setLineCap(.round)
            let y = size.height / 2, x0: CGFloat = 2, length: CGFloat = 17
            func segment(_ a: CGFloat, _ b: CGFloat) {
                g.move(to: CGPoint(x: x0 + a + 1, y: y)); g.addLine(to: CGPoint(x: x0 + b - 1, y: y))
            }
            switch dash {
            case .dashed: for i in 0..<3 { segment(CGFloat(i) * 6.5, CGFloat(i) * 6.5 + 4) }
            case .dotted: for i in 0..<5 { segment(CGFloat(i) * 3.75, CGFloat(i) * 3.75 + 2) }
            // A dash, a dot, a dash (pens only), 3 pt apart like the ink's gaps.
            case .dashDotted: segment(0.5, 4.5); segment(7.5, 9.5); segment(12.5, 16.5)
            default: segment(0, length)
            }
            g.strokePath()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// The head tiles' glyphs: none is a 17.5 x 2 pt line; open is an 18 pt arrow with 7 pt
    /// barbs at 45 degrees (16 pt tall); filled is a 19.5 pt arrow whose head is 9 pt long and 15 pt
    /// tall. Lines 1.5 pt with round ends. Pointing left at the start, right at the end.
    static func headGlyph(_ head: ArrowHead?, start: Bool) -> UIImage {
        let size = CGSize(width: 24, height: 18)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            UIColor.black.setStroke()
            UIColor.black.setFill()
            g.setLineCap(.round)
            g.setLineJoin(.round)
            let y = size.height / 2
            // Drawn pointing right, mirrored for the start column.
            if start { g.translateBy(x: size.width, y: 0); g.scaleBy(x: -1, y: 1) }
            switch head {
            case .open?:
                g.setLineWidth(1.5)
                let tip = CGPoint(x: 21.75, y: y)
                g.move(to: CGPoint(x: 4.5, y: y)); g.addLine(to: tip)
                g.move(to: CGPoint(x: tip.x - 7, y: y - 7)); g.addLine(to: tip); g.addLine(to: CGPoint(x: tip.x - 7, y: y + 7))
                g.strokePath()
            case .filled?:
                g.setLineWidth(1.5)
                let tip = CGPoint(x: 22, y: y)
                g.move(to: CGPoint(x: 3.25, y: y)); g.addLine(to: CGPoint(x: tip.x - 8, y: y)); g.strokePath()
                g.setLineWidth(1)
                g.move(to: tip)
                g.addLine(to: CGPoint(x: tip.x - 8.5, y: y - 7)); g.addLine(to: CGPoint(x: tip.x - 8.5, y: y + 7))
                g.closePath()
                g.drawPath(using: .fillStroke)
            default:
                g.setLineWidth(2)
                g.move(to: CGPoint(x: 4.25, y: y)); g.addLine(to: CGPoint(x: 19.75, y: y)); g.strokePath()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

extension ObjectsController {
    /// The shapes bar's Stroke Settings, attached to its button (it hangs under the bar
    /// with its arrow on the button).
    func showShapeToolStroke(from anchor: UIView) {
        let page = ShapeStrokeSettingsPage(tool: shapeTool) { [weak self] t, actionName in
            guard let self else { return }
            let old = shapeTool
            shapeTool = t
            shapeTool.save()
            if shapeSelectionShowsTools {
                restyleSelectedShapes(actionName) { s in
                    guard var stroke = s.stroke else { return }
                    if t.width != old.width { stroke.width = t.width }
                    // A picked pattern replaces exact imported dash lengths.
                    if t.dash != old.dash { stroke.dash = t.dash; stroke.dashLengths = nil }
                    if t.rounded != old.rounded { stroke.rounded = t.rounded ? nil : false }
                    s.stroke = stroke
                    if s.shape == .line, t.startHead != old.startHead || t.endHead != old.endHead {
                        s.startHead = t.startHead
                        s.endHead = t.endHead
                        s.arrowEnd = t.endHead != nil ? true : (s.isConnector ? false : nil)
                    }
                }
            }
        }
        let nav = PopoverPage.popover(page, from: anchor, arrows: [.up, .down])
        // The panel hangs 4 pt lower than Nib's did (title 4 pt lower, measured): the shapes
        // tile is 37 pt tall against the writing bar's 45, centred on the same bar, so its bottom is 4 pt
        // higher. Anchored at the 45 pt tile's bottom, as the pen's Stroke Settings is.
        if let p = nav.popoverPresentationController {
            var r = anchor.bounds
            r.size.height += 4
            p.sourceRect = r
        }
        host.present(nav)
    }
}
