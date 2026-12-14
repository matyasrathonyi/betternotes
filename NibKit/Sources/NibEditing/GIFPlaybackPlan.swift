import Foundation

/// Which animated GIF image objects play (import phase 4b). Pure rules, applied by the app's `GIFPlayback` on every
/// attach, visibility change and a twice-a-second check: only GIFs whose view is alive and on screen play (pages kept
/// next to the visible one do not count), at most `cap` at once (the most recently attached win), none with Reduce
/// Motion; views that went away are forgotten.
public enum GIFPlaybackPlan {
    public struct Candidate<ID: Hashable>: Sendable where ID: Sendable {
        public var id: ID
        public var alive: Bool
        public var visible: Bool
        public init(id: ID, alive: Bool, visible: Bool) {
            self.id = id
            self.alive = alive
            self.visible = visible
        }
    }

    public struct Change<ID: Hashable>: Equatable where ID: Sendable {
        public var start: [ID]
        public var stop: [ID]
        public var forget: [ID]
    }

    /// `wanted` oldest first; `playing` the GIFs playing now.
    public static func next<ID: Hashable>(wanted: [Candidate<ID>], playing: Set<ID>, cap: Int,
                                          reduceMotion: Bool) -> Change<ID> {
        let forget = wanted.filter { !$0.alive }.map(\.id)
        let eligible = reduceMotion ? [] : wanted.filter { $0.alive && $0.visible }.map(\.id)
        let chosen = Array(eligible.suffix(max(cap, 0)))
        let chosenSet = Set(chosen)
        let start = chosen.filter { !playing.contains($0) }
        let wantedOrder = wanted.map(\.id)
        let stop = wantedOrder.filter { playing.contains($0) && !chosenSet.contains($0) }
            + playing.filter { id in !wantedOrder.contains(id) }
        return Change(start: start, stop: stop, forget: forget)
    }
}
