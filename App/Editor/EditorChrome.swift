import UIKit
import NibFormat
import NibEditing

/// Editor chrome colours. The tab row and tool row are one neutral system-material bar, and colour appears only on
/// selection, in the violet accent (`NibPalette.accent`, the same fill in light and dark). The `*Solid`
/// values are the material's opaque approximations: the bar falls back to them with Reduce Transparency or
/// Increase Contrast, and contrast was measured against them. Every token is dynamic (light and dark).
enum EditorPalette {
    // MARK: Bar (tab row and tool row)
    /// One bar for both rows: rgba(34,34,38,0.86) / rgba(250,250,252,0.84) in the mockup over the canvas.
    static let barSolid = dynamic(hex(0x1F1F22), light: hex(0xF6F6F8))
    /// The old names, kept so every chrome that read them (boards, text docs, study sets) follows the bar.
    static let tabRow = barSolid
    static let toolRow = barSolid
    static let lightTabRow = barSolid
    static let lightToolRow = barSolid
    /// Over the light chrome material: measured on the iPad Pro 11 simulator the material alone drew
    /// about #FCFDFC over the light surround, so the white open tab hardly showed; this tint brings the
    /// bar to the mockup's #F6F6F8. Dark needs none (the material drew #202022 against #1F1F22).
    static let barTint = dynamic(.clear, light: UIColor(white: 0, alpha: 0.025))
    /// Read Only keeps the neutral bar (the "Read Only" pill says it). Only the opaque fallback takes this
    /// step darker tool row; over the material a tint would split the one bar into two bands again.
    static let readOnlyToolRow = dynamic(hex(0x18181B), light: hex(0xEDEDF0))
    /// The open tab: a raised segment, white in light (with a 1 pt shadow) and lifted grey in dark.
    static let tabActive = dynamic(hex(0x3A3A3F), light: hex(0xFFFFFF))
    static let tabText = dynamic(hex(0xA1A1A8), light: hex(0x6E6E73))
    static let tabTextActive = dynamic(hex(0xF2F2F7), light: hex(0x1D1D1F))
    /// Home while pressed: the inactive title colour at about two thirds.
    static let tabTextPressed = dynamic(hex(0xA1A1A8).withAlphaComponent(0.65), light: hex(0x6E6E73).withAlphaComponent(0.65))
    /// Thin separators between inactive tabs.
    static let tabSeparator = dynamic(UIColor(white: 1, alpha: 0.14), light: UIColor(white: 0, alpha: 0.14))
    /// The active tab's close button: a round soft fill behind its X (mockup: an 18 pt circle).
    static let tabCloseFill = dynamic(UIColor(white: 1, alpha: 0.12), light: UIColor(white: 0, alpha: 0.06))
    static let tabCloseActive = dynamic(hex(0xF2F2F7).withAlphaComponent(0.8), light: hex(0x1D1D1F).withAlphaComponent(0.9))
    /// Inactive tabs' close X: the inactive title colour, dimmer in dark so the titles lead; full in light, where
    /// 75% measured 2.96:1 on the bar.
    static let tabClose = dynamic(hex(0xA1A1A8).withAlphaComponent(0.75), light: hex(0x6E6E73))
    static let tabCloseDisabled = dynamic(UIColor(white: 1, alpha: 0.25), light: UIColor(white: 0, alpha: 0.2))
    /// Soft fills on the bar: the "Read Only" pill and the round More Tools button (and pressed). White
    /// fills on the old navy; on the neutral bar they need a dark tint in light mode to show at all.
    static let barFill = dynamic(UIColor(white: 1, alpha: 0.10), light: UIColor(white: 0, alpha: 0.06))
    static let roundButton = dynamic(UIColor(white: 1, alpha: 0.16), light: UIColor(white: 0, alpha: 0.07))
    static let roundButtonPressed = dynamic(UIColor(white: 1, alpha: 0.28), light: UIColor(white: 0, alpha: 0.13))
    /// One device pixel under the tool row (over it when the row docks at the bottom).
    static let toolRowHairline = dynamic(UIColor(white: 1, alpha: 0.10), light: UIColor(white: 0, alpha: 0.12))
    /// The selected tool's tile and its white glyph (one violet in both modes).
    static let selectedTool = NibPalette.accent
    static let lightSelectedTool = NibPalette.accent
    static let selectedToolIcon = UIColor.white
    /// The selected tool
    /// (tool row and options capsule) shows its colour icon (`NibIcon.colorGlyph`: Nib's colour
    /// layers under a near black outline) on a pale violet tile, so the accent stays and the colours read. The tile
    /// is light in both modes: dark #DCCDFB is 11.1:1 on the dark bar and 9.5:1 on the dark
    /// capsule; light #E6DAFD is only 1.2:1 on the light bar, so it has a 1 pt accent ring (4.2:1 on the bar,
    /// 4.5:1 on the capsule). The outline is 11.5 to 12.8:1 on either tile.
    static let colorTile = dynamic(hex(0xDCCDFB), light: hex(0xE6DAFD))
    static let colorTileRing = dynamic(.clear, light: NibPalette.accent)
    /// A selected icon without colour layers, and the ink line's keyline, on the colour tile (`NibIcon.colorOutline`).
    static let colorTileGlyph = NibIcon.colorOutline
    /// The chevron after a selected Lasso, Laser or sub-tool on the colour tile: 5.2:1 (dark tile), 5.8:1 (light).
    static let colorTileChevron = hex(0x5B4A7F)
    static let icon = dynamic(hex(0xF2F2F7), light: hex(0x1D1D1F))
    static let disabledIcon = dynamic(UIColor(white: 1, alpha: 0.35), light: UIColor(white: 0, alpha: 0.28))

    // MARK: Surfaces under the bar
    static let surround = dynamic(hex(0x111113), light: hex(0xEDEDF0))
    /// Tool popovers' background (their cards sit on it).
    static let popover = dynamic(hex(0x1F1F22), light: hex(0xF9F9FB))
    /// Options capsule. Opaque on purpose: the selected sub-tool tile against it is 3.07:1 in dark, and a
    /// translucent capsule over a light page would push that under 3:1.
    static let capsule = dynamic(hex(0x2B2B2F), light: hex(0xFDFDFD))
    static let capsuleBorder = dynamic(UIColor(white: 1, alpha: 0.10), light: UIColor(white: 0, alpha: 0.08))
    /// The selected sub-tool tile in the options capsule: the tool row's colour tile.
    static let activeSubtool = colorTile
    static let selectedSlot = dynamic(hex(0x4A4A50), light: hex(0xE3E3E8))
    /// Popover cards and the round header buttons.
    static let card = dynamic(hex(0x2C2C30), light: hex(0xFFFFFF))
    static let pill = dynamic(hex(0x3A3A3F), light: hex(0xE3E3E8))
    /// Slider tracks (the unfilled part); the filled part is the accent.
    static let track = dynamic(hex(0x3A3A3F), light: hex(0xE3E3E8))

    static func hex(_ v: Int) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func dynamic(_ dark: UIColor, light: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .light ? light : dark }
    }
    /// Page sidebar background and the current page ring (the accent).
    static let sidebar = UIColor(red: 0x26 / 255, green: 0x29 / 255, blue: 0x2B / 255, alpha: 1)
    static let currentPageRing = NibPalette.accent
}

/// The editor bar's surface: the
/// system chrome material behind the tab and tool rows, or the opaque `EditorPalette.barSolid` when Reduce
/// Transparency or Increase Contrast is on. `UIBlurEffect(.systemChromeMaterial)` rather than `UIGlassEffect`:
/// glass is made for floating controls (it lenses and highlights its edges and picks its own light or dark
/// tint from what is under it), while this is a flat full-width bar whose icons must keep the
/// `EditorPalette.icon` contrast; the chrome material is the one UIKit's own bars use and follows the
/// trait's light or dark style. Not interactive.
final class ChromeBarBackground: UIView {
    /// DEBUG `-NibOpaqueBar YES`: the opaque fallback without changing the accessibility settings, for
    /// screenshots (ChromeSceneShots `@opaque`).
    static var forcesOpaque: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "NibOpaqueBar")
        #else
        false
        #endif
    }

    static var usesOpaqueFallback: Bool {
        UIAccessibility.isReduceTransparencyEnabled || UIAccessibility.isDarkerSystemColorsEnabled || forcesOpaque
    }

    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private(set) var isOpaqueFallback = false
    /// The fallback turned on or off (the top bar's Read Only row only darkens in it).
    var onFallbackChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        material.frame = bounds
        material.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        material.contentView.backgroundColor = EditorPalette.barTint
        addSubview(material)
        for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                     UIAccessibility.darkerSystemColorsStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged), name: name, object: nil)
        }
        applyFallback()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func accessibilityChanged() {
        let was = isOpaqueFallback
        applyFallback()
        if isOpaqueFallback != was { onFallbackChange?() }
    }

    private func applyFallback() {
        isOpaqueFallback = Self.usesOpaqueFallback
        material.isHidden = isOpaqueFallback
        backgroundColor = isOpaqueFallback ? EditorPalette.barSolid : .clear
    }
}

extension NSLayoutConstraint {
    func withPriority(_ p: UILayoutPriority) -> NSLayoutConstraint {
        priority = p
        return self
    }
}

