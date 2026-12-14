import UIKit
import NibEditing

/// The Mac: spelling marks in text documents without taking over Undo.
///
/// macOS checks spelling in a UITextView by replacing a checked word with the same characters carrying its marks
/// (the text input system's annotated replacement; the text view's delegate is not asked). Each such replacement
/// registers an undo step of its own ("Replace") in the text view's undo manager, a moment after a misspelled word is
/// typed and again after an undo brings one back, so Cmd-Z took back only the marks and the checker put them back.
/// No public API keeps that step out of the stack, so this labels every undo step of a tracked text view's undo
/// manager as a mark step or not, and Undo and Redo step over mark steps: one Cmd-Z takes back the user's last change,
/// as on the iPad. A step is a mark step only on positive evidence: it changed the spelling checker's attributes and
/// nothing else (same characters, same attributes otherwise). Anything else, or anything not seen, is the user's.
///
/// Known limit: when an undo brings back a misspelled word, the checker's new step empties the redo stack (as any new
/// change does). Mac only (`InputStyleMode.isPointerFirst`); the iPad and iPhone keep spell checking as it was.
///
/// Autocorrection: a correction replaces the word with the system's attributes and drops Nib's own (block type and
/// id, runs), which the document reads from the first character of a paragraph. In a text document's body
/// the correction is on as the Mac's setting and Edit > Spelling and Grammar say, and the document's storage delegate
/// puts the replaced word's attributes back on the correction (`DocumentAutocorrect`), from the tracked copy of the text
/// before the edit (`textBeforeEdit`).
/// Markdown notes keep it off: nothing may change characters the person did not type.
@MainActor
final class SpellMarkUndo {
    /// Whether this launch uses it (the Mac).
    static var isOn: Bool { InputStyleMode.isPointerFirst }

    /// Spell checking as the Mac's setting says, autocorrection where `AutocorrectRule` has it (a text document's body,
    /// `DocumentAutocorrect`), the text tracked. Before the text view first takes focus. Does nothing on the iPad and
    /// iPhone.
    static func configure(_ textView: UITextView, _ surface: AutocorrectRule.Surface) {
        guard isOn else { return }
        textView.spellCheckingType = .default
        textView.autocorrectionType = AutocorrectRule.corrects(surface) ? .default : .no
        observeUndoManagers()
        watches.removeAll { $0.textView == nil }
        guard !watches.contains(where: { $0.textView === textView }) else { return }
        watches.append(Watch(textView))
    }

    /// Undo for `undoManager`: the user's last change and the mark steps on top of it, or nothing when only mark steps
    /// are left.
    static func undo(_ undoManager: UndoManager) {
        if let t = tracker(undoManager) { t.undo() } else { undoManager.undo() }
    }

    /// Redo for `undoManager`: the user's next change and the mark steps around it.
    static func redo(_ undoManager: UndoManager) {
        if let t = tracker(undoManager) { t.redo() } else { undoManager.redo() }
    }

    /// Whether Undo would take back a change of the user's; nil when `undoManager` is not tracked (the iPad).
    static func canUndo(_ undoManager: UndoManager) -> Bool? {
        tracker(undoManager).map { $0.undoPlan() != nil }
    }

    /// Whether Redo would put back a change of the user's; nil when `undoManager` is not tracked.
    static func canRedo(_ undoManager: UndoManager) -> Bool? {
        tracker(undoManager).map { $0.redoPlan() != nil }
    }

    /// An edit whose owner registers its own undo step for it right after (a Markdown note's typing rule): not typing
    /// that runs on in the step below, so that step keeps its label (a mark step stays one).
    static var ownStepEdit = false

    /// Inside an Undo that registers nothing to redo (a Markdown note's pause mark, `MarkdownNoteTyping`): that undo
    /// manager's next did-undo notification adds no redo label for it. Only a tracked manager takes it.
    static func undoLeavesNoRedo(_ m: UndoManager) {
        if let t = trackers[ObjectIdentifier(m)], t.manager === m { t.leavesNoRedo = true }
    }

