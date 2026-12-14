import Foundation

/// Back and Forward through the places a library window showed (Finder's Go > Back and Forward, Command-[ and
/// Command-]): a place shown by any other means is recorded and clears Forward; Back and Forward move through the
/// record without adding to it.
public struct LibraryHistory<Place: Hashable & Sendable>: Sendable {
    public private(set) var back: [Place] = []
    public private(set) var forward: [Place] = []
    public private(set) var current: Place?
    /// The place Back or Forward is about to show: its arrival is not recorded again.
    private var pending: Place?
    /// The most places kept behind.
    public let limit: Int

    public init(limit: Int = 100) { self.limit = limit }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// The window shows `place` now.
    public mutating func arrived(at place: Place) {
        if let pending, pending == place {
            self.pending = nil
            current = place
            return
        }
        pending = nil
        guard place != current else { return }
        // After the current place went (`removeAll`): no Back step to where the window arrives.
        if current == nil, back.last == place { back.removeLast() }
        if let current {
            back.append(current)
            if back.count > limit { back.removeFirst(back.count - limit) }
        }
        forward = []
        current = place
    }

    /// Back: the place to show, or nil.
    public mutating func goBack() -> Place? {
        guard let previous = back.popLast() else { return nil }
        if let current { forward.append(current) }
        current = previous
        pending = previous
        return previous
    }

    /// Forward: the place to show, or nil.
    public mutating func goForward() -> Place? {
        guard let next = forward.popLast() else { return nil }
        if let current { back.append(current) }
        current = next
        pending = next
        return next
    }

    /// Places that are gone (a folder moved to the Trash) leave the record, the current one too (the window moves on
    /// from it, and that arrival is recorded without it). No step is left that goes to where the window already is.
    public mutating func removeAll(where gone: (Place) -> Bool) {
        if let c = current, gone(c) { current = nil }
        if let p = pending, gone(p) { pending = nil }
        func tidy(_ list: [Place]) -> [Place] {
            var out: [Place] = []
            for place in list where !gone(place) && out.last != place { out.append(place) }
            return out
        }
        back = tidy(back)
        forward = tidy(forward)
        while let last = back.last, last == current { back.removeLast() }
        while let last = forward.last, last == current { forward.removeLast() }
    }
}
