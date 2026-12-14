import SwiftUI
import UIKit
import NibStroke

/// The inks of the onboarding drawings (`InkAnimationView`), one set for light and one for dark appearance. A drawing's
/// k-th distinct ink colour (in order of first use) is drawn in slot k (`k % count`), so a drawing is written in any
/// colours and recoloured here; the set is picked at load and again when the appearance changes.
struct OnboardingPalette: Equatable, Sendable {
    var light: [InkColor]
    var dark: [InkColor]

    init(light: [InkColor], dark: [InkColor]) {
        self.light = light
        self.dark = dark
    }

    /// Each colour resolved in light and in dark appearance (dynamic system or asset colours work).
    init(_ colors: [UIColor]) {
        light = colors.map { Self.ink($0.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))) }
        dark = colors.map { Self.ink($0.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))) }
    }

    init(_ colors: [Color]) {
        self.init(colors.map { UIColor($0) })
    }

    func inks(for style: UIUserInterfaceStyle) -> [InkColor] {
        style == .dark ? dark : light
    }

    /// Slot 0 the writing ink, slot 1 Nib's accent, then a blue and a warm red. Dark: the same hues lifted so each
    /// reads on the system background (#000000 and #1C1C1E) and none glows.
    static let standard = OnboardingPalette(
        light: [hex(0x1E1B1B), hex(0x8E51F2), hex(0x117BC5), hex(0xC84B3C)],
        dark: [hex(0xECE8E1), hex(0xA67AFF), hex(0x4BA3E3), hex(0xEF7A66)])

    static func hex(_ v: UInt32) -> InkColor {
        InkColor(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }

    static func ink(_ c: UIColor) -> InkColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return InkColor(r: 0, g: 0, b: 0) }
        func clamp(_ v: CGFloat) -> Double { min(max(Double(v), 0), 1) }
        return InkColor(r: clamp(r), g: clamp(g), b: clamp(b), a: clamp(a))
    }
}
