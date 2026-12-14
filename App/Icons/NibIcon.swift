import SwiftUI
import UIKit

/// Nib's own icon set (Design/Icons): custom SF Symbols generated
/// into NibIcons.xcassets. A name is a manifest name
/// (Design/Icons/manifest.tsv), the line variant drawn for the unselected state; `<name>.fill` is the
/// solid variant for the selected state (same outer contour, so swapping does not move anything).
///
/// Names that are not in the set are SF Symbols on the keep-native list (chevrons, checkmark, xmark,
/// Apple hardware and services ...). They are drawn at `.light`, the SF weight whose stroke is closest
/// to the set's 1.25 unit hairline (measured on `circle` at 100 pt: light 6.3, Nib 6.6, regular 8.2).
///
/// Bold Text: every icon has bold stroke masters at Semibold and Bold, which the system picks when the
/// user turns Bold Text on. Other weights fall back to the hairline, so an explicit `.medium` or
/// `.semibold` at a call site is not needed and should not be passed for an icon.
enum NibIcon {
    /// True when `name` (or its line variant, for `x.fill`) is one of Nib's icons.
    nonisolated static func isIcon(_ name: String) -> Bool {
        NibIconNames.all.contains(name.hasSuffix(".fill") ? String(name.dropLast(5)) : name)
    }

    /// The solid (selected) variant's name.
    nonisolated static func solid(_ name: String) -> String { name.hasSuffix(".fill") ? name : name + ".fill" }

    /// `name`, or its solid variant when `selected`.
    nonisolated static func name(_ name: String, selected: Bool) -> String {
        selected && !keepsLineWhenSelected.contains(name) ? solid(name) : name
    }

    /// Icons whose solid variant reads as a different icon at toolbar size: selected, they keep the
    /// line art and the button's background shows the state. The solid
    /// sticky note was a dark block with a small fold; the selected sticky keeps its outline.
    nonisolated static let keepsLineWhenSelected: Set<String> = ["stickyNote"]

    /// The icon as a symbol image (scales with `configuration` like any SF Symbol), or the keep-native
    /// SF Symbol at the light weight.
    nonisolated static func image(_ name: String, configuration: UIImage.SymbolConfiguration? = nil) -> UIImage? {
        if isIcon(name) {
            return UIImage(named: name, in: .main, with: configuration)
        }
        return native(name, configuration: configuration)
    }

    /// The icon as a symbol image at `pointSize`.
    nonisolated static func image(_ name: String, pointSize: CGFloat, selected: Bool = false) -> UIImage? {
        image(self.name(name, selected: selected), configuration: UIImage.SymbolConfiguration(pointSize: pointSize))
    }

    /// A keep-native SF Symbol at the light weight (any weight in `configuration` is replaced).
    nonisolated static func native(_ name: String, configuration: UIImage.SymbolConfiguration? = nil) -> UIImage? {
        let light = UIImage.SymbolConfiguration(weight: .light)
        return UIImage(systemName: name, withConfiguration: configuration?.applying(light) ?? light)
    }

