import UIKit
import NibFormat
import NibEditing
import NibShapes
import NibStroke
import NibInk

/// A popover page that shows part of `ToolState`; the editor pushes every change to the open
/// popover's pages so they always show what the canvas uses.
@MainActor
protocol ToolStatePage: AnyObject {
    func update(_ state: ToolState)
}

/// The tool popovers, as pages of one navigation popover: pen type
/// with its `Settings` rows, pencil and highlighter options, Stroke
/// Settings, eraser type and eraser Advanced Settings. The colour picker is
/// `ToolColorPage`. The ink sliders (tip sharpness, pressure, flatness, stabilization) and
/// the Reduce Latency, rotation and speed switches are stored in `ToolState`; the ink engine reads
/// them once ink feel is in scope.
final class ToolPopoverController: PopoverPage, ToolStatePage {
    enum Kind: Equatable {
        case penType, inkOptions, thickness, color, eraserType, eraserOptions
        /// Tape and Draw Shape.
        case tapeOptions, drawShapeOptions
        /// Laser Pointer type.
        case laser
        /// Pushed pages.
        case penSettings, drawAndHold, penGestures
        /// Edit Saved Styles (`ToolPopovers+SavedStyles.swift`).
        case savedStyles
    }

    let kind: Kind
    private(set) var state: ToolState
    var onChange: ((ToolState) -> Void)?
    /// Eraser Advanced Settings > `Clear Page`.
    var onClearPage: (() -> Void)?
    /// Tape popover > `Remove All Tape`.
    var onRemoveAllTape: (() -> Void)?
    private weak var slider: UISlider?
    private weak var sliderValue: UILabel?

    override var pageWidth: CGFloat {
        switch kind {
        case .thickness: 320
        case .eraserType: 394
        case .laser: 290
        default: 393
        }
    }

    /// The switches end 16 pt inside the card (track at 298 pt in a 393 pt popover).
    /// The eraser's Advanced Settings keep theirs at 300.
    override var switchTrailingInset: CGFloat { kind == .eraserOptions ? 0 : 2 }

    /// Stroke Settings has its own insets (tiles 19.5 pt in, the slider ends 24 pt above
    /// the popover's bottom).
    override var stackMargins: NSDirectionalEdgeInsets {
        // Draw Shape ends 55 pt under its last card.
        if kind == .drawShapeOptions { var m = super.stackMargins; m.bottom = 55; return m }
        // The caption's cap top 47 pt under the title's centre, 14 pt at the bottom.
        if kind == .eraserOptions { var m = super.stackMargins; m.top = 7; m.bottom = 14; return m }
        // 3 pt less under the footnote.
        if kind == .eraserType { var m = super.stackMargins; m.bottom = 17; return m }
        // The pencil and highlighter options end 35 pt under their last
        // card (popovers 421 and 341 pt tall).
        if kind == .inkOptions { var m = super.stackMargins; m.bottom += 14.5; return m }
        guard kind == .thickness else { return super.stackMargins }
        return NSDirectionalEdgeInsets(top: 12.5, leading: 19.5, bottom: 24, trailing: 19.5)
    }

    init(kind: Kind, state: ToolState) {
        self.kind = kind
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        view.accessibilityIdentifier = "popover.\(kind)"
        super.viewDidLoad()
    }

    /// The eraser's Advanced Settings popover is black; its bar, arrow and container
    /// follow (`PopoverPage.popover` sets them before it is presented).
    override var surfaceColor: UIColor { kind == .eraserOptions ? Self.eraserOptionsBackground : super.surfaceColor }

    /// Also the pages pushed on top of this one.
    func update(_ newState: ToolState) {
        state = newState
        for case let page as ToolPopoverController in navigationController?.viewControllers ?? [] where page !== self {
            page.state = newState
            page.refresh()
        }
        refresh()
    }

    private func refresh() {
        guard isViewLoaded else { return }
        // A change the page's controls show in place (a slider's value, a switch, the preview) updates
        // them; the page rebuilt every row under the finger's lift before. A rebuild is for a new layout only.
        if !Self.oldRebuilds, let builtKey, layoutKey(state) == builtKey {
            for b in bindings { b.apply(state) }
            #if DEBUG
            PopoverProbe.inPlace += 1
            #endif
            return
        }
        // While the thickness slider is dragged only its label follows (a rebuild ends the drag).
        if kind == .thickness, let slider, slider.isTracking {
            refreshThicknessLabel()
            return
        }
        // A slider-card value lands when the finger lifts; never rebuild under a drag.
        if isDraggingSlider { return }
        rebuild()
    }

    /// A control that shows part of `state` and follows it in place: `apply` shows a state, `neutral` sets the
    /// part it shows to a fixed value. Two states equal after every `neutral` of the page build the same rows.
    private struct Binding {
        var apply: (ToolState) -> Void
        var neutral: (inout ToolState) -> Void
    }

    private var bindings: [Binding] = []
    /// `layoutKey(state)` when the page was built.
    private var builtKey: ToolState?

    func bind(_ apply: @escaping (ToolState) -> Void, neutral: @escaping (inout ToolState) -> Void) {
        bindings.append(Binding(apply: apply, neutral: neutral))
    }

    private func layoutKey(_ s: ToolState) -> ToolState {
        var k = s
        for b in bindings { b.neutral(&k) }
        return k
    }

    /// A switch row of `bindSwitch`'s page follows `read` in place.
    private func bindSwitch(_ row: UIView, _ read: @escaping (ToolState) -> Bool,
                            neutral: @escaping (inout ToolState) -> Void) -> UIView {
        let toggle = row.subviews.compactMap { $0 as? UISwitch }.first
        bind({ [weak toggle] s in
            guard let toggle, toggle.isOn != read(s) else { return }
            toggle.setOn(read(s), animated: true)
        }, neutral: neutral)
        return row
    }

    /// The width and colour of the current tool's selected slot (the preview and the thickness slider show them).
    private static func neutralSlot(_ s: inout ToolState) {
        s.setSelectedWidth(0)
        if s.tool.isInking, let black = RGBA(hex: "#000000FF") { s.setSelectedColor(black) }
        s.recentColors = []
    }

    func change(_ edit: (inout ToolState) -> Void) {
        var s = state
        edit(&s)
        guard s != state else { return }
        onChange?(s)
    }

    func push(_ kind: Kind) {
        let page = ToolPopoverController(kind: kind, state: state)
        page.onChange = onChange
        page.onClearPage = onClearPage
        page.onRemoveAllTape = onRemoveAllTape
        navigationController?.pushViewController(page, animated: true)
    }

    override func build() {
        bindings = []
        previewView = nil
        previewShown = nil
        defer { builtKey = layoutKey(state) }
        switch kind {
        case .penType: buildPenType()
        case .inkOptions: buildInkOptions()
        case .thickness: buildThickness()
        case .color: break
        case .eraserType: buildEraserType()
        case .eraserOptions: buildEraserOptions()
        case .penSettings: buildPenSettings()
        case .drawAndHold: buildDrawAndHold()
        case .penGestures: buildPenGestures()
        case .tapeOptions: buildTape()
        case .drawShapeOptions: buildDrawShape()
        case .laser: buildLaser()
        case .savedStyles: buildSavedStylesPage()
        }
    }

    // MARK: Pen

