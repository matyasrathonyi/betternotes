import Foundation

/// "Draw and hold": did the pen stay still at the end of the stroke long enough?
public enum HoldDetector {
    /// How long the pen rests before a held stroke snaps. It was 0.4 s.
    public static let defaultDuration: Double = 0.72
    public static let defaultRadius: Double = 6

    /// Index of the first sample of the trailing hold: the earliest sample from which every later sample stays
    /// within `radius` of the last one. Equals `samples.count - 1` when the pen was still moving.
    public static func holdStart(_ samples: [ShapeSample], radius: Double = defaultRadius) -> Int {
        guard let last = samples.last else { return 0 }
        var k = samples.count - 1
        while k > 0, distance(samples[k - 1].vec, last.vec) <= radius { k -= 1 }
        return k
    }

    /// How long the pen has been within `radius` of where it is now, in seconds.
    /// Pass `now` from a timer when no new samples arrive while the pen rests (the hold keeps growing).
    public static func holdDuration(_ samples: [ShapeSample], radius: Double = defaultRadius, now: Double? = nil) -> Double {
        guard let last = samples.last else { return 0 }
        let start = samples[holdStart(samples, radius: radius)]
        return max(0, (now ?? last.t) - start.t)
    }

    /// True when the stroke ends with the pen held within `radius` for at least `duration` seconds.
    public static func isHolding(_ samples: [ShapeSample], duration: Double = defaultDuration,
                                 radius: Double = defaultRadius, now: Double? = nil) -> Bool {
        !samples.isEmpty && holdDuration(samples, radius: radius, now: now) >= duration
    }
}
