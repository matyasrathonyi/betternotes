import UIKit
import UIKit.UIGestureRecognizerSubclass
import NibFormat
import NibEditing

/// Nib's Apple Pencil Pro squeeze palette.
/// An arc-shaped band around the Pencil tip, a flyout hanging from the width, colour and shortcuts items; small
/// and tight because a Pencil tip is more precise than a finger:
/// - Size: band 42 pt, middle 102 pt from the tip (140 pt and 112 pt were both too far on an iPad), items
///   36 pt apart, a 33 pt selected disc, flyouts 42 pt thick 6 pt outside the band. The arc spans about 183 degrees.
///   Everything is 1.15 times that (`scale`), same arc and angles.
/// - Along the arc from its lower end: Redo, Undo | Shortcuts | the tools (a window of four that scrolls along
///   the arc, faded at both ends; the selected one on Nib's violet disc) | width, colour, saved pen styles
///   (its flyout lists the styles, then Save Current Style; a style pick closes the palette; hidden for now, `showsSavedStyles`). Undo is the upper one of
///   the pair: the one nearer the arc's middle, so a Pencil coming down from the tools meets
///   it first; Redo sits at the very end. Mirrored and flipped arcs keep this (slot 0 is always the lower end).
/// - Shortcuts flyout (`shortcuts`, set by the editor): Clear Page, Bookmark, Add Page, Laser Pointer, Ruler.
///   Flyout items act on a tap only, never on hover; Clear Page (red) needs a second tap while armed.
/// - Width, colour and shortcuts open a flyout on the outer side of their item, when the Pencil hovers over the
///   item (after `hoverDwell`) or on a tap (Pencils and iPads without hover). Hovering another band item
///   closes it after `hoverLeave`; the band never moves or resizes for a flyout.
/// - Frosted: the system thick material (light or dark with the app) under a tint, with a hairline rim and a
///   soft shadow; the opaque capsule colour when Reduce Transparency or Increase Contrast is on.
/// - The colour item and every swatch carry a contrast ring, so black, white and colours close to the bar show.
/// - A tool, colour or width applies at once (the toolbar follows live) and the palette stays. The next stroke,
///   a touch anywhere off the palette (that touch goes on to the page and draws), or another squeeze closes it.
///   Motion (no jumps or flicker, and it can be interrupted): it
///   grows out of the Pencil tip on a critically damped spring and shrinks back into it, a squeeze while it opens
///   or closes turns the same animation round; the material fades its blur in (never an alpha on the blur's
///   ancestors, which made it pop). One flyout surface sweeps out of its item along the outer ring and moves to
///   the next item when the flyout changes (no two frosted surfaces over each other); the tool row settles from
///   where it was let go with its speed (`Spring`).
final class SqueezePalette: UIView, UIGestureRecognizerDelegate {
    /// The band's middle, from the ring's centre (the Pencil tip). 140 pt and then 112 pt
    /// opened too far off the Pencil: 102 pt (2.0 cm on an iPad Pro 11) and the band 38 became 42 pt, so its inner edge is
    /// 81 pt (1.6 cm) from the tip (it was 93 pt), still clear of the tip, its hover shadow and the last word
    /// written; the arc faces away from the barrel, so the hand stays on the other side. With the wider item pitch
    /// the arc spans about 183 degrees (164 before): its ends sit beside the tip, not behind it.
    /// The ring, band, items, glyphs and flyouts are 15 % bigger,
    /// all together, so the arc keeps its angles and the band's inner edge stays the same share of the radius.
    static let scale: CGFloat = 1.15
    static let radius: CGFloat = 102 * scale
    static let band: CGFloat = 42 * scale
    /// Item pitch along the band's middle (36 pt; it was 34), times `scale`.
    static let pitch: CGFloat = 36 * scale
    /// Radians between slots.
    static let step: CGFloat = pitch / radius
    /// The band runs this many slots past the first and last slot's centre (0.62 before; the band's round ends need
    /// less of a slot at the wider pitch, and the arc stays near a half circle).
    static let endRun: CGFloat = 0.55
    /// Nine slots while the Saved Styles slot is hidden (the band ends at the colour), ten with it.
    static var slotCount: Int { showsSavedStyles ? 10 : 9 }
    /// Slot numbers along the arc.
    static let redoSlot: CGFloat = 0, undoSlot: CGFloat = 1, quickSlot: CGFloat = 2, firstToolSlot: CGFloat = 3
    static let sizesSlot: CGFloat = 7, colorSlot: CGFloat = 8
    /// Saved pen styles: always there, so nothing moves when the first style is saved.
    static let stylesSlot: CGFloat = 9
    /// The Saved Styles slot beside the colour is hidden for now; `-NibSqueezeStyles`
    /// shows it again.
    static let showsSavedStyles = ProcessInfo.processInfo.arguments.contains("-NibSqueezeStyles")
    /// The flyout: as thick as the band, `outerGap` outside it, its items `outerPitch` apart.
    static let outerBand: CGFloat = 42 * scale
    static let outerGap: CGFloat = 6 * scale
    static let outerPitch: CGFloat = 36 * scale
    static let corner: CGFloat = 10 * scale
    /// Discs behind a selected, toggled on or hovered item (4.5 pt inside the band; 30 pt in a 38 pt band before).
    static let disc: CGFloat = (33 * scale).rounded()
    /// The glyphs' base point size (it was 15); each tool scales it as the tool row does.
    static let glyphSize: CGFloat = (17 * scale * 2).rounded() / 2
    static let visibleTools = 4
    static let tools: [ToolState.Tool] = [.lasso, .pen, .highlighter, .pencil, .tape, .drawShape, .eraser]
    /// Pencil hover: how long it rests on width, colour or shortcuts before their flyout opens, and on another
    /// band item before an open flyout closes.
    static let hoverDwell: TimeInterval = 0.08
    static let hoverLeave: TimeInterval = 0.22
    /// With a flyout open, another opener waits this long before its flyout replaces the open one, so a Pencil
    /// crossing a neighbour on its way out to the open flyout does not switch it.
    static let hoverSwitch: TimeInterval = 0.18
    /// A hovered item keeps the hover until the Pencil is this far past its edge (no flicker on a boundary).
    static let hoverSlack: CGFloat = 5
    /// Along the arc, how far (pt) a touch on the tool row travels before it scrolls instead of tapping. The field
    /// log: 8 of 11 Pencil taps on items scrolled the row after 0.4 to 5 pt and picked nothing.
    static let scrollSlop: CGFloat = 10
    /// The waits in use (the test hook `squeezehover:slowtimers` stretches them so a tap can land while one runs).
    private var dwell = SqueezePalette.hoverDwell
    private var leave = SqueezePalette.hoverLeave