    private func buildPenType() {
        title = state.penType.title
        stack.addArrangedSubview(preview())
        let tiles = ToolState.PenType.allCases.map { type in
            tile(symbol: type.symbol, title: type.title, id: "penType.\(type.rawValue)",
                 selected: type == state.penType, canvas: true) { [weak self] in
                self?.change { $0.penType = type }
            }
        }
        let typeCard = tileCard(tiles)
        typeCard.heightAnchor.constraint(equalToConstant: PopoverMetrics.tileHeight).isActive = true
        stack.addArrangedSubview(typeCard)
        // 19.5 pt from the tiles to the slider card.
        stack.setCustomSpacing(19.5, after: typeCard)
        // Four sliders with percentages between the tiles and Settings.
        let type = state.penType
        let feel = state.feel(for: type)
        func with(_ s: ToolState, _ path: WritableKeyPath<ToolState.PenFeel, Double>, _ v: Double) -> ToolState {
            var s = s
            var f = s.feel(for: type)
            f[keyPath: path] = v
            s.setFeel(f, for: type)
            return s
        }
        func row(_ title: String, _ id: String, _ path: WritableKeyPath<ToolState.PenFeel, Double>, ticks: Int) -> SliderRow {
            bind({ [weak self] s in self?.setCardSlider(id, value: s.feel(for: type)[keyPath: path]) },
                 neutral: { $0.setFeel(ToolState.PenFeel.defaults(for: type), for: type) })
            // The preview follows the knob while the finger is down; the value is stored at the lift.
            return SliderRow(title: title, id: id, value: feel[keyPath: path], ticks: ticks,
                             set: { [weak self] v in self?.change { $0 = with($0, path, v) } },
                             live: { [weak self] v in
                                 guard let self else { return }
                                 // From the current state: another slider's change since the page was built stays.
                                 showPreview(for: with(self.state, path, v), live: true)
                             })
        }
        // Each pen shows the sliders that change its ink (`PenType.sliders`): the ball pen
        // Stroke Stabilization only, the fountain and brush pens all four.
        stack.addArrangedSubview(sliderCard(type.sliders.map { slider in
            switch slider {
            case .tipSharpness: row("Tip Sharpness", "pen.tipSharpness", \.tipSharpness, ticks: 5)
            case .pressureSensitivity: row("Pressure Sensitivity", "pen.pressure", \.pressureSensitivity, ticks: 5)
            case .tipFlatness: row("Tip Flatness", "pen.tipFlatness", \.tipFlatness, ticks: 4)
            case .stabilization: row("Stroke Stabilization", "pen.stabilization", \.stabilization, ticks: 0)
            }
        }))
        stack.addArrangedSubview(section("Settings"))
        // No Writing Aids row: writing aids for handwriting are left out.
        // Math Assist is cloud AI and stays out. Palette Shortcuts is left out for now.
        stack.addArrangedSubview(card([
            drillRow(title: "Pen Settings", id: "pen.settings") { [weak self] in self?.push(.penSettings) },
        ]))
        addSavedStylesSection()
    }

    /// Pen Settings: React to Pen Rotation, Adjust Thickness by Speed and
    /// Reduce Latency, then Draw and Hold and Pen Gestures. The three switches
    /// are stored; the ink engine reads them once ink feel is in scope.
    private func buildPenSettings() {
        title = "Pen Settings"
        // A "Settings" caption over the card.
        stack.addArrangedSubview(section("Settings"))
        stack.addArrangedSubview(card([
            bindSwitch(switchRow(title: "React to Pen Rotation", id: "pen.rotation", isOn: state.reactToPenRotation) { [weak self] on in
                self?.change { $0.reactToPenRotation = on }
            }, { $0.reactToPenRotation }, neutral: { $0.reactToPenRotation = false }),
            bindSwitch(switchRow(title: "Adjust Thickness by Speed", id: "pen.speed", isOn: state.adjustThicknessBySpeed) { [weak self] on in
                self?.change { $0.adjustThicknessBySpeed = on }
            }, { $0.adjustThicknessBySpeed }, neutral: { $0.adjustThicknessBySpeed = false }),
            latencyRow(for: .pen),
            drillRow(title: "Draw and Hold", id: "pen.drawAndHold") { [weak self] in self?.push(.drawAndHold) },
            drillRow(title: "Pen Gestures", id: "pen.gestures") { [weak self] in self?.push(.penGestures) },
        ]))
    }

    private func latencyRow(for tool: ToolState.Tool) -> UIView {
        bindSwitch(switchRow(title: "Reduce Latency", id: "\(tool.rawValue).latency", isOn: state.reducesLatency(tool)) { [weak self] on in
            self?.change { $0.setReducesLatency(on, for: tool) }
        }, { $0.reducesLatency(tool) }, neutral: { $0.setReducesLatency(false, for: tool) })
    }

    /// Draw and Hold. The advanced options are shared with Draw Shape.
    private func buildDrawAndHold() {
        title = "Draw and Hold"
        stack.addArrangedSubview(card([
            bindSwitch(switchRow(title: "Draw and Hold", id: "ink.drawAndHold", isOn: state.drawAndHold) { [weak self] on in
                self?.change { $0.drawAndHold = on }
            }, { $0.drawAndHold }, neutral: { $0.drawAndHold = false }),
        ]))
        stack.addArrangedSubview(footnote("Transform your drawing into perfect shapes when you draw and hold your pencil."))
        stack.addArrangedSubview(section("Advanced Options"))
        stack.addArrangedSubview(shapeOptionsCard(enabled: { $0.drawAndHold }))
    }

    /// `Snap to Other Shapes` and `Fill Color` (Draw and Hold, Draw Shape); `enabled` greys them in place.
    private func shapeOptionsCard(enabled: ((ToolState) -> Bool)? = nil) -> UIView {
        let on = enabled?(state) ?? true
        let rows = [
            bindSwitch(switchRow(title: "Snap to Other Shapes", id: "ink.snapToShapes", isOn: state.snapToOtherShapes,
                                 enabled: on) { [weak self] on in self?.change { $0.snapToOtherShapes = on } },
                       { $0.snapToOtherShapes }, neutral: { $0.snapToOtherShapes = false }),
            bindSwitch(switchRow(title: "Fill Color", id: "ink.fillColor", isOn: state.shapeFillColor,
                                 enabled: on) { [weak self] on in self?.change { $0.shapeFillColor = on } },
                       { $0.shapeFillColor }, neutral: { $0.shapeFillColor = false }),
        ]
        if let enabled {
            bind({ s in rows.forEach { Self.setRowEnabled($0, enabled(s)) } }, neutral: { _ in })
        }
        return card(rows)
    }

    /// Greys a `switchRow` in or out in place: its switch, title and glyph, as `switchRow` draws them.
    private static func setRowEnabled(_ row: UIView, _ enabled: Bool) {
        for v in row.subviews {
            if let s = v as? UISwitch { s.isEnabled = enabled }
            if let l = v as? UILabel { l.textColor = enabled ? .label : .tertiaryLabel }
            if let i = v as? UIImageView { i.tintColor = enabled ? .label : .tertiaryLabel }
        }
    }