    /// After a text storage delegate changed attributes in `textStorage(_:didProcessEditing:)` (a Markdown note restyles
    /// the edited blocks there): the copy takes them. The storage posts its did-process notification, which the copy
    /// follows, before it calls the delegate, so without this the copy keeps an edit's attributes as typed, and the
    /// checker's next step on those characters (same text, the restyled attributes and its marks) looked like the
    /// user's formatting: one Cmd-Z took back only the marks in a wrapped table row, where typed text is restyled to
    /// hidden. Attributes only; `range` in the text as it is now.
    static func restyled(_ textView: UITextView, range: NSRange) {
        guard isOn else { return }
        watches.first { $0.textView === textView }?.resync(range)
    }

    /// The text `range` held before the edit the storage of `textView` is processing now; only valid inside its
    /// delegate's `willProcessEditing`. Nil when the view is not tracked.
    static func textBeforeEdit(_ textView: UITextView, range: NSRange) -> NSAttributedString? {
        guard isOn else { return nil }
        return watches.first { $0.textView === textView }?.before(range)
    }

    /// After `removeAllActions` on a tracked text view's undo manager (it posts nothing): its step labels go too.
    static func cleared(_ undoManager: UndoManager) {
        guard let t = trackers[ObjectIdentifier(undoManager)], t.manager === undoManager else { return }
        t.undoSteps.removeAll()
        t.redoSteps.removeAll()
        t.open = nil
    }

    // MARK: Steps

    /// What one text storage edit changed: nothing that counts, only the checker's marks, other attributes (formatting),
    /// or the characters.
    fileprivate enum Edit { case none, mark, attributes, text }

    private struct Group {
        var sawMark = false
        var sawOther = false
        var isMark: Bool { sawMark && !sawOther }
    }

    private weak var manager: UndoManager?
    /// One label per undo step, last = the step Undo takes back next: true for a mark step.
    private var undoSteps: [Bool] = []
    /// The same for the redo stack, last = the step Redo puts back next.
    private var redoSteps: [Bool] = []
    private var leavesNoRedo = false
    /// The top-level group being filled (a new step). Commands that edit the text first and register their undo after
    /// (formatting, Find and Replace) open a group that sees no edit: a change of the user's, as every unseen one.
    private var open: Group?

    private init(_ manager: UndoManager) { self.manager = manager }

    /// How many steps Undo takes back (`UndoStepPlan`, NibKit); nil: nothing of the user's to undo.
    private func undoPlan() -> Int? {
        guard let m = manager else { return nil }
        return UndoStepPlan.undo(steps: undoSteps, open: open.map(\.isMark), canUndo: m.canUndo)
    }

    /// How many steps Redo puts back (`UndoStepPlan`).
    private func redoPlan() -> Int? {
        guard let m = manager else { return nil }
        return UndoStepPlan.redo(steps: redoSteps, canRedo: m.canRedo)
    }

    /// What the step an Undo or Redo is replaying changed: the checker's marks, other things.
    private var replaySawMark = false
    private var replaySawOther = false

    #if DEBUG
    /// The probe's `undostate` (MacProbe): the undo manager and this tracker's labels, no text.
    static func debugState(_ m: UndoManager) -> String {
        let t = tracker(m)
        let steps = (t?.undoSteps ?? []).map { $0 ? "m" : "u" }.joined()
        let redo = (t?.redoSteps ?? []).map { $0 ? "m" : "u" }.joined()
        return "canUndo \(m.canUndo) canRedo \(m.canRedo) name \(m.undoActionName) level \(m.groupingLevel) "
            + "open \(t?.open.map { $0.isMark ? "m" : "u" } ?? "-") undo [\(steps)] redo [\(redo)] "
            + "plan \(t?.undoPlan().map(String.init) ?? "nil")"
    }
    #endif

    private func undo() {
        guard let m = manager else { return }
        if open == nil, !m.canUndo { undoSteps.removeAll() }
        #if DEBUG
        NSLog("[NibUndo] undo %@", Self.debugState(m))
        #endif
        var rounds = 0
        var user = (mark: false, other: false)
        repeat {
            guard let n = undoPlan() else { return }
            user = (false, false)
            for _ in 0..<n where m.canUndo || open != nil {
                let isMark = open?.isMark ?? undoSteps.last ?? false
                replay { m.undo() }
                if !isMark { user = (replaySawMark, replaySawOther) }
            }
            rounds += 1
        } while UndoStepPlan.goesOn(sawMark: user.mark, sawOther: user.other, canGoOn: m.canUndo, rounds: rounds)
    }

