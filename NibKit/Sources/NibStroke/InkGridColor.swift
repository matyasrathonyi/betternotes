import Foundation

/// Colour on the ink file's grid: 8 bits per channel, straight sRGB.
/// Nib's presets are hex colours, so they are on the grid already.
extension InkGrid {
    /// A channel's 8-bit value: round(c x 255), clamped to 0...255; non-finite reads as 0.
    @inlinable public static func colorUnits(_ c: Double) -> UInt8 {
        guard c.isFinite else { return 0 }
        return UInt8(min(max((c * 255).rounded(), 0), 255))
    }

    @inlinable public static func colorValue(_ q: UInt8) -> Double { Double(q) / 255 }

    /// `c` with every channel on the 8-bit grid: what the file stores and reads back for it.
    @inlinable public static func snapped(_ c: InkColor) -> InkColor {
        InkColor(r: colorValue(colorUnits(c.r)), g: colorValue(colorUnits(c.g)), b: colorValue(colorUnits(c.b)),
                 a: colorValue(colorUnits(c.a)))
    }
}