    // Colours (light, dark).
    static let icon = EditorPalette.icon
    static let disabledIcon = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.38), light: UIColor(white: 0, alpha: 0.4))
    /// Over the material: keeps the bar dark (or light) enough for the icons over any page.
    /// The options capsule's own colour at a third, so the band reads as the same material as the
    /// tool rows above it and the page still shows through the blur.
    static let tint = EditorPalette.dynamic(EditorPalette.hex(0x2B2B2F).withAlphaComponent(0.35),
                                            light: UIColor(white: 0.985, alpha: 0.35))
    /// Reduce Transparency, Increase Contrast.
    static let solid = EditorPalette.capsule
    static let rim = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.22), light: UIColor(white: 0, alpha: 0.18))
    static let separator = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.16), light: UIColor(white: 0, alpha: 0.12))
    /// An open item (its flyout is up) and the chosen width in the flyout.
    static let openDisc = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.16), light: UIColor(white: 0, alpha: 0.09))
    static let hoverDisc = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.10), light: UIColor(white: 0, alpha: 0.055))
    static let pressedDisc = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.2), light: UIColor(white: 0, alpha: 0.12))

    enum Outer: String { case quick, sizes, colors, styles }
    private enum Kind { case tool, opener, plain, swatch, destructive }

    var onChange: ((ToolState) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    /// An item of the shortcuts flyout. `on`: a toggle that is on (the laser in use, the ruler shown, the page
    /// bookmarked), drawn with the grey open disc (violet stays for the current tool and width). `destructive`:
    /// a red glyph, and two taps (the first arms it on a red disc for `armTime`, the second acts). `scale`: the
    /// glyph's size against the others (the wide ruler). Every shortcut closes the palette after its action.
    struct Shortcut {
        var id: String
        var label: String
        var symbol: String
        var on = false
        var enabled = true
        var destructive = false
        var scale: CGFloat = 1
        /// `symbol` is a tool row icon, drawn as the tool row draws it (the laser); else an SF Symbol.
        var toolRowIcon = false
        var action: () -> Void
    }
    /// How long an armed destructive shortcut waits for its second tap.
    static let armTime: TimeInterval = 2.5
    private var disarmTimer: Timer?
    /// The shortcuts flyout, in order along its ring from the arc's lower end (the editor fills it).
    var shortcuts: [Shortcut] = []
    /// A tool on the arc was tapped (even the current one: it still takes over from the laser).
    var onToolTapped: ((ToolState.Tool) -> Void)?
    /// The ring's centre, the angle of the arc's middle from it, and +1 or -1: the way slot numbers run.
    private(set) var centre: CGPoint = .zero
    private(set) var facing: CGFloat = -.pi * 3 / 4
    private(set) var sign: CGFloat = 1
    private(set) var tip: CGPoint = .zero
    private(set) var outer: Outer?
    private var room: CGRect = .zero
    private var state: ToolState
    private var canUndo: Bool
    private var canRedo: Bool
    private let bandSurface = ArcSurface()
    /// The band's items and separators, over the band (their alpha fades them in and out; the band's material
    /// fades its own way).
    private let items = PassThroughView()
    private let separators = CAShapeLayer()
    /// The flyouts' one surface: its ends (in slot units) follow `outerLo` and `outerHi` on springs.
    private let outerSurface = ArcSurface()
    private var outerLo = Spring(), outerHi = Spring()
    /// The open flyout's outline where it comes to rest (hit tests and the room check use this one).
    private var outerRest: (lo: CGFloat, hi: CGFloat)?
    private var flyout: Flyout?
    /// Flyouts fading out while the surface moves on (their items, masked to the surface).
    private var leaving: [Flyout] = []
    /// The tool row's offset settling on a spring after a scroll (nil: at rest or under the finger).
    private var toolSpring: Spring?
    /// The offset's recent samples while it is dragged (its speed at the lift).
    private var scrollSamples: [(t: CFTimeInterval, offset: CGFloat)] = []
    /// The scroll took over from a tap (the touch travelled `scrollSlop` along the arc).
    private var scrollEngaged = false
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// The palette's open and close (and the flyout surface's material), turned round when interrupted.
    private let reveal = Reveal()
    private let outerReveal = Reveal()
    private(set) var isClosing = false
    private var openedAt: CFTimeInterval = 0
    private var toolButtons: [ToolState.Tool: UIButton] = [:]
    private var undoButton: UIButton!
    private var redoButton: UIButton!
    private var quickButton: UIButton!
    private var sizesButton: UIButton!
    private var colorButton: UIButton!
    private var stylesButton: UIButton!
    /// The band item or flyout item under a hovering Pencil.
    private weak var hovered: UIButton?
    private var hoverTimer: Timer?
    /// The first tool slot shows tool `toolOffset` (fractional while the tools scroll).
    private var toolOffset: CGFloat = 0
    private var scrollStart: (angle: CGFloat, offset: CGFloat)?
    /// Where the touch that may become a scroll went down, and its kind (field log).
    private var scrollDown: (point: CGPoint, type: String)?
    /// The open flyout came from a hover (not a tap), so a tap on its item keeps it instead of closing it.
    private var openedByHover = false
    /// The item tapped last: a Pencil still resting on it after the tap does not open its flyout again (a tap
    /// that closed it would otherwise see it reopen 80 ms later), until the Pencil moves to another item.
    private weak var tapped: UIButton?
    /// The item the hover left last, and when (a Pencil touching down ends hover just before the tap).
    private var lastHovered: (button: UIButton?, left: CFTimeInterval) = (nil, 0)
    private weak var hoverAtTouch: UIButton?
    private lazy var scrollPan = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(hovering(_:)))

    /// A flyout's items, in one view the size of the palette (same coordinates), masked to the flyout surface as
    /// it sweeps out (the items show where the surface already is).
    private final class Flyout: PassThroughView {
        let kind: Outer
        var buttons: [UIButton] = []
        let clip = CAShapeLayer()
        init(kind: Outer) {
            self.kind = kind
            super.init(frame: .zero)
            layer.mask = clip
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    init(state: ToolState, canUndo: Bool, canRedo: Bool) {
        self.state = state
        self.canUndo = canUndo
        self.canRedo = canRedo
        super.init(frame: .zero)
        accessibilityIdentifier = "squeeze.palette"
        backgroundColor = .clear
        for v in [bandSurface, outerSurface, items] as [UIView] {
            v.frame = bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
        outerSurface.isHidden = true
        outerSurface.revealed = false
        separators.lineWidth = 1
        separators.lineCap = .round
        items.layer.addSublayer(separators)
        undoButton = slotButton(id: "squeeze.undo", label: "Undo", kind: .plain) { [weak self] in self?.onUndo?(); return "undo" }
        redoButton = slotButton(id: "squeeze.redo", label: "Redo", kind: .plain) { [weak self] in self?.onRedo?(); return "redo" }
        quickButton = slotButton(id: "squeeze.quick", label: "Shortcuts", kind: .opener) { [weak self] in self?.toggle(.quick) ?? "-" }
        sizesButton = slotButton(id: "squeeze.sizes", label: "Thickness", kind: .opener) { [weak self] in self?.toggle(.sizes) ?? "-" }
        colorButton = slotButton(id: "squeeze.colors", label: "Color", kind: .opener) { [weak self] in self?.toggle(.colors) ?? "-" }
        stylesButton = slotButton(id: "squeeze.styles", label: "Saved Styles", kind: .opener) { [weak self] in self?.toggle(.styles) ?? "-" }
        stylesButton.isHidden = !Self.showsSavedStyles
        for tool in Self.tools {
            toolButtons[tool] = slotButton(id: "squeeze.\(tool.rawValue)", label: tool.title, kind: .tool) { [weak self] in
                self?.pick(tool)
                return "pick"
            }
        }
        scrollPan.delegate = self
        // The item under the touch keeps it until the touch has travelled `scrollSlop` along the arc (then the
        // scroll cancels the item's tracking), so a tap with a little wobble still picks the item.
        scrollPan.cancelsTouchesInView = false
        hover.delegate = self
        addGestureRecognizer(scrollPan)
        addGestureRecognizer(hover)
        let i = Self.tools.firstIndex(of: state.tool) ?? 1
        toolOffset = Self.clampOffset(CGFloat(i) - 1)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitLegibilityWeight.self]) { (self: Self, _) in
            self.update(self.state, canUndo: self.canUndo, canRedo: self.canRedo)
            self.applyColors()
        }
        applyColors()
        update(state, canUndo: canUndo, canRedo: canRedo)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func applyColors() {
        separators.strokeColor = Self.separator.resolvedColor(with: traitCollection).cgColor
    }

    /// `action` returns what the tap did, for the field log (`squeezeTap`).
    private func slotButton(id: String, label: String, kind: Kind, in host: UIView? = nil,
                            action: @escaping () -> String) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.contentInsets = .zero
        c.background.cornerRadius = Self.disc / 2
        let inset = (Self.pitch - Self.disc) / 2
        c.background.backgroundInsets = NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] a in
            if self?.scrollTapGuard == true { self?.logTouch("squeezeTap", ["item": id, "did": "ignored.scroll"]); return }
            self?.cancelHoverWait()
            // Only a Pencil tap: the Pencil is still over the item afterwards (a finger tap leaves no hover).
            self?.tapped = self?.scrollDown?.type == "pencil" ? a.sender as? UIButton : nil
            let did = action()
            self?.logTouch("squeezeTap", ["item": id, "did": did])
        })
        b.accessibilityIdentifier = id
        b.accessibilityLabel = label
        b.bounds = CGRect(x: 0, y: 0, width: Self.pitch, height: Self.pitch)
        b.isPointerInteractionEnabled = false
        b.configurationUpdateHandler = { [weak self] b in
            var c = b.configuration
            let hovered = self?.hovered === b
            let fill: UIColor
            switch kind {
            case .tool where b.isSelected: fill = EditorPalette.colorTile
            // An open flyout's item (width, shortcuts, saved styles, colour) has no disc of its own: as the colour
            // item, its disc shows only while the Pencil hovers over it (the grey open disc once stayed on width
            // and shortcuts after the hover had left).
            case .plain where b.isSelected: fill = Self.openDisc
            case .destructive where b.isSelected: fill = .systemRed
            default: fill = b.isHighlighted ? Self.pressedDisc : (hovered && b.isEnabled ? Self.hoverDisc : .clear)
            }
            c?.background.backgroundColor = fill
            // The colour tile's light-mode accent ring, as on the tool row's tile (`EditorPalette.colorTileRing`).
            let ring = kind == .tool && b.isSelected
            c?.background.strokeColor = ring ? EditorPalette.colorTileRing : nil
            c?.background.strokeWidth = ring ? 1 : 0
            switch kind {
            case .tool where b.isSelected: c?.baseForegroundColor = EditorPalette.colorTileGlyph
            case .destructive where b.isSelected: c?.baseForegroundColor = .white
            case .destructive where b.isEnabled: c?.baseForegroundColor = .systemRed
            default: c?.baseForegroundColor = b.isEnabled ? Self.icon : Self.disabledIcon
            }
            b.configuration = c
        }
        (host ?? items).addSubview(b)
        return b
    }

    /// The tool's icon, from the same sources as the tool row and the options bar: Lasso and Eraser are the tool row's
    /// items, the writing tools the options bar's sub-tools, the pen the current pen type (as the Writing button).
    static func symbol(_ tool: ToolState.Tool, penType: ToolState.PenType) -> String {
        switch tool {
        case .lasso: EditorTopBar.symbol(.lasso)
        case .eraser: EditorTopBar.symbol(.eraser)
        case .pen: penType.symbol
        default: WritingTool(tool).map(ToolOptionsBar.symbol) ?? EditorTopBar.symbol(.writing)
        }
    }

    /// The tool's glyph size: `glyphSize` scaled as the bars scale it against their base size (the tool row's 19 pt,
    /// the options bar's 23 pt), so each icon draws at the same proportion as in the bar.
    static func glyphPointSize(_ tool: ToolState.Tool) -> CGFloat {
        switch tool {
        case .lasso: glyphSize * EditorTopBar.glyphPointSize(.lasso) / EditorTopBar.glyphPointSize(.writing)
        case .eraser: glyphSize * EditorTopBar.glyphPointSize(.eraser) / EditorTopBar.glyphPointSize(.writing)
        default: glyphSize * (WritingTool(tool).map(ToolOptionsBar.subtoolGlyphSize) ?? ToolOptionsBar.subtoolPointSize)
            / ToolOptionsBar.subtoolPointSize
        }
    }

    private static func native(_ name: String) -> UIImage? {
        NibIcon.native(name, configuration: .init(pointSize: glyphSize - 0.5, weight: .regular))
    }

    private static func clampOffset(_ o: CGFloat) -> CGFloat {
        min(max(o, 0), CGFloat(tools.count - visibleTools))
    }

    // MARK: State

    func update(_ newState: ToolState, canUndo: Bool, canRedo: Bool) {
        let toolChanged = !hasState || newState.tool != state.tool
        hasState = true
        state = newState
        self.canUndo = canUndo
        self.canRedo = canRedo
        for (tool, b) in toolButtons {
            let on = tool == state.tool
            b.isSelected = on
            // As in the tool row: the line glyph, and the selected tool's colour icon on the pale colour tile.
            let symbol = Self.symbol(tool, penType: state.penType), size = Self.glyphPointSize(tool)
            b.configuration?.image = on ? ChromeButton.colorTileIcon(symbol, pointSize: size)
                                        : ChromeButton.icon(symbol, pointSize: size, canvas: true)
            b.accessibilityValue = on ? "1" : "0"
        }
        undoButton.configuration?.image = Self.native("arrow.uturn.backward")
        undoButton.isEnabled = canUndo
        redoButton.configuration?.image = Self.native("arrow.uturn.forward")
        redoButton.isEnabled = canRedo
        quickButton.configuration?.image = Self.native("ellipsis.circle")
        stylesButton.configuration?.image = Self.native("swatchpalette")
        let hasSizes = state.activePreset != nil || state.tool == .eraser
        sizesButton.configuration?.image = state.tool == .eraser
            ? Self.widthDot(Self.eraserMarks[min(max(selectedWidth ?? 1, 0), 2)])
            : Self.widthLine(Self.widthMarks[min(max(selectedWidth ?? 1, 0), 2)])
        sizesButton.isEnabled = hasSizes
        if let preset = state.activePreset {
            let c = preset.colors[preset.colorIndex]
            colorButton.configuration?.image = Self.swatch(c.uiColor, diameter: 19 * Self.scale, selected: false, square: state.tool == .tape,
                                                           traits: traitCollection)
            colorButton.isEnabled = true
            colorButton.accessibilityValue = ColorPalette.spoken(c)
        } else {
            colorButton.configuration?.image = Self.swatch(nil, diameter: 19 * Self.scale, selected: false, square: false, traits: traitCollection)
            colorButton.isEnabled = false
            colorButton.accessibilityValue = nil
        }
        if let o = outer {
            if (o == .sizes && !hasSizes) || (o == .colors && state.activePreset == nil) {
                setOuter(nil, animated: false)
            } else {
                setOuter(o, animated: false, rebuild: true)
            }
        }
        // A newly selected tool comes into the window, only when the tool changed, so a colour,
        // width or undo no longer scrolls the row back after it was scrolled away from the current tool.
        if toolChanged, let i = Self.tools.firstIndex(of: state.tool) {
            let now = toolSpring?.target ?? toolOffset
            var want = now
            let slot = CGFloat(i) - now
            if slot < 0 { want = Self.clampOffset(CGFloat(i)) }
            if slot > CGFloat(Self.visibleTools - 1) { want = Self.clampOffset(CGFloat(i - Self.visibleTools + 1)) }
            if toolSpring != nil { toolSpring?.target = want } else { toolOffset = want }
        }
        setNeedsLayout()
    }

    private var hasState = false

    private var selectedWidth: Int? {
        state.tool == .eraser ? state.eraserSizeIndex : state.activePreset?.widthIndex
    }

    private func change(_ edit: (inout ToolState) -> Void) {
        var s = state
        edit(&s)
        guard s != state else { return }
        onChange?(s)
    }

    private func pick(_ tool: ToolState.Tool) {
        setOuter(nil, animated: true)
        onToolTapped?(tool)
        change { $0.select(tool) }
    }

    /// A tap on width, colour or shortcuts. With the Pencil
    /// resting on the item its flyout opens after 80 ms, and the tap that followed closed it again, so a hover
    /// and a tap did nothing. A tap on the item of a flyout that hover opened keeps it (the next tap closes it).
    @discardableResult
    private func toggle(_ o: Outer) -> String {
        let opener = opener(o)
        // The Pencil was on the item when the touch came down (a tap after it went elsewhere closes as before).
        if outer == o, openedByHover, hoverAtTouch === opener {
            openedByHover = false
            return "keep.\(o.rawValue)"
        }
        let closing = outer == o
        setOuter(closing ? nil : o, animated: true)
        return (closing ? "close." : "open.") + o.rawValue
    }

    /// Opens flyout `o` (closing any other), or closes the open one for nil. `rebuild` redraws an open flyout
    /// in place after the state changed (no animation, nothing moves).
    ///
    /// One surface for every flyout. Opening sweeps it out of its item along the outer ring; another
    /// flyout moves it over to its own item while the old items fade (no second frosted surface over the first);
    /// closing draws it back into its item. Each end runs on a spring from where it is, so a hover that changes
    /// its mind mid-way turns it round without a jump.
    private func setOuter(_ o: Outer?, animated: Bool, rebuild: Bool = false) {
        guard o != outer || rebuild else { return }
        if !rebuild { openedByHover = false }
        let old = flyout
        outer = o
        flyout = nil
        quickButton.isSelected = o == .quick
        sizesButton.isSelected = o == .sizes
        colorButton.isSelected = o == .colors
        stylesButton.isSelected = o == .styles
        for b in [quickButton!, sizesButton!, colorButton!, stylesButton!] { b.setNeedsUpdateConfiguration() }
        let animate = animated && !rebuild && window != nil
        if animate { debugCapture() }
        if let old {
            old.isUserInteractionEnabled = false
            if animate {
                leaving.append(old)
                UIView.animate(withDuration: Self.itemsFade * Self.debugTime, delay: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                    old.alpha = 0
                } completion: { [weak self, weak old] _ in
                    guard let old else { return }
                    old.removeFromSuperview()
                    self?.leaving.removeAll { $0 === old }
                }
            } else {
                old.removeFromSuperview()
            }
        }
        if let o {
            let f = buildFlyout(o)
            flyout = f
            insertSubview(f, aboveSubview: items)
            let fromItem = outerSurface.isHidden
            layoutFlyout(animating: animate)
            if animate {
                if fromItem {
                    // Out of its item: both ends start at the item's slot (inside the rest range).
                    let s0 = min(max(outerSlot(o), outerRest?.lo ?? 0), outerRest?.hi ?? 0)
                    outerLo = Spring(value: s0, target: outerRest?.lo ?? s0)
                    outerHi = Spring(value: s0, target: outerRest?.hi ?? s0)
                }
                outerSurface.isHidden = false
                f.alpha = 0
                UIView.animate(withDuration: Self.itemsFade * Self.debugTime, delay: Self.itemsDelay * Self.debugTime,
                               options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) { f.alpha = 1 }
                outerReveal.set(true, duration: Self.flyoutTime) { [weak self] on in self?.outerSurface.revealed = on }
                startLink()
            } else {
                outerSurface.isHidden = false
                if !rebuild { outerReveal.set(true, duration: 0) { [weak self] on in self?.outerSurface.revealed = on } }
                applyOuter()
            }
        } else if old != nil {
            // Back into the item it hung from.
            if animate, let rest = outerRest, let kind = old?.kind {
                let s0 = min(max(outerSlot(kind), rest.lo), rest.hi)
                outerLo.target = s0
                outerHi.target = s0
                outerReveal.set(false, duration: Self.flyoutTime * Self.closeFactor) { [weak self] on in
                    self?.outerSurface.revealed = on
                } done: { [weak self] shown in
                    guard let self, !shown, outer == nil else { return }
                    outerSurface.isHidden = true
                }
                startLink()
            } else {
                outerSurface.isHidden = true
                outerReveal.set(false, duration: 0) { [weak self] on in self?.outerSurface.revealed = on }
            }
            outerRest = nil
        }
        updateAccessibilityOrder()
    }

    private func buildFlyout(_ o: Outer) -> Flyout {
        let f = Flyout(kind: o)
        f.frame = bounds
        f.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        f.accessibilityIdentifier = "squeeze.flyout.\(o.rawValue)"
        @discardableResult
        func add(_ id: String, _ label: String, image: UIImage?, kind: Kind = .plain, selected: Bool = false,
                 enabled: Bool = true, action: @escaping () -> String) -> UIButton {
            let b = slotButton(id: id, label: label, kind: kind, in: f, action: action)
            b.configuration?.image = image
            b.isSelected = selected
            b.isEnabled = enabled
            b.accessibilityValue = selected ? "1" : "0"
            f.buttons.append(b)
            return b
        }
        switch o {
        case .quick:
            // Tap only: `hover(at:)` opens flyouts but never fires an item, so a resting Pencil cannot clear a page.
            // A destructive one (Clear Page) also needs a second tap while it is armed.
            for s in shortcuts {
                // The tool row's own icon (the laser) as the tool row draws it, or an SF Symbol as before.
                let image = s.toolRowIcon
                    ? ChromeButton.icon(s.symbol, pointSize: Self.glyphSize * s.scale, canvas: true)
                    : NibIcon.native(s.symbol, configuration: .init(pointSize: (Self.glyphSize - 0.5) * s.scale, weight: .regular))
                weak var button: UIButton?
                button = add("squeeze.\(s.id)", s.label, image: image, kind: s.destructive ? .destructive : .plain,
                             selected: s.on, enabled: s.enabled) { [weak self] in
                    guard let self, let b = button else { return "-" }
                    if s.destructive && !b.isSelected { arm(b, label: s.label); return "arm" }
                    disarmTimer?.invalidate()
                    s.action()
                    close(reason: "shortcut")
                    return "act"
                }
                if s.destructive { button?.accessibilityHint = "Tap twice to \(s.label.lowercased())" }
            }
        case .sizes:
            // As the options capsule shows them: lines as thick as the preset (eraser: discs as big as it).
            let eraser = state.tool == .eraser
            let marks: [CGFloat] = eraser ? Self.eraserMarks : Self.widthMarks
            for i in 0..<ToolState.widthSlotCount {
                add("squeeze.width.\(i)", "Thickness picker \(i + 1)",
                    image: eraser ? Self.widthDot(marks[i]) : Self.widthLine(marks[i]),
                    kind: .tool, selected: i == selectedWidth) { [weak self] in
                    self?.closeOuter { $0.selectWidth(i) }
                    return "width"
                }
            }
        case .styles:
            addStyleItems { id, label, image, selected, enabled, action in
                add(id, label, image: image, selected: selected, enabled: enabled, action: action)
            }
        case .colors:
            if let preset = state.activePreset {
                for i in preset.colors.indices {
                    add("squeeze.color.\(i)", ColorPalette.spoken(preset.colors[i]),
                        image: Self.swatch(preset.colors[i].uiColor, diameter: 21 * Self.scale, selected: i == preset.colorIndex,
                                           square: state.tool == .tape, traits: traitCollection),
                        kind: .swatch, selected: i == preset.colorIndex) { [weak self] in
                        self?.closeOuter { $0.selectColor(i) }
                        return "color"
                    }
                }
            }
        }
        return f
    }

    /// The band item a flyout hangs from.
    private func opener(_ o: Outer) -> UIButton {
        switch o {
        case .quick: quickButton
        case .sizes: sizesButton
        case .colors: colorButton
        case .styles: stylesButton
        }
    }

    /// The saved styles flyout: one item per saved style (its picture), then Save Current
    /// Style. A style applies (the pen, from any tool) and closes the palette; Save keeps the flyout open on the new
    /// item. Save is off off the pen, for a pen already saved, and at `ToolState.maxSavedPenStyles`.
    private func addStyleItems(_ add: (String, String, UIImage?, Bool, Bool, @escaping () -> String) -> Void) {
        let selected = state.selectedPenStyleID
        for (i, style) in state.savedPenStyles.enumerated() {
            let image = SavedStylePreview.cardImage(style, in: state, size: CGSize(width: 30 * Self.scale, height: 20 * Self.scale))
            add("squeeze.style.\(i)", SavedStylePreview.label(style, in: state), image, style.id == selected, true) { [weak self] in
                guard let self else { return "-" }
                change { $0 = $0.applying(style) }
                close(reason: "style")
                return "style"
            }
        }
        let canSave = state.tool == .pen && state.savePenStyleBlock == nil
        add("squeeze.style.save", "Save Current Style", Self.native("plus"), false, canSave) { [weak self] in
            guard let self, let saved = state.savingCurrentPenStyle() else { return "-" }
            onChange?(saved)
            return "style.save"
        }
    }

    /// The first tap on a destructive shortcut: a red disc and "Tap again" for `armTime`, then it disarms.
    private func arm(_ b: UIButton, label: String) {
        b.isSelected = true
        b.accessibilityValue = "armed"
        b.accessibilityLabel = "Tap again to \(label.lowercased())"
        b.setNeedsUpdateConfiguration()
        disarmTimer?.invalidate()
        disarmTimer = .scheduledTimer(withTimeInterval: Self.armTime, repeats: false) { [weak b] _ in
            MainActor.assumeIsolated {
                guard let b else { return }
                b.isSelected = false
                b.accessibilityValue = "0"
                b.accessibilityLabel = label
                b.setNeedsUpdateConfiguration()
            }
        }
    }

    private func closeOuter(_ edit: (inout ToolState) -> Void) {
        setOuter(nil, animated: true)
        change(edit)
        setNeedsLayout()
    }

    /// Line thickness of the three width presets as drawn (the band's width item shows the current one).
    static let widthMarks: [CGFloat] = [1.5, 3, 5].map { $0 * scale }
    /// Disc sizes of the three eraser sizes as drawn.
    static let eraserMarks: [CGFloat] = [6, 10, 14].map { $0 * scale }

    /// A width preset: a short rounded line that thick, in the icon colour.
    private static func widthLine(_ t: CGFloat) -> UIImage {
        let size = CGSize(width: 20 * scale, height: 20 * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.black.setFill()
            UIBezierPath(roundedRect: CGRect(x: 1.5, y: (size.height - t) / 2, width: size.width - 3, height: t),
                         cornerRadius: t / 2).fill()
        }.withRenderingMode(.alwaysTemplate)
    }

    /// An eraser size: a disc that big, in the icon colour.
    private static func widthDot(_ d: CGFloat) -> UIImage {
        let side: CGFloat = 20 * scale
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            UIColor.black.setFill()
            UIBezierPath(ovalIn: CGRect(x: (side - d) / 2, y: (side - d) / 2, width: d, height: d)).fill()
        }.withRenderingMode(.alwaysTemplate)
    }

    /// A colour disc that shows on any bar: a ring in the icon colour (at 70 %) round it, so black on the dark
    /// bar, white on the light one and colours close to either keep an edge (70 %, 1.5 pt). Selected: a violet ring 2 pt
    /// outside it and a tick in black or white, whichever reads on the colour. nil: an empty ring (no colour).
    static func swatch(_ color: UIColor?, diameter d: CGFloat, selected: Bool, square: Bool,
                       traits: UITraitCollection) -> UIImage {
        let side = d + 10
        let icon = Self.icon.resolvedColor(with: traits)
        let bar = Self.solid.resolvedColor(with: traits)
        func shape(_ r: CGRect) -> UIBezierPath {
            square ? UIBezierPath(roundedRect: r, cornerRadius: r.width * 0.24) : UIBezierPath(ovalIn: r)
        }
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let r = CGRect(x: 5, y: 5, width: d, height: d)
            guard let color else {
                // No colour for this tool: a struck-through ring, never mistaken for black ink.
                icon.withAlphaComponent(0.35).setStroke()
                let p = shape(r.insetBy(dx: 1, dy: 1))
                p.lineWidth = 1.5
                p.stroke()
                let slash = UIBezierPath()
                slash.move(to: CGPoint(x: r.minX + 3, y: r.maxY - 3))
                slash.addLine(to: CGPoint(x: r.maxX - 3, y: r.minY + 3))
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                slash.stroke()
                return
            }
            if selected {
                NibPalette.accent.setStroke()
                let ring = shape(r.insetBy(dx: -3, dy: -3))
                ring.lineWidth = 2
                ring.stroke()
            }
            color.setFill()
            shape(r).fill()
            icon.withAlphaComponent(0.7).setStroke()
            let edge = shape(r.insetBy(dx: 0.75, dy: 0.75))
            edge.lineWidth = 1.5
            edge.stroke()
            if selected {
                let tick: UIColor = color.over(bar).isLight ? .black : .white
                let config = UIImage.SymbolConfiguration(pointSize: d * 0.42, weight: .bold)
                if let mark = UIImage(systemName: "checkmark", withConfiguration: config)?
                    .withTintColor(tick, renderingMode: .alwaysOriginal) {
                    mark.draw(at: CGPoint(x: (side - mark.size.width) / 2, y: (side - mark.size.height) / 2))
                }
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    // MARK: Geometry

    /// The screen angle of slot `s` (0 is Redo, 1 Undo, 8 the colour; fractions between).
    func angle(_ s: CGFloat) -> CGFloat {
        facing + sign * (s - CGFloat(Self.slotCount - 1) / 2) * Self.step
    }

    private func point(_ a: CGFloat, radius r: CGFloat) -> CGPoint {
        CGPoint(x: centre.x + cos(a) * r, y: centre.y + sin(a) * r)
    }

    private static var outerRadius: CGFloat { radius + band / 2 + outerGap + outerBand / 2 }

    /// The slot a flyout opens beside.
    private func outerSlot(_ o: Outer) -> CGFloat {
        switch o {
        case .quick: Self.quickSlot
        case .sizes: Self.sizesSlot
        case .colors: Self.colorSlot
        case .styles: Self.stylesSlot
        }
    }

    /// Opens around the Pencil tip `point` (this view's coordinates; the ring's centre), the arc facing
    /// away from the Pencil's barrel (`azimuth`, radians in this view) or, without one, away from the
    /// middle of `room` (the editor under its tool rows); moved in so the band and a flyout's ring fit.
    func place(at point: CGPoint, room: CGRect? = nil, azimuth: CGFloat? = nil) {
        let r = (room ?? bounds).intersection(bounds.inset(by: safeAreaInsets)).insetBy(dx: 8, dy: 8)
        self.room = r
        tip = point
        let mid = CGPoint(x: r.midX, y: r.midY)
        let d = CGVector(dx: point.x - mid.x, dy: point.y - mid.y)
        let preferred: CGFloat
        if let azimuth {
            preferred = azimuth + .pi
        } else {
            // Near the middle: up and to the left.
            preferred = hypot(d.dx, d.dy) < 40 ? -.pi * 3 / 4 : atan2(d.dy, d.dx)
        }
        // Near an edge or the tool bars the arc first turns away from it (10 degree steps, up to 90 either way),
        // so its ring stays centred on the tip; only when no turn fits does it move off the tip, by the least
        // amount (an earlier version moved it for the whole flyout ring at once, up to about 200 pt off the tip).
        centre = point
        var best = (facing: preferred, out: CGFloat.infinity)
        for k in 0...18 {
            let off = CGFloat((k + 1) / 2) * (k % 2 == 1 ? 1 : -1) * .pi / 18
            setFacing(preferred + off)
            let o = overflow(of: footprint(), in: r)
            if o < best.out - 0.5 { best = (preferred + off, o) }
            if o == 0 { break }
        }
        setFacing(best.facing)
        let box = footprint()
        var dx: CGFloat = 0, dy: CGFloat = 0
        if box.width <= r.width {
            if box.minX < r.minX { dx = r.minX - box.minX } else if box.maxX > r.maxX { dx = r.maxX - box.maxX }
        }
        if box.height <= r.height {
            if box.minY < r.minY { dy = r.minY - box.minY } else if box.maxY > r.maxY { dy = r.maxY - box.maxY }
        }
        centre.x += dx
        centre.y += dy
        let u = self.point(angle(Self.undoSlot), radius: Self.radius), c = self.point(angle(Self.colorSlot), radius: Self.radius)
        let rd = self.point(angle(Self.redoSlot), radius: Self.radius)
        accessibilityValue = String(format: "facing=%.0f;sign=%.0f;undo=%.0f,%.0f;redo=%.0f,%.0f;color=%.0f,%.0f;shift=%.0f;turn=%.0f;tip=%.1f,%.1f",
                                    facing * 180 / .pi, sign, u.x, u.y, rd.x, rd.y, c.x, c.y, hypot(dx, dy),
                                    (best.facing - preferred) * 180 / .pi, point.x, point.y)
        setNeedsLayout()
    }

    /// Faces `f`; slot 0 (Redo, with Undo just above it) at the lower end (the left one when both ends are level).
    private func setFacing(_ f: CGFloat) {
        facing = f
        let half = CGFloat(Self.slotCount - 1) / 2 * Self.step
        let a = f - half, b = f + half
        if abs(sin(a) - sin(b)) < 0.05 { sign = cos(a) <= cos(b) ? 1 : -1 } else { sign = sin(a) > sin(b) ? 1 : -1 }
    }

    /// The band and the flyout ring over it, around `centre` at the current facing.
    private func footprint() -> CGRect {
        var box = CGRect.null
        let outerEdge = Self.outerRadius + Self.outerBand / 2
        for i in 0...32 {
            let t = angle(-Self.endRun + CGFloat(i) / 32 * (CGFloat(Self.slotCount - 1) + 2 * Self.endRun))
            for rad in [Self.radius - Self.band / 2, outerEdge] {
                box = box.union(CGRect(origin: self.point(t, radius: rad), size: .zero))
            }
        }
        return box
    }

    private func overflow(of box: CGRect, in r: CGRect) -> CGFloat {
        max(0, r.minX - box.minX) + max(0, box.maxX - r.maxX) + max(0, r.minY - box.minY) + max(0, box.maxY - r.maxY)
    }

    /// An annular sector from slot `s0` to `s1` (radii `r` plus or minus `w` / 2) with round corners `c`.
    private func sector(_ s0: CGFloat, _ s1: CGFloat, radius r: CGFloat, width w: CGFloat, corner c: CGFloat) -> CGPath {
        let lo = min(angle(s0), angle(s1)), hi = max(angle(s0), angle(s1))
        var a0 = lo + c / r, a1 = hi - c / r
        // Shorter than its round ends (a flyout surface starting out of its item): a pill, not an arc that wraps
        // the whole way round (the grey ring flash of the first frame captures).
        if a1 < a0 { a0 = (lo + hi) / 2; a1 = a0 }
        let inner = r - w / 2 + c, outer = r + w / 2 - c
        let p = CGMutablePath()
        p.addArc(center: centre, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: centre, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        // The inset sector grown by `c` with round joins: the rounded outline.
        return p.union(p.copy(strokingWithWidth: c * 2, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }

    private var bandPath: CGPath?
    /// The open flyout's outline at rest.
    private var outerRestPath: CGPath?

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        separators.frame = bounds
        let path = sector(-Self.endRun, CGFloat(Self.slotCount - 1) + Self.endRun, radius: Self.radius,
                          width: Self.band, corner: Self.corner)
        bandPath = path
        bandSurface.outline = path
        let seps = CGMutablePath()
        for s in [max(Self.undoSlot, Self.redoSlot) + 0.5, Self.quickSlot + 0.5, Self.sizesSlot - 0.5] {
            let a = angle(s)
            seps.move(to: point(a, radius: Self.radius - Self.band / 2 + 9 * Self.scale))
            seps.addLine(to: point(a, radius: Self.radius + Self.band / 2 - 9 * Self.scale))
        }
        separators.path = seps
        CATransaction.commit()
        undoButton.center = point(angle(Self.undoSlot), radius: Self.radius)
        redoButton.center = point(angle(Self.redoSlot), radius: Self.radius)
        quickButton.center = point(angle(Self.quickSlot), radius: Self.radius)
        sizesButton.center = point(angle(Self.sizesSlot), radius: Self.radius)
        colorButton.center = point(angle(Self.colorSlot), radius: Self.radius)
        stylesButton.center = point(angle(Self.stylesSlot), radius: Self.radius)
        layoutTools()
        layoutFlyout()
        updateAccessibilityOrder()
    }

    /// The open flyout beside its item, slid along its ring (never the band) when its end would leave the room.
    /// Sets where the flyout surface comes to rest; it goes there at once unless it is moving (`animating`, or
    /// its springs still run).
    private func layoutFlyout(animating: Bool = false) {
        guard let f = flyout, let o = outer, !f.buttons.isEmpty else { return }
        let n = CGFloat(f.buttons.count)
        let stepOut = Self.outerPitch / Self.outerRadius / Self.step // in slot units
        let half = ((n - 1) / 2 + Self.endRun) * stepOut
        let s0 = outerSlot(o)
        /// How far (pt, summed over sample points) the flyout centred at slot `c` runs outside the room.
        func overflow(_ c: CGFloat) -> CGFloat {
            guard !room.isEmpty else { return 0 }
            var out: CGFloat = 0
            for i in 0...12 {
                let s = c - half + CGFloat(i) / 12 * half * 2
                for rad in [Self.outerRadius - Self.outerBand / 2, Self.outerRadius + Self.outerBand / 2] {
                    let p = point(angle(s), radius: rad)
                    out += max(0, room.minX - p.x) + max(0, p.x - room.maxX) + max(0, room.minY - p.y) + max(0, p.y - room.maxY)
                }
            }
            return out
        }
        // Centred on its item; else the nearest position along its ring (quarter slots) that stays in the room;
        // else the one that leaves it least.
        var c = s0, best = overflow(s0)
        if best > 0 {
            for k in 1...24 {
                for cand in [s0 - CGFloat(k) / 4, s0 + CGFloat(k) / 4] {
                    let o = overflow(cand)
                    if o < best { best = o; c = cand }
                }
                if best == 0 { break }
            }
        }
        outerRest = (c - half, c + half)
        outerRestPath = sector(c - half, c + half, radius: Self.outerRadius, width: Self.outerBand, corner: Self.corner)
        outerLo.target = c - half
        outerHi.target = c + half
        if !animating && link == nil || UIAccessibility.isReduceMotionEnabled {
            outerLo = Spring(value: c - half)
            outerHi = Spring(value: c + half)
        }
        f.frame = bounds
        applyOuter()
        for (j, b) in f.buttons.enumerated() {
            let s = c + (CGFloat(j) - (n - 1) / 2) * stepOut
            b.center = point(angle(s), radius: Self.outerRadius)
        }
    }

    private func updateAccessibilityOrder() {
        // VoiceOver and UI tests: the band's controls in order, then the flyout.
        let tools = Self.tools.compactMap { t -> UIButton? in
            guard let b = toolButtons[t], b.alpha > 0.5 else { return nil }
            return b
        }
        accessibilityElements = [undoButton!, redoButton!, quickButton!] + tools + [sizesButton!, colorButton!]
            + (Self.showsSavedStyles ? [stylesButton!] : [])
            + (flyout?.buttons ?? [])
    }

    /// Tools in their window: slots 3 to 6, faded at both ends while they scroll, hidden past them.
    private func layoutTools() {
        let first = Self.firstToolSlot, last = first + CGFloat(Self.visibleTools - 1)
        for (k, tool) in Self.tools.enumerated() {
            guard let b = toolButtons[tool] else { continue }
            let slot = first + CGFloat(k) - toolOffset
            let outside = max(0, first - slot, slot - last)
            let alpha = max(0, 1 - outside * 2.2)
            b.alpha = alpha
            b.isHidden = alpha < 0.02
            b.isUserInteractionEnabled = alpha > 0.5
            b.center = point(angle(slot), radius: Self.radius)
        }
    }

    // MARK: Scrolling the tools along the arc

    /// Scrolling the tools inside the palette sometimes failed, for two causes:
    /// - The start was judged where the pan recognised, about 10 pt (a third of a slot) after the touch went down,
    ///   so a drag that began on the outer half of the first or last tool and ran outward had already left the
    ///   tool window and was refused (with 34 pt items that is a third of every end tool). Now the touch-down point
    ///   decides, and the row follows from it.
    /// - The palette's hover recogniser had no delegate, so while a Pencil hovered over the palette (the
    ///   Pencil in the hand while a finger scrolls, or the tip coming down to drag) it held the scroll off, as
    ///   UIKit lets one recogniser at a time recognise unless a delegate allows both. Hover now runs alongside.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === scrollPan else { return super.gestureRecognizerShouldBegin(g) }
        let p = scrollDown?.point ?? g.location(in: self)
        let dr = hypot(p.x - centre.x, p.y - centre.y) - Self.radius
        let s = slot(at: p)
        let ok = abs(dr) < Self.band / 2 + 6 && s > Self.firstToolSlot - 0.5 && s < Self.sizesSlot - 0.5
        if !ok {
            logTouch("squeezeScroll", ["phase": "refused", "slot": Double(s), "dr": Double(dr), "type": scrollDown?.type ?? "-"])
        }
        return ok
    }

    /// Every touch on the palette: where it went down (the scroll's start) and, for the field log, what is under it.
    /// A touch also ends a pending hover wait, so a tap is never undone by a flyout opening or closing under it.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === scrollPan else { return true }
        let p = touch.location(in: self)
        let type = touch.type == .pencil ? "pencil" : touch.type == .direct ? "finger" : "other"
        scrollDown = (p, type)
        // The item the Pencil hovered as it came down: hovering it still, or left a moment ago (the tip touching
        // ends hover just before the touch).
        hoverAtTouch = hovered ?? (CACurrentMediaTime() - lastHovered.left < 0.25 ? lastHovered.button : nil)
        cancelHoverWait()
        let b = control(at: p)
        logTouch("squeezeTouch", ["item": b?.accessibilityIdentifier ?? "-", "enabled": b.map { $0.isEnabled ? 1 : 0 } ?? -1,
                                  "type": type, "slot": Double(slot(at: p)),
                                  "dr": Double(hypot(p.x - centre.x, p.y - centre.y) - Self.radius),
                                  "flyout": outer?.rawValue ?? "-"])
        return true
    }

    /// Hover never holds another recogniser off (nor is held off), and the scroll runs alongside the editor's
    /// hover and the window's touch clock.
    /// The scroll also runs alongside any recogniser inside the palette's own items (a system button may track its
    /// touch with one, which would otherwise hold off a drag that starts on an icon); the tap it would end in is
    /// dropped (`scrollTapGuard`).
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer { return true }
        guard g === scrollPan, let v = other.view, v !== self else { return false }
        return v.isDescendant(of: self)
    }

    /// A tap that ends a scroll (or arrives just after one) is not an item tap. A touch that never travelled
    /// `scrollSlop` along the arc is a tap.
    private var scrollTapGuard: Bool { scrollEngaged || CACurrentMediaTime() - scrollEndedAt < 0.2 }
    private var scrollEndedAt: CFTimeInterval = 0

    private func slot(at p: CGPoint) -> CGFloat {
        var a = atan2(p.y - centre.y, p.x - centre.x) - facing
        while a > .pi { a -= 2 * .pi }
        while a < -.pi { a += 2 * .pi }
        return a / (sign * Self.step) + CGFloat(Self.slotCount - 1) / 2
    }

    /// The row past its ends: it follows the touch less and less, up to `overscroll` slots (a rubber band).
    private static let overscroll: CGFloat = 0.4
    private static func rubber(_ raw: CGFloat) -> CGFloat {
        let hi = CGFloat(tools.count - visibleTools)
        func band(_ x: CGFloat) -> CGFloat { overscroll * (1 - 1 / (1 + x / overscroll)) }
        if raw < 0 { return -band(-raw) }
        if raw > hi { return hi + band(raw - hi) }
        return raw
    }

    /// Field log: the row only scrolls once the touch has travelled `scrollSlop` along the arc; until
    /// then the item under it keeps the touch, and a lift is a tap on it. The row follows the touch from where it
    /// was (a settle still running stops where it is), and on the lift settles on the slot its speed carries it
    /// to, on a spring that starts with that speed (it used to snap to the nearest slot in a fixed 140 ms ease).
    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        let s = slot(at: g.location(in: self))
        switch g.state {
        case .began, .changed:
            if g.state == .began {
                scrollEngaged = false
                scrollStart = (scrollDown.map { slot(at: $0.point) } ?? s, toolOffset)
                scrollSamples = []
            }
            guard let start = scrollStart else { return }
            if !scrollEngaged {
                guard abs(s - start.angle) * Self.pitch >= Self.scrollSlop else { return }
                scrollEngaged = true
                // The item the touch went down on stops tracking it (no pressed disc, no tap at the end).
                if let p = scrollDown?.point, let b = control(at: p) { b.cancelTracking(with: nil); b.isHighlighted = false }
                if let t = toolSpring {
                    toolOffset = t.value
                    toolSpring = nil
                }
                // From here, less the slop (no jump at the hand-over, and no travel lost when touch events are
                // sparse and the first one past the slop is far past it).
                let slop = Self.scrollSlop / Self.pitch
                scrollStart = (start.angle + (s > start.angle ? slop : -slop), toolOffset)
                logTouch("squeezeScroll", ["phase": "began", "offset": Double(toolOffset), "type": scrollDown?.type ?? "-",
                                           "flyout": outer?.rawValue ?? "-"])
                return
            }
            guard let start = scrollStart else { return }
            let raw = start.offset - (s - start.angle)
            toolOffset = Self.rubber(raw)
            let now = CACurrentMediaTime()
            scrollSamples.append((now, raw))
            scrollSamples.removeAll { now - $0.t > 0.08 }
            layoutTools()
        default:
            let engaged = scrollEngaged
            scrollStart = nil
            scrollEngaged = false
            guard engaged else {
                // Under the slop: the item's own tap (or nothing) ran; the row stays where it is.
                logTouch("squeezeScroll", ["phase": "tap", "offset": Double(toolOffset)])
                return
            }
            scrollEndedAt = CACurrentMediaTime()
            // Speed in slots per second over the last 80 ms, then where it would coast to (a short glide).
            var speed: CGFloat = 0
            if let a = scrollSamples.first, let b = scrollSamples.last, b.t - a.t > 0.008 {
                speed = (b.offset - a.offset) / CGFloat(b.t - a.t)
            }
            scrollSamples = []
            if g.state != .ended { speed = 0 }
            speed = min(max(speed, -40), 40)
            let target = Self.clampOffset((toolOffset + speed * 0.1).rounded())
            logTouch("squeezeScroll", ["phase": g.state == .ended ? "ended" : "cancelled", "offset": Double(target),
                                       "first": Self.tools[Int(target)].rawValue, "speed": Double(speed)])
            // Past an end the row has no speed of its own toward the slot (it springs back from the rubber band).
            let outside = toolOffset < 0 || toolOffset > CGFloat(Self.tools.count - Self.visibleTools)
            // No overshoot past the slot (or past an end): at most the speed that still comes to rest on it.
            var v = outside ? 0 : speed
            if (target - toolOffset) * v > 0 { v = v > 0 ? min(v, Self.toolStiffness * (target - toolOffset))
                                                         : max(v, Self.toolStiffness * (target - toolOffset)) }
            if UIAccessibility.isReduceMotionEnabled {
                toolOffset = target
                layoutTools()
                updateAccessibilityOrder()
                return
            }
            toolSpring = Spring(value: toolOffset, velocity: v, target: target)
            debugCapture()
            startLink()
        }
    }

    // MARK: Pencil hover

    /// The control under `p`: a flyout item first (it lies outside the band), then a band item.
    private func control(at p: CGPoint) -> UIButton? {
        if let f = flyout, f.isUserInteractionEnabled,
           let b = f.buttons.first(where: { hypot($0.center.x - p.x, $0.center.y - p.y) <= Self.pitch / 2 }) { return b }
        guard abs(hypot(p.x - centre.x, p.y - centre.y) - Self.radius) <= Self.band / 2 else { return nil }
        let s = slot(at: p).rounded()
        switch s {
        case Self.undoSlot: return undoButton
        case Self.redoSlot: return redoButton
        case Self.quickSlot: return quickButton
        case Self.sizesSlot: return sizesButton
        case Self.colorSlot: return colorButton
        case Self.stylesSlot: return Self.showsSavedStyles ? stylesButton : nil
        default:
            return toolButtons.values.first { !$0.isHidden && $0.alpha > 0.5 && hypot($0.center.x - p.x, $0.center.y - p.y) <= Self.pitch / 2 }
        }
    }

    @objc private func hovering(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: hover(at: g.location(in: self), source: "palette")
        default: hover(at: nil, source: "palette")
        }
    }

    /// Hover sources reporting the Pencil now: the palette's own recogniser and the editor's (`SqueezeAnchor`).
    private var hoverSources: Set<String> = []

    /// Field log (always on in field builds): hover began, the item under it, a flyout opened by hover, ended.
    private func logHover(_ phase: String, _ b: UIButton?, _ source: String) {
        #if NIB_INK
        InkFieldRecorder.event("squeezeHover", ["phase": phase, "item": b?.accessibilityIdentifier ?? "-", "src": source])
        #endif
    }

    /// The Pencil hovers at `p` (nil: it rose or left). Over width, colour or shortcuts their flyout opens
    /// after `hoverDwell`; over another band item an open flyout closes after `hoverLeave`. Over the flyout,
    /// or off the palette, nothing changes, so the Pencil can travel from an item to its flyout.
    ///
    /// Hover once opened nothing (a tap did): every hover event restarted the dwell timer,
    /// and a real Pencil reports hover many times a second even when held still, so the timer never fired (the
    /// debug hook sent one event and fired the timer itself). Now only a change of item restarts it.
    func hover(at p: CGPoint?, source: String = "test") {
        if p != nil, !hoverSources.contains(source) {
            hoverSources.insert(source)
            logHover("began", nil, source)
        } else if p == nil, hoverSources.contains(source) {
            hoverSources.remove(source)
            logHover("ended", nil, source)
        }
        var b = p.flatMap { control(at: $0) }
        // The hovered item keeps the hover until the Pencil is `hoverSlack` past its edge, so a
        // Pencil resting on the line between two items does not flick between them.
        if let p, let h = hovered, b !== h, h.isEnabled, !h.isHidden, h.alpha > 0.5, h.window != nil,
           hypot(h.center.x - p.x, h.center.y - p.y) <= Self.pitch / 2 + Self.hoverSlack {
            b = h
        }
        guard b !== hovered else { return }
        let old = hovered
        if let old, b == nil { lastHovered = (old, CACurrentMediaTime()) }
        hovered = b
        // The hover disc fades (it switched in one frame): the buttons apply their new state in the layout pass
        // inside the animation.
        let changed = [old, b].compactMap { $0 }
        for x in changed { x.setNeedsUpdateConfiguration() }
        UIView.animate(withDuration: NibMotion.control * Self.debugTime, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            for x in changed { x.layoutIfNeeded() }
        }
        if b != nil { logHover("item", b, source) }
        if let b, b !== tapped { tapped = nil }
        hoverTimer?.invalidate()
        hoverTimer = nil
        guard let b, b.isEnabled, b.superview === items, b !== tapped else { return }
        let want: Outer? = [Outer.quick, .sizes, .colors, .styles].first { opener($0) === b }
        if let want {
            guard want != outer else { return }
            // With another flyout open, a neighbour crossed on the way out to it must not take over at once.
            let wait = outer == nil ? dwell : max(dwell, leave == Self.hoverLeave ? Self.hoverSwitch : leave)
            hoverTimer = .scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.setOuter(want, animated: true)
                    self.openedByHover = true
                    self.logHover("open." + want.rawValue, b, source)
                }
            }
        } else if outer != nil {
            hoverTimer = .scheduledTimer(withTimeInterval: leave, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setOuter(nil, animated: true)
                    self?.logHover("close", b, source)
                }
            }
        }
    }

    /// A pending hover open or close stops (a touch landed, or a tap was handled).
    private func cancelHoverWait() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    /// Field log (always on in field builds): `squeezeTouch` (every touch down on the palette, the item under it),
    /// `squeezeTap` (an item's action ran, and what it did), `squeezeScroll` (the tool row: began, ended, or a drag
    /// refused with where it started).
    private func logTouch(_ name: String, _ fields: [String: Any]) {
        #if NIB_INK
        InkFieldRecorder.event(name, fields)
        #endif
        #if DEBUG
        // UI tests read the last few lines from the palette's label (the simulator has no field log reader).
        let line = name.dropFirst(7) + ":" + fields.keys.sorted().map { "\($0)=\(fields[$0]!)" }.joined(separator: ",")
        debugNotes = Array((debugNotes + [String(line)]).suffix(4))
        accessibilityLabel = debugNotes.joined(separator: " | ")
        #endif
    }
    #if DEBUG
    private var debugNotes: [String] = []
    #endif

    #if DEBUG
    private var debugStream: Timer?
    private weak var debugStreamTarget: UIButton?
    private var debugStreamCount = 0

    private func debugStreamTick() {
        debugStreamCount += 1
        guard let b = debugStreamTarget, debugStreamCount <= 156 else {
            debugStream?.invalidate()
            debugStream = nil
            return
        }
        let j = CGFloat(debugStreamCount % 5) - 2
        hover(at: CGPoint(x: b.center.x + j, y: b.center.y - j), source: "test")
    }

    /// Test hooks that work with no palette open: `slowmo:<x>` (palettes run their motion x times slower) and
    /// `frames:<tag>` (the next motion is captured, `SqueezeFrameProbe`).
    static func debugStatic(_ id: String) -> Bool {
        if id.hasPrefix("frames:") {
            SqueezeFrameProbe.arm(String(id.dropFirst(7)))
            return true
        }
        guard id.hasPrefix("slowmo:") else { return false }
        debugSpeed = 1 / max(Float(id.dropFirst(7)) ?? 1, 0.01)
        return true
    }

    /// `seq:<ms>:<id>,<id>`: hovers the first item, then the second after `ms` (a change of mind mid-motion).
    func debugSequence(_ id: String) -> Bool {
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "seq", let ms = Double(parts[1]) else { return false }
        let ids = parts[2].split(separator: ",").map(String.init)
        guard ids.count == 2 else { return false }
        debugHover(ids[0])
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { [weak self] in self?.debugHover(ids[1]) }
        return true
    }

    /// Test hook (`squeezehover:<id>`, the simulator has no Pencil hover): the Pencil hovers over the item with
    /// accessibility id `id`, at once (no dwell); `none` lifts it.
    func debugHover(_ id: String) {
        let all = [undoButton!, redoButton!, quickButton!, sizesButton!, colorButton!, stylesButton!] + Array(toolButtons.values)
            + (flyout?.buttons ?? [])
        // `stream:<id>`: as a real Pencil does, hover events every 16 ms for 2.5 s with a little jitter, and no
        // forced timer (an earlier dwell restarted on every event and never opened anything on the iPad).
        // `slowtimers`: 3 s hover waits, so a test's tap lands while one is pending. `pending:<id>`: hover over the
        // item and leave its wait running.
        if id == "slowtimers" { dwell = 3; leave = 3; return }
        if Self.debugStatic(id) || debugSequence(id) { return }
        if id.hasPrefix("pending:") {
            guard let b = all.first(where: { $0.accessibilityIdentifier == String(id.dropFirst(8)) }) else { return }
            return hover(at: b.center)
        }
        if id.hasPrefix("stream:") {
            debugStreamTarget = all.first { $0.accessibilityIdentifier == String(id.dropFirst(7)) }
            debugStreamCount = 0
            debugStream?.invalidate()
            debugStream = .scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.debugStreamTick() }
            }
            return
        }
        guard let b = all.first(where: { $0.accessibilityIdentifier == id }) else { return hover(at: nil) }
        hover(at: b.center)
        hoverTimer?.fire()
    }
    #endif

    // MARK: Showing and closing

    /// A touch on the palette stays on it; any other touch closes it and goes on to the page (so the
    /// next stroke draws). Hover and other events pass without closing it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        // Inside the flyout's outline its items come first: a band item's square box reaches past the band's
        // outer edge at a slant and would otherwise take a tap meant for the flyout item drawn there.
        if event?.type != .hover, let f = flyout, f.isUserInteractionEnabled, let fp = outerRestPath, fp.contains(point),
           let v = f.hitTest(convert(point, to: f), with: event) { return v }
        if let v = super.hitTest(point, with: event), v !== self, !v.isDescendant(of: bandSurface) { return v }
        if isOnPalette(point) { return self }
        if event?.type == .hover { return nil }
        #if DEBUG
        // The test hooks (their squeeze button stands for the Pencil's squeeze) are not a touch off it.
        if let sv = superview, sv.subviews.contains(where: {
            ($0.accessibilityIdentifier ?? "").hasPrefix("debug.") && $0.frame.contains(convert(point, to: sv))
        }) { return nil }
        #endif
        if event?.type == .touches {
            logTouch("squeezeTouch", ["item": "off", "x": Double(point.x), "y": Double(point.y), "flyout": outer?.rawValue ?? "-"])
            close(reason: "off")
        }
        return nil
    }

    /// The hover recogniser sees the Pencil anywhere over the palette's view (the whole editor), so it can
    /// tell when it leaves an item; hover events pass through to the page.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if event?.type == .hover { return isOnPalette(point) }
        return super.point(inside: point, with: event)
    }

    private func isOnPalette(_ p: CGPoint) -> Bool {
        if let b = bandPath, b.contains(p) { return true }
        if flyout != nil, let f = outerRestPath, f.contains(p) { return true }
        return false
    }

    // Motion. Local values, so the palette can move to NibMotion's spring token when it lands.
    /// The open: NibMotion's floating-UI spring (critically damped, no bounce, as popovers open), about settled in
    /// 0.15 s (half way at about 30 ms, 90 % at about 65 ms).
    static let openTime: TimeInterval = NibMotion.float.duration
    /// The close, and an open turned round: the same spring this much quicker.
    static let closeFactor: Double = 0.7
    /// The palette grows from this size at the Pencil tip.
    static let openScale: CGFloat = 0.55
    /// The flyout surface's material, and its items fading in (after `itemsDelay`) or out.
    static let flyoutTime: TimeInterval = 0.16
    static let itemsFade: TimeInterval = 0.09
    static let itemsDelay: TimeInterval = 0.03
    /// Springs driven frame by frame (rad/s, critically damped): the flyout surface's ends and the tool row's
    /// settle (about 99 % in 0.2 s and 0.25 s).
    static let outerStiffness: CGFloat = 34
    static let toolStiffness: CGFloat = 26

    #if DEBUG
    /// Test hook `squeezehover:slowmo:<x>`: the palettes opened after it run their motion x times slower.
    static var debugSpeed: Float = 1
    static var debugTime: Double { 1 / Double(debugSpeed) }
    #else
    static var debugTime: Double { 1 }
    #endif

    private func debugCapture() {
        #if DEBUG
        if let w = window { SqueezeFrameProbe.start(in: w, around: convert(tip, to: w)) }
        #endif
    }

    /// The open or closed look (`open`), for the open and close animation.
    private func applyOpen(_ open: Bool) {
        let s = open || UIAccessibility.isReduceMotionEnabled ? 1 : Self.openScale
        // Scaled about the Pencil tip (the ring's centre, or the point it moved off from near an edge).
        let dx = tip.x - bounds.midX, dy = tip.y - bounds.midY
        transform = open ? .identity
            : CGAffineTransform(translationX: dx, y: dy).scaledBy(x: s, y: s).translatedBy(x: -dx, y: -dy)
        bandSurface.revealed = open
        if !outerSurface.isHidden { outerSurface.revealed = open && outer != nil }
        items.alpha = open ? 1 : 0
        flyout?.alpha = open ? 1 : 0
    }

    func show() {
        openedAt = CACurrentMediaTime()
        debugCapture()
        UIView.performWithoutAnimation { applyOpen(false) }
        reveal.set(true, duration: Self.openTime) { [weak self] on in self?.applyOpen(on) }
    }

    /// The palette closing, and why (field log `squeezeClose`: squeeze, off, shortcut, style).
    func close(reason: String = "other") {
        guard superview != nil, !isClosing else { return }
        hoverTimer?.invalidate()
        disarmTimer?.invalidate()
        isUserInteractionEnabled = false
        isClosing = true
        logClose(reason)
        debugCapture()
        reveal.set(false, duration: Self.openTime * Self.closeFactor) { [weak self] on in
            self?.applyOpen(on)
        } done: { [weak self] shown in
            guard let self, !shown, isClosing else { return }
            stopLink()
            removeFromSuperview()
        }
    }

    /// A squeeze while it closes (near where it opened): it turns round and opens again from where it is.
    func reopen() {
        guard isClosing, superview != nil else { return }
        isClosing = false
        openedAt = CACurrentMediaTime()
        // Fresh, as a new open would be: no flyout (an armed Clear Page or shortcut states from before the close
        // would otherwise come back).
        setOuter(nil, animated: false)
        debugCapture()
        #if NIB_INK
        InkFieldRecorder.event("squeezeOpen", ["src": "reopen", "radius": Double(Self.radius)])
        #endif
        // Touches wait for the end: until then the views hold the closed look the close set (scaled, items at
        // alpha 0), and a tap on a band item would land off the palette and close it.
        reveal.set(true, duration: Self.openTime) { [weak self] on in self?.applyOpen(on) } done: { [weak self] shown in
            guard let self, shown, !isClosing else { return }
            isUserInteractionEnabled = true
        }
    }

    private func logClose(_ reason: String) {
        #if NIB_INK
        InkFieldRecorder.event("squeezeClose", ["reason": reason, "openMs": Double((CACurrentMediaTime() - openedAt) * 1000),
                                                "opening": reveal.isRunning ? 1 : 0, "flyout": outer?.rawValue ?? "-"])
        #endif
    }

    // MARK: Frame-driven springs

    private func startLink() {
        guard link == nil, window != nil else { return applyOuter() }
        let l = EnergyRegistry.displayLink("squeeze", target: LinkTarget(self), selector: #selector(LinkTarget.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        lastTick = CACurrentMediaTime()
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    fileprivate func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 1.0 / 30) / Self.debugTime)
        lastTick = now
        var moving = false
        if !outerSurface.isHidden {
            outerLo.step(dt, stiffness: Self.outerStiffness)
            outerHi.step(dt, stiffness: Self.outerStiffness)
            applyOuter()
            moving = moving || !outerLo.isAtRest || !outerHi.isAtRest
        }
        if var t = toolSpring {
            t.step(dt, stiffness: Self.toolStiffness)
            toolOffset = t.value
            if t.isAtRest {
                toolOffset = t.target
                toolSpring = nil
            } else {
                toolSpring = t
                moving = true
            }
            layoutTools()
            if toolSpring == nil { updateAccessibilityOrder() }
        }
        if !moving { stopLink() }
    }

    /// The flyout surface between its ends now, and the open flyout's (and fading ones') items masked to it.
    private func applyOuter() {
        guard !outerSurface.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = sector(outerLo.value, outerHi.value, radius: Self.outerRadius, width: Self.outerBand, corner: Self.corner)
        outerSurface.outline = path
        for f in leaving + (flyout.map { [$0] } ?? []) {
            f.clip.frame = f.bounds
            f.clip.path = path
        }
        CATransaction.commit()
    }
}