@MainActor
enum ChromeButton {
    /// A plain icon button with an identifier and a label for VoiceOver and UI tests. `symbol` is a
    /// Nib icon or a keep-native SF Symbol. `canvas` draws a Nib icon on the fixed
    /// square box of the editor's old drawn glyphs (`NibIcon.glyph`), for buttons that had one; without
    /// it the icon is a symbol image sized like the SF Symbol it replaced. The selected button shows
    /// the icon's solid variant (`ChromeIconButton`).
    static func make(symbol: String, id: String, label: String, pointSize: CGFloat = 19, canvas: Bool = false,
                     action: (() -> Void)? = nil) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = icon(symbol, pointSize: pointSize, canvas: canvas)
        config.preferredSymbolConfigurationForImage = symbolConfiguration(symbol, pointSize: pointSize)
        config.baseForegroundColor = EditorPalette.icon
        config.contentInsets = .zero
        config.background.cornerRadius = 10
        let button = ChromeIconButton(configuration: config)
        button.symbol = symbol
        button.pointSize = pointSize
        button.canvas = canvas
        if let action { button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered) }
        button.accessibilityIdentifier = id
        button.accessibilityLabel = label
        if MacTabRing.isOn { button.macTabStop = MacTabStop() } // the Mac: Tab reaches the bar's buttons
        // The Mac: a hover fill and the label as a tooltip (a later `toolTip` with a shortcut replaces it).
        PointerChrome.install(on: button, tooltip: label, corner: 10)
        button.configurationUpdateHandler = { b in
            var c = b.configuration
            // A colour-tile button (the tool row's tools) draws its selected state in its own selection layer
            // (`ChromeIconButton.selection`), so the configuration always shows the unselected look.
            let selected = b.isSelected && (b as? ChromeIconButton)?.colorTile != true
            c?.baseForegroundColor = b.isEnabled ? (selected ? EditorPalette.selectedToolIcon : EditorPalette.icon)
                                                 : EditorPalette.disabledIcon
            c?.background.backgroundColor = selected
                ? ((b as? ChromeIconButton)?.selectedFill ?? EditorPalette.selectedTool) : .clear
            b.configuration = c
            (b as? ChromeIconButton)?.applyLineLook()
        }
        return button
    }

    /// `symbol` as an image: a Nib icon (solid when `selected`) on its fixed canvas or as a symbol
    /// image, or a keep-native SF Symbol at the light weight.
    static func icon(_ symbol: String, pointSize: CGFloat, selected: Bool = false, canvas: Bool = false) -> UIImage? {
        guard NibIcon.isIcon(symbol) else {
            return NibIcon.native(symbol, configuration: UIImage.SymbolConfiguration(pointSize: pointSize))
        }
        if canvas { return NibIcon.glyph(symbol, pointSize: pointSize, selected: selected) }
        return NibIcon.image(symbol, pointSize: pointSize, selected: selected)
    }

    /// The selected tool's icon on the colour tile (`EditorPalette.colorTile`): its colour icon (`NibIcon.colorGlyph`)
    /// when it has colour layers, else the solid glyph in `EditorPalette.colorTileGlyph`; `chevron` adds the small down
    /// chevron `gap` points after it. The one source for the tool row's colour tiles and the squeeze palette's
    /// selected tool, so the squeeze menu shows the same coloured icons as the bar.
    static func colorTileIcon(_ symbol: String, pointSize: CGFloat, canvas: Bool = true, chevron: Bool = false,
                              gap: CGFloat = 3, chevronSize: CGFloat = 10) -> UIImage? {
        (NibIcon.hasColor(symbol) && canvas
            ? NibIcon.colorGlyph(symbol, pointSize: pointSize, chevron: chevron ? EditorPalette.colorTileChevron : nil, gap: gap)
            : nil)
            ?? (chevron
                ? withChevron(symbol, pointSize: pointSize, selected: true, canvas: canvas, gap: gap, chevronSize: chevronSize)
                : icon(symbol, pointSize: pointSize, selected: true, canvas: canvas))?
                .withTintColor(EditorPalette.colorTileGlyph, renderingMode: .alwaysOriginal)
    }

    /// A button's `preferredSymbolConfigurationForImage` for `symbol`: the point size, and the light
    /// weight for a keep-native SF Symbol (a Nib icon takes no weight, so Bold Text picks its masters).
    static func symbolConfiguration(_ symbol: String, pointSize: CGFloat) -> UIImage.SymbolConfiguration {
        NibIcon.isIcon(symbol) ? UIImage.SymbolConfiguration(pointSize: pointSize)
                               : UIImage.SymbolConfiguration(pointSize: pointSize, weight: .light)
    }

    /// A symbol with a small down chevron after it (selected Lasso, Pen tile, Accessories),
    /// as one template image so the button's tint applies. UIKit's `.popup` indicator draws an
    /// up-and-down pair instead. `selected` and `canvas` as in `icon`. Cached: the row asks for it on
    /// every tool change.
    static func withChevron(_ symbol: String, pointSize: CGFloat = 19, selected: Bool = false,
                            canvas: Bool = false, gap: CGFloat = 3, chevronSize: CGFloat = 10) -> UIImage? {
        let key = "\(symbol)@\(pointSize)\(selected ? "s" : "")\(canvas ? "c" : "")g\(gap)v\(chevronSize)" as NSString
        if let hit = chevronCache.object(forKey: key) { return hit }
        let base = Self.icon(symbol, pointSize: pointSize, selected: selected, canvas: canvas)
        guard let base, let chevron = NibIcon.native("chevron.down", configuration: UIImage.SymbolConfiguration(pointSize: chevronSize))
        else { return base }
        let size = CGSize(width: base.size.width + gap + chevron.size.width, height: max(base.size.height, chevron.size.height))
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            base.withTintColor(.black).draw(at: CGPoint(x: 0, y: (size.height - base.size.height) / 2))
            chevron.withTintColor(.black).draw(at: CGPoint(x: base.size.width + gap,
                                                           y: (size.height - chevron.size.height) / 2))
        }.withRenderingMode(.alwaysTemplate)
        chevronCache.setObject(image, forKey: key)
        return image
    }

    private static let chevronCache = NSCache<NSString, UIImage>()

    static func size(_ view: UIView, _ w: CGFloat, _ h: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: w),
                                     view.heightAnchor.constraint(equalToConstant: h)])
    }

    /// `faint`: the tool row's dividers after Lasso and before Record. Both the same
    /// height, at about half the brightness of the other dividers (summed over the line, 40 against
    /// 82 levels above the row's blue).
    static func divider(height: CGFloat = 24, faint: Bool = false) -> UIView {
        let v = UIView()
        v.backgroundColor = faint
            ? EditorPalette.dynamic(UIColor(white: 1, alpha: 0.12), light: UIColor(white: 0, alpha: 0.08))
            : EditorPalette.dynamic(UIColor(white: 1, alpha: 0.25), light: UIColor(white: 0, alpha: 0.15))
        size(v, 1, height)
        return v
    }
}

/// A `ChromeButton`: shows its icon's solid variant while selected and the line variant otherwise,
/// with the chevron after it while `showsChevron`. Line and solid share one outer
/// contour and image size, so the swap does not move anything. The image is only rebuilt when the
/// selection or the chevron changes, so a caller's own image stays until then.
final class ChromeIconButton: UIButton {
    var symbol = ""
    var pointSize: CGFloat = 19
    var canvas = false
    /// The selected tile's fill; nil is `EditorPalette.selectedTool` (the violet accent).
    var selectedFill: UIColor? { didSet { setNeedsUpdateConfiguration() } }
    /// Selected, the button shows its colour icon on `EditorPalette.colorTile` (the tool row's tools), in
    /// `selection`, a layer of its own over the unselected look: selecting fades it in, deselecting fades it out
    /// (`setSelected(_:animated:)`), so a change never swaps pictures and a quick tap turns it from where it shows.
    var colorTile = false {
        didSet {
            guard colorTile != oldValue else { return }
            if colorTile, selection.superview == nil { addSubview(lineIcon); addSubview(selection) }
            selection.isHidden = !colorTile
            lineIcon.isHidden = !colorTile
            refreshIcon()
            setNeedsUpdateConfiguration()
        }
    }
    /// The colour tile's insets in the button (its width with the chevron for Lasso and Laser, whether or not
    /// it shows, so the tile keeps its size while it fades).
    var selectionInsets = NSDirectionalEdgeInsets(top: 4, leading: 5, bottom: 4, trailing: 5) {
        didSet { setNeedsLayout() }
    }
    /// The selected tile draws the chevron (Lasso, Laser): set once, it does not follow `showsChevron`, so the
    /// chevron fades with the tile.
    var selectionChevron = false {
        didSet { if selectionChevron != oldValue { refreshIcon() } }
    }
    /// A colour-tile button's unselected glyph, drawn here instead of by the configuration (whose image stays, clear,
    /// for the button's size), so it can move with the colour icon: with a chevron the colour icon's glyph sits left
    /// of the button's centre, and both glyphs travel together while the tile fades, so the two never show apart.
    private let lineIcon: UIImageView = {
        let v = UIImageView()
        v.contentMode = .center
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = false
        return v
    }()
    private lazy var selection: SelectionTile = {
        let v = SelectionTile()
        v.alpha = isSelected ? 1 : 0
        return v
    }()

