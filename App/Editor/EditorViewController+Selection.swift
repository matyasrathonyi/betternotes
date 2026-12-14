import UIKit
import NibFormat
import NibStore
import NibEditing
import NibRender
import NibShapes
import NibInk
import NibInkFile
import NibStroke
import UniformTypeIdentifiers
import NibInkFile

extension EditorViewController {
    // MARK: Selection edit actions (Edit menu, Cmd-C, Cmd-X, Cmd-V, Delete, Escape)

    override func copy(_ sender: Any?) { objects.copySelection() }
    override func cut(_ sender: Any?) { objects.cut() }
    override func paste(_ sender: Any?) { objects.paste() }
    override func delete(_ sender: Any?) { objects.deleteSelection() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): objects.hasSelection
        case #selector(paste(_:)): objects.canPaste
        default: canPerformMenuAction(action, sender: sender) ?? super.canPerformAction(action, withSender: sender)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty {
            if objects.handleKey(key.keyCode) { return }
            // Arrow keys nudge the selection, Shift for 10 pt.
            if objects.handleArrow(key.keyCode, shift: key.modifierFlags.contains(.shift)) { return }
            if let turn = readerPageKey(key) { return perform(turn) }
        }
        super.pressesBegan(presses, with: event)
    }

    /// Test hook: one synthetic stroke on the current page, through the same undo and save path as real ink.
    func injectStroke() {
        #if DEBUG
        if let n = Self.injectEngineCount { return injectEngineStrokes(n) }
        #endif
        guard let session, stack.currentIndex < session.pages.count else { return }
        let page = session.pages[stack.currentIndex]
        guard let ink = page.ink else { return }
        let n = CGFloat(ink.count)
        let y = 120 + (n * 30).truncatingRemainder(dividingBy: max(60, page.size.h - 200))
        session.commit(page.id, to: ink.appending(Self.testStroke(from: CGPoint(x: 90, y: y),
                                                                  to: CGPoint(x: page.size.w - 120, y: y + 8), tools: tools)),
                       actionName: "Ink")
    }

    /// The test hook's stroke: a wavy line in the current tool's colour, a highlighter or pencil stroke for those tools,
    /// a ball pen stroke otherwise (black for tools that do not ink).
    static func testStroke(from a: CGPoint, to b: CGPoint, tools: ToolState) -> EngineStroke {
        let n = 40
        let points = (0..<n).map { i -> StrokePoint in
            let t = Double(i) / Double(n - 1)
            return StrokePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 14) * 5,
                               t: Double(i) * 0.008, r: 1.5, force: 1)
        }
        let inks: Bool = switch tools.tool {
        case .pen, .pencil, .highlighter, .tape, .drawShape: true
        default: false
        }
        let engineTool: EngineTool = switch tools.tool {
        case .highlighter: .highlighter
        case .pencil: .pencil
        default: .ballPen
        }
        let c = inks ? (tools.activePreset ?? ToolState.defaultPen).color.components : nil
        let color = c.map { InkColor(r: $0.red, g: $0.green, b: $0.blue, a: $0.alpha) } ?? InkColor(r: 0, g: 0, b: 0)
        return EngineStroke(tool: engineTool, color: InkGrid.snapped(color), width: 3 / BallPen.widthFactor, points: points)
    }

    // MARK: Object tool hooks

    /// Wires the object tools into the tool row from this file: Text (the row wires it), Image, Shapes and
    /// Sticky Note buttons through `setAction(_:for:)` and `activeItem`, the row's `Change Color` popover,
    /// one-shot tools back to Lasso (`oneShotToolFinished`), the sub-bars' place under the row.
    /// Called once from `viewDidLoad` (the one-line hook there).
    func installObjectsHooks() {
        objects.toolAnchor = { [weak self] item in self?.topBar.button(for: item) }
        objects.oneShotFinished = { [weak self] in self?.oneShotToolFinished() }
        objects.goToPage = { [weak self] i in self?.stack.scrollTo(page: i, animated: true) }
        objects.changeColor = { [weak self] current, anchor, title, onPick in
            self?.presentChangeColor(current: current, from: anchor, title: title,
                                     arrows: self?.objects.shapeColorArrows ?? [.up, .down], onPick: onPick)
        }
        objects.changeShapeColor = { [weak self] current, anchor, fill, opacity, onPick, onFill in
            self?.presentShapeColor(current: current, from: anchor, fill: fill, opacity: opacity, onPick: onPick, onFill: onFill)
        }

        topBar.setAction({ [weak self] in self?.objects.toggleShapeMode() }, for: .shapes)
        objects.shapeModeChanged = { [weak self] on in self?.objectToolShown(.shapes, on) }
        topBar.setAction({ [weak self] in self?.objects.toggleStickyMode() }, for: .stickyNote)
        objects.stickyModeChanged = { [weak self] on in self?.objectToolShown(.stickyNote, on) }
        topBar.setAction({ [weak self] in
            guard let self, let image = topBar.button(for: .image) else { return }
            objects.showImages(from: image)
        }, for: .image)
        // Element is a live tool with the Elements popover.
        topBar.setAction({ [weak self] in
            guard let self, let button = topBar.button(for: .element) else { return }
            objects.showElements(from: button)
        }, for: .element)
        objects.elementsShown = { [weak self] on in self?.objectToolShown(.element, on) }
        objects.imagesShown = { [weak self] on in self?.objectToolShown(.image, on) }
        // The sub-bars sit where the pen options capsule sits: the sub-bar dock places them all at the
        // same edge (top, bottom, left or right).
        for bar in [objects.textSubBar, objects.shapeSubBar, objects.stickySubBar] { subBarDock.add(bar) }
    }

    /// Shapes or Sticky Note mode turned on or off: the button shows selected through the tool row's `activeItem`.
    private func objectToolShown(_ item: EditorToolbar.Item, _ on: Bool) {
        if on { topBar.activeItem = item } else if topBar.activeItem == item { topBar.activeItem = nil }
        topBar.button(for: item)?.accessibilityValue = on ? "1" : "0"
        updateOptionsVisibility()
        // The pen options hide while the Elements or
        // Images popover is up; they come back when it closes.
        if on, item == .element || item == .image { options.isHidden = true }
    }

    /// The shape's `Change Color` popover with `Fill Color` and `Opacity` under the colours.
    /// The same page as `presentChangeColor`, with the two shape rows added.
    @discardableResult
    func presentShapeColor(current: RGBA, from anchor: UIView, fill: Bool, opacity: Double,
                           onPick: @escaping (RGBA, Bool) -> Void, onFill: @escaping (Bool, Double, Bool) -> Void) -> UIViewController {
        let page = ShapeColorPage(title: "Change Color", model: .init(current: current, presets: tools.presets,
                                                                      recents: tools.recentColors), showsDropper: false)
        page.fill = fill
        page.opacity = opacity
        page.onFill = onFill
        page.onPick = { [weak self, weak page] color, final in
            onPick(color, final)
            guard let self, let page else { return }
            if final {
                var t = tools
                t.recordRecent(color)
                apply(t)
            }
            page.update(.init(current: color, presets: tools.presets, recents: tools.recentColors))
        }
        let nav = PopoverPage.popover(page, from: anchor, style: chromeStyle, arrows: objects.shapeColorArrows)
        presentOnTop(nav)
        return nav
    }
}

