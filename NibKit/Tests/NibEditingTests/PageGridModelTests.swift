import Testing
import NibEditing

@Suite struct PageGridModelTests {
    @Test func plainCommandAndShiftClicks() {
        var s = PageGridSelection()
        s.click(2, shift: false, command: false)
        #expect(s.ordered == [2])
        s.click(5, shift: false, command: true)
        #expect(s.ordered == [2, 5])
        s.click(2, shift: false, command: true)
        #expect(s.ordered == [5])
        // Shift from the anchor (5, the last Command click) to 3.
        s.click(3, shift: true, command: false)
        #expect(s.ordered == [3, 4, 5])
        // A second Shift-click replaces the range from the same anchor.
        s.click(7, shift: true, command: false)
        #expect(s.ordered == [5, 6, 7])
        s.click(1, shift: false, command: false)
        #expect(s.ordered == [1])
        #expect(s.anchor == 1 && s.focus == 1)
    }

    @Test func shiftClickWithoutAnchorSelectsThatPage() {
        var s = PageGridSelection()
        s.click(4, shift: true, command: false)
        #expect(s.ordered == [4])
    }

    @Test func arrowsMoveAndExtendInsideTheGrid() {
        var s = PageGridSelection()
        s.move(by: 1, extend: false, count: 10)
        #expect(s.ordered == [0])
        s.move(by: 4, extend: false, count: 10)  // down a row of four
        #expect(s.ordered == [4])
        s.move(by: 1, extend: true, count: 10)
        s.move(by: 1, extend: true, count: 10)
        #expect(s.ordered == [4, 5, 6])
        s.move(by: -1, extend: true, count: 10)
        #expect(s.ordered == [4, 5])
        s.move(by: 100, extend: false, count: 10)
        #expect(s.ordered == [9])
        s.move(by: -100, extend: false, count: 10)
        #expect(s.ordered == [0])
        var back = PageGridSelection()
        back.move(by: -1, extend: false, count: 3)
        #expect(back.ordered == [2])
    }

    @Test func selectAllAndClear() {
        var s = PageGridSelection()
        s.selectAll(count: 3)
        #expect(s.ordered == [0, 1, 2])
        s.clear()
        #expect(s.selected.isEmpty && s.anchor == nil)
    }

    @Test func selectionFollowsThePagesAfterAReorder() {
        let before = ["a", "b", "c", "d", "e"]
        var s = PageGridSelection()
        s.click(1, shift: false, command: false)
        s.click(3, shift: false, command: true)  // b and d
        let after = PageReorder.order(before, moving: ["b", "d"], before: 0)
        #expect(after == ["b", "d", "a", "c", "e"])
        s.follow(from: before, to: after)
        #expect(s.ordered == [0, 1])
        // A deleted page leaves the selection.
        let deleted = ["b", "a", "c", "e"]
        s.follow(from: after, to: deleted)
        #expect(s.ordered == [0])
    }

    @Test func dropOrderKeepsTheBlockInPageOrder() {
        let l = ["a", "b", "c", "d", "e"]
        #expect(PageReorder.order(l, moving: ["a"], before: 3) == ["b", "c", "a", "d", "e"])
        #expect(PageReorder.order(l, moving: ["d", "b"], before: 0) == ["b", "d", "a", "c", "e"])
        #expect(PageReorder.order(l, moving: ["a", "c"], before: 5) == ["b", "d", "e", "a", "c"])
        // Dropping a block onto itself or between its own items changes nothing but gathers it.
        #expect(PageReorder.order(l, moving: ["b", "c"], before: 2) == l)
        #expect(PageReorder.order(l, moving: ["b", "d"], before: 3) == ["a", "c", "b", "d", "e"])
        #expect(PageReorder.order(l, moving: [], before: 2) == l)
        #expect(PageReorder.order(l, moving: ["z"], before: 2) == l)
    }

    @Test func dropAtDestinationIndexCountsTheMovedPagesOut() {
        let l = ["a", "b", "c", "d", "e"]
        // One page to the slot before "e": index 3 of [a, b, d, e].
        #expect(PageReorder.order(l, moving: ["c"], insertingAt: 3) == ["a", "b", "d", "c", "e"])
        #expect(PageReorder.order(l, moving: ["c"], insertingAt: 2) == l)
        #expect(PageReorder.order(l, moving: ["b", "d"], insertingAt: 0) == ["b", "d", "a", "c", "e"])
        #expect(PageReorder.order(l, moving: ["a", "b"], insertingAt: 99) == ["c", "d", "e", "a", "b"])
        #expect(PageReorder.order(l, moving: ["a"], insertingAt: -1) == l)
        #expect(PageReorder.order(l, moving: [], insertingAt: 1) == l)
    }