    /// The tile: the colour tile's fill, its light-mode ring and the colour icon, centred like the button's image.
    private final class SelectionTile: UIView {
        let icon = UIImageView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            // Over the button's own views whatever order UIKit keeps them in, without reordering in layout.
            layer.zPosition = 1
            backgroundColor = EditorPalette.colorTile
            layer.cornerRadius = 10
            layer.cornerCurve = .continuous
            icon.contentMode = .center
            addSubview(icon)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: SelectionTile, _: UITraitCollection) in v.applyRing() }
            applyRing()
        }
        required init?(coder: NSCoder) { fatalError() }
        func applyRing() {
            let ring = EditorPalette.colorTileRing.resolvedColor(with: traitCollection)
            layer.borderColor = ring.cgColor
            layer.borderWidth = ring.cgColor.alpha > 0 ? 1 : 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard colorTile else { return }
        let i = selectionInsets
        selection.frame = CGRect(x: i.leading, y: i.top, width: bounds.width - i.leading - i.trailing,
                                 height: bounds.height - i.top - i.bottom)
        placeIcons(on: isSelected)
    }

    /// The glyphs where `on` puts them. Selected, the colour icon (glyph and chevron) is centred on the button and the
    /// line glyph sits under its glyph; unselected, the line glyph is centred and the colour icon's glyph over it.
    private func placeIcons(on: Bool) {
        let size = selection.icon.image?.size ?? .zero
        let line = lineIcon.image?.size ?? .zero
        // How far the colour icon's glyph sits left of its centre: half the chevron and its gap.
        let shift = selectionChevron ? max(0, (size.width - size.height) / 2) : 0
        selection.icon.frame = CGRect(x: bounds.midX - size.width / 2 + (on ? 0 : shift) - selection.frame.minX,
                                      y: bounds.midY - size.height / 2 - selection.frame.minY,
                                      width: size.width, height: size.height)
        lineIcon.frame = CGRect(x: bounds.midX - line.width / 2 - (on ? shift : 0), y: bounds.midY - line.height / 2,
                                width: line.width, height: line.height)
    }

    /// The line glyph's colour, as the configuration's for the unselected look; never dimmed by a presented controller.
    /// Called from `ChromeButton.make`'s update handler on every state change. Not from overrides: overriding
    /// `updateConfiguration()` stopped UIKit calling the handler (a blue press tile), and overriding `isHighlighted`
    /// gave the press a much stronger dim.
    func applyLineLook() {
        guard colorTile else { return }
        lineIcon.tintColor = isEnabled ? EditorPalette.icon : EditorPalette.disabledIcon
        lineIcon.tintAdjustmentMode = .normal
        lineIcon.alpha = isHighlighted ? 0.5 : 1
    }

    /// Selects or deselects; a colour-tile button fades its tile in or out (`duration`, from where it shows).
    func setSelected(_ on: Bool, duration: TimeInterval) {
        let changed = on != isSelected
        // The glyphs start from where they show now.
        if colorTile, duration > 0, window != nil { layoutIfNeeded() }
        isSelected = on
        guard colorTile else { return }
        guard changed || abs(selection.alpha - (on ? 1 : 0)) > 0.001 else { return }
        guard duration > 0, window != nil else {
            selection.layer.removeAllAnimations()
            selection.icon.layer.removeAllAnimations()
            lineIcon.layer.removeAllAnimations()
            selection.alpha = on ? 1 : 0
            setNeedsLayout()
            return
        }
        NibMotion.animate(duration, curve: NibMotion.pageShift, animations: { [self] in
            selection.alpha = on ? 1 : 0
            placeIcons(on: on)
        })
    }
    var showsChevron = false {
        didSet { if showsChevron != oldValue { refreshIcon() } }
    }
    /// Space between the icon and the chevron (the tool row's selected Lasso and Laser: 4.5 pt).
    var chevronGap: CGFloat = 3
    /// The chevron's point size (10 draws it 8.5 x 4.5).
    var chevronSize: CGFloat = 10
    /// The Share and More menus grow from a clear point just under the button, so they open
    /// under the bar, never cover their own button, and a second tap on it closes them (as the old panels
    /// did). While such a menu is open a clear view covers the window's content, so the tap that closes
    /// the menu never reaches the page (it inked a dot).
    var menuHangsBelow = false
    private var menuBlocker: UIView?
    /// The editor that held the keyboard focus (first responder) when this button's menu opened; it gets it back
    /// when the menu closes.
    private weak var menuHeldResponder: UIViewController?

    /// On an iPhone simulator, a menu that opens while a view controller of the button's own chain is first
    /// responder (the notebook viewer and the board keep it for their key commands) brought up the software keyboard
    /// over the menu, with no text field focused (Share: Whole Notebook under the keyboard). The text document,
    /// whose controller is not first responder there, had no keyboard. The controller lets go while the menu is open
    /// and takes it back when the menu closes. Not on the Mac, whose menus never raise a keyboard.
    private func releaseFocusForMenu() {
        if let vc = MenuFocus.release(from: self) { menuHeldResponder = vc }
    }

    private func restoreFocusAfterMenu() {
        MenuFocus.restore(menuHeldResponder)
        menuHeldResponder = nil
    }

    private static func buttonImplements(_ selector: String) -> Bool {
        UIButton.instancesRespond(to: NSSelectorFromString(selector))
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                         highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard menuHangsBelow else {
            // UIButton may not implement this; calling super then crashed (sidebar filter button).
            guard Self.buttonImplements("contextMenuInteraction:configuration:highlightPreviewForItemWithIdentifier:") else { return nil }
            return super.contextMenuInteraction(interaction, configuration: configuration,
                                                highlightPreviewForItemWithIdentifier: identifier)
        }
        let dot = UIView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: 1))
        dot.backgroundColor = .clear
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        let target = UIPreviewTarget(container: self, center: CGPoint(x: bounds.midX, y: bounds.maxY + 4))
        return UITargetedPreview(view: dot, parameters: parameters, target: target)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        if Self.buttonImplements("contextMenuInteraction:willDisplayMenuForConfiguration:animator:") {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        }
        // The top presented controller's view: the editor sits above the window's root (a full-screen
        // presentation), so a blocker in the root's view lay under the page.
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        releaseFocusForMenu()
        guard menuHangsBelow, menuBlocker == nil, let host = top?.view else { return }
        let blocker = UIView(frame: host.bounds)
        blocker.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blocker.backgroundColor = .clear
        blocker.isAccessibilityElement = false
        host.addSubview(blocker)
        menuBlocker = blocker
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        if Self.buttonImplements("contextMenuInteraction:willEndForConfiguration:animator:") {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        }
        menuBlocker?.removeFromSuperview()
        menuBlocker = nil
        if let animator { animator.addCompletion { [weak self] in self?.restoreFocusAfterMenu() } } else { restoreFocusAfterMenu() }
        // The Mac: the pointer left for the menu, so the hover never saw it go.
        PointerChrome.endHover(on: self)
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { refreshIcon() } }
    }

    /// Shows another icon at once (the tool row's Writing button follows the selected pen).
    func setSymbol(_ name: String, pointSize size: CGFloat, fade: TimeInterval = 0) {
        guard name != symbol || size != pointSize else { return }
        symbol = name
        pointSize = size
        guard fade > 0, window != nil else { return refreshIcon() }
        // The icon dissolves into the new one inside the tile (and the line glyph under it with it).
        UIView.transition(with: self, duration: fade, options: [.transitionCrossDissolve, .allowUserInteraction,
                                                                 .beginFromCurrentState]) { self.refreshIcon() }
    }

    private static var blanks: [String: UIImage] = [:]
    private static func blank(_ size: CGSize) -> UIImage {
        let key = "\(size.width)x\(size.height)"
        if let hit = blanks[key] { return hit }
        let image = UIGraphicsImageRenderer(size: size).image { _ in }.withRenderingMode(.alwaysOriginal)
        blanks[key] = image
        return image
    }

    private func refreshIcon() {
        guard NibIcon.isIcon(symbol) || showsChevron, var c = configuration else { return }
        // A selected tool with colour layers shows its colour icon,
        // with the chevron in `colorTileChevron`. Same canvas and chevron box as
        // the template image, so the swap moves nothing. Other selected buttons keep the solid glyph.
        if colorTile {
            let line = ChromeButton.icon(symbol, pointSize: pointSize, canvas: canvas)
            // The configuration keeps an empty image of the glyph's size (the button's size stays) and never draws a
            // background: the line glyph is `lineIcon`, the selected look `selection`, and a press showed UIKit's blue
            // highlight tile.
            c.image = line.map { Self.blank($0.size) }
            c.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
            configuration = c
            lineIcon.image = line?.withRenderingMode(.alwaysTemplate)
            applyLineLook()
            selection.icon.image = ChromeButton.colorTileIcon(symbol, pointSize: pointSize, canvas: canvas,
                                                              chevron: selectionChevron, gap: chevronGap,
                                                              chevronSize: chevronSize)
            setNeedsLayout()
            return
        }
        c.image = showsChevron
            ? ChromeButton.withChevron(symbol, pointSize: pointSize, selected: isSelected, canvas: canvas, gap: chevronGap,
                                       chevronSize: chevronSize)
            : ChromeButton.icon(symbol, pointSize: pointSize, selected: isSelected, canvas: canvas)
        configuration = c
    }
}

/// Tab row (Home and the window's document tabs) over the tool row.
final class EditorTopBar: UIView {
    let addPageButton: UIButton
    let shareButton: UIButton
    let moreButton: UIButton
    let sidebarButton: UIButton
    /// In-document search (NotebookSearchController); enabled once the notebook is open.
    let searchButton: UIButton
    /// Editing Mode: switches the notebook between editing and Read Only.
    let editingModeButton: UIButton
    /// The phone companion's reader (`PhoneCompanion.notebookReader`): "Edit" brings the object tools and undo,
    /// "Done" goes back to reading. Hidden unless the reader is on and the notebook is not Read Only by choice.
    let readerEditButton: UIButton = {
        var c = UIButton.Configuration.plain()
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        c.baseForegroundColor = NibPalette.accent
        let b = UIButton(configuration: c)
        b.accessibilityIdentifier = "editor.readerEdit"
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.isHidden = true
        return b
    }()
    /// Save status, next to the active tab's title. Hidden while everything is saved.
    let saveBadge = SaveBadgeView()
    let tabBar: DocumentTabBar
    /// One button per tool row item (`EditorToolbar.Item`), built once.
    private(set) var itemButtons: [EditorToolbar.Item: UIButton] = [:]
    /// The round `More Tools` chevron that holds Sticky Note and Laser Pointer in a narrow row.
    let moreToolsButton: UIButton
    /// Lasso, Writing and Eraser: the editor handles them (`ToolState` tools).
    var onTool: ((EditorToolbar.Item) -> Void)?
    /// Actions and menus other features set for their buttons (`setAction`, `setMenu`).
    private var actions: [EditorToolbar.Item: () -> Void] = [:]
    private var menus: [EditorToolbar.Item: UIMenu] = [:]
    /// Text, Image and the other object tools need an editable notebook.
    var isEditable = true { didSet { if isEditable != oldValue { refreshEnabled() } } }
    /// Text mode is on: the Text button shows selected instead of the current tool.
    var isTextSelected = false { didSet { update(tool: currentTool) } }
    /// Another feature's tool is active (Shapes, Sticky Note, Laser...): shown selected instead of the
    /// current `ToolState` tool. Nil goes back to the `ToolState` tool.
    var activeItem: EditorToolbar.Item? {
        didSet {
            update(tool: currentTool)
            if activeItem != oldValue { onActiveItemChange?(activeItem) }
        }
    }
    /// The editor follows the active item (the Laser Pointer turns on and off with it).
    var onActiveItemChange: ((EditorToolbar.Item?) -> Void)?
    /// The overflow tool used last stays in a folded row.
    private(set) var lastOverflow: EditorToolbar.Item?
    /// How many of the last visible tools sit in `More Tools`.
    private var overflow = 0
    private var foldCheckedWidth: CGFloat = -1
    /// The narrow bar: buttons that left it because even the fully folded tool row did not fit
    /// (`EditorToolbar.barFolds`). Record and Accessories sit in `More Tools`; Search, Share and Add Page in More.
    private(set) var barFolds: Set<EditorToolbar.BarItem> = []
    /// The host's More panel has rows for Search, Share and Add Page (the notebook editor), so they may leave the bar.
    var foldsPageActions = false {
        didSet { if foldsPageActions != oldValue { foldCheckedWidth = -1; setNeedsLayout() } }
    }
    /// Where a panel for `button` hangs from: More, when the button left the bar for it.
    func anchor(for button: UIButton) -> UIButton {
        let folded = (button === searchButton && barFolds.contains(.search))
            || (button === shareButton && barFolds.contains(.share))
            || (button === addPageButton && barFolds.contains(.addPage))
        return folded ? moreButton : button
    }
    /// Settings' toolbar: visible tools in order, accessories in the row.
    var layout = ChromeLayout() {
        didSet { if layout != oldValue { refreshShownLayout() } }
    }
    /// An external display, AirPlay mirroring or Nib's presentation is on (`PresentationCenter.isPresenting`):
    /// the Laser Pointer shows in the row by itself, and only then.
    private(set) var isPresenting = PresentationCenter.shared.isPresenting {
        didSet { if isPresenting != oldValue { refreshShownLayout(animated: true) } }
    }
    /// What the row shows: `layout`, plus the laser in the last tool slot while presenting, less what this device
    /// cannot use (no ink input: Writing, Eraser, Zoom Window and Ruler are hidden, `InkInputPolicy`).
    private(set) var shownLayout = InkInputMode.policy.filtered(ChromeLayout())
    /// The tool group's centre, 3 pt left of the row's.
    private var centerToolsX: NSLayoutConstraint?

    private func refreshShownLayout(animated: Bool = false) {
        let new = InkInputMode.policy.filtered(layout.presenting(isPresenting))
        guard new != shownLayout else { return }
        let laserLeft = shownLayout.tools.contains(.laser) && !new.tools.contains(.laser)
        let motion = animated ? presentingLaserMotion(to: new) : nil
        shownLayout = new
        foldCheckedWidth = -1
        rebuildCenter()
        holdLeadingEnd()
        setNeedsLayout()
        if let motion { animatePresentingLaser(motion) } else if animated { notePresentingLaserMotion(animated: false) }
        // The laser left the row (mirroring ended, or it was taken out in Toolbar Customization) while
        // pointing: back to the writing tool used last. `onTool` runs while the laser is still the active
        // item, so the Writing tap selects rather than collapsing the sub-bar.
        if laserLeft, activeItem == .laser {
            onTool?(.writing)
            if activeItem == .laser { activeItem = nil }
        }
    }

    /// Stable controls: the group is centred, so the presenting laser would push
    /// every tool left by half its slot. While it shows, the centre moves right by that half instead, so the
    /// row keeps its leading end and grows at the trailing end only.
    private func holdLeadingEnd() {
        let slot = shownLayout.showsPresentingLaser ? (toolWidths[.laser] ?? 46) + centerTools.spacing : 0
        centerToolsX?.constant = -3 + slot / 2
    }

    @objc private func presentationChanged() {
        isPresenting = PresentationCenter.shared.isPresenting
    }

    // MARK: Presenting laser motion

