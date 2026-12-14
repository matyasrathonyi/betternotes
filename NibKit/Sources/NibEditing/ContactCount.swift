/// Touches down on a page canvas, fingers and Pencil counted together (the hover shadow hides while any
/// is down). Overlapping contacts in either order keep it down until the last one lifts; a cancelled
/// touch lifts like an ended one; a reset (UIKit giving up the gesture) ends any contact still counted.
public struct ContactCount: Sendable, Equatable {
    public private(set) var down = 0

    public init() {}

    public var isDown: Bool { down > 0 }

    /// `count` touches went down. True when this starts a contact (none was down).
    public mutating func began(_ count: Int) -> Bool {
        guard count > 0 else { return false }
        let starts = down == 0
        down += count
        return starts
    }

    /// `count` touches ended or were cancelled. True when this ends the contact (none left down).
    public mutating func lifted(_ count: Int) -> Bool {
        guard down > 0, count > 0 else { return false }
        down = max(0, down - count)
        return down == 0
    }

    /// The recogniser was reset. True when a contact was still counted (it ends now).
    public mutating func reset() -> Bool {
        defer { down = 0 }
        return down > 0
    }
}