#if DEBUG
/// DEBUG frame capture for the palette's motion (`squeezehover:frames:<tag>`): the next open, close or flyout
/// change renders a 560 pt square of the window around the Pencil tip every display frame for `seconds`
/// (times the slow-motion factor), as `<tag>-<frame>-<ms>.png` in the app's `NIB_SHOT_DIR`.
@MainActor enum SqueezeFrameProbe {
    private static var armed: String?
    private static var link: CADisplayLink?
    private static var target: Target?
    static let seconds: Double = 0.4

    static func arm(_ tag: String) { armed = tag }

    static func start(in window: UIWindow, around p: CGPoint) {
        guard let tag = armed, link == nil,
              let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] else { return }
        armed = nil
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let side: CGFloat = 560
        let rect = CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side)
        let t = Target(window: window, rect: rect, dir: dir, tag: tag, start: CACurrentMediaTime())
        target = t
        let l = CADisplayLink(target: t, selector: #selector(Target.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        t.tick(l)
    }

    fileprivate static func stop() {
        link?.invalidate()
        link = nil
        target = nil
    }

    final class Target: NSObject {
        weak var window: UIWindow?
        let rect: CGRect, dir: String, tag: String, start: CFTimeInterval
        var n = 0
        init(window: UIWindow, rect: CGRect, dir: String, tag: String, start: CFTimeInterval) {
            self.window = window; self.rect = rect; self.dir = dir; self.tag = tag; self.start = start
        }
        @objc func tick(_ l: CADisplayLink) {
            MainActor.assumeIsolated {
                let ms = (CACurrentMediaTime() - start) * 1000
                guard let window, ms < SqueezeFrameProbe.seconds * SqueezePalette.debugTime * 1000 else {
                    return SqueezeFrameProbe.stop()
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
                    window.drawHierarchy(in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: window.bounds.size),
                                         afterScreenUpdates: false)
                }
                let name = String(format: "%@-%03d-%04.0f.png", tag, n, ms)
                try? image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                n += 1
            }
        }
    }
}
#endif

