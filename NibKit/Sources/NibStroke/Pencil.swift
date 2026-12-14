import CoreGraphics
import Foundation

/// The pencil's input rules and sizes, shared by the graphite pencil (`GraphiteStamper`), the only pencil look
/// since the particle model was removed.
///
/// Nib's pencil slots and the widths they draw, how a finger stroke is told from a Pencil stroke, and how
/// the stroke container (PencilKit's binary) keeps each input value, so a stroke read back from a file draws
/// exactly what it drew live.
public enum PencilGrain {
    /// Width knots: Nib's pencil slot (page points, `ToolState.defaultPencil`) and the width it draws in page
    /// units (FACT: 0.3, 0.9, 1.5 mm = 1.559, 4.677, 7.795 units), up to 2.00 mm (the pens' slider end,
    /// `SlotWidths.sliderRange`; taken for the pencil too [I]). Below 0.3 mm is not reachable:
    /// Nib's pencil range starts at the 2.4 pt slot. A wider slot (PencilKit's pencil allows 16 pt) draws as 8.6.
    public static let slots: [(slot: Double, units: Double)] = [(2.4, 1.5590552), (4, 4.6771650), (7, 7.7952757),
                                                                 (8.6, 2.0 / SlotWidths.millimetresPerUnit)]
    /// The thickness slider's range (page points) when the pencil draws on Nib Ink.
    public static let sliderPoints: ClosedRange<Double> = 2.4...8.6
    public static func widthUnits(slot: Double) -> Double {
        SlotTable.interpolate(slots, min(max(slot, sliderPoints.lowerBound), sliderPoints.upperBound))
    }

    /// Line width in page points on a page `pageWidth` points wide for a Nib slot value.
    public static func lineWidth(slot: Double, pageWidth: Double = 612) -> Double {
        widthUnits(slot: slot) * TunedPens.scale(pageWidth: pageWidth)
    }

    /// Force as the model uses it: UITouch force, raw (the iPad stores it raw; 4.17 at the Pencil's maximum),
    /// 0 without force.
    @inlinable
    public static func force(_ f: Double) -> Double { f > 0 ? min(f, 4.1666665) : 0 }

    /// A finger stroke, from its first point: no force and the upright altitude Nib's input gives a finger
    /// (InkInputRecognizer.sample). A Pencil touch always reports an altitude below vertical.
    public static func isFinger(_ p: StrokePoint) -> Bool { !(p.force > 0) && abs(p.altitude - .pi / 2) < 1e-6 }

    /// A value as the stroke container keeps it (FACT, PencilKit's binary, probed in PencilContainerTests):
    /// positions as Float32, force floored to thousandths. The stamper reads every input through
    /// these, so a stroke read back from a file draws exactly the grain it drew live.
    @inlinable public static func stored(_ v: Double) -> Double { Double(Float(v)) }
    /// PencilKit keeps force as floor(f x 1000) / 1000, 0 for f <= 0 (FACT, probed on 60,000 values, macOS 27.2:
    /// 1.4999999999999998 reads back as 1.499). A read-back value can move again when encoded again (0.232 x 1000 is
    /// 231.99999999999997, so 0.232 is kept as 0.231; 180 of 20,000), so the stamper applies PencilKit's rule until
    /// the value stops moving (at most 2 steps). A raw value, its read-back and any re-saved copy then give the same
    /// force (60,000 of 60,000); it is PencilKit's own value whenever that value survives a re-save.
    @inlinable public static func storedForce(_ f: Double) -> Double {
        var v = f
        while true {
            let k = v > 0 ? floor(v * 1000) / 1000 : 0
            if k == v { return v }
            v = k
        }
    }

    /// PencilKit's altitude and azimuth steps (FACT, probed on 300,000 values through `PKStrokePoint`, macOS 27.2):
    /// altitude is kept as ceil(a / step), 0...65535; azimuth as
    /// floor(((z + pi) mod 2 pi) / step) and read back as -pi + j x step. A value read back sits within 1e-11
    /// steps of its grid point, so these give the same bin for a raw value and for its stored copy (they differ
    /// only for a raw value within 1e-9 of a step edge).
    public static let altitudeStep = (Double.pi / 2) / 65535
    public static let azimuthStep = 2 * Double.pi / 65535
    @inlinable public static func storedAltitude(_ a: Double) -> Double {
        guard a.isFinite else { return .pi / 2 }
        return min(max((a / altitudeStep - 1e-9).rounded(.up), 0), 65535) * altitudeStep
    }
    @inlinable public static func storedAzimuth(_ z: Double) -> Double {
        guard z.isFinite else { return 0 }
        var v = (z + .pi).truncatingRemainder(dividingBy: 2 * .pi)
        if v < 0 { v += 2 * .pi }
        var j = (v / azimuthStep + 1e-9).rounded(.down)
        if j >= 65535 { j -= 65535 }
        return -.pi + j * azimuthStep
    }
}

public enum PencilHash {
    @inlinable
    public static func mix(_ v: UInt64...) -> UInt64 {
        var h: UInt64 = 0x9E3779B97F4A7C15
        for x in v {
            h ^= x
            h = h &* 0xBF58476D1CE4E5B9
            h ^= h >> 31
            h = h &* 0x94D049BB133111EB
            h ^= h >> 29
        }
        return h
    }

    /// Uniform in [0, 1).
    @inlinable
    public static func unit(_ v: UInt64...) -> Double {
        var h: UInt64 = 0x9E3779B97F4A7C15
        for x in v {
            h ^= x
            h = h &* 0xBF58476D1CE4E5B9
            h ^= h >> 31
            h = h &* 0x94D049BB133111EB
            h ^= h >> 29
        }
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }
}
