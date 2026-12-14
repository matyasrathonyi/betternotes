import UIKit
import NibFormat
import NibEditing
import NibStroke

/// The floating capsule with the current tool's options, the writing sub-bar: the tool's own button (opens its popover), three width slots, the
/// colour slots and Add Slot; for the eraser its type, options and three sizes.
/// Tapping a selected width or colour slot again opens the thickness or colour popover.
final class ToolOptionsBar: UIView, UIScrollViewDelegate, DockableSubBar {
    /// The dock that places this bar (top, bottom, left or right) and slides it in and out.
    weak var dock: SubBarDock?
    /// The length this bar leaves out compared with
    /// its longest state (another writing tool's extra colours, the Stroke eraser's sizes, the twelfth
    /// colour's Add Slot). The capsule ends at its last control; the dock keeps the leading end where the
    /// longest state puts it, so no slot moves when the tool or type changes, only the trailing end.
    private(set) var heldRoom: CGFloat = 0
    private var pendingRoom: CGFloat = 0
    var onChange: ((ToolState) -> Void)?
    /// Asks the editor to show a popover anchored at a view of this bar.
    var onPopover: ((ToolPopoverController.Kind, UIView) -> Void)?
    /// A button that opens a popover is touched down: its content can be prepared before the finger lifts.
    var onPopoverPress: (() -> Void)?
    private let stack = UIStackView()
    /// Scrolls the slots sideways when the capsule is wider than the space it gets (many colour
    /// slots, the sidebar open in portrait, a narrow window).
    private let scroll = UIScrollView()
    private var state = ToolState()
    /// The control an open popover belongs to: a colour slot gets a halo.
    var popoverAnchorID: String? {
        didSet {
            guard popoverAnchorID != oldValue else { return }
            if let old = oldValue { control(id: old)?.layer.sublayers?.first { $0.name == "halo" }?.removeFromSuperlayer() }
            if let id = popoverAnchorID, id.hasPrefix("options.color."), let slot = control(id: id) { addHalo(to: slot) }
        }
    }