/// The display link holds this, not the palette (a link retains its target).
private final class LinkTarget: NSObject {
    weak var palette: SqueezePalette?
    init(_ p: SqueezePalette) { palette = p }
    @objc func tick(_ l: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let palette else { return l.invalidate() }
            palette.tick(l)
        }
    }
}

/// A critically damped spring on one number (no overshoot), stepped exactly for any frame time, so it moves on
/// from wherever it is, with the speed it has, when its target changes.
struct Spring {
    var value: CGFloat = 0
    var velocity: CGFloat = 0
    var target: CGFloat = 0
    init(value: CGFloat = 0, velocity: CGFloat = 0, target: CGFloat? = nil) {
        self.value = value
        self.velocity = velocity
        self.target = target ?? value
    }
    var isAtRest: Bool { abs(value - target) < 0.002 && abs(velocity) < 0.02 }
    mutating func step(_ dt: CGFloat, stiffness w: CGFloat) {
        let x = value - target, v = velocity
        let e = exp(-w * dt)
        value = target + (x + (v + w * x) * dt) * e
        velocity = (v - w * (v + w * x) * dt) * e
    }
}

/// A view that takes no touches itself, only its subviews do.
class PassThroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        return v === self ? nil : v
    }
}

/// An open or close that can turn round: a second call the other way while it runs reverses the same animator
/// from where it is (a quicker way back), so nothing jumps. `apply(true)` sets the shown look, `apply(false)`
/// the hidden one; `done(shown)` runs when it comes to rest.
@MainActor final class Reveal {
    private var animator: UIViewPropertyAnimator?
    /// The animator's way at its start (it may run reversed since).
    private var forward = true
    private var done: ((Bool) -> Void)?
    private(set) var target = false
    var isRunning: Bool { animator?.state == .active }