    /// The shift `holdLeadingEnd` leaves after the tools is animated rather than avoided.
    /// When mirroring starts or ends, what sits after the tools (the divider, Record, Accessories) slides by the
    /// laser's slot and the laser fades and shrinks to 85 % in or out around its own centre, like the tools in
    /// Read Only: one `NibMotion.toolSelect` (0.21 s) on `pageShift`. The row is laid out at its new places at
    /// once and the sliding views start from their old places by a transform, so Auto Layout, hit testing and
    /// accessibility frames are final from the first frame; nothing before the laser moves. Reduce Motion, a
    /// row not yet shown (a display already on at launch or when the editor opens), Read Only (the tools are
    /// hidden) or a change that folds tools into More Tools: the row just changes.
    private struct LaserMotion {
        /// Where Record or Accessories (the first view after the tools) started, in the tool row.
        var anchorMinX: CGFloat
        var anchor: UIView
        var appearing: Bool
        /// The leaving laser's last picture, at its place in the tool row.
        var picture: UIView?
        var overflow: Int
    }

    private var laserMotionAnimator: UIViewPropertyAnimator?
    private var laserMotionPicture: UIView?
    /// When the tool row last came on screen: a display reported within `laserMotionSettle` of that counts as
    /// already connected (the external scene attaches as the app or the editor opens), so the row does not jump.
    private var toolRowShownAt: CFTimeInterval = .infinity
    private static let laserMotionSettle: CFTimeInterval = 0.5

    private func presentingLaserMotion(to new: ChromeLayout) -> LaserMotion? {
        guard new.showsPresentingLaser != shownLayout.showsPresentingLaser, new.tools.count != shownLayout.tools.count,
              toolRow.window != nil, !centerTools.isHidden, !isReadOnlyMode, !toolRow.bounds.isEmpty,
              CACurrentMediaTime() - toolRowShownAt > Self.laserMotionSettle, !Self.reduceMotion else { return nil }
        finishLaserMotion()
        toolRow.layoutIfNeeded()
        let arranged = centerTools.arrangedSubviews.filter { !$0.isHidden }
        let actions = [itemButtons[.record], itemButtons[.accessories]].compactMap { $0 } + Array(accessoryButtons.values)
        guard let anchor = arranged.first(where: { v in actions.contains { $0 === v } }) else { return nil }
        var picture: UIView?
        if !new.showsPresentingLaser, let laser = itemButtons[.laser], arranged.contains(laser),
           let snap = laser.snapshotView(afterScreenUpdates: false) {
            snap.frame = laser.convert(laser.bounds, to: toolRow)
            snap.isUserInteractionEnabled = false
            snap.isAccessibilityElement = false
            snap.accessibilityElementsHidden = true
            picture = snap
        }
        return LaserMotion(anchorMinX: anchor.convert(anchor.bounds, to: toolRow).minX, anchor: anchor,
                           appearing: new.showsPresentingLaser, picture: picture, overflow: overflow)
    }

    private func animatePresentingLaser(_ m: LaserMotion) {
        layoutIfNeeded()
        toolRow.layoutIfNeeded()
        let laser = itemButtons[.laser]
        let laserShown = laser.map { centerTools.arrangedSubviews.contains($0) && !$0.isHidden } ?? false
        let shift = m.anchor.convert(m.anchor.bounds, to: toolRow).minX - m.anchorMinX
        guard overflow == m.overflow, m.anchor.superview === centerTools, abs(shift) > 0.5,
              m.appearing == laserShown, m.appearing || m.picture != nil else {
            notePresentingLaserMotion(animated: false)
            return
        }
        // Everything after the laser's slot: on appearing, what lies right of the laser; on leaving, what now
        // starts at or after the laser's old leading edge (Sticky Note ends 4 pt before it).
        let edge: CGFloat
        if m.appearing, let laser { edge = laser.convert(laser.bounds, to: toolRow).maxX - 1 }
        else { edge = (m.picture?.frame.minX ?? 0) - 2 }
        let sliding = centerTools.arrangedSubviews.filter { $0 !== laser && $0.convert($0.bounds, to: toolRow).minX > edge }
        for v in sliding { v.transform = CGAffineTransform(translationX: -shift, y: 0) }
        if m.appearing, let laser {
            laser.alpha = 0
            laser.transform = Self.readOnlyShrink
        }
        if let picture = m.picture {
            toolRow.addSubview(picture)
            laserMotionPicture = picture
        }
        let a = UIViewPropertyAnimator(duration: NibMotion.toolSelect, timingParameters: NibMotion.pageShift.timing)
        a.isUserInteractionEnabled = true
        a.addAnimations {
            for v in sliding { v.transform = .identity }
            if m.appearing, let laser { laser.alpha = 1; laser.transform = .identity }
            m.picture?.alpha = 0
            m.picture?.transform = Self.readOnlyShrink
        }
        a.addCompletion { [weak self] _ in
            m.picture?.removeFromSuperview()
            guard let self, laserMotionAnimator === a else { return }
            laserMotionAnimator = nil
            laserMotionPicture = nil
        }
        laserMotionAnimator = a
        a.startAnimation()
        notePresentingLaserMotion(animated: true, anchor: m.anchor, from: -shift, laser: m.appearing ? laser : m.picture)
    }

    /// A laser change that starts while one runs: the running one ends where it was going.
    private func finishLaserMotion() {
        guard let a = laserMotionAnimator else { return }
        laserMotionAnimator = nil
        a.stopAnimation(true)
        for v in centerTools.arrangedSubviews { v.transform = .identity }
        if let laser = itemButtons[.laser] { laser.alpha = 1; laser.transform = .identity }
        laserMotionPicture?.removeFromSuperview()
        laserMotionPicture = nil
    }

    /// The system's Reduce Motion, or (DEBUG) `-NibReduceMotion on|off` (`InkAnimationView.reduceMotion`).
    private static var reduceMotion: Bool { InkAnimationView.reduceMotion }

    #if DEBUG
    /// `lasermotion` in the editor's `debug.cmd`: how many mirroring changes slid and how many just happened, and
    /// for the last one that slid, the first sliding view's starting offset and its offset and the laser's opacity
    /// part way (30 % of the time, early enough to land inside the slide on a loaded simulator), read from the
    /// presentation layers.
    private(set) var debugLaserMotion = (animated: 0, immediate: 0, from: CGFloat(0), midX: CGFloat.nan, midAlpha: Float.nan)
    #endif

    private func notePresentingLaserMotion(animated: Bool, anchor: UIView? = nil, from: CGFloat = 0, laser: UIView? = nil) {
        #if DEBUG
        guard animated else { debugLaserMotion.immediate += 1; return }
        debugLaserMotion.animated += 1
        debugLaserMotion.from = from
        debugLaserMotion.midX = .nan
        debugLaserMotion.midAlpha = .nan
        Task { @MainActor [weak self, weak anchor, weak laser] in
            try? await Task.sleep(for: .seconds(NibMotion.toolSelect * 0.3))
            self?.debugLaserMotion.midX = anchor?.layer.presentation()?.affineTransform().tx ?? .nan
            self?.debugLaserMotion.midAlpha = laser?.layer.presentation()?.opacity ?? .nan
        }
        #endif
    }

    var debugLaserMotionSummary: String {
        #if DEBUG
        let m = debugLaserMotion
        return String(format: "animated=%ld immediate=%ld from=%.1f mid=%.1f alpha=%.2f", m.animated, m.immediate,
                      m.from, m.midX, m.midAlpha)
        #else
        return ""
        #endif
    }

    /// Accessory buttons put in the toolbar, built when first shown.
    private var accessoryButtons: [ChromeLayout.Accessory: UIButton] = [:]
    /// Actions for accessories (zoom window, ruler, time keeper, recordings). Nil keeps them disabled.
    private var accessoryActions: [ChromeLayout.Accessory: () -> Void] = [:]
    /// `Toolbar Customization` in More Tools and the Accessories menu; nil disables those items.
    var onToolbarCustomization: (() -> Void)?
    private var currentTool: ToolState.Tool = .pen
    var textButton: UIButton? { itemButtons[.text] }
    var imageButton: UIButton? { itemButtons[.image] }
    func button(for item: EditorToolbar.Item) -> UIButton? { itemButtons[item] }
    let tabRow = UIView()
    let toolRow = UIView()
    private let centerTools = UIStackView()
    private let leftGroup = UIStackView()
    private let rightGroup = UIStackView()
    private(set) var isReadOnlyMode = false