    /// Pen Gestures, live: the detectors (`PenGestureSettings`, saved per device)
    /// run after each pen or pencil stroke. Erase Shapes and Highlighter also governs the eraser, so it
    /// stays available with Scribble to Erase off.
    private func buildPenGestures() {
        title = "Pen Gestures"
        let g = PenGestureSettings.load()
        func set(_ edit: @escaping (inout PenGestureSettings) -> Void) -> (Bool) -> Void {
            { _ in
                var s = PenGestureSettings.load()
                edit(&s)
                s.save()
                #if DEBUG
                PopoverProbe.inPlace += 1
                #endif
            }
        }
        let shapesRow = switchRow(title: "Erase Shapes and Highlighter", id: "pen.scribbleShapes",
                                  isOn: g.eraseShapesAndHighlighter,
                                  action: set { $0.eraseShapesAndHighlighter.toggle() })
        stack.addArrangedSubview(card([
            switchRow(title: "Scribble to Erase", id: "pen.scribbleToErase", isOn: g.scribbleToErase,
                      action: set { $0.scribbleToErase.toggle() }),
            shapesRow,
        ]))
        stack.addArrangedSubview(footnote(PenGestureSettings.scribbleCaption))
        // No Circle to Lasso switch while nothing turns a loop into a lasso (a pen loop stays ink; a
        // Pencil long-press trigger is not built). The stored value is kept.
    }

    // MARK: Tape and Draw Shape