    func set(_ show: Bool, duration: TimeInterval, apply: @escaping (Bool) -> Void, done: ((Bool) -> Void)? = nil) {
        if let done { self.done = done } else if show != target { self.done = nil }
        guard duration > 0 else {
            animator?.stopAnimation(true)
            animator = nil
            target = show
            UIView.performWithoutAnimation { apply(show) }
            self.done?(show)
            return
        }
        if let a = animator, a.state == .active {
            guard show != target else { return }
            target = show
            a.pauseAnimation()
            a.isReversed = show != forward
            // A fresh spring for the rest of the way: the same one run backwards would start slow (a spring ends
            // flat), a visible pause before a close that comes late in the open.
            a.continueAnimation(withTimingParameters: UISpringTimingParameters(dampingRatio: 1),
                                durationFactor: show ? 1 : CGFloat(SqueezePalette.closeFactor))
            return
        }
        target = show
        forward = show
        let a = UIViewPropertyAnimator(duration: duration * SqueezePalette.debugTime,
                                       timingParameters: UISpringTimingParameters(dampingRatio: 1))
        a.isInterruptible = true
        a.isUserInteractionEnabled = true
        a.addAnimations { apply(show) }
        a.addCompletion { [weak self, weak a] position in
            guard let self, let a, animator === a else { return }
            animator = nil
            let shown = (position == .end) == forward
            done?(shown)
        }
        animator = a
        a.startAnimation()
    }
}