    init(onAddPage: @escaping () -> Void, onSidebar: @escaping () -> Void, onEditingMode: @escaping () -> Void) {
        // The glyphs fill about 21 to 23 pt of a 24 pt box. Sidebar 20 x 18 -> 22 x 20, search 18.5 x 19 ->
        // 20 x 20, Add Page 17 x 21 -> 18 x 22 at 19 pt; the point sizes below draw these boxes.
        sidebarButton = ChromeButton.make(symbol: "sidebar", id: "editor.sidebar", label: "Sidebar", pointSize: 21,
                                          canvas: true, action: onSidebar)
        searchButton = ChromeButton.make(symbol: "search", id: "editor.search", label: "Search", pointSize: 20.5,
                                         canvas: true)
        searchButton.isEnabled = false
        editingModeButton = ChromeButton.make(symbol: "editingMode", id: "editor.editingMode",
                                              label: "Editing Mode", canvas: true, action: onEditingMode)
        addPageButton = ChromeButton.make(symbol: "addPage", id: "editor.addPage", label: "Add Page", pointSize: 20,
                                          canvas: true, action: onAddPage)
        // Target boxes: share 19 x 19 pt, More 22 x 22 pt. The sizes
        // above were set for SF Symbols; Nib's share icon drew 12 x 15 at 15 pt
        // and More 19 x 19 at 18 pt. At 19 and 21 they draw 15 x 19 and 22 x 22.
        shareButton = ChromeButton.make(symbol: "square.and.arrow.up", id: "editor.share", label: "Share", pointSize: 19)
        shareButton.showsMenuAsPrimaryAction = true
        // More opens Nib's own panel (`EditorViewController.showMorePanel`); a popover's
        // outside tap never reaches the page, so it needs no `menuHangsBelow` blocker.
        moreButton = ChromeButton.make(symbol: "ellipsis.circle", id: "editor.more", label: "More", pointSize: 21)
        (shareButton as? ChromeIconButton)?.menuHangsBelow = true
        tabBar = DocumentTabBar(saveBadge: saveBadge)
        moreToolsButton = ChromeButton.make(symbol: "chevron.down", id: "tool.moreTools", label: "More Tools",
                                            pointSize: 14)
        super.init(frame: .zero)
        build()
        setReadOnly(false)
        NotificationCenter.default.addObserver(self, selector: #selector(presentationChanged),
                                               name: PresentationCenter.didChange, object: nil)
        if isPresenting { refreshShownLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Read Only: the tool group and Add Page go, the tool row darkens, and Editing
    /// Mode shows a "Read Only" pill.
    /// Entering Read Only used to jump the icons on its left around: the button used to become the pill itself (a
    /// title and wider insets in its configuration, laid out inside a cross-dissolve), so its glyph slid 4 pt right
    /// and the old picture of the button stretched while the stack widened it; leaving waited 0.16 s before the pill
    /// shrank back. Now the button keeps its 36 pt and its glyph never moves: the pill is a view of its own behind it
    /// that grows to the right while "Read Only" fades in beside the glyph (nothing sits to its right in the left
    /// group, and the tools it would reach are fading). Everything changes together, one `toolSelect` (0.21 s) on
    /// `pageShift` like the tool row's tile, the same both ways: tools and Add Page fade and shrink to 85 %
    /// in place, each around its own centre, and come back the same way; nothing else moves.
    func setReadOnly(_ on: Bool, animated: Bool = false) {
        let animate = animated && window != nil && !UIAccessibility.isReduceMotionEnabled && on != isReadOnlyMode
        isReadOnlyMode = on
        editingModeButton.accessibilityValue = on ? "Read Only" : "Editing"
        let fading = readOnlyFading
        readOnlyAnimator?.stopAnimation(true)
        readOnlyAnimator = nil
        readOnlyTitleAnimator?.stopAnimation(true)
        readOnlyTitleAnimator = nil
        guard animate else {
            for v in fading { v.alpha = 1; v.transform = .identity }
            centerTools.isHidden = on
            addPageButton.isHidden = on || barFolds.contains(.addPage)
            applyRowColors()
            applyReadOnlyPill(on)
            return
        }
        // From where things show now (a quick second tap turns the change around mid-way).
        if !on, centerTools.isHidden || addPageButton.isHidden {
            for v in fading { v.alpha = 0; v.transform = Self.readOnlyShrink }
            centerTools.isHidden = false
            addPageButton.isHidden = barFolds.contains(.addPage)
        }
        toolRow.layoutIfNeeded()
        let a = UIViewPropertyAnimator(duration: NibMotion.toolSelect, timingParameters: NibMotion.pageShift.timing)
        a.isUserInteractionEnabled = true
        a.addAnimations { [self] in
            for v in fading { v.alpha = on ? 0 : 1; v.transform = on ? Self.readOnlyShrink : .identity }
            applyRowColors()
            applyReadOnlyPill(on, title: false)
            toolRow.layoutIfNeeded()
        }
        a.addCompletion { [weak self] position in
            guard let self, position == .end, isReadOnlyMode == on else { return }
            if on {
                centerTools.isHidden = true
                addPageButton.isHidden = true
                for v in fading { v.alpha = 1; v.transform = .identity }
            }
            readOnlyAnimator = nil
        }
        readOnlyAnimator = a
        a.startAnimation()
        // The title shows only while the tools are mostly gone, so it never sits over a fading tool (in a narrow row
        // the pill reaches the Lasso): in over the second half of entering, out over the first half of leaving.
        let label = readOnlyLabel
        // The phone companion's reader reads by default: no "Read Only" title over its row.
        let titled = on && !PhoneCompanion.notebookReader
        let t = UIViewPropertyAnimator(duration: NibMotion.toolSelect / 2, curve: .easeOut) { label.alpha = titled ? 1 : 0 }
        readOnlyTitleAnimator = t
        if on { t.startAnimation(afterDelay: NibMotion.toolSelect / 2) } else { t.startAnimation() }
    }

    /// The reader's Edit button: shown or not, and its word ("Edit" while reading, "Done" while editing).
    func setReaderEditing(_ editing: Bool, shown: Bool) {
        if readerEditButton.isHidden == shown {
            // The phone row folds a tool for it (`layoutPhoneRow`): fold again at this width too.
            foldCheckedWidth = -1
            setNeedsLayout()
        }
        readerEditButton.isHidden = !shown
        readerEditButton.configuration?.titleLineBreakMode = .byClipping
        var title = AttributedString(editing ? "Done" : "Edit")
        title.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: editing ? .semibold : .regular)
        readerEditButton.configuration?.attributedTitle = title
        readerEditButton.accessibilityLabel = editing ? "Done" : "Edit"
        readerEditButton.accessibilityHint = editing ? "Back to reading." : "Shows the tools and undo."
    }

    /// What fades out in Read Only: each tool row button (around its own centre, so none slides) and Add Page.
    private var readOnlyFading: [UIView] { centerTools.arrangedSubviews + [addPageButton] }
    private static let readOnlyShrink = CGAffineTransform(scaleX: 0.85, y: 0.85)
    private var readOnlyAnimator: UIViewPropertyAnimator?
    private var readOnlyTitleAnimator: UIViewPropertyAnimator?
    /// The "Read Only" pill behind Editing Mode (it grows to the right from the button's 36 pt) and its title beside
    /// the button's glyph. A tap on the title toggles like a tap on the button, as on the old pill.
    private let readOnlyPill = UIView()
    private let readOnlyLabel = UILabel()
    private var readOnlyPillWidth: NSLayoutConstraint?

    private func buildReadOnlyPill() {
        let pill = readOnlyPill, label = readOnlyLabel
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.backgroundColor = EditorPalette.barFill
        pill.layer.cornerRadius = 10
        pill.layer.cornerCurve = .continuous
        pill.isUserInteractionEnabled = false
        pill.isAccessibilityElement = false
        pill.alpha = 0
        toolRow.insertSubview(pill, belowSubview: leftGroup)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = "Read Only"
        label.font = .systemFont(ofSize: 17, weight: .regular)
        label.textColor = EditorPalette.icon
        label.isAccessibilityElement = false
        label.alpha = 0
        label.isUserInteractionEnabled = true
        label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(readOnlyLabelTapped)))
        toolRow.addSubview(label)
        let width = pill.widthAnchor.constraint(equalToConstant: 36)
        readOnlyPillWidth = width
        NSLayoutConstraint.activate([
            width,
            pill.leadingAnchor.constraint(equalTo: editingModeButton.leadingAnchor),
            pill.centerYAnchor.constraint(equalTo: editingModeButton.centerYAnchor),
            pill.heightAnchor.constraint(equalTo: editingModeButton.heightAnchor),
            // The glyph's 24 pt canvas is centred in the 36 pt button, so the title starts 6 pt after it, as before.
            label.leadingAnchor.constraint(equalTo: editingModeButton.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: editingModeButton.centerYAnchor),
        ])
    }

    @objc private func readOnlyLabelTapped() {
        guard isReadOnlyMode, editingModeButton.isEnabled else { return }
        editingModeButton.sendActions(for: .primaryActionTriggered)
    }

    /// The pill and its title shown or not (12 pt after the title, as the old pill's trailing inset).
    private func applyReadOnlyPill(_ on: Bool, title: Bool = true) {
        // iPhone: Editing Mode is not in the bar (Read Only is a switch in More), so neither is its pill.
        let on = on && !PhoneLayout.isOn
        readOnlyPillWidth?.constant = on ? 36 + readOnlyLabel.intrinsicContentSize.width + 12 : 36
        readOnlyPill.alpha = on ? 1 : 0
        if title { readOnlyLabel.alpha = on ? 1 : 0 }
        readOnlyLabel.isUserInteractionEnabled = on
    }

    /// The bar in light mode. The bar follows the window's appearance (the material, dark icons
    /// on light), so this sets the light or dark style on the bar and on a tool row docked at the bottom
    /// (its host view is held dark). Hosts set it from their appearance; joining a window sets it too, so
    /// a new editor (every tab switch) never shows one frame in the wrong style.
    var lightChrome = false {
        didSet {
            guard lightChrome != oldValue else { return }
            let style: UIUserInterfaceStyle = lightChrome ? .light : .dark
            for v in [self, toolRow, bottomBackdrop] as [UIView] { v.overrideUserInterfaceStyle = style }
        }
    }

    /// The material sits behind both rows (and the status bar above them); the rows are clear on it.
    private let barBackground = ChromeBarBackground()

    private func applyRowColors() {
        // Read Only darkens the tool row only in the opaque fallback (`EditorPalette.readOnlyToolRow`).
        let opaque = barBackground.isOpaqueFallback || bottomBackdrop.isOpaqueFallback
        toolRow.backgroundColor = isReadOnlyMode && opaque ? EditorPalette.readOnlyToolRow : .clear
        tabBar.rowColor = EditorPalette.barSolid
        tabBar.activeColor = EditorPalette.tabActive
    }

    private func build() {
        barBackground.frame = bounds
        barBackground.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(barBackground)
        barBackground.onFallbackChange = { [weak self] in self?.applyRowColors() }
        for v in [tabRow, toolRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        toolRow.backgroundColor = .clear
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabRow.addSubview(tabBar)

        // Tool row: the tool group in the centre (EditorToolbar), page actions on the right.
        let center = centerTools
        center.axis = .horizontal
        center.alignment = .center
        center.spacing = 4
        for item in EditorToolbar.Item.allCases {
            let button = ChromeButton.make(symbol: Self.symbol(item), id: item.identifier, label: item.title,
                                           pointSize: Self.glyphPointSize(item), canvas: true) { [weak self] in self?.tapped(item) }
            // 46 wide, down to 34 when the window is too narrow (Split View, Stage
            // Manager) so the tools never run into the left and right groups.
            button.translatesAutoresizingMaskIntoConstraints = false
            let wide: CGFloat = item == .accessories ? 53 : item == .record ? 37 : item == .lasso ? 47 : 46
            let width = button.widthAnchor.constraint(equalToConstant: wide)
            // Above the button's content hugging (250), below required: it gives way only when the
            // row has no room left even after the group moved off centre.
            width.priority = UILayoutPriority(740)
            NSLayoutConstraint.activate([width, button.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
                                         button.heightAnchor.constraint(equalToConstant: item.isTool ? 44 : 36)])
            if item == .accessories, let b = button as? ChromeIconButton {
                // The chevron is 10 x 6, 4.5 pt after the glyph's drawn
                // edge; at 10 pt with a 3 pt gap Nib's was 8.5 x 4.5, 8.5 after (the 22 pt glyph's canvas adds
                // about 4 pt of margin). 12 pt with -2.5 measured 10 x 5.5 from the glyph's 4.5 pt.
                b.chevronSize = 12
                b.chevronGap = -2.5
                b.showsChevron = true
            }
            // Laser's 27 pt glyph sits on a 34 pt canvas, so with the 4.5 pt gap and the chevron the
            // selected image was 47 wide and widened its 46 pt button, moving the whole row 2 pt
            // (testStableControls). 1.5 keeps it at 44 (about 7 pt from the drawn glyph to the chevron).
            if item.hasOptionsChevron { (button as? ChromeIconButton)?.chevronGap = item == .laser ? 1.5 : Self.chevronGap }
            toolWidths[item] = wide
            // Hover (the Mac): the 36 pt tile the selected tool sits on, not the 46 x 44 button (`HoverShape`).
            let tile = HoverShape.Size.toolTile
            PointerChrome.setShape(.inset(dx: max(0, (wide - tile) / 2), dy: item.isTool ? 4 : 0, corner: 10), on: button)
            if item.isTool, let b = button as? ChromeIconButton {
                b.selectionChevron = item.hasOptionsChevron
                b.selectionInsets = Self.tileInsets(wide: wide, chevron: item.hasOptionsChevron)
                b.colorTile = true
                // The selected tool sits on a 36 x 36 tile (#C8D3DF) inside its 46 x 44 button.
                var c = button.configuration
                c?.background.backgroundInsets = Self.tileInsets(wide: wide, chevron: false)
                c?.background.cornerRadius = 10
                button.configuration = c
            }
            itemButtons[item] = button
        }
        moreToolsButton.toolTip = "More Tools"
        // A popover under the button, not a native menu, which
        // opened over the tool row and covered its own button; a second tap closes it.
        moreToolsButton.addAction(UIAction { [weak self] _ in self?.showMoreTools() }, for: .primaryActionTriggered)
        ChromeButton.size(moreToolsButton, 37, 36)
        moreToolsButton.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseForegroundColor = EditorPalette.icon
            c?.background.backgroundColor = b.isHighlighted ? EditorPalette.roundButtonPressed : EditorPalette.roundButton
            c?.background.cornerRadius = 18
            b.configuration = c
        }
        rebuildCenter()
        // The Accessories popover; a caller can still give it a menu (setMenu).
        actions[.accessories] = { [weak self] in self?.showAccessories() }
        refreshEnabled()
        sidebarButton.toolTip = EditorShortcut.tooltip("Sidebar", for: .toggleSidebar)
        editingModeButton.toolTip = "Editing Mode"
        addPageButton.toolTip = EditorShortcut.tooltip("Add Page", for: .newPage)
        shareButton.toolTip = "Share and Export"
        moreButton.toolTip = "More"
        // The left group: Sidebar, Search, Editing Mode.
        let left = leftGroup
        // Page Text (handwriting read out) is gone; handwriting is found with Search,
        // in the library and in documents.
        [sidebarButton, searchButton, editingModeButton].forEach(left.addArrangedSubview)
        left.spacing = 8
        ChromeButton.size(sidebarButton, 36, 36)
        ChromeButton.size(searchButton, 36, 36)
        // iPhone (`PhoneChrome`): no room for Editing Mode in the one bottom row; Read Only is a switch in More.
        editingModeButton.isHidden = PhoneLayout.isOn
        editingModeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([editingModeButton.heightAnchor.constraint(equalToConstant: 36),
                                     editingModeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 36)])
        let right = rightGroup
        [readerEditButton, addPageButton, shareButton, moreButton].forEach(right.addArrangedSubview)
        readerEditButton.translatesAutoresizingMaskIntoConstraints = false
        readerEditButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        readerEditButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        setReaderEditing(false, shown: false)
        right.spacing = 8
        ChromeButton.size(addPageButton, 36, 36)
        ChromeButton.size(shareButton, 36, 36)
        ChromeButton.size(moreButton, 36, 36)
        for v in [left, center, right] {
            v.translatesAutoresizingMaskIntoConstraints = false
            toolRow.addSubview(v)
        }
        buildReadOnlyPill()
        let line = toolRowHairline
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = EditorPalette.toolRowHairline
        line.isUserInteractionEnabled = false
        toolRow.addSubview(line)
        hairlineBelow = [line.topAnchor.constraint(equalTo: toolRow.bottomAnchor)]
        hairlineAbove = [line.bottomAnchor.constraint(equalTo: toolRow.topAnchor)]
        let lineHeight = line.heightAnchor.constraint(equalToConstant: 1)
        DisplayPixel.hairline(lineHeight, of: line)
        NSLayoutConstraint.activate(hairlineBelow + [
            line.leadingAnchor.constraint(equalTo: toolRow.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: toolRow.trailingAnchor),
            lineHeight,
        ])

        let centerX = center.centerXAnchor.constraint(equalTo: toolRow.centerXAnchor, constant: -3).withPriority(UILayoutPriority(700))
        centerToolsX = centerX
        dockTop = [
            toolRow.topAnchor.constraint(equalTo: tabRow.bottomAnchor),
            toolRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolRow.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(dockTop + [
            tabRowTop,
            tabRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            tabRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabRow.heightAnchor.constraint(equalToConstant: MacTitleBar.tabRowHeight),
            toolRow.heightAnchor.constraint(equalToConstant: 44),

            tabBar.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: tabRow.trailingAnchor),
            tabBar.topAnchor.constraint(equalTo: tabRow.topAnchor),
            tabBar.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor),

            // The tool group sits 3 pt left of the row's centre.
            centerX,
            center.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            center.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -8),
            center.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
            left.leadingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            left.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: toolRow.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            right.centerYAnchor.constraint(equalTo: toolRow.centerYAnchor),
        ])
    }

    /// The tool buttons' preferred widths (46, Lasso 47), for the selected tile's insets.
    private var toolWidths: [EditorToolbar.Item: CGFloat] = [:]
    /// A selected Lasso or Laser with its chevron sits on a
    /// 45.5 x 36 tile, the icon 5 pt and the chevron 6 pt in from its edges, 4.5 pt apart. Nib's 36 pt
    /// tile left the chevron touching the right edge.
    static let chevronTileWidth: CGFloat = 45.5
    static let plainTileWidth: CGFloat = 36
    static let chevronGap: CGFloat = 4.5

    /// The selected tile's insets in a tool button `wide` points wide: 36 pt, or 45.5 with a chevron.
    static func tileInsets(wide: CGFloat, chevron: Bool) -> NSDirectionalEdgeInsets {
        let dx = max(0, (wide - (chevron ? chevronTileWidth : plainTileWidth)) / 2)
        return NSDirectionalEdgeInsets(top: 4, leading: dx, bottom: 4, trailing: dx)
    }

    // MARK: Height

    /// The tab row starts 24 pt from the top of a full-screen window, just under the status bar's
    /// text (tab row 24 to 70 pt, tool row 70 to 114). The top safe
    /// area on iPadOS 26 and later is 32 pt (it also makes room for the window controls), which put
    /// Nib's rows 8 pt lower. In a window (Stage Manager, Split View), or with the
    /// status bar hidden, the rows keep the whole safe area.
    static let fullScreenTabRowTop: CGFloat = 24
    private lazy var tabRowTop = tabRow.topAnchor.constraint(equalTo: topAnchor, constant: 0)

    private func updateTabRowTop() {
        let safe = safeAreaInsets.top
        var top = safe
        if let window, let scene = window.windowScene, window.bounds.size == scene.screen.bounds.size,
           let bar = scene.statusBarManager, !bar.isStatusBarHidden, bar.statusBarFrame.height > 0,
           // iPhone: the top safe area holds the Dynamic Island or notch; the rows stay under all of it.
           !PhoneLayout.isOn {
            top = min(safe, Self.fullScreenTabRowTop)
        }
        if MacTitleBar.isOn { top = 0 } // Mac: the tab row is the title bar row (`MacTitleBar`)
        if tabRowTop.constant != top { tabRowTop.constant = top }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateTabRowTop()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateTabRowTop()
        if let window { lightChrome = window.traitCollection.userInterfaceStyle == .light }
        toolRowShownAt = window == nil ? .infinity : CACurrentMediaTime()
        if window == nil { finishLaserMotion() }
    }

    // MARK: Tool Position

    /// A 1 px line between the tool row and the page. It hangs just outside
    /// the row: under it at the top, over it when the row docks at the bottom.
    private let toolRowHairline = UIView()
    private var hairlineBelow: [NSLayoutConstraint] = []
    private var hairlineAbove: [NSLayoutConstraint] = []
    private var dockTop: [NSLayoutConstraint] = []
    private var dockBottom: [NSLayoutConstraint] = []
    /// The bar's material (or opaque fallback) behind a bottom tool row, down through the home indicator area.
    private let bottomBackdrop = ChromeBarBackground()
    private(set) var toolsAtBottom = false

    /// `Tool Position` Bottom: the tool row leaves the top bar and docks at the bottom of `host`
    /// (above the home indicator); the tab row stays at the top. False puts it back under the tabs.
    func setToolsAtBottom(_ on: Bool, in host: UIView) {
        guard on != toolsAtBottom else { return }
        toolsAtBottom = on
        NSLayoutConstraint.deactivate(dockTop + dockBottom)
        toolRow.removeFromSuperview()
        bottomBackdrop.removeFromSuperview()
        if on {
            bottomBackdrop.translatesAutoresizingMaskIntoConstraints = false
            bottomBackdrop.onFallbackChange = { [weak self] in self?.applyRowColors() }
            host.addSubview(bottomBackdrop)
            host.addSubview(toolRow)
            dockBottom = [
                toolRow.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                toolRow.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                toolRow.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor),
                bottomBackdrop.topAnchor.constraint(equalTo: toolRow.topAnchor),
                bottomBackdrop.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                bottomBackdrop.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                bottomBackdrop.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                tabRow.bottomAnchor.constraint(equalTo: bottomAnchor),
            ]
            NSLayoutConstraint.activate(dockBottom)
        } else {
            addSubview(toolRow)
            dockTop = [
                toolRow.topAnchor.constraint(equalTo: tabRow.bottomAnchor),
                toolRow.leadingAnchor.constraint(equalTo: leadingAnchor),
                toolRow.trailingAnchor.constraint(equalTo: trailingAnchor),
                toolRow.bottomAnchor.constraint(equalTo: bottomAnchor),
            ]
            NSLayoutConstraint.activate(dockTop)
        }
        NSLayoutConstraint.deactivate(on ? hairlineBelow : hairlineAbove)
        NSLayoutConstraint.activate(on ? hairlineAbove : hairlineBelow)
        foldCheckedWidth = -1
        setNeedsLayout()
    }

    /// The tool row icon (Design/Icons/manifest.tsv), the same name Settings' toolbar rows use.
    static func symbol(_ item: EditorToolbar.Item) -> String { item.symbol }

    /// Each glyph's drawn box at 19 pt was 1 to 7 pt smaller than its target box, by a different
    /// factor per icon, so each gets the point size that draws the target (19 x target / drawn). Writing
    /// keeps 19 (its glyph follows the current pen). The glyphs scale with the point size
    /// (`NibIcon.glyph`); the 36 pt selected tile and the button widths stay.
    static func glyphPointSize(_ item: EditorToolbar.Item) -> CGFloat {
        switch item {
        case .lasso: 21          // 18 x 20 -> 21 x 21
        case .writing: 19
        case .eraser: 23         // 17.5 x 17 -> 21 x 20.5
        case .text: 22           // 19 x 19 -> 23 x 21 (a different drawing: 22 x 22 is within 1 pt)
        case .element: 20.5      // 20 x 20.5 -> 22 x 22
        case .image: 21          // 20 x 18 -> 22 x 20
        case .shapes: 21.5       // 19 x 18.5 -> 21.5 x 21
        case .stickyNote: 20     // 19 x 19 -> 20 x 20
        case .laser: 27          // 16.5 x 16.5 -> 23.5 x 23.5
        case .record: 22         // 14 x 20 -> 18 x 22 (a narrower drawing: 16 x 23)
        case .accessories: 22    // 17.5 x 17.5 -> 20.5 x 20
        }
    }

    /// The shortcut behind a tool row button, for its tooltip.
    private static func shortcutAction(_ item: EditorToolbar.Item) -> EditorShortcut.Action? {
        switch item {
        case .lasso: .lasso
        case .writing: .pen
        case .eraser: .eraser
        case .text: .text
        case .image: .image
        default: nil
        }
    }

    // MARK: Hooks for other features

    /// Gives a tool row button its action and enables it (Text, Shapes, Element, Sticky Note,
    /// Laser Pointer, Record, Accessories). Nil disables it again. One-shot tools call
    /// `EditorViewController.oneShotToolFinished()` after their single use.
    func setAction(_ action: (() -> Void)?, for item: EditorToolbar.Item) {
        actions[item] = action
        refreshEnabled()
    }

    /// Gives a tool row button a menu that opens on tap (Image's Insert from, Accessories).
    func setMenu(_ menu: UIMenu?, for item: EditorToolbar.Item) {
        menus[item] = menu
        let button = itemButtons[item]
        button?.menu = menu
        button?.showsMenuAsPrimaryAction = menu != nil
        refreshEnabled()
    }

    /// The action of an accessory in the toolbar and in the Accessories menu.
    func setAccessoryAction(_ action: (() -> Void)?, for accessory: ChromeLayout.Accessory) {
        accessoryActions[accessory] = action
        if let b = accessoryButtons[accessory] { configureAccessory(b, accessory) }
    }

    /// Accessories and More Tools hang from their button: under it with the tool row at the top, over it with
    /// `Tool Position` Bottom (an up arrow there left the popover 4 pt tall, with no rows).
    private var barPopoverArrows: UIPopoverArrowDirection { toolsAtBottom ? .down : .up }

    /// The Accessories popover under the button: the rows live once their actions
    /// are set, `Toolbar Customization` once `onToolbarCustomization` is set.
    private func showAccessories() {
        guard let button = itemButtons[.accessories], let host = hostViewController() else { return }
        if PopoverToggle.closesInstead(from: button) { return }
        let rows = ChromeLayout.Accessory.allCases.filter { InkInputMode.policy.shows($0) }.map { a in
            AccessoriesPanel.Row(title: a.title, symbol: Self.symbol(a), action: accessoryActions[a])
        }
        let panel = AccessoriesPanel(rows: rows, onCustomize: onToolbarCustomization)
        var top = host
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let nav = PopoverPage.popover(panel, from: button, style: overrideUserInterfaceStyle == .unspecified
                                          ? traitCollection.userInterfaceStyle : overrideUserInterfaceStyle,
                                      arrows: barPopoverArrows)
        // Hangs from the button with its arrow, over the sub-bar if need be. The
        // sub-bar clearance had moved it below the sub-bar, which left it floating.
        nav.popoverPresentationController?.sourceRect = button.bounds
        PopoverMotion.present(nav, on: top)
    }

    private func hostViewController() -> UIViewController? {
        var r: UIResponder? = self
        while let next = r?.next {
            if let vc = next as? UIViewController { return vc }
            r = next
        }
        return nil
    }

    static func symbol(_ a: ChromeLayout.Accessory) -> String {
        switch a {
        case .showRecordings: "audio"
        case .zoomWindow: "rectangle.and.text.magnifyingglass"
        case .ruler: "ruler"
        case .timeKeeper: "timer"
        }
    }

    private func accessoryButton(_ a: ChromeLayout.Accessory) -> UIButton {
        if let b = accessoryButtons[a] { return b }
        let b = ChromeButton.make(symbol: Self.symbol(a), id: "accessory.\(a.rawValue)", label: a.title) { [weak self] in
            self?.accessoryActions[a]?()
        }
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 41).withPriority(UILayoutPriority(740)),
                                     b.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
                                     b.heightAnchor.constraint(equalToConstant: 36)])
        configureAccessory(b, a)
        accessoryButtons[a] = b
        return b
    }

    private func configureAccessory(_ b: UIButton, _ a: ChromeLayout.Accessory) {
        let ready = accessoryActions[a] != nil
        b.isEnabled = ready
        b.toolTip = ready ? a.title : "\(a.title): not available yet"
        b.accessibilityHint = ready ? nil : "Not available yet"
    }

    private func hasHandler(_ item: EditorToolbar.Item) -> Bool {
        [.lasso, .writing, .eraser].contains(item) || actions[item] != nil || menus[item] != nil
    }

    private func tapped(_ item: EditorToolbar.Item) {
        if EditorToolbar.overflowed(layout: shownLayout, overflow: overflow).contains(item) { noteOverflowUse(item) }
        if let action = actions[item] { return action() }
        if menus[item] == nil { onTool?(item) }
    }

    /// Enabled when the button has something to do; the object tools also need an editable notebook.
    /// A button whose feature is not built yet stays visible, disabled, with a tooltip that says so.
    private func refreshEnabled() {
        for (item, button) in itemButtons {
            let ready = hasHandler(item)
            let needsEditing = ![.lasso, .writing, .eraser, .accessories].contains(item)
            button.isEnabled = ready && (isEditable || !needsEditing)
            let name = EditorShortcut.tooltip(item.title, for: Self.shortcutAction(item))
            button.toolTip = ready ? name : "\(item.title): not available yet"
            button.accessibilityHint = ready ? nil : "Not available yet"
        }
        if let lasso = itemButtons[.lasso], lasso.isSelected { lasso.accessibilityHint = "Tap again for lasso options" }
    }

    // MARK: Folding

    override func layoutSubviews() {
        updateTabRowTop()
        super.layoutSubviews()
        // Room between the left and right groups; Sticky Note and Laser Pointer fold into More Tools
        // when the full group does not fit (portrait, Split View).
        let row = toolRow.bounds.width > 0 ? toolRow.bounds.width : bounds.width
        guard row > 0, row != foldCheckedWidth else { return }
        foldCheckedWidth = row
        // Fitting widths, not frames: the groups' own layout runs after this pass.
        let fit = { (v: UIView) in v.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width }
        let inner = row - toolRow.safeAreaInsets.left - toolRow.safeAreaInsets.right
        if PhoneLayout.isOn { return layoutPhoneRow() }
        // The narrow bar: what does not fit even with every tool folded leaves the bar (nothing in wider rows).
        let bar = EditorToolbar.barFolds(row: Double(inner), layout: shownLayout, pageActions: foldsPageActions)
        let barChanged = bar != barFolds
        if barChanged {
            barFolds = bar
            searchButton.isHidden = bar.contains(.search)
            shareButton.isHidden = bar.contains(.share)
            addPageButton.isHidden = isReadOnlyMode || bar.contains(.addPage)
        }
        let available = Double(inner - 4 - 10 - fit(leftGroup) - fit(rightGroup) - 16)
        let n = EditorToolbar.overflowCount(available: available, layout: shownLayout, lastOverflow: lastOverflow, bar: bar)
        if n != overflow || barChanged {
            overflow = n
            rebuildCenter()
        }
    }

    /// iPhone (`PhoneChrome`): a fixed row whatever its width: Sidebar and Search, Lasso, Text, Image and More Tools
    /// (every other tool, Record and the accessories), Share and More (Add Page). No tool moves in or out with use.
    private func layoutPhoneRow() {
        let bar = PhoneChrome.barFolds
        let barChanged = bar != barFolds
        if barChanged {
            barFolds = bar
            searchButton.isHidden = false
            shareButton.isHidden = false
            addPageButton.isHidden = true
        }
        var n = PhoneChrome.overflow(shownLayout)
        // The reader's Edit or Done (`PhoneCompanion.notebookReader`) keeps its word whole: while it shows, Image folds
        // into More Tools too (on an iPhone 18 Pro, "Done" lost its "e" between More Tools and Share).
        if !readerEditButton.isHidden { n = min(shownLayout.tools.count, n + 1) }
        if n != overflow || barChanged {
            overflow = n
            rebuildCenter()
        }
    }

    /// A bottom tool row is laid out by the editor's view, not this one: it asks again when it resizes.
    func toolRowDidLayout() { setNeedsLayout() }

    private func rebuildCenter() {
        centerTools.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let shown = Set(shownLayout.tools)
        for item in EditorToolbar.Item.allCases where item.isTool && item != .lasso {
            itemButtons[item]?.isHidden = !shown.contains(item)
        }
        // Gaps: 8 pt across the divider after Lasso, 16 pt across the one
        // before Record, 13 pt between Record and Accessories, 4 pt elsewhere.
        var dividers = 0
        var previous: UIView?
        let lastOverflow = PhoneLayout.isOn ? nil : self.lastOverflow
        let slots = EditorToolbar.slots(layout: shownLayout, overflow: overflow, lastOverflow: lastOverflow, bar: barFolds)
        for slot in slots {
            let view: UIView?
            switch slot {
            case .item(let item):
                view = itemButtons[item]
                view?.isHidden = false
            case .divider:
                let d = ChromeButton.divider(faint: true)
                let half = CGFloat(EditorToolbar.dividerHalfGap(index: dividers, in: slots))
                if let previous { centerTools.setCustomSpacing(half, after: previous) }
                centerTools.addArrangedSubview(d)
                centerTools.setCustomSpacing(half, after: d)
                dividers += 1
                previous = d
                continue
            case .moreTools: view = moreToolsButton
            case .accessory(let a): view = accessoryButton(a)
            }
            guard let view else { continue }
            centerTools.addArrangedSubview(view)
            if case .item(.record) = slot { centerTools.setCustomSpacing(13, after: view) }
            previous = view
        }
    }

    private func noteOverflowUse(_ item: EditorToolbar.Item) {
        guard lastOverflow != item else { return }
        lastOverflow = item
        if overflow > 0 { rebuildCenter() }
    }

    /// `More Tools`: a `Tools` popover with the folded tools (Sticky Notes and Laser
    /// Pointer in portrait), and `Toolbar Customization` in its own card.
    private func showMoreTools() {
        let button = moreToolsButton
        guard let host = hostViewController(), !PopoverToggle.closesInstead(from: button) else { return }
        let rowFolds = EditorToolbar.foldsRowItems(layout: shownLayout, bar: barFolds)
        let folded = overflow > 0 ? EditorToolbar.overflowed(layout: shownLayout, overflow: overflow)
            : rowFolds ? [] : EditorToolbar.overflowItems.filter { InkInputMode.policy.shows($0) }
        var rows: [AccessoriesPanel.Row] = []
        if PhoneLayout.isOn, let options = onLassoOptions {
            rows.append(AccessoriesPanel.Row(title: "Lasso Options", symbol: Self.symbol(.lasso), action: options))
        }
        rows += folded.map { item in
            AccessoriesPanel.Row(title: item.overflowTitle, symbol: Self.symbol(item),
                                 action: itemButtons[item]?.isEnabled == true ? { [weak self] in
                guard let self else { return }
                noteOverflowUse(item)
                if let action = actions[item] { action() } else if menus[item] == nil { onTool?(item) }
            } : nil)
        }
        // The narrow bar: Record and the Accessories popover's rows when they left the row.
        if shownLayout.showsRecord, barFolds.contains(.record) {
            rows.append(AccessoriesPanel.Row(title: EditorToolbar.Item.record.title, symbol: Self.symbol(.record),
                                             action: actions[.record]))
        }
        if barFolds.contains(.accessories) {
            rows += ChromeLayout.Accessory.allCases.filter { InkInputMode.policy.shows($0) }.map { a in
                AccessoriesPanel.Row(title: a.title, symbol: Self.symbol(a), action: accessoryActions[a])
            }
        }
        let checked = Set(folded.filter { $0 == activeItem }.map(\.overflowTitle))
        let panel = AccessoriesPanel(rows: rows, onCustomize: onToolbarCustomization, title: "Tools",
                                     idPrefix: "moreTools", checked: checked)
        var top = host
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let nav = PopoverPage.popover(panel, from: button, style: overrideUserInterfaceStyle == .unspecified
                                          ? traitCollection.userInterfaceStyle : overrideUserInterfaceStyle,
                                      arrows: barPopoverArrows)
        // Hangs from the button with its arrow, over the sub-bar if need be. The
        // sub-bar clearance had moved it below the sub-bar, which left it floating.
        nav.popoverPresentationController?.sourceRect = button.bounds
        PopoverMotion.present(nav, on: top)
    }

    /// The item shown selected: another feature's active tool, Text mode, or the `ToolState` tool. iPhone: the
    /// Lasso shows selected only while it is armed (fingers draw a lasso); otherwise fingers scroll and no tool is lit.
    var selectedItem: EditorToolbar.Item? {
        let item = activeItem ?? (isTextSelected ? .text : currentTool.toolbarItem)
        return PhoneLayout.isOn && item == .lasso && !phoneLassoArmed ? nil : item
    }

    /// iPhone: one finger draws a lasso (the Lasso was tapped). Set by the editor with the tools.
    var phoneLassoArmed = false

    /// iPhone: Lasso Options, a row of More Tools (a second tap on the Lasso puts the lasso away there).
    var onLassoOptions: (() -> Void)?

    /// The Writing
    /// button shows the current writing tool's icon, the pen type's for the pen (ball, fountain, brush), also
    /// while another tool is selected (the one Writing goes back to). The sizes keep the sub-bar's
    /// proportions, the pen at the 19 pt the group icon had.
    func update(writing tool: ToolState.Tool, penType: ToolState.PenType) {
        guard let sub = WritingTool(tool), let button = itemButtons[.writing] as? ChromeIconButton else { return }
        let symbol = tool == .pen ? penType.symbol : sub.symbol
        let size = Self.glyphPointSize(.writing) * ToolOptionsBar.subtoolGlyphSize(sub) / ToolOptionsBar.subtoolPointSize
        // Toolbar motion: the icon cross-fades with the options bar's own change (`subBarFade`).
        button.setSymbol(symbol, pointSize: size, fade: NibMotion.subBarFade)
        button.accessibilityHint = tool == .pen ? penType.title : sub.title
    }

    func update(tool: ToolState.Tool) {
        currentTool = tool
        let selected = selectedItem
        for (item, b) in itemButtons where item.isTool {
            let on = item == selected
            b.accessibilityValue = on ? "1" : "0"
            guard b.isSelected != on else { continue }
            // Toolbar motion: the old tool's tile and
            // colour icon fade out while the new one's fade in, in place (`NibMotion.toolSelect`, half way at
            // about 50 ms); it never slides. A dissolve, so it stays with Reduce Motion. A tap during one turns it
            // from where it shows. The selected Lasso and Laser show a chevron; a second
            // tap opens their options. It is part of the tile, so it fades with it.
            if let icon = b as? ChromeIconButton {
                icon.showsChevron = item.hasOptionsChevron && on
                icon.setSelected(on, duration: window == nil ? 0 : NibMotion.toolSelect)
            } else {
                b.isSelected = on
            }
        }
        refreshEnabled()
    }
}