    /// Tape popover: preview, `Straight Tape`, red `Remove All Tape` (this page's strips, one undo
    /// step). No `React to Pen Rotation` row: the tape ignores the Pencil's roll.
    private func buildTape() {
        title = "Tape"
        let preview = UIImageView(image: Self.tapePreview(color: state.tape.color.uiColor,
                                                          light: traitCollection.userInterfaceStyle == .light))
        bind({ [weak self, weak preview] s in
            guard let self else { return }
            preview?.image = Self.tapePreview(color: s.tape.color.uiColor, light: traitCollection.userInterfaceStyle == .light)
        }, neutral: Self.neutralSlot)
        preview.contentMode = .center
        preview.accessibilityIdentifier = "popover.preview"
        // The preview band is 125 pt (Settings 25 pt higher than with the earlier 150).
        preview.heightAnchor.constraint(equalToConstant: 125).isActive = true
        stack.addArrangedSubview(preview)
        stack.addArrangedSubview(section("Settings"))
        stack.addArrangedSubview(card([
            bindSwitch(switchRow(title: "Straight Tape", id: "tape.straight", isOn: state.straightTape) { [weak self] on in
                self?.change { $0.straightTape = on }
            }, { $0.straightTape }, neutral: { $0.straightTape = false }),
        ]))
        var remove = UIButton.Configuration.plain()
        var t = AttributedString("Remove All Tape")
        t.font = .systemFont(ofSize: Self.rowFont)
        remove.attributedTitle = t
        remove.baseForegroundColor = .systemRed
        let button = UIButton(configuration: remove, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let action = onRemoveAllTape
            PopoverMotion.dismiss(self) { action?() }
        })
        button.accessibilityIdentifier = "tape.removeAll"
        button.isEnabled = onRemoveAllTape != nil
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        stack.addArrangedSubview(button)
    }

    /// Our own preview art: "hide content" over "hide" and a strip of the tape's colour.
    static func tapePreview(color: UIColor, light: Bool) -> UIImage {
        let key = "tape.\(RGBA(color).hex).\(light)" as NSString
        if let hit = previewCache.object(forKey: key) { return hit }
        let made = drawTapePreview(color: color, light: light)
        previewCache.setObject(made, forKey: key)
        return made
    }

    private static func drawTapePreview(color: UIColor, light: Bool) -> UIImage {
        let size = CGSize(width: 200, height: 84)
        return UIGraphicsImageRenderer(size: size).image { _ in
            // The sample words are about 20 pt.
            let font = UIFont.systemFont(ofSize: 21, weight: .semibold).withRoundedDesign()
            let ink: UIColor = light ? .black : .white
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
            let hide = NSAttributedString(string: "hide", attributes: attrs)
            let content = NSAttributedString(string: "content", attributes: attrs)
            let gap: CGFloat = 12
            let x0 = (size.width - hide.size().width - gap - content.size().width) / 2
            hide.draw(at: CGPoint(x: x0, y: 10))
            content.draw(at: CGPoint(x: x0 + hide.size().width + gap, y: 10))
            hide.draw(at: CGPoint(x: x0, y: 44))
            ink.setFill() // S3w6 (056): the sample strip is in the text colour, not the tape's.
            UIBezierPath(rect: CGRect(x: x0 + hide.size().width + gap, y: 49, width: content.size().width,
                                      height: 21)).fill()
        }
    }

    /// Draw Shape popover: `Require Hold to Snap`, then `Snap to Other Shapes` and
    /// `Fill Color` under `Advanced Options`.
    private func buildDrawShape() {
        title = "Draw Shape"
        stack.addArrangedSubview(section("Settings"))
        stack.addArrangedSubview(card([
            bindSwitch(switchRow(title: "Require Hold to Snap", id: "drawShape.requireHold",
                                 isOn: state.drawShapeRequiresHold) { [weak self] on in
                self?.change { $0.drawShapeRequiresHold = on }
            }, { $0.drawShapeRequiresHold }, neutral: { $0.drawShapeRequiresHold = false }),
        ]))
        stack.addArrangedSubview(section("Advanced Options"))
        stack.addArrangedSubview(shapeOptionsCard())
    }

    // MARK: Laser Pointer

    /// `Laser Pointer`, two tiles `Dot` and `Line` with red glyphs.
    private func buildLaser() {
        title = "Laser Pointer"
        let tiles = ToolState.LaserMode.allCases.map { mode in
            tile(symbol: mode == .dot ? "laserDot" : "laserLine", title: mode.title, id: "laser.\(mode.rawValue)",
                 selected: mode == state.laserMode, tint: UIColor(red: 1, green: 0.16, blue: 0.14, alpha: 1),
                 canvas: true) { [weak self] in
                self?.change { $0.laserMode = mode }
            }
        }
        let typeCard = tileCard(tiles)
        typeCard.heightAnchor.constraint(equalToConstant: 82).isActive = true
        stack.addArrangedSubview(typeCard)
    }

    // MARK: Pencil and highlighter

    /// Pencil: preview, then Reduce Latency and Draw and Hold. Highlighter: no
    /// preview, a STROKE STABILIZATION slider, then Reduce Latency and Draw in Straight Line.
    private func buildInkOptions() {
        title = state.tool == .highlighter ? "Highlighter" : "Standard Pencil"
        if state.tool == .highlighter {
            bind({ [weak self] s in self?.setCardSlider("highlighter.stabilization", value: s.highlighterStabilization) },
                 neutral: { $0.highlighterStabilization = 0 })
            let stabilization = sliderCard([
                .init(title: "Stroke Stabilization", id: "highlighter.stabilization", value: state.highlighterStabilization,
                      ticks: 0) { [weak self] v in self?.change { $0.highlighterStabilization = v } },
            ])
            stack.addArrangedSubview(stabilization)
            // The Settings card 47 pt under the slider card, not 48.5.
            stack.setCustomSpacing(PopoverMetrics.cardToSection - 1, after: stabilization)
            stack.addArrangedSubview(section("Settings"))
            stack.addArrangedSubview(card([
                latencyRow(for: .highlighter),
                bindSwitch(switchRow(title: "Draw in Straight Line", id: "highlighter.straightLine",
                                     isOn: state.highlighterStraightLine) { [weak self] on in
                    self?.change { $0.highlighterStraightLine = on }
                }, { $0.highlighterStraightLine }, neutral: { $0.highlighterStraightLine = false }),
            ]))
        } else {
            stack.addArrangedSubview(preview())
            stack.addArrangedSubview(section("Settings"))
            stack.addArrangedSubview(card([
                latencyRow(for: .pencil),
                drillRow(title: "Draw and Hold", id: "pencil.drawAndHold") { [weak self] in self?.push(.drawAndHold) },
            ]))
        }
    }

    // MARK: Stroke Settings

    private var toolName: String {
        switch state.tool {
        case .highlighter, .pencil, .tape: state.tool.title
        default: "Pen"
        }
    }

    private func buildThickness() {
        guard let preset = state.activePreset else { return }
        title = "Stroke Settings"
        navigationItem.leftBarButtonItem = roundBarItem(symbol: "sliders", id: "stroke.settings",
                                                        label: "settings", canvas: true, action: nil)
        // Draw Shape draws Dashed and Dotted as short PencilKit strokes
        // (`InkSnapping.dashes`). The ball, fountain and brush pens draw them on Nib Ink
        // (`StrokeDash`); a pen on PencilKit shows them disabled. The pencil and the highlighter have no
        // style, so their Stroke Settings have no style row (it did nothing there).
        // The tape has no line style either (its tiles could only show Solid), so it has no row.
        let styleRow = state.tool != .pencil && state.tool != .highlighter && state.tool != .tape
        let shapes = state.tool == .drawShape
        let pens = state.tool == .pen && InkEngine.style(for: state) != nil
        let pen = state.tool == .pen
        let current: ShapeDash = shapes ? state.drawShapeDash : pens ? state.penDash : .solid
        // The pens have a fourth style, Dash-Dot (Nib's own; shapes keep three). Its symbol is a stand-in:
        // every tile's image is its `lineGlyph`.
        let kinds = [("Solid", "lineSolid", ShapeDash.solid), ("Dashed", "lineDashed", .dashed), ("Dotted", "lineDotted", .dotted)]
            + (pen ? [("Dash-Dot", "lineDashed", ShapeDash.dashDotted)] : [])
        let styles = kinds
            .map { name, symbol, dash -> UIButton in
                let available = shapes || pens || dash == .solid
                let b = tile(symbol: symbol, title: name, id: "stroke.\(dash.rawValue)", selected: dash == current,
                             tint: ShapeStrokeSettingsPage.blue, canvas: true) { [weak self] in
                    // A pen on PencilKit draws solid: its Solid tile sets the slot back to solid.
                    if shapes { self?.change { $0.drawShapeDash = dash } } else if pens || pen {
                        self?.change { $0.penDash = dash }
                    }
                }
                // R9: 17 x 2 pt line glyphs in blue, 33 pt into a 16 pt-cornered tile.
                b.configuration?.image = ShapeStrokeSettingsPage.lineGlyph(dash)
                b.configuration?.imagePadding = 20
                b.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 23, leading: 2, bottom: 16.5, trailing: 2)
                b.configuration?.background.cornerRadius = 16
                if !available {
                    b.toolTip = "\(name): needs Nib Ink"
                    b.isEnabled = false
                    b.accessibilityHint = "Needs Nib Ink"
                }
                return b
            }
        // Tiles 83.5 by 93 at 98.5 pt pitch.
        let row = UIStackView(arrangedSubviews: styles)
        row.distribution = .fillEqually
        row.spacing = 15
        row.heightAnchor.constraint(equalToConstant: 93.5).isActive = true
        if styleRow { stack.addArrangedSubview(row) }
        // The caps header 27.5 pt in, its cap top 40 pt under the tiles; the mm readout
        // 30.5 pt in; the wedge from 110 pt to 21.5 pt before the edge.
        let header = capsHeader("\(toolName) Thickness")
        header.textColor = .secondaryLabel
        let capTop = header.font.ascender - header.font.capHeight
        if styleRow { stack.setCustomSpacing(35.5 - capTop, after: row) }
        stack.addArrangedSubview(header.padded(top: 0, bottom: 0, leading: 8))
        let range = Self.sliderRange(for: state)
        // A white wedge, thin at the left and round at
        // the right, under a white knob with a dark dot.
        let slider = WedgeSlider()
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(preset.width)
        slider.accessibilityIdentifier = "thickness.slider"
        slider.accessibilityLabel = "Thickness"
        Self.setStops(slider, for: state.tool)
        slider.addAction(UIAction { [weak self, weak slider] _ in
            guard let self, let slider else { return }
            // The pencil has three sizes only (0.3, 0.9, 1.5 mm): the knob snaps to the nearest.
            slider.snapToStop()
            change { $0.setSelectedWidth(Double(slider.value)) }
            #if DEBUG
            if slider.isTracking { PopoverProbe.dragMoved(self) }
            #endif
        }, for: .valueChanged)
        #if DEBUG
        slider.addAction(UIAction { [weak self] _ in if let self { PopoverProbe.dragBegan(self) } }, for: .touchDown)
        slider.addAction(UIAction { [weak self] _ in if let self { PopoverProbe.dragEnded(self) } },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        #endif
        bind({ [weak self, weak slider] s in
            guard let self, let slider, let preset = s.activePreset else { return }
            if !slider.isTracking, abs(Double(slider.value) - preset.width) > 1e-6 { slider.value = Float(preset.width) }
            refreshThicknessLabel()
        }, neutral: Self.neutralSlot)
        let value = UILabel()
        // R9: the readout is about 16% smaller than the 12 pt caption (8 pt digits).
        value.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        value.textColor = .label
        value.accessibilityIdentifier = "thickness.value"
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.widthAnchor.constraint(equalToConstant: 67.5).isActive = true
        let sliderRow = UIStackView(arrangedSubviews: [value, slider])
        // R9: the wedge from 110 pt to 22 pt before the edge (it was 112 and 20.5).
        sliderRow.spacing = 10
        sliderRow.alignment = .center
        sliderRow.isLayoutMarginsRelativeArrangement = true
        sliderRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 11, bottom: 0, trailing: 1.5)
        // R9: 13 (was 15.5) keeps the track in place now that the 28 pt knob makes the row taller.
        stack.setCustomSpacing(13, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(sliderRow)
        self.slider = slider
        sliderValue = value
        refreshThicknessLabel()
    }

    /// The pencil's thickness slider stops at its three sizes; other tools' sliders
    /// are continuous.
    static func setStops(_ slider: WedgeSlider, for tool: ToolState.Tool) {
        slider.stops = tool == .pencil ? ToolState.pencilSizes.map(Float.init) : []
    }

    /// The tool's slot range (the inking tools at their fitted widths).
    static func sliderRange(for state: ToolState) -> ClosedRange<Double> {
        // The pencil's three sizes, 0.3 to 1.5 mm.
        if state.tool == .pencil { return ToolState.widthRange(for: .pencil) }
        // A Nib Ink pen: 0.10 to 2.00 mm, not PencilKit's ink range.
        if let gn = InkEngine.millimetreSliderPoints(for: state) { return gn }
        // Draw Shape keeps the range PencilKit's monoline ink gave it (0.5 to 4 pt) before PencilKit went (stage 5g).
        if state.tool == .drawShape { return 0.5...4 }
        return ToolState.widthRange(for: state.tool)
    }

    private func refreshThicknessLabel() {
        guard let preset = state.activePreset else { return }
        let range = Self.sliderRange(for: state)
        let shown = ToolOptionsBar.millimetres(min(max(preset.width, range.lowerBound), range.upperBound), for: state)
        sliderValue?.text = shown
        slider?.accessibilityValue = shown
        if let wedge = slider as? WedgeSlider {
            if let mm = Double(shown.split(separator: " ").first ?? "") { wedge.millimetres = mm }
            // The grown knob's dot in the tool's colour where it reads on the white pill, else black.
            let c = preset.color.components
            wedge.pillDotColor = c.flatMap { WidthPill.readsOnWhite(red: $0.red, green: $0.green, blue: $0.blue) ? preset.color.uiColor.withAlphaComponent(1) : nil }
        }
    }

    // MARK: Eraser

    private func buildEraserType() {
        title = "Eraser Type"
        // The captions break after the type (`Precision` over `Eraser`), the
        // tiles are 102.5 pt tall with the icon's centre 37.5 pt from their top.
        let tiles = ToolState.EraserMode.allCases.map { mode in
            let b = tile(symbol: Self.eraserSymbol(mode), title: "\(mode.title)\nEraser", id: "eraserType.\(mode.rawValue)",
                         selected: mode == state.eraserMode) { [weak self] in
                self?.change { $0.eraserMode = mode }
            }
            b.configuration?.titleAlignment = .center
            b.accessibilityLabel = "\(mode.title) Eraser"
            return b
        }
        let typeCard = tileCard(tiles)
        typeCard.heightAnchor.constraint(equalToConstant: 102.5).isActive = true
        stack.addArrangedSubview(typeCard)
        stack.setCustomSpacing(10.5, after: typeCard)
        let detail = footnote(state.eraserMode.detail)
        detail.textAlignment = .center
        detail.accessibilityIdentifier = "eraserType.detail"
        stack.addArrangedSubview(detail)
    }

    static func eraserSymbol(_ mode: ToolState.EraserMode) -> String {
        switch mode {
        case .precision: "eraserPrecision"
        case .standard: "eraserTool"
        case .stroke: "eraserStroke"
        }
    }

    /// In points: the only black tool popover. `ERASER FILTER`
    /// sits above its card (its cap top 47 pt under the title's centre, the card 9 pt under the caption),
    /// rows 52.5 pt with the glyph centred 27 pt and the title 53 pt into the card, hairlines from the
    /// title (the one above `Select all` across the card); the footnote 7.5 pt under the card, the
    /// second card 15.5 pt under it, 14 pt to the popover's bottom.
    static let eraserOptionsBackground = EditorPalette.dynamic(.black, light: PopoverPage.background)

    private func buildEraserOptions() {
        title = "Advanced Settings"
        // Off means the eraser leaves that tool's marks alone.
        let filters = ToolState.eraserFilterTools.map { tool in
            let row = switchRow(title: tool.title, id: "eraser.filter.\(tool.rawValue)", isOn: state.eraserErases(tool),
                                icon: WritingTool(tool).map(ToolOptionsBar.symbol)) { [weak self] on in
                self?.change { s in if on { s.eraserIgnores.remove(tool) } else { s.eraserIgnores.insert(tool) } }
            }
            (row as? UIStackView)?.spacing = 15
            return bindSwitch(row, { $0.eraserErases(tool) }, neutral: { $0.eraserIgnores = [] })
        }
        let header = capsHeader("Eraser Filter")
        header.textColor = .secondaryLabel
        // `Select all` is the last row of the filter card, left aligned, dimmed while
        // every tool is already on; Clear Page shares a card with Auto-Deselect.
        var selectAll = UIButton.Configuration.plain()
        var selectAllTitle = AttributedString("Select all")
        selectAllTitle.font = .systemFont(ofSize: Self.rowFont)
        selectAll.attributedTitle = selectAllTitle
        selectAll.contentInsets = .zero
        let selectAllButton = UIButton(configuration: selectAll, primaryAction: UIAction { [weak self] _ in
            self?.change { $0.eraserIgnores = [] }
        })
        // Dimmed while every tool is already on.
        selectAllButton.isEnabled = state.eraserIsFiltered
        bind({ [weak selectAllButton] s in selectAllButton?.isEnabled = s.eraserIsFiltered }, neutral: { $0.eraserIgnores = [] })
        selectAllButton.accessibilityIdentifier = "eraser.filter.selectAll"
        selectAllButton.contentHorizontalAlignment = .leading
        let headerRow = header.padded(top: 0, bottom: 0, leading: 16)
        stack.addArrangedSubview(headerRow)
        stack.setCustomSpacing(9, after: headerRow)
        let filterCard = card(filters + [selectAllButton], corner: Self.eraserCardCorner)
        Self.setRowHeights(in: filterCard, 52)
        Self.insetHairlines(in: filterCard, leading: 37, exceptLast: true)
        stack.addArrangedSubview(filterCard)
        stack.setCustomSpacing(7.5, after: filterCard)
        let note = footnote("The eraser ignores marks from any tool that's turned off.")
        // The line is 279 pt wide (it was 318 at 12 pt, 10.5 pt).
        note.font = .systemFont(ofSize: 10.5)
        note.preferredMaxLayoutWidth -= 32
        stack.addArrangedSubview(note.padded(top: 0, bottom: 0, leading: 16, trailing: 16))
        stack.setCustomSpacing(15.5, after: stack.arrangedSubviews.last ?? note)
        var clear = UIButton.Configuration.plain()
        var clearTitle = AttributedString("Clear Page")
        clearTitle.font = .systemFont(ofSize: Self.rowFont)
        clear.attributedTitle = clearTitle
        clear.baseForegroundColor = .systemRed
        clear.contentInsets = .zero
        let clearButton = UIButton(configuration: clear, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let action = onClearPage
            PopoverMotion.dismiss(self) { action?() }
        })
        clearButton.accessibilityIdentifier = "eraser.clearPage"
        clearButton.isEnabled = onClearPage != nil
        clearButton.contentHorizontalAlignment = .leading
        let clearCard = card([
            clearButton,
            bindSwitch(switchRow(title: "Auto-Deselect", id: "eraser.autoDeselect", isOn: state.eraserAutoDeselect) { [weak self] on in
                self?.change { $0.eraserAutoDeselect = on }
            }, { $0.eraserAutoDeselect }, neutral: { $0.eraserAutoDeselect = false }),
        ], corner: Self.eraserCardCorner)
        Self.setRowHeights(in: clearCard, 52)
        stack.addArrangedSubview(clearCard)
    }

    /// Every row of a `card` gets this height (rows are the card's views other than its hairlines).
    private static func setRowHeights(in card: UIView, _ height: CGFloat) {
        for row in (card as? UIStackView)?.arrangedSubviews ?? [] {
            // Only constraints made in code (not UIKit's intrinsic-size ones).
            if let c = row.constraints.first(where: { type(of: $0) == NSLayoutConstraint.self && $0.firstAttribute == .height && $0.secondItem == nil }) {
                guard c.constant > 2 else { continue }
                c.constant = height
            } else {
                row.heightAnchor.constraint(equalToConstant: height).isActive = true
            }
        }
    }

    /// Hairlines of a `card` start `leading` points into the row margins (at the row titles), the last
    /// one across the card when `exceptLast` (above `Select all`).
    private static func insetHairlines(in card: UIView, leading: CGFloat, exceptLast: Bool) {
        guard let card = card as? UIStackView else { return }
        let lines = card.arrangedSubviews.filter { $0.constraints.contains { $0.firstAttribute == .height && $0.constant < 2 } }
        for (i, line) in lines.enumerated() {
            let full = exceptLast && i == lines.count - 1
            let inset = full ? -card.directionalLayoutMargins.leading : leading
            let mask = UIView()
            mask.translatesAutoresizingMaskIntoConstraints = false
            line.backgroundColor = .clear
            line.addSubview(mask)
            // (79, 83, 85) on the (42, 45, 46) card.
            mask.backgroundColor = UIColor(white: 1, alpha: 0.17)
            NSLayoutConstraint.activate([
                mask.topAnchor.constraint(equalTo: line.topAnchor),
                mask.bottomAnchor.constraint(equalTo: line.bottomAnchor),
                mask.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: inset),
                mask.trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: full ? card.directionalLayoutMargins.trailing : 0),
            ])
        }
    }

    // MARK: Preview

    /// A sample stroke drawn by Nib Ink as the tool draws, in white on the dark popover, with a simulated pressure swell so pressure-sensitive inks show their shape.
    private func preview() -> UIView {
        let image = UIImageView()
        image.contentMode = .center
        image.accessibilityIdentifier = "popover.preview"
        // The tiles start 97 pt under the title bar (19 pt inset plus this); the pencil's
        // preview band is 45 pt taller.
        image.heightAnchor.constraint(equalToConstant: state.tool == .pencil ? 141 : 96).isActive = true
        previewView = image
        showPreview(for: state, live: false)
        // The sample follows the pen's width, colour and feel in place.
        bind({ [weak self] s in self?.showPreview(for: s, live: false) }, neutral: { s in
            Self.neutralSlot(&s)
            s.setFeel(ToolState.PenFeel(), for: s.penType)
        })
        return image
    }

    private weak var previewView: UIImageView?
    /// The key of the sample `previewView` shows (or is rendering).
    private var previewShown: NSString?

    /// Shows the sample for `s` in `previewView`. A pen's sample is drawn by the engine at once (about a millisecond),
    /// so it follows a slider under the finger (`live`); the pencil's and highlighter's (`previewImage`, graphite and
    /// a larger image) fill in on the next turn of the run loop. Cached per look.
    private func showPreview(for s: ToolState, live: Bool) {
        guard let image = previewView else { return }
        let light = traitCollection.userInterfaceStyle == .light || navigationController?.overrideUserInterfaceStyle == .light
        let key = Self.previewKey(s, light: light)
        guard key != previewShown else { return }
        previewShown = key
        func shown(_ made: UIImage) {
            image.image = made
            image.accessibilityValue = key as String
            #if DEBUG
            PopoverProbe.preview = key as String
            if live { PopoverProbe.live += 1 }
            #endif
        }
        if let hit = Self.previewCache.object(forKey: key) {
            shown(hit)
        } else if let style = Self.engineStyle(for: s) {
            guard let made = PerfLog.measure("popover.preview", { Self.engineImage(style, light: light) }) else { return }
            // A drag passes through hundreds of looks: only the settled ones are kept.
            if !live { Self.previewCache.setObject(made, forKey: key) }
            shown(made)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let made = PerfLog.measure("popover.preview", { Self.previewImage(for: s, light: light) }) else { return }
                Self.previewCache.setObject(made, forKey: key)
                guard let self, previewShown == key else { return }
                shown(made)
            }
        }
    }

    /// The sample for `s` drawn into the cache before a popover asks for it (`MenuWarmup`): idle time after the
    /// editor appears and the press on a tool button, so the pen popover shows it in its first frame.
    static func warmPreview(for s: ToolState, light: Bool) {
        let key = previewKey(s, light: light)
        guard previewCache.object(forKey: key) == nil else { return }
        let made = PerfLog.measure("popover.previewWarm") { () -> UIImage? in
            if let style = engineStyle(for: s) { return engineImage(style, light: light) }
            return previewImage(for: s, light: light)
        }
        if let made { previewCache.setObject(made, forKey: key) }
    }

    private static let previewCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 64
        return c
    }()

    /// The look a sample shows: the tool, pen type, slot width and colour, and the Nib Ink style (its feel,
    /// stabilization and nib) when the pen draws with Nib Ink.
    private static func previewKey(_ s: ToolState, light: Bool) -> NSString {
        let engine = engineStyle(for: s).map { "\($0.width).\($0.stabilization).\(String(describing: $0.feel)).\(String(describing: $0.dash))" } ?? "tool"
        return "\(light).\(s.tool.rawValue).\(s.penType.rawValue).\(s.activePreset?.width ?? 0).\(s.activePreset?.color.hex ?? "").\(engine)" as NSString
    }

    /// The Nib Ink style of the pen's sample, nil for the pencil's and highlighter's (`previewImage`).
    private static func engineStyle(for s: ToolState) -> StrokeStyle? {
        guard s.tool == .pen, var style = InkEngine.style(for: s) else { return nil }
        // The slot's Dashed or Dotted shows in the sample as the pen draws it.
        style.dash = EditorViewController.penDash(s.penDash)
        return style
    }

    /// The engine's sample (`PenOptionsSample`): an S curve shaped by the engine with the pen's style and
    /// tuning, as a Pencil stroke with a pressure swell and a little hand tremor (so Stroke Stabilization shows),
    /// drawn 2.2 times the ink's size (the fountain and brush 4.4 times, so Tip Sharpness
    /// shows: `PenOptionsSample.scale`), white on the dark popover, black on the light.
    static func engineImage(_ style: StrokeStyle, light: Bool) -> UIImage? {
        let size = CGSize(width: PenOptionsSample.imageWidth, height: PenOptionsSample.imageHeight)
        let k = PenOptionsSample.scale(style.tool)
        var s = style
        s.color = light ? InkColor(r: 0, g: 0, b: 0, a: 1) : InkColor(r: 1, g: 1, b: 1, a: 1)
        let tuning = InkEngine.tuning(for: s, pageWidth: InkEngine.referencePageWidth)
        guard let stroke = PenOptionsSample.stroke(s, tuning: tuning) else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.scaleBy(x: k, y: k)
            EngineInk.drawVector([stroke], in: ctx.cgContext)
        }
    }

    /// The Ball Pen sample curve (`PenOptionsSample.curve`), in the 220 x 100 pt image.
    static func penSample(_ t: CGFloat) -> CGPoint {
        let p = PenOptionsSample.curve(Double(t))
        return CGPoint(x: p.x, y: p.y)
    }

    /// The pencil's and highlighter's sample, drawn by Nib Ink as the tool draws.
    /// The highlighter's is the S curve at 2.2 times the
    /// ink's size (less for lines over 30 pt) in the pen's 220 x 100 pt image, in its colour; the pencil's a long, fine,
    /// mid-grey line across most of the popover at the ink's own size, low at the left, rising to a crest at about 70%.
    static func previewImage(for state: ToolState, light: Bool = false) -> UIImage? {
        guard var style = InkEngine.style(for: state) else { return nil }
        let pencil = state.tool == .pencil
        let size = pencil ? CGSize(width: 330, height: 120) : CGSize(width: 220, height: 100)
        // The highlighter's widest slots draw a 20 pt line: at 2.2 times its caps and crest would leave the image, so
        // the sample shrinks to keep the line at most 30 pt.
        let k: Double = pencil ? 1 : min(2.2, 30 / max(style.width, 0.1))
        if pencil {
            let g = light ? 0.3 : 0.62
            style.color = InkColor(r: g, g: g, b: g, a: 1)
        } else if state.tool != .highlighter {
            style.color = light ? InkColor(r: 0, g: 0, b: 0, a: 1) : InkColor(r: 1, g: 1, b: 1, a: 1)
        }
        let samples = SyntheticInk.stroke(name: "preview", duration: 0.7, jitter: 0.25, seed: 7,
                                          force: { u in pencil ? 0.55 + 0.35 * sin(u * .pi) : 0.2 + 0.6 * sin(u * .pi) }) { u in
            let p: (x: Double, y: Double) = pencil
                ? (10 + (Double(size.width) - 20) * u, Double(size.height) / 2 + 20 - sin(u * .pi * 0.72) * 40)
                : PenOptionsSample.curve(u)
            return (p.x / k, p.y / k)
        }.samples
        var builder = StrokeBuilder(style: style, tuning: InkEngine.tuning(for: style, pageWidth: InkEngine.referencePageWidth))
        for sample in samples { builder.add([sample]) }
        builder.dropPrediction()
        guard let stroke = builder.finish() else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.scaleBy(x: k, y: k)
            EngineInk.drawVector([stroke], in: ctx.cgContext)
        }
    }
}