/// The palette's frosted surface for one outline (the band or a flyout): a soft shadow outside the shape only,
/// the system thick material clipped to it under `SqueezePalette.tint`, and a hairline rim. With Reduce
/// Transparency or Increase Contrast (`ChromeBarBackground.usesOpaqueFallback`) the material gives way to the
/// opaque `SqueezePalette.solid`. Not interactive.
/// `revealed` fades it in or out inside an animation block: the blur through the effect view's `effect` (an alpha
/// on the effect view or any view above it stops the blur rendering until it is back at 1, a visible pop),
/// the tint, shadow and rim through their own views' alpha.
final class ArcSurface: UIView {
    private static let blur = UIBlurEffect(style: .systemThickMaterial)
    private let shadow = CALayer()
    private let shadowCut = CAShapeLayer()
    private let back = UIView()
    private let front = UIView()
    private let material = UIVisualEffectView(effect: ArcSurface.blur)
    private let materialMask = CAShapeLayer()
    /// A visual effect view is clipped through its `mask` view (a layer mask stops the blur rendering).
    private let clip = UIView()
    private let solidLayer = CAShapeLayer()
    private let rim = CAShapeLayer()

    var outline: CGPath? {
        didSet { applyPath() }
    }

    var revealed = true {
        didSet {
            material.effect = revealed ? Self.blur : nil
            material.contentView.alpha = revealed ? 1 : 0
            back.alpha = revealed ? 1 : 0
            front.alpha = revealed ? 1 : 0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        shadow.shadowColor = UIColor.black.cgColor
        shadow.shadowOpacity = 0.16
        shadow.shadowRadius = 10
        shadow.shadowOffset = CGSize(width: 0, height: 3)
        shadowCut.fillRule = .evenOdd
        shadow.mask = shadowCut
        for v in [back, front] { v.isUserInteractionEnabled = false }
        addSubview(back)
        back.layer.addSublayer(shadow)
        back.layer.addSublayer(solidLayer)
        material.contentView.backgroundColor = SqueezePalette.tint
        clip.layer.addSublayer(materialMask)
        material.mask = clip
        addSubview(material)
        rim.fillColor = nil
        rim.lineWidth = 1
        addSubview(front)
        front.layer.addSublayer(rim)
        for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                     UIAccessibility.darkerSystemColorsStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(applyLook), name: name, object: nil)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.applyLook() }
        applyLook()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func applyLook() {
        let opaque = ChromeBarBackground.usesOpaqueFallback
        material.isHidden = opaque
        solidLayer.isHidden = !opaque
        solidLayer.fillColor = SqueezePalette.solid.resolvedColor(with: traitCollection).cgColor
        rim.strokeColor = SqueezePalette.rim.resolvedColor(with: traitCollection).cgColor
        shadow.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.3 : 0.22
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyPath()
    }