/// The save status next to the notebook tab: nothing while saved, a dim "Saving" when work has
/// waited a while, red "Not saved" on failure. Tappable when there is something to explain.
final class SaveBadgeView: UIButton {
    private(set) var badge = SaveBadge.hidden
    private var notice: (short: String, detail: String)?
    private var noticeTask: Task<Void, Never>?
    /// Tapped while it has details (the badge's, or the notice's).
    var onTap: ((_ badge: SaveBadge, _ notice: String?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        config.imagePadding = 5
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12)
        config.background.cornerRadius = 8
        configuration = config
        accessibilityIdentifier = "editor.saveStatus"
        isHidden = true
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            onTap?(badge, notice?.detail)
        }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ badge: SaveBadge) {
        self.badge = badge
        render()
    }

    /// A short note that shows for a few seconds when the badge has nothing more important to say.
    func show(notice short: String, detail: String) {
        notice = (short, detail)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.notice = nil
            self?.render()
        }
        render()
    }

    private func render() {
        var config = configuration ?? .plain()
        let text: String?
        let tone: SaveBadge.Tone
        if let t = badge.text {
            text = t
            tone = badge.tone
        } else if let notice {
            text = notice.short
            tone = .warning
        } else {
            text = nil
            tone = .quiet
        }
        isHidden = text == nil
        let color: UIColor = switch tone {
        // Beside the active title on its raised segment (light or dark), so the title's grey.
        case .quiet: EditorPalette.tabText
        case .warning: UIColor.systemYellow
        case .error: UIColor(red: 1, green: 0.42, blue: 0.4, alpha: 1)
        }
        var title = AttributedString(text ?? "")
        title.font = .systemFont(ofSize: 13, weight: tone == .quiet ? .regular : .semibold)
        config.attributedTitle = title
        config.baseForegroundColor = color
        config.image = switch tone {
        case .quiet: nil
        case .warning: NibIcon.image("exclamationmark.triangle.fill")
        case .error: NibIcon.image("exclamationmark.circle.fill")
        }
        config.background.backgroundColor = tone == .error ? UIColor(red: 1, green: 0.25, blue: 0.2, alpha: 0.18) : .clear
        configuration = config
        let tappable = badge.text != nil ? badge.detail != nil : notice != nil
        isUserInteractionEnabled = tappable
        accessibilityLabel = text
        accessibilityHint = tappable ? "Shows details" : nil
    }
}

