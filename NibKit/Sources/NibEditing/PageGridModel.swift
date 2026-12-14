/// The Mac notebook page grid (an overview grid of pages for reordering by drag; Mac notebooks are a reader and
/// arranger): which pages are selected, how a click, Shift-click,
/// Command-click and the arrow keys change that, and the page order a drop or a keyboard move asks for. Pure data, so
/// the rules are tested here; `App/Editor/PageGridView.swift` draws the grid and the notebook session applies the new
/// order as undoable moves.
public struct PageGridSelection: Equatable, Sendable {
    /// Selected page indexes.
    public private(set) var selected: Set<Int> = []
    /// Where a Shift-click or Shift-arrow range starts (the last plain or Command click).
    public private(set) var anchor: Int?
    /// The page the arrows move from (the last page clicked or reached).
    public private(set) var focus: Int?

    public init() {}

    public init(selected: Set<Int>, anchor: Int?, focus: Int?) {
        self.selected = selected
        self.anchor = anchor
        self.focus = focus
    }

    /// The selection in page order.
    public var ordered: [Int] { selected.sorted() }

    /// A click on page `index` (Finder's rules): plain selects only it; Command adds or removes it; Shift selects the
    /// range from the anchor to it (and keeps what Command added before the anchor's range).
    public mutating func click(_ index: Int, shift: Bool, command: Bool) {
        if shift, let a = anchor {
            selected = Set(min(a, index)...max(a, index)).union(command ? selected : [])
            focus = index
        } else if command {
            if selected.contains(index) {
                // Taking a page out keeps the range's start, unless it was that page.
                selected.remove(index)
                if anchor == index { anchor = selected.max() }
            } else {
                selected.insert(index)
                anchor = index
            }
            focus = index
        } else {
            selected = [index]
            anchor = index
            focus = index
        }
    }

    public mutating func selectAll(count: Int) {
        selected = count > 0 ? Set(0..<count) : []
        anchor = count > 0 ? 0 : nil
        focus = count > 0 ? count - 1 : nil
    }

    public mutating func clear() {
        selected = []
        anchor = nil
        focus = nil
    }

    /// An arrow key: the focus moves by `delta` (one page sideways, `columns` pages up or down), staying in the grid;
    /// with Shift the range from the anchor grows or shrinks, without it only the new page is selected. Nothing
    /// selected yet: the first (or last, going back) page.
    public mutating func move(by delta: Int, extend: Bool, count: Int) {
        guard count > 0 else { return clear() }
        guard let f = focus else {
            let start = delta < 0 ? count - 1 : 0
            return click(start, shift: false, command: false)
        }
        let next = min(max(f + delta, 0), count - 1)
        if extend {
            let a = anchor ?? f
            selected = Set(min(a, next)...max(a, next))
            anchor = a
            focus = next
        } else {
            click(next, shift: false, command: false)
        }
    }

    /// Indexes after the page list changed under the selection (a move, a delete, a duplicate): the same pages by
    /// identity. `before` and `after` are the page ids in order before and after.
    public mutating func follow<ID: Hashable>(from before: [ID], to after: [ID]) {
        var position: [ID: Int] = [:]
        for (i, id) in after.enumerated() { position[id] = i }
        func map(_ i: Int?) -> Int? { i.flatMap { before.indices.contains($0) ? position[before[$0]] : nil } }
        selected = Set(selected.compactMap { map($0) })
        anchor = map(anchor) ?? selected.min()
        focus = map(focus) ?? selected.max()
    }
}

public enum PageReorder {
    /// The list after the items `moving` (taken in list order) are dropped as one block before the item at
    /// `destination` of the original list (`list.count`: at the end). Items not in the list are ignored.
    public static func order<ID: Hashable>(_ list: [ID], moving: Set<ID>, before destination: Int) -> [ID] {
        let block = list.filter { moving.contains($0) }
        guard !block.isEmpty else { return list }
        let d = min(max(destination, 0), list.count)
        // The block goes in where the first unmoved item at or after the destination is.
        let rest = list.filter { !moving.contains($0) }
        let anchor = list[d...].first { !moving.contains($0) }
        let at = anchor.flatMap { a in rest.firstIndex(of: a) } ?? rest.count
        return Array(rest[..<at]) + block + Array(rest[at...])
    }

    /// The list after the items `moving` (taken in list order) go in as one block at `index` of the list without
    /// them: where a drop's destination index puts them (the collection view counts the dragged items out). An index
    /// past the end puts them last.
    public static func order<ID: Hashable>(_ list: [ID], moving: Set<ID>, insertingAt index: Int) -> [ID] {
        let block = list.filter { moving.contains($0) }
        guard !block.isEmpty else { return list }
        let rest = list.filter { !moving.contains($0) }
        let at = min(max(index, 0), rest.count)
        return Array(rest[..<at]) + block + Array(rest[at...])
    }

    /// The list after the selected block moves one place earlier (`delta` -1) or later (+1) as the keyboard does:
    /// the block passes the one unselected neighbour on that side. Unchanged at an end.
    public static func nudge<ID: Hashable>(_ list: [ID], moving: Set<ID>, by delta: Int) -> [ID] {
        let indexes = list.indices.filter { moving.contains(list[$0]) }
        guard let first = indexes.first, let last = indexes.last, delta != 0 else { return list }
        if delta < 0 {
            guard first > 0 else { return list }
            return order(list, moving: moving, before: first - 1)
        }
        guard last < list.count - 1 else { return list }
        return order(list, moving: moving, before: last + 2)
    }

    /// Single moves that turn `from` into `to` (the same items in another order), each as (item, its index after the
    /// move), so applying them in order (and undoing them in reverse) is exact. Only the items outside the longest run
    /// already in the right order move, so a selection of k pages dropped anywhere costs k moves (each move reloads the
    /// page list and is one package write).
    public static func moves<ID: Hashable>(from: [ID], to: [ID]) -> [(id: ID, to: Int)] {
        precondition(from.count == to.count && Set(from) == Set(to), "the same items")
        var target: [ID: Int] = [:]
        for (i, id) in to.enumerated() { target[id] = i }
        let stays = Set(longestIncreasingRun(from.map { target[$0]! }).map { from[$0] })
        var current = from
        var steps: [(id: ID, to: Int)] = []
        // In target order, each moving item goes right after the item before it in the target, which by then is in
        // place (it stays, or it moved earlier in this loop): the placed items keep the target's order throughout.
        for (t, id) in to.enumerated() where !stays.contains(id) {
            guard let at = current.firstIndex(of: id) else { continue }
            current.remove(at: at)
            let after = t == 0 ? 0 : (current.firstIndex(of: to[t - 1]).map { $0 + 1 } ?? 0)
            current.insert(id, at: after)
            if after != at { steps.append((id, after)) }
        }
        return steps
    }

    /// Indexes of a longest strictly increasing run in `values` (patience sorting, n log n).
    static func longestIncreasingRun(_ values: [Int]) -> [Int] {
        var tails: [Int] = []          // index into values of the smallest tail of each run length
        var previous = [Int](repeating: -1, count: values.count)
        for (i, v) in values.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if values[tails[mid]] < v { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var run: [Int] = []
        var k = tails.last ?? -1
        while k >= 0 { run.append(k); k = previous[k] }
        return run.reversed()
    }
}