/// The colour picker for the current inking tool (`Pen Color`, `Pencil Color`, `Highlighter Color`).
final class ToolColorPage: ColorPickerPage, ToolStatePage {
    var onChange: ((ToolState) -> Void)?
    private var state: ToolState
    /// The wheel's colour before a drag, so a drag records one recent colour.
    private var dragging = false

    init(state: ToolState) {
        self.state = state
        let name = switch state.tool {
        case .highlighter, .pencil, .tape: state.tool.title
        case .drawShape: "Shape"
        default: "Pen"
        }
        super.init(title: "\(name) Color", model: Self.model(state))
        onPick = { [weak self] color, final in self?.pick(color, final: final) }
        onAddPreset = { [weak self] color in
            guard let self else { return }
            var s = self.state
            if s.addPreset(color) { onChange?(s) }
        }
        onRestore = { [weak self] in
            guard let self else { return }
            var s = self.state
            s.restoreColorSets()
            onChange?(s)
        }
        onRemovePreset = { [weak self] i in
            guard let self else { return }
            var s = self.state
            if s.removePreset(at: i) { onChange?(s) }
        }
        onMovePreset = { [weak self] from, to in
            guard let self else { return }
            var s = self.state
            if s.movePreset(from: from, to: to) { onChange?(s) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func model(_ s: ToolState) -> Model {
        Model(current: s.activePreset?.color ?? RGBA(hex: "#000000FF")!, presets: s.presets, recents: s.recentColors)
    }

    func update(_ state: ToolState) {
        self.state = state
        update(Self.model(state))
    }

    private func pick(_ color: RGBA, final: Bool) {
        var s = state
        s.setSelectedColor(color)
        if !final {
            // Live while the wheel turns; the recent list only takes the colour the drag ends on.
            s.recentColors = state.recentColors
        }
        guard s != state else { return }
        onChange?(s)
    }
}

extension UIView {
    /// Wraps a view with padding, for a header inside a card.
    func padded(top: CGFloat, bottom: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0) -> UIView {
        let holder = UIView()
        translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: leading),
            trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -trailing),
            topAnchor.constraint(equalTo: holder.topAnchor, constant: top),
            bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -bottom),
        ])
        return holder
    }
}