/// The colour page plus the shape rows: `Fill Color` switch and `Opacity` slider.
final class ShapeColorPage: ColorPickerPage {
    var fill = true
    var opacity = 0.1
    /// Fill on or off and its opacity; `final` false while the Opacity slider is being dragged (a live
    /// preview), true once for the change that is committed (one undo step per drag).
    var onFill: ((_ on: Bool, _ opacity: Double, _ final: Bool) -> Void)?

    /// The pastel row over the presets in the shape's colour page (four
    /// rows in all).
    static let pastels: [RGBA] = ["#FFD9DC", "#FFE3CD", "#FFF1B5", "#DFF8D8", "#D3FCF4", "#E6F2FE", "#F3EAFF", "#FFE7F5"]
        .compactMap { RGBA(hex: $0 + "FF") }

    override func build() {
        super.build()
        // The segmented control now sits in a padding view, so ask the page's tab.
        if colorTab == 0, let i = stack.arrangedSubviews.firstIndex(where: { $0 is SwatchGridView }) {
            let pastel = SwatchGridView(colors: Self.pastels, columns: ColorPalette.presetColumns, style: .round,
                                        current: model.current, idPrefix: "color.pastel")
            pastel.onPick = { [weak self] c in self?.onPick?(c, true) }
            stack.insertArrangedSubview(pastel, at: i)
            stack.setCustomSpacing(0, after: pastel)
        }
        // Fill Color, Opacity and its value are 13 pt (caption) labels.
        let caption = UIFont.systemFont(ofSize: 13)
        let label = UILabel()
        label.text = "Fill Color"
        label.font = caption
        let toggle = UISwitch()
        toggle.isOn = fill
        toggle.accessibilityIdentifier = "shape.fillColor"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            fill = toggle.isOn
            onFill?(fill, opacity, true)
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label, toggle])
        row.distribution = .equalSpacing
        let opacityLabel = UILabel()
        opacityLabel.text = "Opacity"
        opacityLabel.font = caption
        let value = UILabel()
        value.text = "\(Int((opacity * 100).rounded()))%"
        // The value is white like the labels.
        value.textColor = .label
        value.font = .systemFont(ofSize: 11)
        // A fine track with interval dots and a small thumb.
        let slider = FineTickSlider()
        slider.minimumValue = 0.05
        slider.maximumValue = 1
        slider.value = Float(opacity)
        slider.accessibilityIdentifier = "shape.fillOpacity"
        slider.addAction(UIAction { [weak self, weak slider, weak value] _ in
            guard let self, let slider else { return }
            let next = (Double(slider.value) * 20).rounded() / 20
            value?.text = "\(Int((next * 100).rounded()))%"
            // The shape follows the slider while it moves; the release commits.
            guard next != opacity || !fill else { return }
            opacity = next
            fill = true
            onFill?(true, opacity, !slider.isTracking)
        }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            fill = true
            onFill?(true, opacity, true)
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let head = UIStackView(arrangedSubviews: [opacityLabel, value])
        head.distribution = .equalSpacing
        let card = UIStackView(arrangedSubviews: [row, head, slider])
        card.axis = .vertical
        // Fill Color sits 25 pt further under the palette, and the
        // rows are 3 pt further apart.
        card.spacing = 13
        card.setCustomSpacing(15, after: head)
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(37, after: last) }
        stack.addArrangedSubview(card)
    }
}
