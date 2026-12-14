import CoreGraphics
import Foundation

/// The order of the Mac's Tab ring (`MacTabRing` in the app): the sidebar's stops first, then the rest in reading
/// order, top to bottom and left to right, with stops whose centres are within `rowTolerance` of each other read as
/// one row. A stop that takes the keyboard itself (`ownsArea`, the library's items) owns its frame: the stops inside
/// it are left out.
public enum MacTabOrder {
    public struct Stop: Sendable, Equatable {
        public var region: Int
        public var frame: CGRect
        public var ownsArea: Bool

        public init(region: Int, frame: CGRect, ownsArea: Bool = false) {
            self.region = region
            self.frame = frame
            self.ownsArea = ownsArea
        }
    }

    /// The indices of `stops` in Tab order.
    public static func order(_ stops: [Stop], rowTolerance: CGFloat = 8) -> [Int] {
        let owners = stops.filter(\.ownsArea).map(\.frame)
        let kept = stops.indices.filter { i in
            let s = stops[i]
            return s.ownsArea || !owners.contains { $0.contains(CGPoint(x: s.frame.midX, y: s.frame.midY)) }
        }
        return kept.sorted { i, j in
            let a = stops[i], b = stops[j]
            if a.region != b.region { return a.region < b.region }
            if abs(a.frame.midY - b.frame.midY) > rowTolerance { return a.frame.midY < b.frame.midY }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return i < j
        }
    }

    /// The position after (`forward`) or before `current` in a ring of `count` stops, wrapping; with no current stop
    /// the first or the last.
    public static func step(count: Int, from current: Int?, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else { return forward ? 0 : count - 1 }
        return (current + (forward ? 1 : -1) + count) % count
    }
}