extension UIFont {
    /// The same font in the rounded design when the system has it.
    func withRoundedDesign() -> UIFont {
        guard let d = fontDescriptor.withDesign(.rounded) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}

/// Stroke Settings' thickness slider: the track is a tapered wedge drawn behind a
/// native slider whose own tracks are clear, so dragging, VoiceOver and keyboard stay the system's.
final class WedgeSlider: UISlider {
    private let wedge = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        setMinimumTrackImage(clear, for: .normal)
        setMaximumTrackImage(clear, for: .normal)
        setThumbImage(Self.knob(dot: dotDiameter), for: .normal)
        layer.insertSublayer(wedge, at: 0)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The knob's dot shows the width (3 pt at 0.3 mm and 6 pt at 0.6 mm; 10 pt per mm, kept between
    /// 3 and 12 pt).
    var dotDiameter: CGFloat = 3 {
        didSet { if dotDiameter != oldValue { setThumbImage(Self.knob(dot: dotDiameter), for: .normal) } }
    }

    static func dot(millimetres mm: Double) -> CGFloat { min(12, max(3, (CGFloat(mm) * 20).rounded() / 2)) }

    /// The width the slider shows, in millimetres: the knob's dot and the grown pill's dot follow it.
    var millimetres: Double? {
        didSet {
            if let millimetres { dotDiameter = Self.dot(millimetres: millimetres) }
            if millimetres != oldValue { movePill() }
        }
    }