/// Undo and redo in their own floating capsule at the top left.
final class UndoCapsule: UIView {
    let undoButton: UIButton
    let redoButton: UIButton

    init(onUndo: @escaping () -> Void, onRedo: @escaping () -> Void) {
        undoButton = ChromeButton.make(symbol: "arrow.uturn.backward", id: "editor.undo", label: "Undo", pointSize: 17,
                                       action: onUndo)
        redoButton = ChromeButton.make(symbol: "arrow.uturn.forward", id: "editor.redo", label: "Redo", pointSize: 17,
                                       action: onRedo)
        undoButton.toolTip = EditorShortcut.tooltip("Undo", for: .undo)
        redoButton.toolTip = EditorShortcut.tooltip("Redo", for: .redo)
        super.init(frame: .zero)
        backgroundColor = EditorPalette.capsule
        // A 17.5 pt corner.
        layer.cornerRadius = 17.5
        layer.borderWidth = 1
        layer.borderColor = EditorPalette.capsuleBorder.resolvedColor(with: traitCollection).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = EditorPalette.capsuleBorder.resolvedColor(with: self.traitCollection).cgColor
        }
        let stack = UIStackView(arrangedSubviews: [undoButton, redoButton])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        ChromeButton.size(undoButton, 36, 37)
        ChromeButton.size(redoButton, 36, 37)
        addSubview(stack)
        NSLayoutConstraint.activate([
            // An 88 x 45 pill, 4 pt around the two 36 x 37 buttons.
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
    }
}

/// "2 of 5" in the bottom-left corner. It shows while the pages scroll and fades out shortly after they stop; it is never
/// on screen at rest.
final class PageNumberPill: UILabel {
    private static let edge = EditorPalette.dynamic(UIColor(white: 1, alpha: 0.22), light: UIColor(white: 0, alpha: 0.16))
    private var fadeTask: Task<Void, Never>?
    /// DEBUG `-NibPageNumberHold`: the pill stays up after it showed (for screenshots).
    private static let holdsForScreenshots: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-NibPageNumberHold")
        #else
        false
        #endif
    }()

