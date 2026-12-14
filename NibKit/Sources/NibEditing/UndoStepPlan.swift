/// How many undo steps one Undo or Redo takes on the Mac, where the spelling checker puts steps of its own on the text
/// view's undo stack (`SpellMarkUndo` in the app labels each step: true for a step that changed only the checker's
/// marks). Pure, so the order is tested here.
public enum UndoStepPlan {
    /// Undo: the mark steps on top and the user's change under them. `steps`: the labels, last = the step Undo takes
    /// back next; `open`: the step being filled (nil: none; true: marks only so far); `canUndo`: the undo manager's.
    /// Nil: nothing of the user's to undo.
    public static func undo(steps: [Bool], open: Bool?, canUndo: Bool) -> Int? {
        var marks = 0
        if let open {
            if !open { return 1 }
            marks = 1
        }
        var i = steps.count - 1
        while i >= 0, steps[i] { marks += 1; i -= 1 }
        if i >= 0 { return canUndo || open != nil ? marks + 1 : nil }
        // No labelled change of the user's: steps never seen are the user's; only marks, nothing.
        return marks == 0 && canUndo ? 1 : nil
    }

    /// Redo: the mark steps before the user's next change, the change, and the mark steps after it. `steps`: the redo
    /// labels, last = the step Redo puts back next.
    public static func redo(steps: [Bool], canRedo: Bool) -> Int? {
        guard canRedo else { return nil }
        var j = steps.count - 1
        var lead = 0
        while j >= 0, steps[j] { lead += 1; j -= 1 }
        guard j >= 0 else { return lead == 0 ? 1 : nil }
        var trail = 0
        var k = j - 1
        while k >= 0, steps[k] { trail += 1; k -= 1 }
        return lead + 1 + trail
    }

    /// After an Undo or Redo took its planned steps: whether it goes on with the next ones. `sawMark`, `sawOther`: what
    /// the round's step labelled the user's changed (not the mark steps taken with it). It goes on when that step
    /// changed the checker's marks and nothing else (a checker step labelled the user's because its edit came before
    /// its step opened: one Cmd-Z showed no change). A step that changed nothing in the text at all (a
    /// block of the empty last paragraph, the page format) ends it, with or without mark steps taken along.
    /// `rounds`: how many it took so far.
    public static func goesOn(sawMark: Bool, sawOther: Bool, canGoOn: Bool, rounds: Int) -> Bool {
        sawMark && !sawOther && canGoOn && rounds < maxRounds
    }

    public static let maxRounds = 20
}