    private func addHalo(to slot: UIView) {
        let halo = CAShapeLayer()
        halo.name = "halo"
        let d: CGFloat = 40
        halo.path = UIBezierPath(ovalIn: CGRect(x: (slot.bounds.width - d) / 2, y: (slot.bounds.height - d) / 2,
                                                width: d, height: d)).cgPath
        halo.fillColor = EditorPalette.surround.cgColor
        halo.strokeColor = UIColor(white: 1, alpha: 0.12).cgColor
        halo.lineWidth = 1
        slot.layer.insertSublayer(halo, at: 0)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = EditorPalette.capsule
        layer.cornerRadius = Self.cornerRadius
        layer.borderWidth = 1
        layer.borderColor = EditorPalette.capsuleBorder.resolvedColor(with: traitCollection).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = EditorPalette.capsuleBorder.resolvedColor(with: self.traitCollection).cgColor
        }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        accessibilityIdentifier = "editor.toolOptions"
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.delegate = self
        // No rounded clip here; at 22.5 pt it cut the selected tile's left end.
        // A scrolled capsule clips its slots at the straight 4 pt inset.
        addSubview(scroll)
        scroll.addSubview(stack)
        scroll.showsVerticalScrollIndicator = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])
        // As long as its content, unless the editor caps the length (then it scrolls).
        let fitWidth = scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        fitWidth.priority = .defaultHigh
        let fitHeight = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        fitHeight.priority = .defaultHigh
        axisConstraints = (
            horizontal: [scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                         scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                         scroll.topAnchor.constraint(equalTo: topAnchor),
                         scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
                         fitWidth,
                         stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
                         heightAnchor.constraint(equalToConstant: 45)],
            // R9: the selected tile starts 5 pt under the bar's top.
            vertical: [scroll.topAnchor.constraint(equalTo: topAnchor, constant: 1),
                       scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
                       scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
                       scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                       fitHeight,
                       stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
                       widthAnchor.constraint(equalToConstant: 45)])
        NSLayoutConstraint.activate(axisConstraints.horizontal)
        addInteraction(UIDropInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Docking

    private var axisConstraints: (horizontal: [NSLayoutConstraint], vertical: [NSLayoutConstraint]) = ([], [])

    /// Horizontal under the toolbar or at the bottom; vertical (45 pt wide) on the left or right,
    /// where the three thickness slots fold into one button.
    var dockAxis: NSLayoutConstraint.Axis = .horizontal {
        didSet {
            guard dockAxis != oldValue else { return }
            let vertical = dockAxis == .vertical
            NSLayoutConstraint.deactivate(vertical ? axisConstraints.horizontal : axisConstraints.vertical)
            NSLayoutConstraint.activate(vertical ? axisConstraints.vertical : axisConstraints.horizontal)
            stack.axis = dockAxis
            scroll.layer.mask = nil
            laidOutLength = 0
            accessibilityValue = isCollapsed ? "collapsed" : (vertical ? "vertical" : nil)
            shown = nil
            update(state)
        }
    }

    private var isVertical: Bool { dockAxis == .vertical }

    /// Sizes a slot: `along` the bar's length, `across` its 45 pt thickness.
    private func size(_ view: UIView, along: CGFloat, across: CGFloat) {
        if isVertical { ChromeButton.size(view, across, along) } else { ChromeButton.size(view, along, across) }
    }

    /// The sub-bar capsule's ends
    /// are 16 pt corners, not a full 22.5 pt half circle, so the 33 pt selected tile 4 pt in sits clear
    /// of the curve. Nib's object sub-bars use the same.
    static let cornerRadius: CGFloat = 16
    /// A tile 4 pt inside the capsule (the pen tile, the eraser style tile): concentric with its ends.
    static let chipRadius: CGFloat = cornerRadius - 4

    // MARK: Hiding the sub-bar by tapping the selected tool

    /// What the editor asked for (`isHidden`), before the user's collapse is applied.
    private var requestedHidden = false
    /// Tapping the selected
    /// Writing or Eraser button again hides its sub-bar, the next tap shows it. A new tool shows it again.
    private(set) var isCollapsed = false
    /// The sub-bar was hidden or shown by a tap on its tool (`animated` as in `setCollapsed`): the
    /// editor hides the navy strip behind it with it (otherwise an empty stripe stays).
    var onCollapsedChange: ((_ collapsed: Bool, _ animated: Bool) -> Void)?

    override var isHidden: Bool {
        get { super.isHidden }
        set {
            requestedHidden = newValue
            let hide = newValue || isCollapsed
            guard hide != super.isHidden else { return }
            // The bar slides behind the toolbar as it goes, and drops out from it as it comes.
            if hide { dock?.slideOut(self) }
            super.isHidden = hide
            if !hide { dock?.slideIn(self) }
        }
    }

    func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        accessibilityValue = collapsed ? "collapsed" : (isVertical ? "vertical" : nil)
        onCollapsedChange?(collapsed, animated && !requestedHidden && !UIAccessibility.isReduceMotionEnabled)
        let hide = requestedHidden || collapsed
        guard animated, !requestedHidden, !UIAccessibility.isReduceMotionEnabled else {
            layer.removeAllAnimations()
            alpha = 1
            super.isHidden = hide
            return
        }
        // The sub-bar fades in about 0.15 s.
        if !hide {
            alpha = 0
            super.isHidden = false
        }
        NibMotion.animate(NibMotion.panel, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = hide ? 0 : 1
        } completion: { _ in
            guard self.isCollapsed == collapsed else { return }
            if hide { super.isHidden = true }
            self.alpha = 1
        }
    }

    /// The tool row's Writing or Eraser button was tapped. When it is the selected tool (and no
    /// object tool such as Text is active), the sub-bar hides or shows and this returns true; the
    /// caller then leaves the tool as it is. Any other tap shows the sub-bar again.
    /// Scripted taps (DebugScene's `tap:` steps) only select, as the scripted scenes expect.
    static var selectsOnly = false

    static func whileSelectingOnly(_ work: () -> Void) {
        selectsOnly = true
        defer { selectsOnly = false }
        work()
    }

    func toggleIfReselected(_ item: EditorToolbar.Item, tool: ToolState.Tool, objectToolActive: Bool) -> Bool {
        let reselected = switch item {
        case .writing: tool.isInking
        case .eraser: tool == .eraser
        default: false
        }
        guard reselected, !objectToolActive, !Self.selectsOnly else {
            setCollapsed(false, animated: false)
            return false
        }
        setCollapsed(!isCollapsed, animated: true)
        return true
    }

    /// The view with this accessibility identifier, to re-anchor an open popover after a rebuild.
    func control(id: String) -> UIView? {
        stack.arrangedSubviews.first { $0.accessibilityIdentifier == id }
    }

    /// What the capsule shows; an update that changes none of it keeps the buttons as they are.
    private struct Shown: Equatable {
        var tool: ToolState.Tool
        var penType: ToolState.PenType
        var preset: ToolState.InkPreset?
        var eraserMode: ToolState.EraserMode
        var eraserSizeIndex: Int
        var writingTools: [WritingTool]
    }
    private var shown: Shown?

    func update(_ newState: ToolState) {
        state = newState
        let now = Shown(tool: newState.tool, penType: newState.penType, preset: newState.activePreset,
                        eraserMode: newState.eraserMode, eraserSizeIndex: newState.eraserSizeIndex,
                        writingTools: writingTools)
        guard now != shown else { return }
        // A pen type pick from the open Pen popover changes only the pen chip. Rebuilding the bar would
        // replace that chip, the popover's anchor, and the popover re-presents from the new one (it
        // seemed to close and reopen). The chip keeps its view; only its glyph and label change.
        if var penOnly = shown, penOnly.tool == .pen, now.tool == .pen {
            penOnly.penType = now.penType
            if penOnly == now, refreshPenChip() {
                shown = now
                return
            }
        }
        // The thickness slider and the colour picker change the selected slot's width or
        // colour on every step of a drag. Rebuilding the bar replaced the slot the open popover hangs from, so the
        // popover moved to a new button on every step (and in a whiteboard it stayed on the removed one).
        if let old = shown, refreshSelectedSlot(from: old, to: now) {
            shown = now
            return
        }
        if let shown, shown.tool != now.tool { setCollapsed(false, animated: false) }
        // A different bar (writing <-> eraser) slides out and the new one in. Toolbar motion: a
        // writing tool to another writing tool, or another width or colour preset, changes in place
        // with a cross-fade (`NibMotion.subBarFade`): the tile, the icons and the slots dissolve, nothing slides.
        let swaps = shown.map { ($0.tool == .eraser) != (now.tool == .eraser) } ?? false
        let visible = !super.isHidden && now.tool != .lasso
        let fadesInPlace = shown != nil && !swaps && visible && mask == nil
        if swaps, visible { dock?.slideOut(self) }
        let before = shown
        shown = now
        let rebuild = {
            self.clearGlyphMovers()
            self.stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            self.pendingRoom = 0
            let wasHidden = super.isHidden
            self.isHidden = self.state.tool == .lasso
            if swaps, visible, !wasHidden { self.dock?.slideIn(self) }
            switch self.state.tool {
            case .lasso:
                break
            case .pen, .pencil, .highlighter, .tape, .drawShape:
                self.addWritingTools()
                self.addSlots(for: self.state.tool)
            case .eraser:
                self.addEraserControls()
            }
            if abs(self.pendingRoom - self.heldRoom) > 0.01 {
                self.heldRoom = self.pendingRoom
                self.dock?.heldRoomChanged(self)
            }
        }
        if fadesInPlace {
            // Another sub-tool: its glyph and the old one's move between their plain and selected places while they
            // fade (and glyphs still moving from a fade before keep going), so no glyph shows twice.
            var ids = Array(glyphMovers.keys)
            if let before, before.tool != now.tool, let from = WritingTool(before.tool), let to = WritingTool(now.tool) {
                ids += [from.identifier, to.identifier]
            }
            if ids.isEmpty || !crossFadeMovingGlyphs(Array(Set(ids)), change: rebuild) {
                NibMotion.crossFade(self, duration: NibMotion.subBarFade, change: rebuild)
            }
        } else {
            rebuild()
        }
        scrollToSelectedColor()
        if let id = popoverAnchorID, id.hasPrefix("options.color."), let slot = control(id: id) {
            layoutIfNeeded()
            addHalo(to: slot)
        }
    }

    // MARK: Moving glyphs

    /// The selected sub-tool's glyph sits left of its chip's centre (the chevron takes the right), a plain one is
    /// centred: a picture dissolve showed both, apart. Pictures of the new glyphs, in the capsule over their hidden
    /// views until the fade ends, by sub-tool identifier.
    private var glyphMovers: [String: [UIImageView]] = [:]
    private var glyphHidden: [UIView] = []

    private func clearGlyphMovers() {
        glyphMovers.values.joined().forEach { $0.removeFromSuperview() }
        glyphMovers = [:]
        glyphHidden.forEach { Self.showGlyph($0, true) }
        glyphHidden = []
    }

    /// Hides or shows what a glyph source draws. A plain button keeps taking touches (alpha 0 would not): only its
    /// image goes clear.
    private static func showGlyph(_ view: UIView, _ on: Bool) {
        if let plain = view as? ChromeIconButton, var c = plain.configuration {
            c.imageColorTransformer = on ? nil : UIConfigurationColorTransformer { _ in .clear }
            plain.configuration = c
        } else {
            view.alpha = on ? 1 : 0
        }
    }

    private static func imageViews(in view: UIView) -> [UIImageView] {
        view.subviews.flatMap { sub -> [UIImageView] in
            if let image = sub as? UIImageView, image.image != nil, !image.isHidden, image.alpha > 0.01 { return [image] }
            return imageViews(in: sub)
        }
    }

    /// A view that draws part of a sub-tool's glyph (it hides while its copy stands in), the copy, and where the copy
    /// goes in `space`.
    private typealias GlyphSource = (view: UIView, copy: UIImageView, frame: CGRect)

    /// The glyph of sub-tool `id` as copies in its normal look: its pictures while it moves; a plain sub-tool's glyph
    /// drawn again from its symbol in the icon colour, centred as its configuration centres it (at the tap the button
    /// is already highlighted, a look the screen does not show yet, and its image views are UIKit's own); the selected
    /// chip's images (glyph and ink line).
    private func glyphSources(_ id: String, in space: UIView) -> [GlyphSource] {
        // Copies sit outside the capsule, whose appearance can differ: their colours are resolved for the capsule.
        let resolved = { (tint: UIColor?) in tint?.resolvedColor(with: self.traitCollection) }
        if let movers = glyphMovers[id] {
            return movers.map { ($0, Self.copy(image: $0.image, tint: resolved($0.tintColor)), shownFrame($0, in: space)) }
        }
        guard let button = control(id: id) else { return [] }
        if let plain = button as? ChromeIconButton, !plain.symbol.isEmpty,
           let glyph = ChromeButton.icon(plain.symbol, pointSize: plain.pointSize, canvas: plain.canvas) {
            let size = glyph.size
            let at = CGRect(x: plain.bounds.midX - size.width / 2, y: plain.bounds.midY - size.height / 2,
                            width: size.width, height: size.height)
            return [(plain, Self.copy(image: glyph.withRenderingMode(.alwaysTemplate),
                                      tint: resolved(plain.isEnabled ? EditorPalette.icon : EditorPalette.disabledIcon)),
                     plain.convert(at, to: space))]
        }
        return Self.imageViews(in: button).map { ($0, Self.copy(image: $0.image, tint: resolved($0.tintColor)), shownFrame($0, in: space)) }
    }

    private static func copy(image: UIImage?, tint: UIColor?) -> UIImageView {
        let copy = UIImageView(image: image)
        copy.tintColor = tint
        copy.isUserInteractionEnabled = false
        copy.isAccessibilityElement = false
        return copy
    }

    /// Where a view shows now, in `space`.
    private func shownFrame(_ view: UIView, in space: UIView) -> CGRect {
        (view.superview ?? view).convert(view.layer.presentation()?.frame ?? view.frame, to: space)
    }

    /// `NibMotion.crossFade` for a change that moves the glyphs of the sub-tools `ids`: the capsule's picture is taken
    /// without them, and each glyph gets copies that travel from its old place to its new one while the old fade out
    /// over the new. The glyph is each image's leading square (the chevron follows it). False (nothing changed) when
    /// there is nothing to fade.
    private func crossFadeMovingGlyphs(_ ids: [String], change: () -> Void) -> Bool {
        guard window != nil, !super.isHidden, alpha > 0.01, !bounds.isEmpty, let superview, let host = stack.superview
        else { return false }
        var olds: [(id: String, picture: UIView, x: CGFloat)] = []
        var hidden: [UIView] = []
        for id in ids {
            let sources = glyphSources(id, in: superview)
            guard let first = sources.first else { continue }
            let x = first.frame.minX + first.frame.height / 2
            for source in sources {
                source.copy.frame = source.frame
                olds.append((id, source.copy, x))
                hidden.append(source.view)
            }
        }
        guard !olds.isEmpty else { return false }
        // The copies go up before their views hide: the picture below renders the screen, which never shows the
        // capsule without its glyphs.
        olds.forEach { superview.insertSubview($0.picture, aboveSubview: self) }
        let alphas = hidden.map(\.alpha)
        hidden.forEach { $0.alpha = 0 }
        guard let picture = snapshotView(afterScreenUpdates: true) else {
            zip(hidden, alphas).forEach { $0.alpha = $1 }
            olds.forEach { $0.picture.removeFromSuperview() }
            return false
        }
        picture.frame = frame
        picture.isUserInteractionEnabled = false
        picture.accessibilityElementsHidden = true
        superview.insertSubview(picture, aboveSubview: self)
        change()
        // Highlighter to Tape: a
        // tool with another colour count changes the room the dock holds, so the capsule gets another width. Laid
        // out only inside, it still had the old width, the scroll took an offset for the wider content, and the new
        // places were measured shifted: the glyphs did not slide but showed twice, apart. The dock lays it out first.
        superview.layoutIfNeeded()
        layoutIfNeeded()
        var shift: [String: CGFloat] = [:]
        var movers: [(view: UIView, dx: CGFloat)] = []
        for id in Set(olds.map(\.id)) {
            guard let oldX = olds.first(where: { $0.id == id })?.x else { continue }
            // In the superview's space, as the old copies: a shift is the same in any space.
            let sources = glyphSources(id, in: superview)
            guard let first = sources.first else { continue }
            let dx = first.frame.minX + first.frame.height / 2 - oldX
            shift[id] = dx
            guard abs(dx) > 0.25 else { continue }
            for source in sources {
                source.copy.frame = superview.convert(source.frame, to: host).offsetBy(dx: -dx, dy: 0)
                host.addSubview(source.copy)
                Self.showGlyph(source.view, false)
                glyphHidden.append(source.view)
                glyphMovers[id, default: []].append(source.copy)
                movers.append((source.copy, dx))
            }
        }
        NibMotion.animate(NibMotion.subBarFade, curve: NibMotion.pageShift, animations: {
            picture.alpha = 0
            for old in olds {
                old.picture.alpha = 0
                old.picture.center.x += shift[old.id] ?? 0
            }
            for mover in movers { mover.view.center.x += mover.dx }
        }, completion: { [weak self] _ in
            picture.removeFromSuperview()
            olds.forEach { $0.picture.removeFromSuperview() }
            // Unless a later change replaced them.
            if movers.contains(where: { $0.view.superview != nil }) { self?.clearGlyphMovers() }
        })
        return true
    }

    // MARK: Narrow page areas

    /// In portrait with the page sidebar open the page area is narrower than the writing sub-bar
    /// (459 against about 600 pt): the capsule scrolls. Its clipped ends fade, and whenever its width
    /// changes it scrolls to its end, so the sizes, every colour and Add Slot show and the pen types
    /// sit under the leading fade (before, the scroll stayed at the start with no sign it could move,
    /// and the colours looked gone).
    private let fade = ScrollEdgeFade(width: 20)
    private var laidOutLength: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if isVertical {
            // A vertical bar that does not fit scrolls from its top (the tools first).
            laidOutLength = scroll.bounds.height
            return
        }
        if abs(scroll.bounds.width - laidOutLength) > 0.5 {
            laidOutLength = scroll.bounds.width
            scroll.layoutIfNeeded()
            let maxOffset = max(0, scroll.contentSize.width - scroll.bounds.width)
            if abs(scroll.contentOffset.x - maxOffset) > 0.5 { scroll.contentOffset.x = maxOffset }
        }
        fade.update(scroll)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { if !isVertical { fade.update(scroll) } }

    /// The capsule's width with every slot showing (no scrolling).
    var naturalWidth: CGFloat {
        stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + 8
    }

    /// When the capsule scrolls, keep the selected colour in view.
    private func scrollToSelectedColor() {
        guard let i = state.activePreset?.colorIndex, let slot = control(id: "options.color.\(i)") else { return }
        layoutIfNeeded()
        guard !isVertical, scroll.contentSize.width > scroll.bounds.width + 1 else { return }
        scroll.scrollRectToVisible(slot.frame.insetBy(dx: -24, dy: 0), animated: false)
    }

    private func mutate(_ change: (inout ToolState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        onChange?(s)
    }

    // MARK: Writing sub-tools

    /// The Writing sub-toolbar: Pen, Pencil, Highlighter, Tape, Draw Shape,
    /// 46 by 45 at 46 pitch. The selected one is a teal tile with a chevron; tapping it again opens
    /// its popover.
    /// The Writing sub-tools shown, in order (Writing Tools Customization). The selected
    /// sub-tool always shows, also when it was hidden after it was picked with a key.
    var writingTools: [WritingTool] = WritingTool.defaultVisible {
        didSet { if writingTools != oldValue { shown = nil; update(state) } }
    }

    private func addWritingTools() {
        var list = writingTools.isEmpty ? WritingTool.defaultVisible : writingTools
        if let current = WritingTool(state.tool), !list.contains(current) { list.append(current) }
        // The Pen chip shows the current pen type selected or not, as
        // the tool row's Writing button does (the plain chip drew the fountain pen, the selected one the ball pen).
        let symbol = { (sub: WritingTool) in sub == .pen ? self.state.penType.symbol : Self.symbol(sub) }
        for sub in list {
            let tool = sub.tool
            let selected = tool == state.tool
            let button: UIButton
            if selected {
                let label = tool == .pen ? state.penType.title : sub.title
                // The glyph keeps
                // its plain size (Highlighter 25 had been drawn at 23 here, so it grew while it slid); the chip lays it
                // out in the 23 pt slot every sub-tool uses, so the chevron, the ink line and the slide are the same.
                button = subtoolButton(symbol: symbol(sub), id: sub.identifier, label: label, pointSize: Self.subtoolGlyphSize(sub),
                                       popover: Self.popover(for: tool),
                                       ink: state.activePreset?.color.uiColor)
                button.accessibilityValue = "1"
                button.accessibilityHint = "Tap again for \(sub.title.lowercased()) options"
            } else {
                button = ChromeButton.make(symbol: symbol(sub), id: sub.identifier, label: sub.title,
                                           pointSize: Self.subtoolGlyphSize(sub), canvas: true)
                size(button, along: isVertical ? 44 : 46, across: 45)
                button.accessibilityValue = "0"
                button.addAction(UIAction { [weak self] _ in self?.mutate { $0.select(tool) } },
                                 for: .primaryActionTriggered)
                button.toolTip = EditorShortcut.tooltip(sub.title, for: Self.shortcut(tool))
            }
            stack.addArrangedSubview(button)
        }
    }

    /// Updates the selected pen chip for `state.penType` in place; false when there is no pen chip.
    private func refreshPenChip() -> Bool {
        guard let chip = control(id: WritingTool.pen.identifier) as? UIButton, var config = chip.configuration else { return false }
        let pointSize = Self.subtoolPointSize
        let image = Self.selectedSubtoolImage(state.penType.symbol, pointSize: Self.subtoolGlyphSize(.pen))
        // Toolbar motion: the chip cross-fades to the new pen type (`subBarFade`), in place.
        NibMotion.crossFade(chip, duration: NibMotion.subBarFade) {
            config.image = image
            chip.configuration = config
            if let ink = state.activePreset?.color.uiColor, let image,
               let line = chip.subviews.compactMap({ $0 as? UIImageView }).first(where: { $0 !== chip.imageView }) {
                line.image = Self.inkLine(ink, size: image.size, pointSize: pointSize)
            }
        }
        chip.accessibilityLabel = state.penType.title
        return true
    }

    /// The popover a second tap on the selected sub-tool opens.
    static func popover(for tool: ToolState.Tool) -> ToolPopoverController.Kind {
        switch tool {
        case .pen: .penType
        case .tape: .tapeOptions
        case .drawShape: .drawShapeOptions
        default: .inkOptions
        }
    }

    /// The writing sub-tool glyphs are 20 to 21 pt; at 18 they were 16.5 to 18.
    /// The sub-tool glyphs are 20 to 21 pt across with a 1.5 pt line; at
    /// 20.5 they were 17 to 19 with a 1.35 pt line (thin and soft). At 23 they are 19 to 21 and the 1.25 unit
    /// line is 1.5 pt.
    static let subtoolPointSize: CGFloat = 23

    /// At 2 px per pt: at 20.5 the unselected glyphs drew Pencil 18.5 x 18.5, Highlighter 18 x 16, Tape
    /// 19.5 x 20 and Shapes 19.5 x 20, for target boxes of 21 x 21, 21 x 20.5, 22 x 22 and 22 x 21; each gets
    /// the size that draws its target box, selected or not (the pen keeps `subtoolPointSize`; its glyph follows the pen type).
    static func subtoolGlyphSize(_ sub: WritingTool) -> CGFloat {
        switch sub {
        case .pen: subtoolPointSize
        case .pencil: 23
        case .highlighter: 25
        case .tape: 23
        case .drawShape: 23
        }
    }

    /// The sub-tool's icon (Design/Icons/manifest.tsv), the same name Settings' Writing Tools rows use.
    static func symbol(_ sub: WritingTool) -> String { sub.symbol }

    private static func shortcut(_ tool: ToolState.Tool) -> EditorShortcut.Action? {
        switch tool {
        case .pen: .pen
        case .pencil: .pencil
        case .highlighter: .highlighter
        case .tape: .tape
        case .drawShape: .drawShape
        case .lasso: .lasso
        case .eraser: .eraser
        }
    }

    // MARK: Inking tools

    /// An 8 pt gap with a hairline in the middle between the capsule's groups.
    /// The line is one device pixel, #515356, 28 pt long (it was 1 pt of white at 25 %, 24 long).
    private func gapDivider() -> UIView {
        let gap = UIView()
        let line = UIView()
        line.backgroundColor = EditorPalette.dynamic(EditorPalette.toolRowHairline, light: UIColor(white: 0, alpha: 0.15))
        // Across the vertical bar it lies flat.
        DisplayPixel.sizeLine(line, length: 28, flat: isVertical)
        gap.addSubview(line)
        gap.translatesAutoresizingMaskIntoConstraints = false
        size(gap, along: 8, across: 45)
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: gap.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: gap.centerYAnchor),
        ])
        return gap
    }

    /// Updates the selected width or colour slot in place when nothing else of the capsule changed; false when
    /// the bar needs a rebuild.
    private func refreshSelectedSlot(from old: Shown, to now: Shown) -> Bool {
        guard !ToolPopoverController.oldRebuilds, old.tool == now.tool, old.penType == now.penType,
              old.eraserMode == now.eraserMode, old.eraserSizeIndex == now.eraserSizeIndex,
              old.writingTools == now.writingTools, var a = old.preset, let b = now.preset, a != b,
              a.widthIndex == b.widthIndex, a.colorIndex == b.colorIndex, a.widths.count == b.widths.count,
              a.colors.count == b.colors.count, b.widths.indices.contains(b.widthIndex),
              b.colors.indices.contains(b.colorIndex) else { return false }
        a.widths[a.widthIndex] = b.widths[b.widthIndex]
        a.colors[a.colorIndex] = b.colors[b.colorIndex]
        guard a == b else { return false }
        let tool = now.tool
        let i = b.widthIndex
        if old.preset?.widths[i] != b.widths[i], isVertical {
            // The docked bar's one Thickness button: its menu and hint follow.
            guard let widths = control(id: "options.widths") as? UIButton else { return false }
            widths.menu = widthsMenu(preset: b, range: ToolState.widthRange(for: tool))
            widths.accessibilityHint = Self.millimetres(b.widths[i], for: state)
        } else if old.preset?.widths[i] != b.widths[i] {
            guard let slot = control(id: "options.width.\(i)") as? UIButton else { return false }
            let range = ToolState.widthRange(for: tool)
            slot.configuration?.image = slotGlyph(tool: tool, preset: b, index: i, range: range,
                                                  millimetreSlots: InkEngine.drawsMillimetreSlots(state))
            slot.accessibilityHint = Self.millimetres(b.widths[i], for: state)
            slot.toolTip = Self.millimetres(b.widths[i], for: state)
        }
        let c = b.colorIndex
        if old.preset?.colors[c] != b.colors[c] {
            guard let slot = control(id: "options.color.\(c)") as? UIButton else { return false }
            let shown = slotColor(tool: tool, b.colors[c], millimetreSlots: InkEngine.drawsMillimetreSlots(state))
            let square = tool == .tape
            slot.configuration?.image = Self.cached("s\(RGBA(shown).hex)true\(square)") {
                Self.swatch(shown, selected: true, square: square)
            }
            slot.accessibilityHint = "\(ColorPalette.spoken(b.colors[c])). Opens the colour picker"
            slot.toolTip = ColorPalette.name(of: b.colors[c])
            // The selected sub-tool's ink line under its glyph.
            if let sub = WritingTool(tool), let chip = control(id: sub.identifier) as? UIButton,
               let image = chip.configuration?.image,
               let line = chip.subviews.compactMap({ $0 as? UIImageView }).first(where: { $0 !== chip.imageView }) {
                let pointSize = min(Self.subtoolGlyphSize(sub), 23)
                line.image = Self.inkLine(b.colors[c].uiColor, size: image.size, pointSize: pointSize)
            }
        }
        return true
    }

    /// A width slot's glyph (dots for the highlighter, bars for tape, lines for the rest).
    private func slotGlyph(tool: ToolState.Tool, preset: ToolState.InkPreset, index i: Int, range: ClosedRange<Double>,
                           millimetreSlots: Bool) -> UIImage {
        switch tool {
        // The default highlighter discs are about 12, 24 and 29 pt
        // (Nib drew 10, 12.5 and 15), capped at 34 pt in the 45 pt capsule.
        case .highlighter: Self.dot(diameter: Self.highlighterDot(preset.widths[i], in: range, millimetreSlots: millimetreSlots))
        case .tape: Self.bar(height: Self.glyphSize(preset.widths[i], in: range, from: 6, to: 16))
        // Graphite strokes for the pencil, 2 to 6 pt tall.
        case .pencil: Self.pencilLine(thickness: Self.glyphSize(preset.widths[i], in: range, from: 2, to: 6))
        // 17 pt lines, 1 to 4 pt thick. A pen slot set to Dashed or Dotted shows it while
        // the pen draws with Nib Ink (on PencilKit it draws solid, so the glyph is solid).
        default: Self.line(thickness: Self.glyphSize(preset.widths[i], in: range, from: 1, to: 4),
                           dash: tool == .pen && state.penDashes.indices.contains(i) && InkEngine.style(for: state) != nil
                               ? state.penDashes[i] : .solid)
        }
    }

    /// A colour slot's swatch colour: a Nib Ink highlighter's slot shows its ink.
    private func slotColor(tool: ToolState.Tool, _ color: RGBA, millimetreSlots: Bool) -> UIColor {
        tool == .highlighter && millimetreSlots ? Self.inkColor(HighlighterInk.ink(Self.inkColor(color))) : color.uiColor
    }

    private func addSlots(for tool: ToolState.Tool) {
        guard let preset = state.preset(for: tool) else { return }
        // The tool draws with Nib Ink at its fitted slots (its glyphs and swatches follow them too).
        let millimetreSlots = tool == state.tool && InkEngine.drawsMillimetreSlots(state)
        stack.addArrangedSubview(gapDivider())
        let range = ToolState.widthRange(for: tool)
        if isVertical { addWidthsButton(preset: preset, range: range) }
        for i in 0..<ToolState.widthSlotCount where !isVertical {
            let selected = preset.widthIndex == i
            let image = slotGlyph(tool: tool, preset: preset, index: i, range: range, millimetreSlots: millimetreSlots)
            // Accessibility labels: "Thickness picker 1", value "0.3 mm".
            let button = slotButton(image: image, id: "options.width.\(i)",
                                    label: "Thickness picker \(i + 1)", selected: selected)
            // The value stays "1"/"0" for the test harness (`tap:options.width.*`); the size is the hint.
            button.accessibilityHint = Self.millimetres(preset.widths[i], for: state)
            if selected { button.accessibilityTraits.insert(.selected) }
            button.toolTip = Self.millimetres(preset.widths[i], for: state)
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                if selected { onPopover?(.thickness, button) } else { mutate { $0.selectWidth(i) } }
            }, for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
        }
        for i in preset.colors.indices {
            let selected = preset.colorIndex == i
            // A Nib Ink highlighter's slot shows its ink, the stored colour at
            // half opacity over the capsule (yellow (163, 163, 65) on the selected ring, green (67, 150, 44)).
            let shown = slotColor(tool: tool, preset.colors[i], millimetreSlots: millimetreSlots)
            let button = colorButton(shown, selected: selected, id: "options.color.\(i)",
                                     square: tool == .tape)
            let name = ColorPalette.spoken(preset.colors[i])
            button.accessibilityLabel = "Color picker \(i + 1)"
            button.accessibilityHint = selected ? "\(name). Opens the colour picker" : name
            if selected { button.accessibilityTraits.insert(.selected) }
            button.toolTip = ColorPalette.name(of: preset.colors[i])
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                if selected { onPopover?(.color, button) } else { mutate { $0.selectColor(i) } }
            }, for: .primaryActionTriggered)
            if preset.colors.count > 1 {
                button.addInteraction(UIContextMenuInteraction(delegate: self))
                // Drag a colour slot sideways to reorder it.
                let drag = UIDragInteraction(delegate: self)
                drag.isEnabled = true
                button.addInteraction(drag)
                button.tag = i
            }
            stack.addArrangedSubview(button)
        }
        // Every slot stays put across the writing tools, so the bar's width does not change between
        // tools. The room a tool does not fill is held by the dock at the leading end instead (`heldRoom`), and
        // Add Slot follows the last colour.
        let reserved = reservedColorSlots
        if preset.colors.count < reserved {
            pendingRoom += CGFloat(reserved - preset.colors.count) * colorSlotLength
        }
        // Add Slot is 37 x 37, 3 pt after the last colour. No empty space after
        // Add Slot, so the capsule ends 4 pt after the last control.
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(4, after: last) }
        if !preset.canAddColor {
            // Twelve colours: no Add Slot; the dock holds its room and the 4 pt before it (the capsule ends
            // at the last colour).
            pendingRoom += Self.addSlotSide + 4
        } else {
            let add = ChromeButton.make(symbol: "colorSlot", id: "options.addSlot", label: "Add Slot",
                                        pointSize: 20, canvas: true)
            // A grey dashed ring with a plus, on the 25 pt box the drawn one had.
            var addConfig = add.configuration ?? .plain()
            addConfig.image = Self.addSlotGlyph
            addConfig.preferredSymbolConfigurationForImage = nil
            add.configuration = addConfig
            add.addAction(UIAction { [weak self] _ in self?.addSlot() }, for: .primaryActionTriggered)
            ChromeButton.size(add, Self.addSlotSide, Self.addSlotSide)
            stack.addArrangedSubview(add)
        }
    }

    static let colorSlotWidth: CGFloat = 44
    static let addSlotSide: CGFloat = 37
    private var colorSlotLength: CGFloat { isVertical ? 44 : Self.colorSlotWidth }

    /// The vertical bar's one thickness button (a "lines" glyph): a menu of the tool's
    /// three widths, the current one checked, attached to the button.
    private func addWidthsButton(preset: ToolState.InkPreset, range: ClosedRange<Double>) {
        let button = slotButton(image: Self.linesGlyph, id: "options.widths", label: "Thickness",
                                selected: false, width: 44)
        button.accessibilityHint = Self.millimetres(preset.widths[preset.widthIndex], for: state)
        button.menu = widthsMenu(preset: preset, range: range)
        button.showsMenuAsPrimaryAction = true
        stack.addArrangedSubview(button)
        stack.setCustomSpacing(4, after: button)
    }

    private func widthsMenu(preset: ToolState.InkPreset, range: ClosedRange<Double>) -> UIMenu {
        UIMenu(title: "Thickness", children: (0..<ToolState.widthSlotCount).map { i in
            UIAction(title: Self.millimetres(preset.widths[i], for: state),
                     image: Self.line(thickness: Self.glyphSize(preset.widths[i], in: range, from: 1, to: 4)),
                     state: preset.widthIndex == i ? .on : .off) { [weak self] _ in
                self?.mutate { $0.selectWidth(i) }
            }
        })
    }

    /// Three stacked lines, the lowest thickest (the vertical bar's thickness button).
    static var linesGlyph: UIImage {
        cached("lines") {
            UIGraphicsImageRenderer(size: CGSize(width: 20, height: 18)).image { _ in
                UIColor.white.setFill()
                for (y, h) in [(2.0, 1.5), (7.5, 2.5), (13.0, 3.5)] as [(CGFloat, CGFloat)] {
                    UIBezierPath(roundedRect: CGRect(x: 2, y: y, width: 16, height: h), cornerRadius: h / 2).fill()
                }
            }.withRenderingMode(.alwaysTemplate)
        }
    }

    /// The colour slots every writing tool's capsule makes room for: the most colours any
    /// writing tool shown in the bar has (the selected one is always shown).
    private var reservedColorSlots: Int {
        var list = writingTools.isEmpty ? WritingTool.defaultVisible : writingTools
        if let current = WritingTool(state.tool), !list.contains(current) { list.append(current) }
        return list.compactMap { state.preset(for: $0.tool)?.colors.count }.max() ?? 0
    }

    /// Add Slot: a new colour slot, selected, with the colour popover open on it.
    private func addSlot() {
        mutate { $0.addColorSlot() }
        guard let count = state.activePreset?.colors.count,
              let button = control(id: "options.color.\(count - 1)") else { return }
        onPopover?(.color, button)
    }

    // MARK: Eraser

    private func addEraserControls() {
        if isVertical { return addVerticalEraserControls() }
        let style = eraserStyleButton(state.eraserMode)
        // One width for every eraser type (the widest title), so the options button and the
        // sizes do not move when the type changes.
        let widest = ToolState.EraserMode.allCases.map {
            eraserStyleButton($0).systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
        }.max() ?? 118
        style.widthAnchor.constraint(equalToConstant: max(118, widest.rounded(.up))).isActive = true
        style.addAction(UIAction { [weak self, weak style] _ in
            guard let self, let style else { return }
            onPopover?(.eraserType, style)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(style)
        addEraserSizes(after: style)
    }

    /// The vertical bar's eraser: the type as an icon tile, the options button, three smaller discs
    /// (Stroke keeps their room, so nothing moves).
    private func addVerticalEraserControls() {
        var config = UIButton.Configuration.plain()
        config.image = NibIcon.glyph(ToolPopoverController.eraserSymbol(state.eraserMode), pointSize: 20)?
            .withRenderingMode(.alwaysTemplate)
        config.baseForegroundColor = EditorPalette.icon
        config.background.backgroundColor = EditorPalette.selectedSlot
        // 37 x 37 in the 45 pt wide bar, 4 pt in: concentric at 12.
        config.background.cornerRadius = Self.chipRadius
        config.contentInsets = .zero
        let style = UIButton(configuration: config)
        style.accessibilityIdentifier = "options.eraserMode"
        PointerChrome.install(on: style, shape: .bounds(corner: Self.chipRadius), deepen: true)
        style.accessibilityLabel = "Eraser Style, \(state.eraserMode.title)"
        ChromeButton.size(style, 37, 37)
        style.addAction(UIAction { [weak self, weak style] _ in
            guard let self, let style else { return }
            onPopover?(.eraserType, style)
        }, for: .primaryActionTriggered)
        stack.addArrangedSubview(style)
        let options = ChromeButton.make(symbol: "sliders", id: "options.eraserOptions",
                                        label: "Tool Options", pointSize: 17)
        options.addAction(UIAction { [weak self, weak options] _ in
            guard let self, let options else { return }
            onPopover?(.eraserOptions, options)
        }, for: .primaryActionTriggered)
        ChromeButton.size(options, 37, 37)
        stack.setCustomSpacing(4, after: style)
        stack.addArrangedSubview(options)
        stack.setCustomSpacing(4, after: options)
        guard state.eraserMode.hasSizes else {
            pendingRoom += 3 * 40 + stack.customSpacing(after: options)
            return
        }
        for i in 0..<ToolState.widthSlotCount {
            let selected = state.eraserSizeIndex == i
            let button = slotButton(image: Self.eraserDisc(diameter: [10, 17, 25][i], selected: selected),
                                    id: "options.eraserSize.\(i)", label: "Eraser Size \(i + 1)", selected: false, width: 40)
            button.accessibilityValue = selected ? "1" : "0"
            if selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in self?.mutate { $0.selectWidth(i) } },
                             for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
        }
    }

    /// The `Eraser Style` button: icon, type name, down chevron; 118 by 37.
    private func eraserStyleButton(_ mode: ToolState.EraserMode) -> UIButton {
        var config = UIButton.Configuration.plain()
        // 116.5 pt wide, the type name 14 pt, the glyph about 21 pt across,
        // a small grey chevron.
        // A symbol image in a text attachment is scaled to the
        // run's 14 pt font, so the glyph drew 12.5 pt; fixed bounds keep the 22 pt icon (about 20 pt of
        // ink), centred on the title's cap height; the inset gives back the larger box.
        let iconConfig = UIImage.SymbolConfiguration(pointSize: 22)
        let glyph = NibIcon.glyph(ToolPopoverController.eraserSymbol(mode), pointSize: 22)
            ?? NibIcon.image(ToolPopoverController.eraserSymbol(mode), configuration: iconConfig)
            ?? UIImage()
        let icon = NSTextAttachment(image: glyph.withRenderingMode(.alwaysTemplate))
        let titleFont = UIFont.systemFont(ofSize: 14)
        icon.bounds = CGRect(x: 0, y: (titleFont.capHeight - glyph.size.height) / 2,
                             width: glyph.size.width, height: glyph.size.height)
        var title = AttributedString(NSAttributedString(attachment: icon))
        title += AttributedString(" " + mode.title)
        title.font = titleFont
        config.attributedTitle = title
        config.image = NibIcon.native("chevron.down", configuration: UIImage.SymbolConfiguration(pointSize: 9))?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
        config.imagePlacement = .trailing
        config.imagePadding = 6.5
        config.baseForegroundColor = EditorPalette.icon
        config.background.backgroundColor = EditorPalette.selectedSlot
        // 37 tall in the 45 pt capsule and 4 pt from its end: concentric at 12.
        config.background.cornerRadius = Self.chipRadius
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 8)
        // Leading: the glyph and title start at the button's leading edge whatever the width.
        config.titleAlignment = .leading
        let style = UIButton(configuration: config)
        style.contentHorizontalAlignment = .leading
        style.accessibilityIdentifier = "options.eraserMode"
        PointerChrome.install(on: style, shape: .bounds(corner: Self.chipRadius), deepen: true)
        style.accessibilityLabel = "Eraser Style, \(mode.title)"
        style.translatesAutoresizingMaskIntoConstraints = false
        style.heightAnchor.constraint(equalToConstant: 37).isActive = true
        return style
    }

    /// The options button, then the three sizes (their room kept in Stroke mode).
    private func addEraserSizes(after style: UIButton) {
        // The glyph is 15 pt across and 18.5 tall. At
        // 12 pt Nib's sliders drew 11.5 x 8.5 with a seventh of the ink; at 17 they draw 16 x 12.
        let options = ChromeButton.make(symbol: "sliders", id: "options.eraserOptions",
                                        label: "Tool Options", pointSize: 17)
        options.addAction(UIAction { [weak self, weak options] _ in
            guard let self, let options else { return }
            onPopover?(.eraserOptions, options)
        }, for: .primaryActionTriggered)
        // A 37 x 37 options button 7 pt after the 118 pt style button.
        ChromeButton.size(options, 37, 37)
        stack.setCustomSpacing(7, after: style)
        stack.addArrangedSubview(options)

        // In points: no divider after the options button; discs of
        // 16, 28 and 64 pt in a 4 pt ring (dark grey, blue when selected), their centres 44.5, 96.5
        // and 170.5 pt after the options button's centre; the large one is cut flat by the capsule.
        stack.setCustomSpacing(8.5, after: options)
        let widths: [CGFloat] = [35, 69, 79]
        // Stroke has no sizes; the dock holds their room, so the type and options buttons stay put.
        guard state.eraserMode.hasSizes else {
            pendingRoom += widths.reduce(0, +) + stack.customSpacing(after: options)
            return
        }
        for i in 0..<ToolState.widthSlotCount {
            let selected = state.eraserSizeIndex == i
            let d: CGFloat = [16, 28, 64][i]
            let button = slotButton(image: Self.eraserDisc(diameter: d, selected: selected), id: "options.eraserSize.\(i)",
                                    label: "Eraser Size \(i + 1)", selected: false,
                                    width: widths[i])
            button.accessibilityValue = selected ? "1" : "0"
            if selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in self?.mutate { $0.selectWidth(i) } },
                             for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
        }
    }

    // MARK: Buttons

    private func subtoolButton(symbol: String, id: String, label: String, pointSize: CGFloat = ToolOptionsBar.subtoolPointSize,
                               popover: ToolPopoverController.Kind, ink: UIColor? = nil) -> UIButton {
        var config = UIButton.Configuration.filled()
        // The selected sub-tool shows its solid icon, and a line of the current ink
        // under it (the ink is never part of the icon).
        // The selected writing tool was drawn dark on the teal tile with its body filled
        // (the highlighter green, the pen's nib black) and a light chevron (161, 190, 196), then as a
        // white solid glyph on the violet tile. It now shows the colour icon again, on the
        // tool row's pale violet tile (`EditorPalette.colorTile`, with its light-mode ring). Same image size as
        // the template glyph (one 24 unit canvas, the same 10 pt chevron 3 pt after it), so nothing moves.
        let image = Self.selectedSubtoolImage(symbol, pointSize: pointSize)
        config.image = image
        config.baseBackgroundColor = EditorPalette.activeSubtool
        config.baseForegroundColor = EditorPalette.colorTileGlyph
        config.background.strokeColor = EditorPalette.colorTileRing
        config.background.strokeWidth = 1
        config.background.strokeOutset = -0.5
        // The tile
        // sits 4 pt inside the capsule on every side it shares with it, so its corner is the capsule's
        // minus 4 (16 - 4 = 12). It was 46 x 33 with a 10 pt corner, 4 pt from the end and 6 from the
        // top, which no radius can make concentric.
        config.background.cornerRadius = Self.chipRadius
        config.background.backgroundInsets = isVertical
            // The chip was 46 x 36 (4.5 pt in); the 4 pt inset (46 x 37)
            // is kept so this tile, the eraser style tile and the vertical tile share one concentric 12 pt corner.
            ? NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
            : NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        // 2 pt each side: the 29 pt icon, the gap and the chevron (40.5 pt) fit the 46 pt button
        // without UIKit scaling the image down (a scaled bitmap is what looks soft).
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2)
        let b = UIButton(configuration: config)
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.addAction(UIAction { [weak self, weak b] _ in
            guard let self, let b else { return }
            onPopover?(popover, b)
        }, for: .primaryActionTriggered)
        b.addAction(UIAction { [weak self] _ in self?.onPopoverPress?() }, for: .touchDown)
        size(b, along: isVertical ? 44 : 46, across: 45)
        if let ink, let image {
            // The image is centred in the button (its insets are even), so the line, drawn on a canvas of
            // the image's size, is centred on the button too.
            let line = UIImageView(image: Self.inkLine(ink, size: image.size, pointSize: Self.subtoolPointSize))
            line.isUserInteractionEnabled = false
            line.isAccessibilityElement = false
            line.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(line)
            NSLayoutConstraint.activate([line.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                                         line.centerYAnchor.constraint(equalTo: b.centerYAnchor)])
        }
        return b
    }

    /// The selected sub-tool's icon: its colour icon with the chevron, or the solid glyph for an icon without
    /// colour layers. The glyph is drawn at `pointSize` (its plain size) in the `subtoolPointSize` slot, so every
    /// chip has the same image size and the chevron in the same place.
    static func selectedSubtoolImage(_ symbol: String, pointSize: CGFloat) -> UIImage? {
        NibIcon.colorGlyph(symbol, pointSize: pointSize, chevron: EditorPalette.colorTileChevron, slot: subtoolPointSize)
            ?? ChromeButton.withChevron(symbol, pointSize: min(pointSize, subtoolPointSize), selected: true, canvas: true)
    }

    /// The ink line under the selected writing sub-tool, where the old coloured glyphs drew theirs: a
    /// short tapered line along the bottom of the icon's square box (`NibIcon.glyph`, 24 units), on a
    /// clear canvas of `size` whose left part is that box.
    static func inkLine(_ ink: UIColor, size: CGSize, pointSize: CGFloat) -> UIImage {
        let side = (pointSize * 1.26).rounded()
        let unit = side / 24
        let top = (size.height - side) / 2
        let key = "iw\(RGBA(ink).hex)\(size.width)x\(size.height)@\(pointSize)"
        return cached(key) {
            UIGraphicsImageRenderer(size: size).image { _ in
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 8.5 * unit, y: top + 21.6 * unit))
                p.addLine(to: CGPoint(x: 20.8 * unit, y: top + 20.2 * unit))
                p.addLine(to: CGPoint(x: 20.8 * unit, y: top + 21.9 * unit))
                p.addLine(to: CGPoint(x: 8.5 * unit, y: top + 22.4 * unit))
                p.close()
                // A thin keyline so every ink reads on the tile: the icon's near black outline on the pale colour
                // tile, so white, pale violet and black ink all show (black ink is 11:1 on the tile itself).
                EditorPalette.colorTileGlyph.setStroke()
                p.lineWidth = 1.2 * unit
                p.lineJoinStyle = .round
                p.stroke()
                ink.setFill()
                p.fill()
            }.withRenderingMode(.alwaysOriginal)
        }
    }

    private func slotButton(image: UIImage, id: String, label: String, selected: Bool, width: CGFloat = 44) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = image
        config.baseForegroundColor = EditorPalette.icon
        config.background.cornerRadius = 10
        config.background.backgroundInsets = isVertical
            ? NSDirectionalEdgeInsets(top: 4, leading: 4.5, bottom: 4, trailing: 4.5)
            : NSDirectionalEdgeInsets(top: 4.5, leading: 4, bottom: 4.5, trailing: 4)
        config.background.backgroundColor = selected ? EditorPalette.selectedSlot : .clear
        config.contentInsets = .zero
        let b = UIButton(configuration: config)
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.accessibilityValue = selected ? "1" : "0"
        size(b, along: width, across: 45)
        // Hover (the Mac): the selected slot's own fill shape.
        PointerChrome.install(on: b, shape: slotHover)
        return b
    }

    private func colorButton(_ color: UIColor, selected: Bool, id: String, square: Bool = false) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = Self.cached("s\(RGBA(color).hex)\(selected)\(square)") {
            Self.swatch(color, selected: selected, square: square)
        }
        config.contentInsets = .zero
        let b = UIButton(configuration: config)
        b.accessibilityIdentifier = id
        b.accessibilityValue = selected ? "1" : "0"
        size(b, along: colorSlotLength, across: 45)
        PointerChrome.install(on: b, shape: slotHover)
        return b
    }

    /// A slot's hover: the selected slot's fill, 4 and 4.5 pt in, corner 10.
    private var slotHover: HoverShape {
        isVertical ? .inset(dx: 4.5, dy: 4, corner: 10) : .inset(dx: 4, dy: 4.5, corner: 10)
    }

    // MARK: Glyphs

    /// The highlighter slot's disc: 12, 24 and 29 pt for the 12, 24 and 36 unit slots: the width in units up
    /// to 24, then 5 pt per 12 units, at most 34 pt in the 45 pt capsule. Without Nib Ink: the earlier mapping.
    static func highlighterDot(_ width: Double, in range: ClosedRange<Double>, millimetreSlots: Bool) -> CGFloat {
        guard millimetreSlots else { return min(34, glyphSize(width, in: range, from: 2, to: 45)) }
        let u = HighlighterInk.widthUnits(slot: width)
        return CGFloat(min(34, u <= 24 ? u : 24 + (u - 24) * 5 / 12))
    }

    static func inkColor(_ rgba: RGBA) -> NibStroke.InkColor {
        let c = rgba.components ?? (0, 0, 0, 1)
        return NibStroke.InkColor(r: c.red, g: c.green, b: c.blue, a: c.alpha)
    }

    /// An engine colour as a UIColor (sRGB, with its alpha).
    static func inkColor(_ c: NibStroke.InkColor) -> UIColor {
        UIColor(red: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: CGFloat(c.a))
    }

    /// Maps a width inside the tool's range to a glyph size, so the slots show their real order.
    static func glyphSize(_ width: Double, in range: ClosedRange<Double>, from a: CGFloat, to b: CGFloat) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return a }
        let t = (min(max(width, range.lowerBound), range.upperBound) - range.lowerBound) / span
        return a + (b - a) * CGFloat(t.squareRoot())
    }

    static func millimetres(_ points: Double) -> String {
        String(format: "%.1f mm", points * 25.4 / 72)
    }

    /// A slot's label for `state`: the ink's millimetres when a Nib Ink pen draws it (the label is
    /// what draws), else the slot's points in millimetres.
    static func millimetres(_ points: Double, for state: ToolState) -> String {
        if let mm = InkEngine.slotMillimetres(slotPoints: points, for: state) { return String(format: "%.1f mm", mm) }
        // The pencil's three sizes keep their millimetre names on PencilKit too (#31 review): 0.3, 0.9 and 1.5 mm, not
        // their slot points in millimetres (0.8, 1.4 and 2.5 mm).
        if state.tool == .pencil {
            return String(format: "%.1f mm", PencilGrain.widthUnits(slot: points) * SlotWidths.millimetresPerUnit)
        }
        return millimetres(points)
    }

    /// Capsule glyphs are drawn once per look and reused: a tool switch rebuilds the capsule's
    /// buttons, and drawing every slot image again cost most of it.
    private static let glyphCache = NSCache<NSString, UIImage>()

    static func cached(_ key: String, _ make: () -> UIImage) -> UIImage {
        if let hit = glyphCache.object(forKey: key as NSString) { return hit }
        let image = make()
        glyphCache.setObject(image, forKey: key as NSString)
        return image
    }

    static func line(thickness: CGFloat, dash: ShapeDash = .solid) -> UIImage {
        switch dash {
        case .dashed, .dotted, .dashDotted:
            cached("l\(thickness)\(dash.rawValue)") { drawDashedLine(thickness: thickness, pattern: dashGlyph(dash, thickness: thickness)) }
        default: cached("l\(thickness)") { drawLine(thickness: thickness) }
        }
    }

    /// Centre-line on and off lengths of a slot glyph: dashes 2.9 and 3.9 thicknesses, dots every 2 (the ink's
    /// pattern), with floors for the thinnest slot. Dash-dot is shorter than its ink (1.5 thicknesses on, a cap
    /// gap of 1.5 pt or more) so the thickest slot still shows a dash and a dot in its 17 pt.
    private static func dashGlyph(_ dash: ShapeDash, thickness t: CGFloat) -> [CGFloat] {
        switch dash {
        case .dotted: [0.01, max(1.94 * t, 2.5)]
        case .dashDotted: [max(1.5 * t, 2.5), max(1.25 * t + 1.5, 2.5), 0.01, max(1.25 * t + 1.5, 2.5)]
        default: [max(2.9 * t, 2.5), max(3.9 * t, 3.5)]
        }
    }

    /// A pen slot's glyph for Dashed, Dotted or Dash-Dot: the 17 pt line of round-capped dashes and
    /// round dots, `pattern` its on and off lengths in turn.
    private static func drawDashedLine(thickness t: CGFloat, pattern: [CGFloat]) -> UIImage {
        let size = CGSize(width: 21, height: 14)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            UIColor.white.setStroke()
            g.setLineWidth(t)
            g.setLineCap(.round)
            let y = size.height / 2, x0 = 2 + t / 2, x1 = size.width - 2 - t / 2
            var x = x0, i = 0
            while x <= x1 {
                let on = pattern[i % pattern.count], off = pattern[(i + 1) % pattern.count]
                g.move(to: CGPoint(x: x, y: y))
                g.addLine(to: CGPoint(x: min(x + on, x1), y: y))
                x += on + off
                i += 2
            }
            g.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }

    static func dot(diameter: CGFloat) -> UIImage {
        cached("d\(diameter)") { drawDot(diameter: diameter) }
    }

    /// Tape's width slots: rounded bars of growing height.
    static func bar(height: CGFloat) -> UIImage {
        cached("b\(height)") {
            let size = CGSize(width: 26, height: 20)
            return UIGraphicsImageRenderer(size: size).image { _ in
                UIColor.white.setFill()
                let r = CGRect(x: 1, y: (size.height - height) / 2, width: size.width - 2, height: height)
                UIBezierPath(roundedRect: r, cornerRadius: min(4, height / 2)).fill()
            }.withRenderingMode(.alwaysTemplate)
        }
    }

    /// A white disc with a faint checker (what the eraser lifts), accent ring when selected.
    static func eraserDisc(diameter d: CGFloat, selected: Bool) -> UIImage {
        cached("e\(d)\(selected)") {
            // A 4 pt ring round the disc, (49, 49, 49) or the selection blue (0, 113, 205);
            // a white disc with 3.5 pt light grey checks. Nothing is drawn above or below the 45 pt
            // capsule, so the large disc ends flat at its edges.
            let ring: CGFloat = 4
            let side = d + ring * 2
            let height = min(side, 45)
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: height)).image { ctx in
                let r = CGRect(x: ring, y: (height - d) / 2, width: d, height: d)
                (selected ? NibPalette.accent : UIColor(white: 49 / 255, alpha: 1)).setFill()
                UIBezierPath(ovalIn: r.insetBy(dx: -ring, dy: -ring)).fill()
                let disc = UIBezierPath(ovalIn: r)
                UIColor.white.setFill()
                disc.fill()
                ctx.cgContext.saveGState()
                disc.addClip()
                UIColor(white: 0.9, alpha: 1).setFill()
                let cell: CGFloat = 3.5
                var y = r.minY
                var row = 0
                while y < r.maxY {
                    var x = r.minX + (row % 2 == 0 ? 0 : cell)
                    while x < r.maxX { UIRectFill(CGRect(x: x, y: y, width: cell, height: cell)); x += cell * 2 }
                    y += cell
                    row += 1
                }
                ctx.cgContext.restoreGState()
            }.withRenderingMode(.alwaysOriginal)
        }
    }

    /// Add Slot: the `colorSlot` icon on its 25 pt box, in grey (171, 171, 171).
    static var addSlotGlyph: UIImage? {
        NibIcon.glyph("colorSlot", pointSize: 20)?.withTintColor(UIColor(white: 171 / 255, alpha: 1), renderingMode: .alwaysOriginal)
    }

    static func pencilLine(thickness: CGFloat) -> UIImage {
        cached("p\(thickness)") { drawPencilLine(thickness: thickness) }
    }

    /// Our own graphite stroke (pair 167): a band of light grain with ragged ends, the same seed every
    /// time so a slot never flickers between rebuilds.
    private static func drawPencilLine(thickness: CGFloat) -> UIImage {
        let size = CGSize(width: 20, height: 14)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            var seed: UInt32 = 0x2545F491 &+ UInt32(thickness * 100)
            func next() -> CGFloat {
                seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                return CGFloat(seed % 1000) / 1000
            }
            let g = ctx.cgContext
            let step: CGFloat = 0.5
            let top = (size.height - thickness) / 2
            var x: CGFloat = 1.5
            while x < size.width - 1.5 {
                // Ends taper: fewer grains in the first and last 2 pt.
                let edge = min(x - 1.5, size.width - 1.5 - x)
                let density = min(1, 0.45 + edge / 4)
                var y = top - 0.5
                while y < top + thickness + 0.5 {
                    if next() < density * 0.8 {
                        g.setFillColor(UIColor(white: 1, alpha: 0.35 + 0.65 * next()).cgColor)
                        g.fill(CGRect(x: x, y: y + (next() - 0.5) * 0.6, width: step, height: step))
                    }
                    y += step
                }
                x += step
            }
        }.withRenderingMode(.alwaysTemplate)
    }

    private static func drawLine(thickness: CGFloat) -> UIImage {
        let size = CGSize(width: 21, height: 14)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.setFill()
            let r = CGRect(x: 2, y: (size.height - thickness) / 2, width: size.width - 4, height: thickness)
            UIBezierPath(roundedRect: r, cornerRadius: thickness / 2).fill()
        }.withRenderingMode(.alwaysTemplate)
    }

    private static func drawDot(diameter: CGFloat) -> UIImage {
        let side = max(26, ceil(diameter))
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: (size.width - diameter) / 2, y: (size.height - diameter) / 2,
                                        width: diameter, height: diameter)).fill()
        }.withRenderingMode(.alwaysTemplate)
    }

    /// A colour slot: a 20 pt dot; the selected one keeps its 20 pt dot inside a
    /// 5 pt grey ring (72, 74, 77) with a small chevron, because tapping it again opens the colour picker
    /// (it was a 28 pt dot with a large chevron that read as a check).
    /// `square`: tape's colour slots are rounded squares.
    static func swatch(_ color: UIColor, selected: Bool, square: Bool = false) -> UIImage {
        let size = CGSize(width: 30, height: 30)
        func shape(_ r: CGRect) -> UIBezierPath {
            square ? UIBezierPath(roundedRect: r, cornerRadius: r.width * 0.22) : UIBezierPath(ovalIn: r)
        }
        return UIGraphicsImageRenderer(size: size).image { _ in
            let bounds = CGRect(origin: .zero, size: size)
            if selected {
                let ring = UIColor(red: 72 / 255, green: 74 / 255, blue: 77 / 255, alpha: 1)
                ring.setFill()
                shape(bounds).fill()
                color.setFill()
                shape(bounds.insetBy(dx: 5, dy: 5)).fill()
                let config = UIImage.SymbolConfiguration(pointSize: 5.5, weight: .bold)
                // The chevron reads against what shows: a translucent colour (a highlighter's ink) over the ring.
                let tint: UIColor = color.over(ring).isLight ? .black : .white
                if let chevron = UIImage(systemName: "chevron.down", withConfiguration: config)?
                    .withTintColor(tint, renderingMode: .alwaysOriginal) {
                    chevron.draw(at: CGPoint(x: (size.width - chevron.size.width) / 2,
                                             y: (size.height - chevron.size.height) / 2 + 0.5))
                }
            } else {
                color.setFill()
                shape(bounds.insetBy(dx: 5, dy: 5)).fill()
                if color.alpha == 1, color.isLight || color.isDark {
                    // A keyline against the swatch's own colour, so it shows on either capsule: white on the
                    // light capsule was invisible with a white keyline (toolbar motion review).
                    (color.isLight ? UIColor(white: 0, alpha: 0.2) : UIColor(white: 1, alpha: 0.25)).setStroke()
                    let ring = shape(bounds.insetBy(dx: 5.5, dy: 5.5))
                    ring.lineWidth = 1
                    ring.stroke()
                }
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}

extension ToolOptionsBar: UIContextMenuInteractionDelegate {
    /// Long press or right click on a colour slot: remove it.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let index = interaction.view?.tag else { return nil }
        return UIContextMenuConfiguration.nib(from: interaction.view, at: location, actionProvider: { [weak self] _ in
            UIMenu(children: [UIAction(title: "Remove Colour", image: NibIcon.image("minus.circle"),
                                       attributes: .destructive) { _ in
                self?.mutate { $0.removeColorSlot(index) }
            }])
        })
    }
}

extension ToolOptionsBar: UIDragInteractionDelegate, UIDropInteractionDelegate {
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let index = interaction.view?.tag else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = index
        session.localContext = "nib.colorSlot"
        return [item]
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        session.localDragSession?.localContext as? String == "nib.colorSlot"
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: session.localDragSession == nil ? .forbidden : .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        guard let source = session.items.first?.localObject as? Int,
              let count = state.activePreset?.colors.count else { return }
        // The slot goes where the finger is: count the other slots whose centre is left of it.
        let p = session.location(in: stack)
        var target = 0
        for i in 0..<count where i != source {
            guard let slot = control(id: "options.color.\(i)") else { continue }
            if isVertical ? slot.center.y < p.y : slot.center.x < p.x { target += 1 }
        }
        mutate { $0.moveColorSlot(from: source, to: target) }
    }
}

extension UIColor {
    /// True for colours that need dark marks on top (yellow, white).
    var isLight: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6
    }

    var alpha: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return a
    }

    /// This colour composited over an opaque `base`.
    func over(_ base: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        base.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(red: r * a + br * (1 - a), green: g * a + bg * (1 - a), blue: b * a + bb * (1 - a), alpha: 1)
    }

    /// True for colours that vanish on the dark capsule (near-black ink).
    var isDark: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b < 0.2
    }
}
