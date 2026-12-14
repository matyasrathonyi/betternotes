import Testing
import NibEditing
import NibFormat

/// Live slots follow their page id, never an index.
@Suite struct SlotPlanningTests {
    let a = PageID("A"), b = PageID("B"), c = PageID("C"), d = PageID("D"), x = PageID("X")

    @Test func firstShowAttachesTheVisibleRange() {
        let plan = SlotPlanning.reconcile(live: [PageID](), pages: [a, b, c, d], visible: 0...2)
        #expect(plan.keep.isEmpty)
        #expect(plan.recycle.isEmpty)
        #expect(plan.attach == [0, 1, 2])
    }

    /// The review's scenario: A, B, C on screen, a conflict copy X of A lands at index 1.
    /// B and C keep their slots at their new indices; X gets a fresh slot. Nobody's ink moves.
    @Test func conflictCopyInsertedMidNotebookKeepsSlotsOnTheirPages() {
        let plan = SlotPlanning.reconcile(live: [a, b, c], pages: [a, x, b, c, d], visible: 0...3)
        #expect(plan.keep == [a: 0, b: 2, c: 3])
        #expect(plan.recycle.isEmpty)
        #expect(plan.attach == [1])
    }

    @Test func insertedPagePushesTheLastSlotOffScreen() {
        let plan = SlotPlanning.reconcile(live: [a, b, c], pages: [a, x, b, c], visible: 0...2)
        #expect(plan.keep == [a: 0, b: 2])
        #expect(plan.recycle == [c])
        #expect(plan.attach == [1])
    }

    @Test func sidebarMoveCarriesTheSlotWithItsPage() {
        // C moved to the front.
        let plan = SlotPlanning.reconcile(live: [a, b, c], pages: [c, a, b, d], visible: 0...2)
        #expect(plan.keep == [c: 0, a: 1, b: 2])
        #expect(plan.recycle.isEmpty)
        #expect(plan.attach.isEmpty)
    }

    @Test func deletedPageIsRecycledAndTheNextOneAttached() {
        let plan = SlotPlanning.reconcile(live: [a, b, c], pages: [a, c, d], visible: 0...2)
        #expect(plan.keep == [a: 0, c: 1])
        #expect(plan.recycle == [b])
        #expect(plan.attach == [2])
    }

    @Test func duplicateGetsItsOwnSlot() {
        // B duplicated as X right after it.
        let plan = SlotPlanning.reconcile(live: [a, b, c], pages: [a, b, x, c], visible: 0...3)
        #expect(plan.keep == [a: 0, b: 1, c: 3])
        #expect(plan.attach == [2])
    }

    @Test func noSlotEverPointsAtAnIndexOfAnotherPage() {
        // Every kept slot's index holds that slot's page, for many random edits.
        var rng = SystemRandomNumberGenerator()
        let pool = (0..<12).map { PageID("P\($0)") }
        for _ in 0..<500 {
            let live = Array(pool.shuffled(using: &rng).prefix(Int.random(in: 0...5, using: &rng)))
            let pages = Array(pool.shuffled(using: &rng).prefix(Int.random(in: 0...12, using: &rng)))
            let lo = Int.random(in: 0...12, using: &rng)
            let visible: ClosedRange<Int>? = Bool.random(using: &rng) ? lo...(lo + Int.random(in: 0...4, using: &rng)) : nil
            let plan = SlotPlanning.reconcile(live: live, pages: pages, visible: visible)
            for (id, i) in plan.keep { #expect(pages[i] == id) }
            #expect(Set(plan.keep.keys).isDisjoint(with: plan.recycle))
            #expect(Set(plan.keep.keys).union(plan.recycle) == Set(live))
            #expect(Set(plan.keep.values).isDisjoint(with: plan.attach))
            for i in plan.attach { #expect(pages.indices.contains(i)) }
        }
    }

    @Test func emptyListRecyclesEverything() {
        let plan = SlotPlanning.reconcile(live: [a, b], pages: [], visible: 0...2)
        #expect(plan.keep.isEmpty)
        #expect(plan.recycle == [a, b])
        #expect(plan.attach.isEmpty)
    }
}