    private func redo() {
        guard let m = manager else { return }
        if !m.canRedo { redoSteps.removeAll() }
        var rounds = 0
        var user = (mark: false, other: false)
        repeat {
            guard let n = redoPlan() else { return }
            user = (false, false)
            for _ in 0..<n where m.canRedo {
                let isMark = redoSteps.last ?? false
                replay { m.redo() }
                if !isMark { user = (replaySawMark, replaySawOther) }
            }
            rounds += 1
        } while UndoStepPlan.goesOn(sawMark: user.mark, sawOther: user.other, canGoOn: m.canRedo, rounds: rounds)
    }

    /// One step's undo or redo, with what it changed in `replaySawMark` and `replaySawOther`.
    private func replay(_ step: () -> Void) {
        replaySawMark = false
        replaySawOther = false
        step()
    }

    fileprivate func edited(_ edit: Edit, _ m: UndoManager) {
        guard edit != .none else { return }
        if m.isUndoing || m.isRedoing {
            if edit == .mark { replaySawMark = true } else { replaySawOther = true }
        }
        if open != nil {
            if edit == .mark { open?.sawMark = true } else { open?.sawOther = true }
            return
        }
        // Typing goes on in the last step without a new group: that step is the user's whatever it began as.
        guard edit == .text, !SpellMarkUndo.ownStepEdit, !m.isUndoing, !m.isRedoing, !undoSteps.isEmpty else { return }
        undoSteps[undoSteps.count - 1] = false
    }

    fileprivate func note(_ name: Notification.Name, _ m: UndoManager) {
        #if DEBUG
        NSLog("[NibUndo] %@ level %d undoing %d redoing %d", name.rawValue, m.groupingLevel, m.isUndoing ? 1 : 0,
              m.isRedoing ? 1 : 0)
        #endif
        switch name {
        case .NSUndoManagerDidOpenUndoGroup:
            // A new top-level step (not an undo or redo replaying one); registering it empties the redo stack.
            guard m.groupingLevel == 1, !m.isUndoing, !m.isRedoing, m.isUndoRegistrationEnabled else { return }
            open = Group()
            redoSteps.removeAll()
        case .NSUndoManagerWillCloseUndoGroup:
            guard m.groupingLevel == 1, let o = open else { return }
            undoSteps.append(o.isMark)
            open = nil
        case .NSUndoManagerDidUndoChange:
            let label = undoSteps.popLast() ?? false
            // A step whose Undo registered nothing (a Markdown note's pause mark): the undo manager keeps no redo step.
            if leavesNoRedo { leavesNoRedo = false } else { redoSteps.append(label) }
        case .NSUndoManagerDidRedoChange:
            undoSteps.append(redoSteps.popLast() ?? false)
        default: break
        }
    }

    // MARK: Registry

    private static var trackers: [ObjectIdentifier: SpellMarkUndo] = [:]
    private static var watches: [Watch] = []
    private static var tokens: [NSObjectProtocol] = []

    /// The tracker of an undo manager one of the tracked text views uses (made on first sight).
    private static func tracker(_ m: UndoManager) -> SpellMarkUndo? {
        let key = ObjectIdentifier(m)
        if let t = trackers[key], t.manager === m { return t }
        guard isOn else { return nil }
        watches.removeAll { $0.textView == nil }
        guard watches.contains(where: { $0.textView?.undoManager === m }) else { return nil }
        trackers = trackers.filter { $0.value.manager != nil }
        let t = SpellMarkUndo(m)
        trackers[key] = t
        return t
    }

