import Foundation

/// One step of a Markdown note's undo history: keys typed and deleted at the caret, each within half a second of the
/// one before, come back out in one Undo. Return, Tab, format keys and rule pastes start a new group, which the keys
/// right after them join. A caret move ends a group.
///
/// The text view's own undo steps stay as they are: UIKit's typing steps (one per key at times) and the exact step of
/// each rule. This records the note before the group and each edit in it, so that after an Undo the text view can
/// tell whether the note is now one of the group's earlier states, and run ordinary Undos until it is back at the
/// start (Redo the other way). It never registers, removes or pauses undo actions.
public struct MDUndoGroup: Sendable {
    /// Joining delay between keys.
    public static let delay: TimeInterval = 0.5

    /// One edit: `range` (in the note as it was before the edit) replaced by `inserted`; the selection after it.
    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var inserted: [UInt16]
        public var selection: NSRange
        public init(range: NSRange, inserted: [UInt16], selection: NSRange) {
            self.range = range
            self.inserted = inserted
            self.selection = selection
        }
    }

    /// A state of the note as the base with its middle replaced: the base's first `prefix` units, `middle`, the base's
    /// last `suffix` units. Edits stay near the caret, so the middle stays small whatever the note's length.
    struct State: Sendable {
        var prefix: Int
        var middle: [UInt16]
        var suffix: Int
        var count: Int { prefix + middle.count + suffix }
    }

    /// The note and the selection before the group's first edit.
    public let base: [UInt16]
    public let baseSelection: NSRange
    public private(set) var edits: [Edit] = []
    /// When the last edit came; `-infinity` when nothing may join any more.
    public var last: TimeInterval
    /// `states[i]`: the note after the first `i` edits.
    private var states: [State]

    public var count: Int { edits.count }
    /// The selection after the last edit (the base's when there is none).
    public var selection: NSRange { edits.last?.selection ?? baseSelection }

    public init(base: [UInt16], selection: NSRange, at time: TimeInterval) {
        self.base = base
        baseSelection = selection
        last = time
        states = [State(prefix: base.count, middle: [], suffix: 0)]
    }

    /// Whether an edit of `range` (in the current note) made at `time` joins: within the delay of the last one, and at
    /// the caret (an insertion there, a deletion ending or starting there, or a rule's change around it).
    public func joins(_ range: NSRange, at time: TimeInterval) -> Bool {
        let s = selection
        guard time - last <= Self.delay, time >= last, s.length == 0 else { return false }
        return range.location <= s.location && s.location <= range.location + range.length
    }

    /// Records an edit (the caller decided it belongs to this group). False, and nothing recorded, when the edit does
    /// not fit the group's last state.
    @discardableResult
    public mutating func add(_ edit: Edit, at time: TimeInterval) -> Bool {
        let s = states[states.count - 1]
        let a = edit.range.location, b = edit.range.location + edit.range.length, n = s.count
        guard a >= 0, a <= b, b <= n else { return false }
        // The new middle spans from the earlier of the two starts to the later of the two ends (counted from the end);
        // the first edit's middle is the edit alone.
        let first = states.count == 1
        let p = first ? a : min(s.prefix, a), tail = first ? n - b : min(s.suffix, n - b)
        var middle = slice(s, p, a)
        middle += edit.inserted
        middle += slice(s, b, n - tail)
        states.append(State(prefix: p, middle: middle, suffix: tail))
        edits.append(edit)
        last = time
        return true
    }

    /// Units `from ..< to` of state `s`.
    private func slice(_ s: State, _ from: Int, _ to: Int) -> [UInt16] {
        guard from < to else { return [] }
        var out: [UInt16] = []
        out.reserveCapacity(to - from)
        let midEnd = s.prefix + s.middle.count
        if from < s.prefix { out += base[from..<min(to, s.prefix)] }
        if to > s.prefix, from < midEnd {
            out += s.middle[max(from, s.prefix) - s.prefix..<min(to, midEnd) - s.prefix]
        }
        if to > midEnd {
            let off = base.count - s.suffix - midEnd
            out += base[max(from, midEnd) + off..<to + off]
        }
        return out
    }

    /// The note after the first `i` edits.
    public func state(_ i: Int) -> [UInt16] { slice(states[i], 0, states[i].count) }

    /// The selection after the first `i` edits.
    public func selection(after i: Int) -> NSRange { i == 0 ? baseSelection : edits[i - 1].selection }

    /// How many units state `i` keeps beside the base (its middle).
    func kept(_ i: Int) -> Int { states[i].middle.count }

    /// Whether `text` is exactly state `i`, compared in place.
    public func matches(_ text: [UInt16], _ i: Int) -> Bool {
        let s = states[i]
        guard text.count == s.count else { return false }
        let midEnd = s.prefix + s.middle.count
        return text[0..<s.prefix].elementsEqual(base[0..<s.prefix])
            && text[s.prefix..<midEnd].elementsEqual(s.middle)
            && text[midEnd...].elementsEqual(base[(base.count - s.suffix)...])
    }

    /// The latest state below `limit` (0 ... count) whose text is exactly `text`. Where equal texts repeat (keys typed
    /// and deleted again), the latest is the one an Undo of one step reaches; when UIKit's step went further, the next
    /// Undo lands outside the states below and is put back (the caller's guard). The earliest would stop such a group
    /// half way.
    public func index(of text: [UInt16], below limit: Int) -> Int? {
        stride(from: min(limit, count + 1) - 1, through: 0, by: -1).first { matches(text, $0) }
    }

    /// A group an Undo took off the stack but did not take back (the Undo found only steps above it, a spelling mark or
    /// a pause mark) goes back under the groups typed since, when the first of them started from its last state. Nil
    /// when it no longer fits (its text changed underneath): grouping then starts afresh, as after any other change.
    public static func restore(_ undone: MDUndoGroup, under groups: [MDUndoGroup], since: Int) -> [MDUndoGroup]? {
        guard since >= 0, since <= groups.count else { return nil }
        if since < groups.count {
            guard undone.index(of: groups[since].base, below: undone.count + 1) == undone.count else { return nil }
        }
        var out = groups
        out.insert(undone, at: since)
        return out
    }

    /// The earliest state above `limit` whose text is exactly `text`.
    public func index(of text: [UInt16], above limit: Int) -> Int? {
        let from = max(limit + 1, 0)
        guard from <= count else { return nil }
        return (from...count).first { matches(text, $0) }
    }
}