    /// The pill's dot colour: the tool's colour where it reads on white (`WidthPill.readsOnWhite`); nil draws it black.
    var pillDotColor: UIColor? {
        didSet { if pillDotColor != oldValue { movePill() } }
    }

    // MARK: The grown knob

    /// While a finger holds the knob it grows upward into a tall white pill (`WidthPill`) with the width's dot near its
    /// top. The pill lives in the window so the popover's clipping never cuts it; the popover keeps its size.
    private var pill: WidthPillView?
    #if DEBUG
    /// DEBUG (`-NibWidthPillHold`): the pill stays after the lift, for screenshots of the grown knob.
    private static let holdsPill = ProcessInfo.processInfo.arguments.contains("-NibWidthPillHold")
    #endif

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let began = super.beginTracking(touch, with: event)
        if began { growPill() }
        return began
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let going = super.continueTracking(touch, with: event)
        movePill()
        return going
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        shrinkPill()
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        shrinkPill()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { dropPill() }
    }

    /// The knob's centre in the window (the thumb image is centred on the knob).
    private var knobCenterInWindow: CGPoint? {
        guard let window else { return nil }
        let t = thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value)
        return convert(CGPoint(x: t.midX, y: t.midY), to: window)
    }

    private var pillDot: CGFloat {
        millimetres.map(WidthPill.dotDiameter(millimetres:)) ?? dotDiameter
    }

    private func growPill() {
        dropPill()
        guard let window, let knob = knobCenterInWindow else { return }
        let pill = WidthPillView()
        self.pill = pill
        window.addSubview(pill)
        pill.show(knob: knob, progress: 0, dot: dotDiameter, color: .black)
        let grown = { [weak self] in
            guard let self, let knob = self.knobCenterInWindow else { return }
            pill.show(knob: knob, progress: 1, dot: self.pillDot, color: self.pillDotColor ?? .black)
        }
        if UIAccessibility.isReduceMotionEnabled {
            grown()
        } else {
            NibMotion.animate(NibMotion.panel, animations: grown)
        }
        #if DEBUG
        PopoverProbe.pillShown(pill, knob: knob)
        #endif
    }

    private func movePill() {
        guard let pill, !pill.shrinking, let knob = knobCenterInWindow else { return }
        UIView.performWithoutAnimation {
            pill.show(knob: knob, progress: 1, dot: pillDot, color: pillDotColor ?? .black)
        }
        #if DEBUG
        PopoverProbe.pillShown(pill, knob: knob, count: false)
        #endif
    }

    private func shrinkPill() {
        #if DEBUG
        if Self.holdsPill { return }
        #endif
        guard let pill, !pill.shrinking else { return }
        pill.shrinking = true
        guard !UIAccessibility.isReduceMotionEnabled, let knob = knobCenterInWindow else { dropPill(); return }
        pill.isUserInteractionEnabled = false
        NibMotion.animate(NibMotion.control, options: [.curveEaseIn]) { [dot = dotDiameter] in
            pill.show(knob: knob, progress: 0, dot: dot, color: .black)
        } completion: { [weak self, weak pill] _ in
            pill?.removeFromSuperview()
            if let self, self.pill === pill { self.pill = nil }
        }
    }

    private func dropPill() {
        pill?.removeFromSuperview()
        pill = nil
    }

    /// Fixed stops (the pencil's three sizes; empty: continuous). `snapToStop` moves the knob to the nearest one,
    /// and VoiceOver's adjust steps to the next or previous one. UISlider's own adjust moves a tenth of the
    /// range, which the snap pulled straight back to the same size.
    var stops: [Float] = []
    /// DEBUG proof only (`a11ystep old`): VoiceOver's adjust as before the stops were stepped.
    var stepsStops = true

    func snapToStop() {
        guard let i = nearestStop() else { return }
        if value != stops[i] { value = stops[i] }
    }

    private func nearestStop() -> Int? {
        stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) }
    }

    override func accessibilityIncrement() { if !step(1) { super.accessibilityIncrement() } }
    override func accessibilityDecrement() { if !step(-1) { super.accessibilityDecrement() } }

    /// Moves to the stop `by` places away (kept at the ends) and sends the change; false without stops.
    private func step(_ by: Int) -> Bool {
        guard stepsStops, let i = nearestStop() else { return false }
        let j = min(max(i + by, 0), stops.count - 1)
        if j != i {
            value = stops[j]
            sendActions(for: .valueChanged)
        }
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let track = trackRect(forBounds: bounds)
        // The wedge is 0.5 pt at its thin end and 10 pt at the round end.
        let height: CGFloat = 10
        let r = height / 2
        let thin: CGFloat = 0.25
        let midY = track.midY
        let p = UIBezierPath()
        p.move(to: CGPoint(x: track.minX + 2, y: midY - thin))
        p.addLine(to: CGPoint(x: track.maxX - r, y: midY - r))
        p.addArc(withCenter: CGPoint(x: track.maxX - r, y: midY), radius: r, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: track.minX + 2, y: midY + thin))
        p.addArc(withCenter: CGPoint(x: track.minX + 2, y: midY), radius: thin, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        p.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wedge.frame = bounds
        wedge.path = p.cgPath
        wedge.fillColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    /// A white knob with a shadow and a dark dot in its centre. The knob is 28 pt across
    /// (was 24) with a black dot that shows the width.
    private static var knobs: [CGFloat: UIImage] = [:]

    private static func knob(dot: CGFloat) -> UIImage {
        if let k = knobs[dot] { return k }
        let side: CGFloat = 34
        let k = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let g = ctx.cgContext
            // Centred on the track (it sat 1.5 pt above).
            let r = CGRect(x: 3, y: 3, width: 28, height: 28)
            g.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.35).cgColor)
            UIColor.white.setFill()
            g.fillEllipse(in: r)
            g.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.black.setFill()
            g.fillEllipse(in: CGRect(x: r.midX - dot / 2, y: r.midY - dot / 2, width: dot, height: dot))
        }
        knobs[dot] = k
        return k
    }
}

