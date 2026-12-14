import NibEditing
import Testing

/// One Undo or Redo on the Mac, over the spelling checker's own steps (`UndoStepPlan`): true = a mark step.
@Suite struct UndoStepPlanTests {
    @Test func undoTakesTheMarksOnTopAndTheChangeUnderThem() {
        // Typing, then two checker steps: one Undo takes all three.
        #expect(UndoStepPlan.undo(steps: [false, false, true, true], open: nil, canUndo: true) == 3)
        // The user's change on top: one.
        #expect(UndoStepPlan.undo(steps: [false, true, false], open: nil, canUndo: true) == 1)
        // A step still being filled: the user's alone, or marks so far on top of the rest.
        #expect(UndoStepPlan.undo(steps: [false], open: false, canUndo: true) == 1)
        #expect(UndoStepPlan.undo(steps: [false], open: true, canUndo: true) == 2)
    }

    @Test func nothingOfTheUsersToUndo() {
        #expect(UndoStepPlan.undo(steps: [true, true], open: nil, canUndo: true) == nil)
        #expect(UndoStepPlan.undo(steps: [false], open: nil, canUndo: false) == nil)
        // Steps the labels never saw (the stack kept from before): the user's.
        #expect(UndoStepPlan.undo(steps: [], open: nil, canUndo: true) == 1)
    }

    @Test func eachSuggestedKeystrokeIsOneUndo() {
        // Five suggested keystrokes, each a step of the user's (they all stay on the stack now): five Undos.
        var steps = [false, false, false, false, false]
        var undos = 0
        while let n = UndoStepPlan.undo(steps: steps, open: nil, canUndo: !steps.isEmpty) {
            steps.removeLast(n)
            undos += 1
        }
        #expect(undos == 5)
    }

    @Test func redoPutsBackTheChangeWithItsMarks() {
        // Redo stack, last = next: marks before the change, the change, marks after it.
        #expect(UndoStepPlan.redo(steps: [true, false, true], canRedo: true) == 3)
        #expect(UndoStepPlan.redo(steps: [false, false], canRedo: true) == 1)
        #expect(UndoStepPlan.redo(steps: [true], canRedo: true) == nil)
        #expect(UndoStepPlan.redo(steps: [false], canRedo: false) == nil)
    }

    @Test func goesOnOnlyPastAStepThatChangedMarksAlone() {
        #expect(UndoStepPlan.goesOn(sawMark: true, sawOther: false, canGoOn: true, rounds: 1))
        // Text or formatting changed: that was the user's step.
        #expect(!UndoStepPlan.goesOn(sawMark: true, sawOther: true, canGoOn: true, rounds: 1))
        // Nothing in the text changed (the empty last paragraph's block, the page format): that was the step.
        #expect(!UndoStepPlan.goesOn(sawMark: false, sawOther: false, canGoOn: true, rounds: 1))
        #expect(!UndoStepPlan.goesOn(sawMark: true, sawOther: false, canGoOn: false, rounds: 1))
        #expect(!UndoStepPlan.goesOn(sawMark: true, sawOther: false, canGoOn: true, rounds: UndoStepPlan.maxRounds))
    }
}