    private static func observeUndoManagers() {
        guard tokens.isEmpty else { return }
        for name in [Notification.Name.NSUndoManagerDidOpenUndoGroup, .NSUndoManagerWillCloseUndoGroup,
                     .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let m = note.object as? UndoManager else { return }
                MainActor.assumeIsolated { tracker(m)?.note(name, m) }
            })
        }
    }

    /// The spelling and grammar checker's own attributes (macOS writes them with its marks; Nib never stores them).
    fileprivate static func isCheckerKey(_ key: NSAttributedString.Key) -> Bool {
        let name = key.rawValue
        return checkerKeys.contains(name) || name.contains("Spelling") || name.contains("Grammar")
    }

    /// Nib's own bookkeeping, written without undo (block ids made unique when the document is read): not a change.
    fileprivate static let bookkeepingKeys: Set<NSAttributedString.Key> = [.nibBlockID, .nibConflict]

    private static let checkerKeys: Set<String> = [
        "NSTextChecked", "NSTextEdited", "NSTextCorrection", "NSReplacedString", "NSTextAlternatives",
        "NSDominantLanguageAttributeName", "NSDominantScriptAttributeName",
    ]

    /// A tracked text view: a copy of its text, so an edit can be told apart from marks on the same characters.
    @MainActor private final class Watch {
        weak var textView: UITextView?
        private let shadow: NSMutableAttributedString
        nonisolated(unsafe) private var token: NSObjectProtocol?

        init(_ textView: UITextView) {
            self.textView = textView
            shadow = NSMutableAttributedString(attributedString: textView.textStorage)
            token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                           object: textView.textStorage, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.processed() }
            }
        }

        deinit { if let token { NotificationCenter.default.removeObserver(token) } }

        /// The copy's text in `range`: before the edit being processed, while the storage's delegate is asked
        /// (`willProcessEditing` comes before the did-process notification that brings the copy up to date).
        func before(_ range: NSRange) -> NSAttributedString? {
            guard range.location != NSNotFound, range.length >= 0, NSMaxRange(range) <= shadow.length else { return nil }
            return shadow.attributedSubstring(from: range)
        }

        private func processed() {
            guard let tv = textView else { return }
            let storage = tv.textStorage
            let range = storage.editedRange
            guard range.location != NSNotFound, NSMaxRange(range) <= storage.length else { return }
            let old = NSRange(location: range.location, length: range.length - storage.changeInLength)
            guard old.length >= 0, NSMaxRange(old) <= shadow.length else {
                shadow.setAttributedString(storage)
                if let m = tv.undoManager { SpellMarkUndo.tracker(m)?.edited(.text, m) }
                return
            }
            let new = storage.attributedSubstring(from: range)
            let edit = Self.compare(shadow.attributedSubstring(from: old), new)
            shadow.replaceCharacters(in: old, with: new)
            if let m = tv.undoManager { SpellMarkUndo.tracker(m)?.edited(edit, m) }
        }

        /// The copy's attributes in `range` as the text view's now (same characters: see `restyled`).
        func resync(_ range: NSRange) {
            guard let storage = textView?.textStorage, storage.length == shadow.length, range.location != NSNotFound,
                  NSMaxRange(range) <= storage.length, range.length > 0 else { return }
            shadow.replaceCharacters(in: range, with: storage.attributedSubstring(from: range))
        }

        /// `.text` when the characters differ; else `.mark` when only the checker's attributes do, `.attributes` when
        /// others do, `.none` when nothing that counts does.
        private static func compare(_ before: NSAttributedString, _ after: NSAttributedString) -> Edit {
            guard before.string == after.string else { return .text }
            var checker = false
            var other = false
            after.enumerateAttributes(in: NSRange(location: 0, length: after.length)) { now, run, stop in
                before.enumerateAttributes(in: run) { was, _, innerStop in
                    let keys = Set(now.keys).union(was.keys)
                    for key in keys where !SpellMarkUndo.bookkeepingKeys.contains(key) {
                        let a = now[key] as? NSObject, b = was[key] as? NSObject
                        guard a != b else { continue }
                        if SpellMarkUndo.isCheckerKey(key) { checker = true } else { other = true }
                    }
                    if other { innerStop.pointee = true }
                }
                if other { stop.pointee = true }
            }
            return other ? .attributes : checker ? .mark : .none
        }
    }
}