    @Test func keyboardNudgePassesOneNeighbour() {
        let l = [1, 2, 3, 4, 5]
        #expect(PageReorder.nudge(l, moving: [2], by: 1) == [1, 3, 2, 4, 5])
        #expect(PageReorder.nudge(l, moving: [2], by: -1) == [2, 1, 3, 4, 5])
        #expect(PageReorder.nudge(l, moving: [2, 3], by: 1) == [1, 4, 2, 3, 5])
        #expect(PageReorder.nudge(l, moving: [1], by: -1) == l)
        #expect(PageReorder.nudge(l, moving: [5], by: 1) == l)
        // A split selection gathers next to its first (back) or last (forward) item's neighbour.
        #expect(PageReorder.nudge(l, moving: [2, 4], by: 1) == [1, 3, 5, 2, 4])
    }

    @Test func movesReplayAndUndoExactly() {
        let from = Array(0..<8)
        for target in [[7, 6, 5, 4, 3, 2, 1, 0], [1, 0, 2, 3, 4, 5, 6, 7], [3, 4, 0, 1, 2, 5, 6, 7], from] {
            let steps = PageReorder.moves(from: from, to: target)
            var list = from
            var undo: [(id: Int, back: Int)] = []
            for s in steps {
                let at = list.firstIndex(of: s.id)!
                list.remove(at: at)
                list.insert(s.id, at: s.to)
                undo.append((s.id, at))
            }
            #expect(list == target)
            for u in undo.reversed() {
                list.remove(at: list.firstIndex(of: u.id)!)
                list.insert(u.id, at: u.back)
            }
            #expect(list == from)
        }
        #expect(PageReorder.moves(from: from, to: from).isEmpty)
    }

    @Test func anyOrderReplaysExactlyWithTheFewestMoves() {
        // Shuffles from a fixed seed: the steps replay to the target, undo back, and move only what must move.
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for n in [1, 2, 3, 7, 40] {
            for _ in 0..<50 {
                let from = Array(0..<n)
                var target = from
                for i in stride(from: n - 1, to: 0, by: -1) { target.swapAt(i, next() % (i + 1)) }
                let steps = PageReorder.moves(from: from, to: target)
                var list = from
                var undo: [(id: Int, back: Int)] = []
                for s in steps {
                    let at = list.firstIndex(of: s.id)!
                    list.remove(at: at)
                    list.insert(s.id, at: min(s.to, list.count))
                    undo.append((s.id, at))
                }
                #expect(list == target)
                for u in undo.reversed() {
                    list.remove(at: list.firstIndex(of: u.id)!)
                    list.insert(u.id, at: u.back)
                }
                #expect(list == from)
                // Fewest moves: n minus the longest run already in order (checked by brute force on small n).
                if n <= 7 {
                    let positions = from.map { target.firstIndex(of: $0)! }
                    var best = 0
                    for mask in 0..<(1 << n) {
                        let picked = (0..<n).filter { mask & (1 << $0) != 0 }.map { positions[$0] }
                        if zip(picked, picked.dropFirst()).allSatisfy({ $0 < $1 }) { best = max(best, picked.count) }
                    }
                    #expect(steps.count == n - best)
                }
            }
        }
    }

    @Test func aSelectionMoveCostsItsSize() {
        let from = Array(0..<300)
        // The first page to the end and the last to the front: one move each, not 299.
        #expect(PageReorder.moves(from: from, to: Array(1..<300) + [0]).count == 1)
        #expect(PageReorder.moves(from: from, to: [299] + Array(0..<299)).count == 1)
        // A block of three dropped far away, either way: three moves.
        let later = PageReorder.order(from, moving: [10, 11, 12], before: 250)
        #expect(PageReorder.moves(from: from, to: later).count == 3)
        let earlier = PageReorder.order(from, moving: [200, 201, 202], before: 5)
        #expect(PageReorder.moves(from: from, to: earlier).count == 3)
        // A selection on both sides of the drop point: the first and last page before page 151, two moves.
        let split = PageReorder.order(from, moving: [0, 299], before: 150)
        #expect(PageReorder.moves(from: from, to: split).count == 2)
        // Every result replays exactly.
        for target in [later, earlier, split, Array(1..<300) + [0], [299] + Array(0..<299)] {
            var list = from
            for s in PageReorder.moves(from: from, to: target) {
                list.remove(at: list.firstIndex(of: s.id)!)
                list.insert(s.id, at: s.to)
            }
            #expect(list == target)
        }
    }
}