    private func applyPath() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for v in [material, clip, back, front] { v.frame = bounds }
        for l in [shadow, shadowCut, materialMask, solidLayer, rim] as [CALayer] { l.frame = bounds }
        shadow.shadowPath = outline
        let cut = CGMutablePath()
        cut.addRect(bounds.insetBy(dx: -40, dy: -40))
        if let outline { cut.addPath(outline) }
        shadowCut.path = cut
        materialMask.path = outline
        solidLayer.path = outline
        // A hairline just inside the edge.
        rim.path = outline
        CATransaction.commit()
    }
}

/// Where a squeeze opens the palette, and a second hover source for it (it opened too
/// far off the Pencil, and hover opened nothing).
/// - Anchor: the squeeze's hover pose at its end; else the pose it had at its start or while held (Apple:
///   `hoverPose` is nil whenever the Pencil is not close enough to hover, and the palette then opened in the
///   middle of the editor); else where the Pencil last hovered over the editor in the last 0.5 s; only then the
///   middle. The field log says which (`squeezeOpen`).
/// - Hover: a Pencil-only hover recogniser on the editor's view (it sees hover over every page and the palette,
///   all its descendants) feeds the open palette, beside the palette's own recogniser, so hover still arrives if
///   UIKit keeps a hover that began over a page with that page.
@MainActor final class SqueezeAnchor: NSObject, UIGestureRecognizerDelegate {
    struct Pose { var point: CGPoint; var azimuth: CGFloat?; var time: CFTimeInterval; var source: String }
    /// The squeeze's latest hover pose (editor view coordinates) while it is held.
    var pose: Pose?
    private(set) var lastHover: Pose?
    /// Where a Pencil touch last was (editor view coordinates), from a recogniser that only watches.
    private(set) var lastTouch: Pose?
    /// How old the last known Pencil position may be and still beat the middle (field log: 15 of 26
    /// opens had no hover pose and opened in the middle of the screen).
    static let recentPencil: CFTimeInterval = 20
    private weak var view: UIView?
    var onHover: ((CGPoint?) -> Void)?