/// A text document's text view (body, table cell, column). On the Mac, Edit > Undo and Redo (Cmd-Z, Shift-Cmd-Z) step
/// over spelling marks (`SpellMarkUndo`) while this view has the keyboard; otherwise the actions go on up the responder
/// chain as before (UITextView itself does not handle them), and on the iPad and iPhone nothing changes.
class SpellMarkTextView: UITextView {
    // Optional and made on first use: UIKit can make a text view through an initializer Swift does not see (its
    // stored properties then read as zero), and it lays that one out too.
    private var raster: PageRasterState?
    /// The page view's scale this text view is shown at (the document's text view, and the table cells and columns
    /// in it): its layers draw at the screen's pixels at that scale (`TextPageRasterWalk`). Nil: UIKit's own.
    var pageRasterScale: CGFloat? {
        get { raster?.scale }
        set {
            guard newValue != raster?.scale else { return }
            if raster == nil { raster = PageRasterState() }
            raster?.scale = newValue
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // TextKit makes and reuses its fragment views in the pass above.
        raster?.didLayout(self)
    }

    @objc(undo:) func undoFromMenu(_ sender: Any?) { if let m = undoManager { SpellMarkUndo.undo(m) } }
    @objc(redo:) func redoFromMenu(_ sender: Any?) { if let m = undoManager { SpellMarkUndo.redo(m) } }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(undoFromMenu(_:)) || action == #selector(redoFromMenu(_:)) {
            guard SpellMarkUndo.isOn, isFirstResponder, isEditable, let m = undoManager else { return false }
            return (action == #selector(undoFromMenu(_:)) ? SpellMarkUndo.canUndo(m) : SpellMarkUndo.canRedo(m))
                ?? (action == #selector(undoFromMenu(_:)) ? m.canUndo : m.canRedo)
        }
        // Edit > Find: a text view without a find bar of its own (a text document's, whose editor has the find bar) lets
        // the item go on up the responder chain to its editor.
        if Self.findActions.contains(action), !isFindInteractionEnabled { return false }
        if action == #selector(makeUpperCase(_:)) || action == #selector(makeLowerCase(_:)) || action == #selector(capitalize(_:)) {
            guard allowsTransformations, isEditable else { return false }
            return (transformableRange(selectedRange)?.length ?? 0) > 0
        }
        return super.canPerformAction(action, withSender: sender)
    }

    // MARK: Edit > Transformations (the Mac, `MacMenu.tidyTextMenus`)
    //
    // The system's own items (uppercaseWord: and friends) reach the text view past UIKit's validation and rewrite the
    // selection with its first character's attributes and none of Nib's: in a text document a selection over two
    // paragraphs made the second one a heading. The menu sends these instead. A Markdown note's
    // plain text takes them as one edit (`allowsTransformations`); text documents keep them dimmed.

    /// Whether Edit > Transformations (Make Upper Case, Make Lower Case, Capitalize) apply here.
    var allowsTransformations: Bool { false }

    @objc func makeUpperCase(_ sender: Any?) { transformSelection { $0.uppercased() } }
    @objc func makeLowerCase(_ sender: Any?) { transformSelection { $0.lowercased() } }
    @objc func capitalize(_ sender: Any?) { transformSelection { $0.capitalized } }

    /// The part of `range` a transformation may change (a Markdown note leaves out its hidden properties); nil: none.
    func transformableRange(_ range: NSRange) -> NSRange? { range }

    /// The transformed text (a Markdown note keeps its link targets as they are).
    func transformedText(_ text: String, _ change: (String) -> String) -> String { change(text) }

    /// The selection replaced by its transformed text, as one edit (undo, the delegate and a note's restyle see it).
    private func transformSelection(_ change: (String) -> String) {
        guard allowsTransformations, isEditable, let range = transformableRange(selectedRange), range.length > 0,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let r = textRange(from: start, to: end), let s = text(in: r) else { return }
        let new = transformedText(s, change)
        guard new != s else { return }
        replace(r, withText: new)
    }

    private static let findActions: Set<Selector> = [
        #selector(find(_:)), #selector(findAndReplace(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)),
        #selector(useSelectionForFind(_:)),
    ]
}