/// The width slider's grown knob: a white capsule with the knob's shadow and a round dot (`WidthPill`).
private final class WidthPillView: UIView {
    let dot = UIView()
    var shrinking = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .white
        layer.cornerCurve = .circular
        // The resting knob's shadow (`WedgeSlider.knob`: 1 pt down, 3 pt blur, 35% black).
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 1.5
        layer.shadowOffset = CGSize(width: 0, height: 1)
        dot.layer.cornerCurve = .circular
        addSubview(dot)
        accessibilityIdentifier = "width.pill"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The knob at `progress` (0 rest, 1 grown) for a knob centred at `knob` in the superview.
    func show(knob: CGPoint, progress: CGFloat, dot d: CGFloat, color: UIColor) {
        let f = WidthPill.frame(knobCenter: knob, progress: progress)
        bounds = CGRect(origin: .zero, size: f.size)
        center = CGPoint(x: f.midX, y: f.midY)
        layer.cornerRadius = f.width / 2
        let c = WidthPill.dotCenter(knobCenter: knob, progress: progress)
        dot.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        dot.layer.cornerRadius = d / 2
        dot.center = CGPoint(x: c.x - f.minX, y: c.y - f.minY)
        dot.backgroundColor = color
    }
}

/// The shape's Opacity slider: a hairline track, blue up to the
/// thumb, a row of interval dots under it and a small white pill thumb. Drawn behind a native slider
/// whose own tracks are clear, so dragging, VoiceOver and keyboard stay the system's.
final class FineTickSlider: UISlider {
    private let track = CAShapeLayer()
    private let filled = CAShapeLayer()
    private let dots = CAShapeLayer()
    /// Dots at every tenth (11 marks across the track).
    var intervals = 10 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        setMinimumTrackImage(clear, for: .normal)
        setMaximumTrackImage(clear, for: .normal)
        setThumbImage(Self.thumb, for: .normal)
        for l in [track, dots, filled] { layer.insertSublayer(l, at: 0) }
        addAction(UIAction { [weak self] _ in self?.drawTrack() }, for: .valueChanged)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        drawTrack()
    }

    override func setValue(_ value: Float, animated: Bool) {
        super.setValue(value, animated: animated)
        drawTrack()
    }

    private func drawTrack() {
        let t = trackRect(forBounds: bounds)
        let thumbX = thumbRect(forBounds: bounds, trackRect: t, value: value).midX
        let line: CGFloat = 1.5
        let y = t.midY - line / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [track, filled, dots] { l.frame = bounds }
        track.path = UIBezierPath(roundedRect: CGRect(x: t.minX, y: y, width: t.width, height: line), cornerRadius: line / 2).cgPath
        track.fillColor = EditorPalette.track.resolvedColor(with: traitCollection).cgColor
        filled.path = UIBezierPath(roundedRect: CGRect(x: t.minX, y: y, width: max(0, thumbX - t.minX), height: line),
                                   cornerRadius: line / 2).cgPath
        filled.fillColor = tintColor.resolvedColor(with: traitCollection).cgColor
        let marks = UIBezierPath()
        let n = max(1, intervals)
        for i in 0...n {
            let x = t.minX + 8 + (t.width - 16) * CGFloat(i) / CGFloat(n)
            marks.append(UIBezierPath(ovalIn: CGRect(x: x - 1, y: t.midY + 5, width: 2, height: 2)))
        }
        dots.path = marks.cgPath
        dots.fillColor = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.28), light: UIColor(white: 0, alpha: 0.22))
            .resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        drawTrack()
    }

    /// A white pill with a soft shadow (about 32 x 21 pt).
    private static let thumb: UIImage = {
        let size = CGSize(width: 38, height: 28)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            let r = CGRect(x: 3, y: 2.5, width: 32, height: 21)
            g.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.3).cgColor)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
        }
    }()
}