    func install(on v: UIView) {
        view = v
        let g = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        g.name = "nib.squeeze.hover"
        g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        g.cancelsTouchesInView = false
        g.delaysTouchesEnded = false
        g.delegate = self
        v.addGestureRecognizer(g)
        let t = PencilTouchWatcher { [weak self] p, az in
            self?.lastTouch = Pose(point: p, azimuth: az, time: CACurrentMediaTime(), source: "touch")
        }
        t.name = "nib.squeeze.touch"
        t.delegate = self
        v.addGestureRecognizer(t)
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        guard let view else { return }
        if g.state == .began || g.state == .changed {
            let p = g.location(in: view)
            lastHover = Pose(point: p, azimuth: g.azimuthAngle(in: view), time: CACurrentMediaTime(), source: "hover")
            onHover?(p)
        } else {
            onHover?(nil)
        }
    }

    /// It only watches: every other recogniser (the pages' hover shadow, recorder and ink) keeps working.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// The anchor for a squeeze that just ended with `ended` (its own pose, editor view coordinates).
    func anchor(ended: Pose?, fallback: CGPoint) -> Pose {
        defer { pose = nil }
        let now = CACurrentMediaTime()
        if let ended { return ended }
        if let pose, now - pose.time < 2 { return pose }
        if let lastHover, now - lastHover.time < 0.5 { return lastHover }
        // Else the Pencil's last known place, hover or touch, whichever came last (not too long ago).
        let recent = [lastHover.map { Pose(point: $0.point, azimuth: $0.azimuth, time: $0.time, source: "lastHover") }, lastTouch]
            .compactMap { $0 }.filter { now - $0.time < Self.recentPencil }.max { $0.time < $1.time }
        if let recent { return recent }
        return Pose(point: fallback, azimuth: nil, time: now, source: "middle")
    }
}

/// Watches Pencil touches on the editor for where the Pencil last was (`SqueezeAnchor`); never recognises, never
/// delays or cancels a touch, and runs alongside every other recogniser.
private final class PencilTouchWatcher: UIGestureRecognizer {
    private let seen: (CGPoint, CGFloat?) -> Void
    init(seen: @escaping (CGPoint, CGFloat?) -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    private func note(_ touches: Set<UITouch>) {
        guard let t = touches.first, let v = view else { return }
        seen(t.location(in: v), t.azimuthAngle(in: v))
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        note(touches)
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
}

extension EditorViewController {
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        let pose = squeeze.hoverPose.map { h in
            SqueezeAnchor.Pose(point: interaction.view.map { $0.convert(h.location, to: view) } ?? h.location,
                               azimuth: h.azimuthAngle, time: CACurrentMediaTime(), source: "pose.\(squeeze.phase.name)")
        }
        if squeeze.phase == .began { squeezeAnchor.pose = nil }
        if let pose, squeeze.phase != .ended { squeezeAnchor.pose = pose }
        // No ink input: no squeeze palette (its tools draw) and no squeeze actions.
        guard squeeze.phase == .ended, !isViewOnly, !isClosing, session != nil, InkInputMode.allowsInk else { return }
        AppTips.pencilSqueezed() // tip 1: the Pencil squeezes, so it knows (onboarding L3)
        // Settings > Apple Pencil > Squeeze: Nib's palette for "Show palette"; the eraser, the previous
        // tool and the other choices do what the system asks.
        let action = UIPencilInteraction.preferredSqueezeAction
        switch action {
        case .showContextualPalette:
            let a = squeezeAnchor.anchor(ended: pose, fallback: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            // The barrel's direction in the interaction's view (the editor's own axes on iPad).
            // The squeeze's timestamp is on the same clock as CACurrentMediaTime (seconds since boot).
            toggleSqueezePalette(at: a.point, azimuth: a.azimuth, source: a.source,
                                 latency: CACurrentMediaTime() - squeeze.timestamp)
        case .switchEraser, .switchPrevious, .showColorPalette, .showInkAttributes:
            perform(pencilTap: action)
        default:
            break
        }
    }

    var squeezePalette: SqueezePalette? {
        view.subviews.first { ($0 as? SqueezePalette)?.isClosing == false } as? SqueezePalette
    }

    /// A squeeze with the palette open closes it (an open still running turns round); otherwise it opens at
    /// `point` (editor view coordinates, the Pencil's hover location). A squeeze while it still closes near the
    /// same place turns the close round (no second palette popping up over the fading one).
    /// `latency`: seconds from the squeeze's end to here (field log).
    func toggleSqueezePalette(at point: CGPoint, azimuth: CGFloat? = nil, source: String = "test", latency: Double? = nil) {
        if let open = squeezePalette { return open.close(reason: "squeeze") }
        if let closing = view.subviews.last(where: { ($0 as? SqueezePalette)?.isClosing == true }) as? SqueezePalette,
           hypot(closing.tip.x - point.x, closing.tip.y - point.y) < 60 {
            return closing.reopen()
        }
        showSqueezePalette(at: point, azimuth: azimuth, source: source, latency: latency)
    }

    func showSqueezePalette(at point: CGPoint, azimuth: CGFloat? = nil, source: String = "test", latency: Double? = nil) {
        if let open = toolPopover, open.isShowing { open.dismiss(animated: false) }
        let history = session?.undoManager
        let palette = SqueezePalette(state: tools, canUndo: history?.canUndo ?? false, canRedo: history?.canRedo ?? false)
        palette.onChange = { [weak self, weak palette] s in
            guard let self else { return }
            apply(s)
            palette?.update(tools, canUndo: session?.undoManager.canUndo ?? false, canRedo: session?.undoManager.canRedo ?? false)
        }
        let refresh: () -> Void = { [weak self, weak palette] in
            guard let self else { return }
            palette?.update(tools, canUndo: session?.undoManager.canUndo ?? false, canRedo: session?.undoManager.canRedo ?? false)
        }
        // A tool picked on the palette takes over from the laser.
        palette.onToolTapped = { [weak self] _ in
            guard let self, topBar.activeItem == .laser else { return }
            topBar.activeItem = nil
        }
        palette.onUndo = { [weak self] in self?.undo(); refresh() }
        palette.onRedo = { [weak self] in self?.redo(); refresh() }
        palette.shortcuts = squeezeShortcuts()
        // Light or dark with the editor's chrome (the options capsule and undo), not the editor view, held dark.
        palette.overrideUserInterfaceStyle = chromeStyle
        palette.frame = view.bounds
        palette.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(palette)
        // Below the tool rows and the options capsule (or above them with the tools at the bottom): otherwise
        // a flyout ran into the capsule when the palette opened under it.
        var room = view.bounds
        var chrome = topBar.convert(topBar.bounds, to: view)
        if !options.isHidden, options.alpha > 0.01, options.window != nil {
            let o = options.convert(options.bounds, to: view)
            if (o.midY < view.bounds.midY) == (chrome.midY < view.bounds.midY), o.width > o.height { chrome = chrome.union(o) }
        }
        if chrome.midY < view.bounds.midY {
            room.origin.y = chrome.maxY
            room.size.height = view.bounds.maxY - chrome.maxY
        } else {
            room.size.height = chrome.minY
        }
        palette.place(at: point, room: room, azimuth: azimuth)
        palette.layoutIfNeeded()
        palette.show()
        squeezeAnchor.onHover = { [weak self] p in
            guard let self, let open = squeezePalette else { return }
            open.hover(at: p.map { self.view.convert($0, to: open) }, source: "editor")
        }
        #if NIB_INK
        // Field log: where the squeeze opened it and how far the ring's centre sits from the tip.
        InkFieldRecorder.event("squeezeOpen", [
            "src": source, "x": Double(point.x), "y": Double(point.y), "az": azimuth.map { Double($0) } ?? -1,
            "shift": Double(hypot(palette.centre.x - point.x, palette.centre.y - point.y)),
            "facing": Double(palette.facing * 180 / .pi), "radius": Double(SqueezePalette.radius),
            "latMs": latency.map { $0 * 1000 } ?? -1,
        ])
        #endif
    }

    /// The squeeze palette's shortcuts flyout: Nib actions that already exist elsewhere and suit the
    /// Pencil tip.
    /// - Clear Page: More > Clear Page's call (`clearPage`), one undo step (`NotebookSession.clearPage` commits
    ///   through `commitPage`). At the flyout's far end, away from the opener; red, and two taps (one
    ///   tap at the Pencil tip was too easy to hit).
    /// - Bookmark: More > Bookmark (the current page). Add Page: a page after the current one.
    /// - Laser Pointer: the toolbar's laser. Ruler: Accessories > Ruler.
    func squeezeShortcuts() -> [SqueezePalette.Shortcut] {
        guard let session, !session.pages.isEmpty else { return [] }
        let i = min(stack.currentIndex, session.pages.count - 1)
        let page = session.pages[i].id
        let editable = session.isEditable && !isViewOnly
        let bookmarked = marks?.isBookmarked(page) ?? false
        return [
            .init(id: "clearPage", label: "Clear Page", symbol: "xmark.rectangle.portrait", enabled: editable,
                  destructive: true) { [weak self] in
                self?.clearPage(i)
            },
            .init(id: "bookmark", label: bookmarked ? "Remove Bookmark" : "Bookmark",
                  symbol: bookmarked ? "bookmark.fill" : "bookmark", on: bookmarked,
                  enabled: marks?.isEditable ?? false) { [weak self] in
                self?.marks?.toggleBookmark(page)
            },
            .init(id: "addPage", label: "Add Page", symbol: "plus.rectangle.portrait", enabled: editable) { [weak self] in
                self?.addPage(.after, style: nil)
            },
            // The tool row's laser icon at its tool row proportion (it was the SF
            // cursorarrow.rays).
            .init(id: "laser", label: "Laser Pointer", symbol: EditorTopBar.symbol(.laser), on: topBar.activeItem == .laser,
                  scale: EditorTopBar.glyphPointSize(.laser) / EditorTopBar.glyphPointSize(.writing), toolRowIcon: true) { [weak self] in
                // A toggle like the others: on again it hands back to the current tool (as a tool pick on the arc does).
                guard let self else { return }
                if topBar.activeItem == .laser { topBar.activeItem = nil } else { laserTapped() }
            },
            .init(id: "ruler", label: "Ruler", symbol: "ruler", on: accessories.isRulerShown, scale: 0.85) { [weak self] in
                self?.accessories.toggleRuler()
            },
        ]
    }
}

private extension UIPencilInteraction.Phase {
    /// For the field log.
    var name: String {
        switch self {
        case .began: "began"
        case .changed: "changed"
        case .ended: "ended"
        case .cancelled: "cancelled"
        @unknown default: "other"
        }
    }
}