    /// The pages moved: show the pill (when the setting is on), and fade it after a pause.
    func flash() {
        guard EditorPreferences.current.showsPageNumber else { return hideNow() }
        fadeTask?.cancel()
        if alpha < 1 { NibMotion.animate(NibMotion.control) { self.alpha = 1 } }
        if Self.holdsForScreenshots { return }
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            NibMotion.animate(NibMotion.fadeAway) { self.alpha = 0 }
        }
    }

    func hideNow() {
        fadeTask?.cancel()
        alpha = 0
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        textColor = EditorPalette.icon
        textAlignment = .center
        // Opaque with a hairline edge, so "1 of 3" reads on a dark or red cover too
        // (at 92% the cover's colour came through and the dark capsule vanished on deep reds).
        backgroundColor = EditorPalette.capsule
        layer.cornerRadius = 15
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.borderWidth = 0.5
        layer.borderColor = Self.edge.resolvedColor(with: traitCollection).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.layer.borderColor = Self.edge.resolvedColor(with: self.traitCollection).cgColor
        }
        alpha = 0
        accessibilityIdentifier = "editor.pageNumber"
        accessibilityLabel = "Page"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + 28, height: 30)
    }

    /// `label`: the page's label (import phase 4a), shown before the number.
    func update(current: Int, count: Int, label: String? = nil) {
        text = label.map { "\($0) (\(current + 1) of \(count))" } ?? "\(current + 1) of \(count)"
        accessibilityValue = text
    }
}


/// A menu that opens while a view controller of the button's own chain is first responder brings up the software
/// keyboard over the menu on iOS 26 (seen on an iPhone simulator). The controller lets go while the menu is open
/// and takes it back when the menu closes. Not on the Mac, whose menus never raise a keyboard.
@MainActor
enum MenuFocus {
    /// The first responder controller in `view`'s chain, which has resigned; nil when none was or it would not.
    static func release(from view: UIView) -> UIViewController? {
        guard !ProcessInfo.processInfo.isMacCatalystApp, !ProcessInfo.processInfo.isiOSAppOnMac else { return nil }
        var r: UIResponder? = view.next
        while let current = r {
            if let vc = current as? UIViewController, vc.isFirstResponder {
                return vc.resignFirstResponder() ? vc : nil
            }
            r = current.next
        }
        return nil
    }

    /// Gives `held` the focus back, only when nothing took it meanwhile (a menu item opened a field).
    static func restore(_ held: UIViewController?) {
        guard let held, let window = held.viewIfLoaded?.window, firstResponder(in: window) == nil else { return }
        held.becomeFirstResponder()
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for sub in view.subviews { if let r = firstResponder(in: sub) { return r } }
        return nil
    }
}

/// A plain button whose menu lets the editor's focus go while it is open (`MenuFocus`), and that can end text editing at
/// its touch: the phone companion's title menu (`PhoneCompanion.titleMenu`), which no keyboard may cover.
final class MenuFocusButton: UIButton {
    private weak var focusHolder: UIViewController?

    /// Text being typed (a text document, a Markdown note): the title menu is navigation, so the keyboard goes when the
    /// menu is asked for, before it opens; a tap in the text brings it back. A menu button sends no touch actions.
    var endsEditing = false

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        if endsEditing { window?.endEditing(true) }
        return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        // UIButton may not implement these; calling super then crashes (as in ChromeIconButton).
        if UIButton.instancesRespond(to: NSSelectorFromString("contextMenuInteraction:willDisplayMenuForConfiguration:animator:")) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        }
        // The editor's controller takes the focus when its text lets go (`endsEditing`; for its key commands),
        // so it is released now, and again a turn later.
        focusHolder = MenuFocus.release(from: self)
        DispatchQueue.main.async { [weak self] in
            guard let self, focusHolder == nil else { return }
            focusHolder = MenuFocus.release(from: self)
        }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        if UIButton.instancesRespond(to: NSSelectorFromString("contextMenuInteraction:willEndForConfiguration:animator:")) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        }
        let held = focusHolder
        focusHolder = nil
        if let animator { animator.addCompletion { MenuFocus.restore(held) } } else { MenuFocus.restore(held) }
    }
}