    /// The icon on its square 24 unit canvas (1.26 x `pointSize` per side) as a template image: the box
    /// the editor's old drawn glyphs had, for call sites whose layout uses the image's size. The canvas
    /// keeps the master's own position, so every icon sits on one centre and line and solid line up.
    static func glyph(_ name: String, pointSize: CGFloat = 19, selected: Bool = false,
                      traits: UITraitCollection = .current) -> UIImage? {
        let resolved = self.name(name, selected: selected)
        guard isIcon(resolved) else { return image(resolved, pointSize: pointSize) }
        let bold = traits.legibilityWeight == .bold
        let key = "\(resolved)@\(pointSize)\(bold ? "b" : "")" as NSString
        if let hit = glyphCache.object(forKey: key) { return hit }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize)
        guard let symbol = UIImage(named: resolved, in: .main, compatibleWith: UITraitCollection(legibilityWeight: bold ? .bold : .regular))?
            .applyingSymbolConfiguration(config) else { return nil }
        let side = (pointSize * 1.26).rounded()
        let unit = side / 24
        // The symbol's baseline sits 18.667 units down the canvas (as generated, the
        // canvas centre is the cap height's middle, cap height 0.7 x point size).
        let baselineY = 18.6667 * unit
        let top = baselineY - (symbol.size.height - (symbol.baselineOffsetFromBottom ?? 0))
        // The symbol's box starts on a whole device pixel, as the system
        // places a symbol image, so the art is not shifted by a fraction of a pixel inside the canvas.
        let scale = traits.displayScale > 0 ? traits.displayScale : 2
        let snap = { (v: CGFloat) in (v * scale).rounded() / scale }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            symbol.withTintColor(.black).draw(in: CGRect(x: snap((side - symbol.size.width) / 2), y: snap(top),
                                                         width: symbol.size.width, height: symbol.size.height))
        }.withRenderingMode(.alwaysTemplate)
        glyphCache.setObject(image, forKey: key)
        return image
    }

    private static let glyphCache = NSCache<NSString, UIImage>()

    /// True when `name` has colour layers (Design/Icons/color) for the selected tool state.
    nonisolated static func hasColor(_ name: String) -> Bool { NibIconNames.colorLayers[name] != nil }

    /// The selected tool's icon. The colour layers (`<name>.color<i>`, bottom first)
    /// fill the icon's bodies, and the line art goes on top in `outline` at the Bold Text stroke (1.75
    /// units, so the selected outline is heavier than the unselected line). Same square canvas and centre as `glyph`, so a button that
    /// swaps the two does not move; every layer is a vector symbol drawn at the screen's scale.
    /// `chevron` adds a small down chevron `gap` points after the icon in its own colour.
    /// `slot` (a point size) lays the image out as that size's canvas with the glyph centred on it, so glyphs of
    /// different sizes give images of one size (the art stays inside a canvas a few points smaller).
    static func colorGlyph(_ name: String, pointSize: CGFloat, outline: UIColor = colorOutline,
                           chevron: UIColor? = nil, gap: CGFloat = 3, slot: CGFloat? = nil) -> UIImage? {
        guard let colors = NibIconNames.colorLayers[name] else { return nil }
        let key = "\(name)@\(pointSize)c\(colorKey(outline))\(chevron.map { "v\(colorKey($0))g\(gap)" } ?? "")s\(slot ?? 0)" as NSString
        if let hit = glyphCache.object(forKey: key) { return hit }
        let side = (pointSize * 1.26).rounded()
        let box = slot.map { ($0 * 1.26).rounded() } ?? side
        let unit = side / 24
        let baselineY = 18.6667 * unit
        let config = UIImage.SymbolConfiguration(pointSize: pointSize)
        func symbol(_ n: String, bold: Bool) -> UIImage? {
            UIImage(named: n, in: .main, compatibleWith: UITraitCollection(legibilityWeight: bold ? .bold : .regular))?
                .applyingSymbolConfiguration(config)
        }
        let chevronImage = chevron.flatMap { _ in native("chevron.down", configuration: UIImage.SymbolConfiguration(pointSize: 10)) }
        let width = box + (chevronImage.map { gap + $0.size.width } ?? 0)
        let height = max(box, chevronImage?.size.height ?? 0)
        let top = (height - side) / 2
        let left = (box - side) / 2
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in
            let scale = UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 2
            let snap = { (v: CGFloat) in (v * scale).rounded() / scale }
            func draw(_ s: UIImage, _ color: UIColor) {
                let y = top + baselineY - (s.size.height - (s.baselineOffsetFromBottom ?? 0))
                s.withTintColor(color).draw(in: CGRect(x: snap(left + (side - s.size.width) / 2), y: snap(y),
                                                       width: s.size.width, height: s.size.height))
            }
            for (i, rgb) in colors.enumerated() {
                guard let s = symbol("\(name).color\(i)", bold: false) else { continue }
                draw(s, UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1))
            }
            if let line = symbol(name, bold: true) { draw(line, outline) }
            if let chevronImage, let chevron {
                chevronImage.withTintColor(chevron).draw(at: CGPoint(x: box + gap, y: (height - chevronImage.size.height) / 2))
            }
        }.withRenderingMode(.alwaysOriginal)
        glyphCache.setObject(image, forKey: key)
        return image
    }

    private static func colorKey(_ c: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%.3f,%.3f,%.3f,%.3f", r, g, b, a)
    }

    /// The selected icon's outline (near black).
    static let colorOutline = UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)
}

extension Image {
    /// A Nib icon by manifest name (`x.fill` for the solid variant), or a keep-native SF Symbol. Sized by
    /// the font and `imageScale` like `Image(systemName:)`. For keep-native symbols in Nib's own chrome
    /// add `.fontWeight(.light)` where the call site can take a modifier.
    init(nib name: String) {
        if NibIcon.isIcon(name) { self.init(name) } else { self.init(systemName: name) }
    }
}

extension Label where Title == Text, Icon == Image {
    /// `Label(_:systemImage:)` for a Nib icon (or a keep-native SF Symbol).
    init(_ titleKey: LocalizedStringKey, nib name: String) {
        self.init { Text(titleKey) } icon: { Image(nib: name) }
    }

    /// `Label(_:systemImage:)` for a Nib icon (or a keep-native SF Symbol), with a verbatim title.
    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, nib name: String) {
        self.init { Text(title) } icon: { Image(nib: name) }
    }
}
