/// Pure planning for the page stack's live slots, keyed by page id.
///
/// A live slot (one canvas) always stands for one page id for its whole time on screen. When the page
/// list changes (a conflict copy inserted mid-notebook, a sidebar move, delete, duplicate, undo), the
/// slot follows its page to the page's new index, or is recycled when the page is gone or off screen.
/// A slot is never re-pointed at another page by index, so ink drawn on a canvas can only be saved
/// into the page that canvas showed.
public enum SlotPlanning {
    public struct Plan<ID: Hashable>: Equatable {
        /// Live slots that stay, with the index their page has now.
        public var keep: [ID: Int]
        /// Live slots to recycle: their page left the list or the visible range.
        public var recycle: Set<ID>
        /// Indices that need a new slot, ascending.
        public var attach: [Int]

        public init(keep: [ID: Int], recycle: Set<ID>, attach: [Int]) {
            self.keep = keep
            self.recycle = recycle
            self.attach = attach
        }
    }

    /// - Parameters:
    ///   - live: the page id each live slot shows.
    ///   - pages: the page list now, in order.
    ///   - visible: the indices that should have a slot (nil or empty: none).
    public static func reconcile<ID: Hashable>(live: some Sequence<ID>, pages: [ID],
                                               visible: ClosedRange<Int>?) -> Plan<ID> {
        var indexOf: [ID: Int] = [:]
        for (i, id) in pages.enumerated() where indexOf[id] == nil { indexOf[id] = i }
        let want: Set<Int> = visible.map { r in Set(r.clamped(to: 0...max(pages.count - 1, 0))) } ?? []
        let wanted = pages.isEmpty ? [] : want
        var keep: [ID: Int] = [:]
        var recycle = Set<ID>()
        for id in live {
            if let i = indexOf[id], wanted.contains(i) { keep[id] = i } else { recycle.insert(id) }
        }
        let covered = Set(keep.values)
        let attach = wanted.subtracting(covered).sorted()
        return Plan(keep: keep, recycle: recycle, attach: attach)
    }
}
