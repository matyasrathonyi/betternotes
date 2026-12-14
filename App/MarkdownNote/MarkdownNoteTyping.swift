import UIKit
import NibMarkdown

/// The keys a Markdown note handles itself.
enum MarkdownKey {
    case tab, shiftTab, shiftReturn, link, task, bold, italic, strike, highlight, comment, deleteLine
    /// Format > Increase Indent: indents lines, never types a tab.
    case indentLines
    /// Format > Paragraph Style (`MarkdownParagraphCommands`).
    case heading(Int), bulletList, numberedList, codeBlock, insertTable
    /// The touch row's own (`MarkdownTouchRow`): inline code, quote, internal link, embed, tag.
    case inlineCode, quote, wikilink, embed, tag

    var mdKey: MDKey {
        switch self {
        case .tab: .tab
        case .shiftTab: .shiftTab
        case .shiftReturn: .shiftReturn
        case .link: .link
        case .task: .task
        case .bold: .bold
        case .italic: .italic
        case .strike: .strike
        case .highlight: .highlight
        case .comment: .comment
        case .deleteLine: .deleteLine
        case .indentLines: .indentLines
        case .heading(let level): .heading(level)
        case .bulletList: .bulletList
        case .numberedList: .numberedList
        case .codeBlock: .codeBlock
        case .insertTable: .insertTable
        case .inlineCode: .inlineCode
        case .quote: .quote
        case .wikilink: .wikilink
        case .embed: .embed
        case .tag: .tag
        }
    }
}

/// A caret move the note makes itself: by word group (Option-arrows) or to the line's text and end (Cmd-arrows, Home,
/// End); `extend` with Shift.
enum MarkdownMove: Equatable {
    case group(forward: Bool, extend: Bool)
    case line(forward: Bool, extend: Bool)
    /// Option-Up and Option-Down: the line's start or end, then the line before or after.
    case paragraph(forward: Bool, extend: Bool)

    var forward: Bool { switch self { case .group(let f, _), .line(let f, _), .paragraph(let f, _): f } }
    var extend: Bool { switch self { case .group(_, let e), .line(_, let e), .paragraph(_, let e): e } }

    private var kind: String {
        switch self {
        case .group: "group"
        case .line: "line"
        case .paragraph: "paragraph"
        }
    }

    var propertyList: [String: String] {
        ["kind": kind, "forward": forward ? "1" : "0", "extend": extend ? "1" : "0"]
    }

    init?(propertyList: Any?) {
        guard let p = propertyList as? [String: String], let k = p["kind"], let f = p["forward"], let e = p["extend"]
        else { return nil }
        let forward = f == "1", extend = e == "1"
        switch k {
        case "group": self = .group(forward: forward, extend: extend)
        case "line": self = .line(forward: forward, extend: extend)
        case "paragraph": self = .paragraph(forward: forward, extend: extend)
        default: return nil
        }
    }
}

/// Typing behaviour in a Markdown note: `MarkdownEditing` (NibMarkdown) decides
/// what a key does to the source; this applies it as one undo step. Only the text changes the rule names are made: the
/// rest of the file's bytes stay as they are.
extension MarkdownNoteViewController {
    var canType: Bool { isWritable && !loading && textView.isEditable && textView.markedTextRange == nil }

    var lineEndingString: String { MarkdownFileText.string(for: lineEnding) }

    /// A keystroke the text view is about to insert: true when a rule took it (Return in a list or quote, a pair, a
    /// wrap, stepping over a closer, Backspace in an empty pair).
    func typingRule(range: NSRange, text: String) -> Bool {
        guard canType else { return false }
        let selection = textView.selectedRange
        // Only typing at the selection: not autocorrection, dictation or a replacement elsewhere.
        let key: MDKey
        if text.isEmpty {
            guard selection.length == 0, range.length == 1, range.location + 1 == selection.location else { return false }
            key = .backspace
        } else {
            guard range == selection else { return false }
            key = .typed(text)
        }
        // A typed key's rule (Return in a list, a pair, a fence) starts a new undo step that the typing after it joins
        // (undo.fence: Cmd-Z after the third backtick leaves the first two). A Backspace rule and a move
        // over a closer join the keys before them (undo.backspace-pair). Return on a plain line stays the text view's
        // (`noteTextEdit` starts the group there) on the iPad and iPhone. Typing in a table cell is typing, and joins.
        let isReturn = text == "\n" || text == "\r" || text == "\r\n"
        if let cell = tableCellEdit(key, selection: selection) { return apply(cell, joins: !isReturn) }
        var edit = MarkdownKeys.edit(key, document, selection: selection, closers: typingClosers,
                                     lineEnding: lineEndingString, rules: Self.noteRules)
        // The Mac: Return on a plain line is a step of its own too, as in a list. The text view's typing step there
        // runs on across Return, so one Cmd-Z took back the typing before it as well (undo.type-enter-type); here
        // Return starts a group that the keys after it join.
        if edit == nil, isReturn, Self.pauseMarksOn {
            let end = selection.location + (lineEndingString as NSString).length
            edit = MDEdit(changes: [.init(selection, lineEndingString)], selection: NSRange(location: end, length: 0))
        }
        guard let edit else { return false }
        guard keepsTables(edit) else { return true }
        let joins: Bool
        if case .backspace = key { joins = true } else { joins = edit.changes.isEmpty }
        return apply(edit, joins: joins)
    }

    /// Pairs, wraps and Backspace in an empty pair for notes (`MarkdownNotePairs`); text documents keep
    /// their own rule (`MarkdownTyping`).
    static let noteRules = MarkdownKeys.Rules.note

    func markdownKey(_ key: MarkdownKey) {
        guard canType, textView.isFirstResponder else { return }
        let s = textView.selectedRange
        if let cell = tableCellEdit(key.mdKey, selection: s) {
            _ = apply(cell, joins: false)
            return
        }
        let edit = MarkdownKeys.edit(key.mdKey, document, selection: s, closers: typingClosers,
                                     lineEnding: lineEndingString, rules: Self.noteRules)
        if let edit, keepsTables(edit) { _ = apply(edit, joins: false) }
    }

    /// Option-arrows, Cmd-arrows, Home and End (`MarkdownMotion`). A Cmd-arrow on a wrapped
    /// line whose target is on another visual line goes to the visual line's edge, as the text view does.
    func markdownMove(_ move: MarkdownMove) {
        guard !loading, textView.isFirstResponder, textView.markedTextRange == nil else { return }
        let sel = textView.selectedRange
        let anchor: Int
        if let m = moveAnchor, m.selection == sel {
            anchor = m.anchor
        } else {
            anchor = sel.length == 0 || move.forward ? sel.location : sel.location + sel.length
        }
        let head = anchor == sel.location ? sel.location + sel.length : sel.location
        var to: Int
        switch move {
        case .group:
            if !move.extend, sel.length > 0 {
                to = move.forward ? sel.location + sel.length : sel.location
            } else {
                let hidden = mode == .livePreview ? MarkdownMotion.hidden(document, in: around(head), selection: sel) : []
                to = MarkdownMotion.group(document, from: head, forward: move.forward, hidden: hidden)
            }
        case .line:
            to = move.forward ? MarkdownMotion.lineEnd(document, from: head) : MarkdownMotion.lineStart(document, from: head)
            if !sameVisualLine(head, to), let edge = visualLineEdge(head, forward: move.forward) { to = edge }
        case .paragraph:
            to = MarkdownMotion.paragraph(document, from: head, forward: move.forward)
        }
        to = max(0, min(to, textView.textStorage.length))
        let new = move.extend ? NSRange(location: min(anchor, to), length: abs(to - anchor)) : NSRange(location: to, length: 0)
        if case .line = move { movingByKey = false } else { movingByKey = true }
        textView.selectedRange = new
        movingByKey = nil
        moveAnchor = move.extend ? (anchor, new) : nil
        textView.scrollRangeToVisible(NSRange(location: to, length: 0))
    }

    /// Live Preview: where the caret goes instead of a delete that would reach a hidden fence line
    /// (`MarkdownEditing.hiddenFenceStop`).
    func hiddenFenceStop(_ range: NSRange) -> Int? {
        guard mode == .livePreview else { return nil }
        return MarkdownEditing.hiddenFenceStop(document, range, selection: textView.selectedRange)
    }

    /// The caret onto a hidden fence line instead of a delete (`hiddenFenceStop`), in view.
    func stopAtFence(_ p: Int) {
        textView.selectedRange = NSRange(location: p, length: 0)
        textView.scrollRangeToVisible(NSRange(location: p, length: 0))
    }

    /// Option-Backspace back to where Option-Left goes, Cmd-Backspace to the line start (the visual line's on a wrapped
    /// line); one undo step like any rule. A selection is deleted as it is.
    func markdownDelete(group: Bool) {
        guard canType, textView.isFirstResponder else { return }
        let sel = textView.selectedRange
        var to: Int
        if sel.length > 0 {
            to = sel.location
        } else if group {
            let hidden = mode == .livePreview ? MarkdownMotion.hidden(document, in: around(sel.location), selection: sel) : []
            to = MarkdownMotion.group(document, from: sel.location, forward: false, hidden: hidden)
        } else {
            to = MarkdownMotion.lineStartForDelete(document, from: sel.location)
            if to < sel.location, !sameVisualLine(sel.location, to), let edge = visualLineEdge(sel.location, forward: false),
               edge < sel.location {
                to = edge
            }
        }
        let end = sel.length > 0 ? sel.location + sel.length : sel.location
        // In a grid table's cell: back to the cell's text start at most.
        if sel.length == 0, mode == .livePreview,
           let start = MDTableEditing.deletionStart(to, end: end, document, selection: sel) { to = start }
        // Never into the hidden YAML above the text.
        if let allowed = propertiesGuard(NSRange(location: to, length: end - to)) { to = allowed.location }
        guard to < end else { return }
        if let stop = hiddenFenceStop(NSRange(location: to, length: end - to)) {
            stopAtFence(stop)
            return
        }
        let edit = MDEdit(changes: [.init(NSRange(location: to, length: end - to), "")], selection: NSRange(location: to, length: 0))
        guard keepsTables(edit) else { return }
        _ = apply(edit, joins: true)
    }

    // MARK: Undo groups

    /// How many groups are kept for Undo (each holds a copy of the note from before it).
    static let undoGroupLimit = 4
    /// Notes longer than this (UTF-16 units) keep the text view's own undo steps as they are.
    static let undoGroupMaxUnits = 2_000_000

    /// DEBUG: the grouping's decisions in the log, with `-NibUndoLog`.
    func groupLog(_ s: @autoclosure () -> String) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NibUndoLog") { NSLog("[NibUndoGroup] \(s())") }
        #endif
    }

    func clearUndoGroups() {
        pendingGroupStep = nil
        passOverMark = false
        pauseMark?.cancel()
        pauseMark = nil
        undoneGroup = nil
        pauseSkipped = false
        undoGroups.removeAll()
        redoGroups.removeAll()
        groupOpen = false
    }

    private func pushUndoGroup(_ g: MDUndoGroup) {
        undoGroups.append(g)
        trimUndoGroups()
    }

    /// The oldest groups over the limit go; a group passed by Cmd-Z keeps its place among the rest.
    private func trimUndoGroups() {
        let n = undoGroups.count - Self.undoGroupLimit
        guard n > 0 else { return }
        undoGroups.removeFirst(n)
        if let u = undoneGroup { undoneGroup = u.since >= n ? (u.group, u.since - n) : nil }
    }

    /// The selection changed: a caret move away from where the open group left it ends the group.
    func noteSelection(_ s: NSRange) {
        guard !applyingRule, !sourceUndo.isUndoing, !sourceUndo.isRedoing, !groupingUndo else { return }
        keySelection = s
        if groupOpen, let g = undoGroups.last, g.selection != s { groupOpen = false }
    }

    /// A text storage edit that is not an Undo or Redo. A key (typing or deleting at the caret) joins the open group
    /// within half a second or starts a group; anything else (a paste, a replacement made in code, composing text)
    /// leaves no group open. Rules record their own edits (`noteRuleEdit`).
    func noteTextEdit(_ range: NSRange, old: some Collection<UInt16>, new: [UInt16]) {
        guard !groupingUndo, !sourceUndo.isUndoing, !sourceUndo.isRedoing else { return }
        // An edit that changes no characters (the Mac's spelling marks replace a word with itself) is not an edit here:
        // it neither joins nor ends a group, nor moves where the next group starts.
        let c = MarkdownEditing.changed(range, old: old, new: new)
        guard c.range.length > 0 || c.newLength > 0 else { return }
        noteEdits += 1
        groupLog("edit \(range) old \(old.count) new \(new.count) rule \(applyingRule) command \(textView.commandEdits) can undo \(sourceUndo.canUndo)")
        guard !applyingRule else { return }
        redoGroups.removeAll()
        guard textView.commandEdits == 0, textView.markedTextRange == nil, document.units.count <= Self.undoGroupMaxUnits
        else { groupOpen = false; return }
        let from = c.range.location - range.location
        let edit = MDUndoGroup.Edit(range: c.range, inserted: Array(new[from..<from + c.newLength]),
                                    selection: NSRange(location: c.range.location + c.newLength, length: 0))
        let now = ProcessInfo.processInfo.systemUptime
        // A line break typed (Return on a plain line) starts a group.
        let lineBreak = edit.inserted.first.map { $0 == 10 || $0 == 13 } ?? false
        if groupOpen, !lineBreak, var g = undoGroups.last, g.joins(c.range, at: joinTime(g, now)) {
            g.add(edit, at: now)
            undoGroups[undoGroups.count - 1] = g
        } else {
            // `document` still holds the text from before this edit.
            var g = MDUndoGroup(base: document.units, selection: keySelection, at: now)
            g.add(edit, at: now)
            pushUndoGroup(g)
            groupOpen = true
        }
        keySelection = edit.selection
        schedulePauseMark()
    }

    /// A rule's exact step (`apply`): it joins the open group when `joins` and it is at the caret within the delay,
    /// or starts a group. `edit` nil: the rule only moved the caret.
    private func noteRuleEdit(_ edit: MDUndoGroup.Edit?, before: NSString?, selection: NSRange, joins: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        defer { keySelection = textView.selectedRange }
        guard let edit, let before else {
            if groupOpen, var g = undoGroups.last, joins,
               g.joins(NSRange(location: g.selection.location, length: 0), at: joinTime(g, now)) {
                g.add(MDUndoGroup.Edit(range: NSRange(location: g.selection.location, length: 0), inserted: [],
                                       selection: textView.selectedRange), at: now)
                undoGroups[undoGroups.count - 1] = g
            }
            return
        }
        redoGroups.removeAll()
        guard before.length <= Self.undoGroupMaxUnits else { clearUndoGroups(); return }
        if joins, groupOpen, var g = undoGroups.last, g.joins(edit.range, at: joinTime(g, now)) {
            g.add(edit, at: now)
            undoGroups[undoGroups.count - 1] = g
        } else {
            var base = [UInt16](repeating: 0, count: before.length)
            before.getCharacters(&base, range: NSRange(location: 0, length: before.length))
            var g = MDUndoGroup(base: base, selection: selection, at: now)
            g.add(edit, at: now)
            pushUndoGroup(g)
        }
        groupOpen = true
        schedulePauseMark()
    }

    // MARK: Pause marks

    /// The Mac only: there the text view's typing step runs on across pauses and Returns (real keys).
    static let pauseMarksOn = InputStyleMode.isPointerFirst

    /// The time a key is judged at for joining the open group: on the Mac the pause mark ends a group, not the clock,
    /// so while it is still due a key joins however late it comes (the mark runs late when the main thread is busy, and
    /// a group ended without one would leave the text view's typing step running on).
    private func joinTime(_ g: MDUndoGroup, _ now: TimeInterval) -> TimeInterval {
        guard Self.pauseMarksOn, let p = pauseMark, !p.isCancelled else { return now }
        return g.last
    }

    /// Half a second after the last key of a group, a pause mark (`markPause`).
    private func schedulePauseMark() {
        guard Self.pauseMarksOn else { return }
        pauseMark?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.markPause() }
        pauseMark = item
        DispatchQueue.main.asyncAfter(deadline: .now() + MDUndoGroup.delay + 0.05, execute: item)
    }

    /// The text view's typing step runs on across pauses, where a note starts a new step: an empty undo step here
    /// ends it (the text view extends a typing step only while it is on top of the stack, #448). Undo passes over the
    /// mark (`pauseMarkTaken`), so it is never a step of its own; its Undo registers nothing, so Redo never meets it.
    /// Only between undo groups of the text view (grouping level 0), never during an Undo, Redo or composing.
    /// `leaving`: the text view is giving up the keyboard (a mark still due runs at once, before another field that may
    /// share the undo manager takes keys); otherwise only while the text view has the keyboard.
    func markPause(leaving: Bool = false) {
        pauseMark = nil
        let m = sourceUndo
        guard leaving || textView.isFirstResponder, groupOpen, isWritable, !loading, !isClosing, m.groupingLevel == 0, !m.isUndoing, !m.isRedoing,
              m.isUndoRegistrationEnabled, textView.markedTextRange == nil, m.canUndo else { return }
        groupOpen = false
        groupLog("pause mark")
        registerPauseMark()
    }

    /// A step of its own, closed at once: left to the undo manager it would open a step that stays open to the end of
    /// the run loop pass and take in a key or spelling mark already waiting, which one Undo would then take back with
    /// the mark and pass over the step below too. It keeps the name of the step below it (Edit > Undo Typing).
    private func registerPauseMark() {
        let m = sourceUndo
        let name = m.undoActionName
        let byEvent = m.groupsByEvent
        m.groupsByEvent = false
        m.beginUndoGrouping()
        m.registerUndo(withTarget: self) { [weak m] vc in vc.pauseMarkTaken(m) }
        m.setActionName(name)
        m.endUndoGrouping()
        m.groupsByEvent = byEvent
    }

    /// Runs inside the Undo that took back a mark: nothing to put back (the undo manager drops the empty redo step,
    /// and `SpellMarkUndo` is told so), then one more ordinary Undo once this one has finished (`sourceDidUndo`).
    /// Only for the undo manager the mark was registered on (a Mac tab moved to another window has another one).
    private func pauseMarkTaken(_ m: UndoManager?) {
        guard let m else { return }
        // Whoever owns the manager now, its Undo of the mark left nothing to redo.
        SpellMarkUndo.undoLeavesNoRedo(m)
        guard m === sourceUndo else { return }
        passOverMark = true
    }

    /// After an Undo that passed a mark: the next one, as the user's own (groups go on as after any Undo).
    private func passOver() {
        let m = sourceUndo
        guard isWritable, !loading, !isClosing, !m.isUndoing, !m.isRedoing, textView.markedTextRange == nil, m.canUndo
        else { return }
        if SpellMarkUndo.isOn { SpellMarkUndo.undo(m) } else { m.undo() }
    }

    /// The next grouped Undo or Redo, on the next main-queue pass (after the one that ran has finished).
    private func scheduleGroupStep(_ step: @escaping () -> Void) {
        pendingGroupStep = step
        DispatchQueue.main.async { [weak self] in
            guard let self, let p = self.pendingGroupStep else { return }
            self.pendingGroupStep = nil
            p()
        }
    }

    /// Before the Mac's Undo or Redo command: grouped steps still to come of the last one run first, so a quick second
    /// Cmd-Z starts where the first one ends.
    func finishGroupSteps() {
        var n = 0
        while let p = pendingGroupStep, n < 10_000 {
            pendingGroupStep = nil
            p()
            n += 1
        }
    }

    /// After an Undo: when the note is now an earlier state of the last group (UIKit can keep a step per key, and
    /// every rule has its own), ordinary Undos follow once this one has finished, one per pass, until the note is as
    /// it was before the group; then the selection from before it too (the caret goes back where it was, where UIKit
    /// selects text a deletion brings back). Nothing is registered, removed or paused.
    @objc func sourceDidUndo(_ note: Notification) {
        guard (note.object as AnyObject?) === sourceUndo, !groupingUndo else { return }
        // The user's own Undo: a grouped step still to come stops (on the Mac the menu command counts it, since one
        // Cmd-Z there can run several undo steps).
        if !SpellMarkUndo.isOn { noteEdits += 1 }
        groupOpen = false
        keySelection = textView.selectedRange
        groupLog("did undo, groups \(undoGroups.map(\.count)) edits \(noteEdits) waiting \(pendingGroupStep != nil)")
        pauseMark?.cancel()
        pauseMark = nil
        if passOverMark {
            // The Mac's Cmd-Z can take spelling marks above the pause mark with it: a group's step scheduled for those
            // runs first (it finds the group's text unchanged and keeps the group next), then the Undo goes on.
            passOverMark = false
            let before = pendingGroupStep
            // A key handled before this pass (queued behind the Cmd-Z) is on top now: the Undo stops there.
            let edits = noteEdits
            scheduleGroupStep { [weak self] in
                guard let self else { return }
                let typed = self.noteEdits != edits
                // A group the Cmd-Z found only spelling marks above goes back under the queued key's group, so a
                // later Undo still takes it back whole.
                if typed, before != nil, let u = self.undoneGroup {
                    self.undoneGroup = nil
                    if let restored = MDUndoGroup.restore(u.group, under: self.undoGroups, since: u.since) {
                        self.undoGroups = restored
                        self.trimUndoGroups()
                    } else {
                        // Something else came between (a paste): only the passed group is given up, with the groups
                        // under it, which a later Undo can no longer reach whole. The queued key's own group and its
                        // pause mark stay.
                        self.undoGroups.removeFirst(min(u.since, self.undoGroups.count))
                    }
                    return
                }
                before?()
                if !typed { self.passOver() }
            }
            return
        }
        // One group per command: the Mac's Cmd-Z can run several undo steps (spelling marks with the user's step), and
        // a group's step is already waiting for the first.
        guard pendingGroupStep == nil, let g = undoGroups.popLast() else { return }
        let edits = noteEdits
        undoneGroup = (g, undoGroups.count)
        scheduleGroupStep { [weak self] in self?.continueGroupedUndo(g, below: g.count + 1, edits: edits) }
    }

    /// `below`: the group's state before the last Undo; each Undo must land on an earlier one. `edits`: no other edit
    /// or Undo of the user's may have come since.
    private func continueGroupedUndo(_ g: MDUndoGroup, below: Int, edits: Int) {
        undoneGroup = nil
        let m = sourceUndo
        // Where the pass leaves the caret is where the next group starts.
        defer { if !m.isUndoing, !m.isRedoing { keySelection = textView.selectedRange } }
        groupLog("undo step below \(below) edits \(edits)/\(noteEdits) undoing \(m.isUndoing) level \(m.groupingLevel)")
        // UndoManager closes one open group itself before an Undo (the iPhone's text view keeps its typing group open)
        // and raises with more.
        guard edits == noteEdits, isWritable, !loading, !isClosing, !m.isUndoing, !m.isRedoing, m.groupingLevel <= 1,
              textView.markedTextRange == nil else { return }
        let text = document.units
        let found = g.index(of: text, below: below)
        groupLog("undo step at \(found.map(String.init) ?? "none") of \(g.count), can undo \(m.canUndo), length \(text.count)")
        guard let i = found else {
            // Not this group's state: grouping starts afresh from here.
            clearUndoGroups()
            return
        }
        if i == g.count {
            // The Undo took back something after the group (a paste, say): the group stays next.
            pushUndoGroup(g)
            return
        }
        if i == 0 {
            let s = g.baseSelection, n = textView.textStorage.length
            if textView.selectedRange != s, s.location + s.length <= n {
                groupingUndo = true
                textView.selectedRange = s
                groupingUndo = false
                keySelection = s
            }
            redoGroups.append(g)
            return
        }
        guard m.canUndo else { return }
        groupingUndo = true
        if SpellMarkUndo.isOn { SpellMarkUndo.undo(m) } else { m.undo() }
        groupingUndo = false
        passOverMark = false
        let after = document.units
        if g.index(of: after, below: i) == nil {
            // The Undo took more than a step of the group (a UIKit step holding earlier typing): one Redo puts it back,
            // as without grouping; when it changed nothing, nothing more happens.
            if !after.elementsEqual(text), m.canRedo {
                groupingUndo = true
                if SpellMarkUndo.isOn { SpellMarkUndo.redo(m) } else { m.redo() }
                groupingUndo = false
            }
            clearUndoGroups()
            return
        }
        scheduleGroupStep { [weak self] in self?.continueGroupedUndo(g, below: i, edits: edits) }
    }

    /// After a Redo of the first step of a group an Undo took back: the rest of the group comes back too, one ordinary
    /// Redo per pass while the note is a state of the group.
    @objc func sourceDidRedo(_ note: Notification) {
        guard (note.object as AnyObject?) === sourceUndo, !groupingUndo else { return }
        if !SpellMarkUndo.isOn { noteEdits += 1 }
        groupOpen = false
        keySelection = textView.selectedRange
        pauseMark?.cancel()
        guard pendingGroupStep == nil, let g = redoGroups.popLast() else { return }
        let edits = noteEdits
        scheduleGroupStep { [weak self] in self?.continueGroupedRedo(g, above: -1, edits: edits) }
    }

    private func continueGroupedRedo(_ g: MDUndoGroup, above: Int, edits: Int) {
        let m = sourceUndo
        // Where the pass leaves the caret is where the next group starts.
        defer { if !m.isUndoing, !m.isRedoing { keySelection = textView.selectedRange } }
        guard edits == noteEdits, isWritable, !loading, !isClosing, !m.isUndoing, !m.isRedoing, m.groupingLevel <= 1,
              textView.markedTextRange == nil else { return }
        let text = document.units
        guard let j = g.index(of: text, above: above) else {
            clearUndoGroups()
            return
        }
        if j == 0 {
            // The Redo put back something before the group: the group stays next.
            redoGroups.append(g)
            return
        }
        if j == g.count {
            let s = g.selection, n = textView.textStorage.length
            if textView.selectedRange != s, s.location + s.length <= n {
                groupingUndo = true
                textView.selectedRange = s
                groupingUndo = false
                keySelection = s
            }
            // All back: the next Undo takes the group out again; new keys start a group of their own.
            pushUndoGroup(g)
            groupOpen = false
            return
        }
        guard m.canRedo else { return }
        groupingUndo = true
        if SpellMarkUndo.isOn { SpellMarkUndo.redo(m) } else { m.redo() }
        groupingUndo = false
        passOverMark = false
        let after = document.units
        if g.index(of: after, above: j) == nil {
            // The Redo took more than a step of the group: one Undo puts it back.
            if !after.elementsEqual(text), m.canUndo {
                groupingUndo = true
                if SpellMarkUndo.isOn { SpellMarkUndo.undo(m) } else { m.undo() }
                groupingUndo = false
            }
            clearUndoGroups()
            return
        }
        scheduleGroupStep { [weak self] in self?.continueGroupedRedo(g, above: j, edits: edits) }
    }

    /// The caret's line and the lines before and after it: where a word move can go.
    private func around(_ p: Int) -> NSRange {
        let ns = textView.textStorage.string as NSString
        let line = ns.lineRange(for: NSRange(location: min(p, ns.length), length: 0))
        let start = line.location > 0 ? ns.lineRange(for: NSRange(location: line.location - 1, length: 0)).location : 0
        let end = line.location + line.length < ns.length ? NSMaxRange(ns.lineRange(for: NSRange(location: NSMaxRange(line), length: 0)))
            : NSMaxRange(line)
        return NSRange(location: start, length: end - start)
    }

    private func position(_ p: Int) -> UITextPosition? {
        textView.position(from: textView.beginningOfDocument, offset: p)
    }

    private func sameVisualLine(_ a: Int, _ b: Int) -> Bool {
        guard let pa = position(a), let pb = position(b) else { return true }
        let ra = textView.caretRect(for: pa), rb = textView.caretRect(for: pb)
        return abs(ra.midY - rb.midY) < max(1, min(ra.height, rb.height) / 2)
    }

    private func visualLineEdge(_ p: Int, forward: Bool) -> Int? {
        guard let pos = position(p),
              let edge = textView.tokenizer.position(from: pos, toBoundary: .line,
                                                     inDirection: forward ? .storage(.forward) : .storage(.backward))
        else { return nil }
        return textView.offset(from: textView.beginningOfDocument, to: edge)
    }

    /// Paste of plain text through a rule (a URL over a selection becomes a link). False: the text view pastes.
    func markdownPaste(_ text: String) -> Bool {
        guard canType, textView.isFirstResponder else { return false }
        if let cell = tableCellEdit(.paste(text), selection: textView.selectedRange) { return apply(cell, joins: false) }
        guard let edit = MarkdownKeys.edit(.paste(text), document, selection: textView.selectedRange, closers: typingClosers,
                                           lineEnding: lineEndingString, rules: Self.noteRules) else { return false }
        guard keepsTables(edit) else { return true }
        return apply(edit, joins: false)
    }

    /// The rule's changes in order, as one undo step, then its selection. `joins`: the step may join the keys before
    /// it in one undo group (`MDUndoGroup`); Return, Tab, format keys and rule pastes start a group of their own,
    /// which the keys after them join. (A paste the text view makes itself starts none: keys after it start a group.)
    /// False when nothing was made (the key then goes to the text view as typed).
    ///
    /// The undo steps before the rule stay undoable: UIKit would empty the stack on the storage edit
    /// (`MarkdownUndoKeep`).
    @discardableResult
    func apply(_ edit: MDEdit, joins: Bool = false) -> Bool {
        var edit = edit
        // Live Preview with the Properties block: a rule never reaches into the hidden YAML (Delete Line on the only
        // line of text would take the closing line's line break). Changes are cut at the text's start.
        if let start = MarkdownProperties.showsBlock(document)?.bodyStart, mode == .livePreview, !propertiesSource,
           edit.changes.contains(where: { $0.range.location < start }) {
            var kept = 0
            edit.changes = edit.changes.compactMap { c in
                guard c.range.location < start else { return c }
                let end = c.range.location + c.range.length
                // Wholly in the YAML: dropped. One that ends at the text's start keeps its insertion there.
                guard end > start || (end == start && !c.text.isEmpty) else { return nil }
                kept += start - c.range.location
                return .init(NSRange(location: start, length: end - start), c.text)
            }
            // Nothing left: the key does nothing (and the caret stays).
            if edit.changes.isEmpty { return true }
            // The YAML units kept push what follows to the right.
            func shift(_ x: Int) -> Int { x >= start - kept ? x + kept : x }
            edit.selection.location = shift(edit.selection.location)
            edit.addedClosers = edit.addedClosers.map(shift)
        }
        // Every change must fit the text it applies to, or none is made (the document and the storage disagree).
        var length = textView.textStorage.length
        for c in edit.changes {
            guard c.range.location >= 0, c.range.location + c.range.length <= length else { return false }
            length += c.text.utf16.count - c.range.length
        }
        var span: ((old: NSRange, new: NSRange), NSString, NSRange)?
        if !edit.changes.isEmpty {
            // One undo step of its own, recorded exactly: UIKit's typing step before it does not run on over it, and
            // Undo puts back the characters and the selection from before the key.
            // A copy: the storage's string is its live, mutable backing store.
            let oldText = NSString(string: textView.textStorage.string)
            let oldSelection = textView.selectedRange
            replaceSource { storage in
                for c in edit.changes {
                    storage.replaceCharacters(in: c.range, with: NSAttributedString(string: c.text, attributes: styles.bodyAttributes))
                }
            }
            span = (Self.changedSpan(old: oldText, new: textView.textStorage.string as NSString), oldText, oldSelection)
        }
        length = textView.textStorage.length
        let sel = NSRange(location: min(edit.selection.location, length),
                          length: min(edit.selection.length, max(0, length - edit.selection.location)))
        // The rule's own caret: the open undo group learns it with the rule's edit (`noteRuleEdit`), not as a move.
        groupingUndo = true
        textView.selectedRange = sel
        groupingUndo = false
        // One exact step of its own: on top of the stack it ends UIKit's typing step before it (UIKit extends a typing
        // step only while that step is on top), and Undo takes back the rule alone on the iPad and on the Mac (real
        // keys, checked through the window server).
        // The grouping of keys and rules into one Undo is `MDUndoGroup` (`sourceDidUndo`).
        if let span {
            registerSourceUndo(range: span.0.new, old: span.1.substring(with: span.0.old), selection: span.2, redoSelection: sel)
            let ns = textView.textStorage.string as NSString
            var inserted = [UInt16](repeating: 0, count: span.0.new.length)
            ns.getCharacters(&inserted, range: span.0.new)
            noteRuleEdit(MDUndoGroup.Edit(range: span.0.old, inserted: inserted, selection: sel), before: span.1,
                         selection: span.2, joins: joins)
        } else {
            // A rule that only moved the caret (over a closer): the open group goes on from there.
            noteRuleEdit(nil, before: nil, selection: sel, joins: joins)
        }
        typingClosers = MarkdownEditing.liveClosers(typingClosers + edit.addedClosers, units: document.units, selection: sel)
        textView.scrollRangeToVisible(sel)
        if edit.opensProperties, mode == .livePreview {
            // `---` on the first line: the Properties block opens with a new property's name.
            DispatchQueue.main.async { [weak self] in
                self?.refreshProperties()
                self?.propertiesView.beginNewProperty()
            }
        }
        return true
    }

    /// Edits the storage directly, telling the keyboard (its own copy of the text, for predictions and autocorrection)
    /// that the text changed. The storage delegate keeps the parse in step, styles it and schedules the save.
    func replaceSource(_ edit: (NSTextStorage) -> Void) {
        applyingRule = true
        SpellMarkUndo.ownStepEdit = true
        defer {
            applyingRule = false
            SpellMarkUndo.ownStepEdit = false
        }
        textView.unmarkText()
        textView.inputDelegate?.textWillChange(textView)
        let storage = textView.textStorage
        MarkdownUndoKeep.during(sourceUndo) {
            storage.beginEditing()
            edit(storage)
            storage.endEditing()
        }
        textView.inputDelegate?.textDidChange(textView)
    }

    /// The stretch where `old` and `new` differ: its range in each.
    static func changedSpan(old: NSString, new: NSString) -> (old: NSRange, new: NSRange) {
        let a = old.length, b = new.length
        var prefix = 0
        while prefix < a, prefix < b, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < a - prefix, suffix < b - prefix, old.character(at: a - 1 - suffix) == new.character(at: b - 1 - suffix) {
            suffix += 1
        }
        return (NSRange(location: prefix, length: a - prefix - suffix), NSRange(location: prefix, length: b - prefix - suffix))
    }

    var sourceUndo: UndoManager { textView.undoManager ?? ownUndo }

    /// Undo puts `old` back over `range` (and `selection`), when the text there is still what the rule left; redo the
    /// same way back. Undo after an outside change finds the stack cleared (`applyOutside`).
    func registerSourceUndo(range: NSRange, old: String, selection: NSRange, redoSelection: NSRange) {
        let ns = textView.textStorage.string as NSString
        guard range.location + range.length <= ns.length else { return }
        let expected = ns.substring(with: range), length = ns.length
        sourceUndo.registerUndo(withTarget: self) { vc in
            vc.restoreSource(range: range, expected: expected, length: length, old: old, selection: selection,
                             redoSelection: redoSelection)
        }
    }

    /// The whole text's length is checked too: a rule that only deleted has nothing to compare at its range.
    private func restoreSource(range: NSRange, expected: String, length: Int, old: String, selection: NSRange,
                               redoSelection: NSRange) {
        let ns = textView.textStorage.string as NSString
        guard isWritable, !loading, ns.length == length, range.location + range.length <= ns.length,
              ns.substring(with: range) == expected else {
            // Not restored (the note turned read-only, or the text is not what this step left, which nothing known
            // does): the steps below would not fit the text. The stack is emptied once this undo has finished running.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let m = self.sourceUndo
                m.removeAllActions()
                SpellMarkUndo.cleared(m)
                self.clearUndoGroups()
            }
            return
        }
        replaceSource { $0.replaceCharacters(in: range, with: NSAttributedString(string: old, attributes: styles.bodyAttributes)) }
        typingClosers.removeAll()
        let length = textView.textStorage.length
        textView.selectedRange = NSRange(location: min(selection.location, length),
                                         length: min(selection.length, max(0, length - selection.location)))
        keySelection = textView.selectedRange
        // Redo: the rule's text again.
        let back = NSRange(location: range.location, length: (old as NSString).length)
        let restored = textView.textStorage.length
        sourceUndo.registerUndo(withTarget: self) { vc in
            vc.restoreSource(range: back, expected: old, length: restored, old: expected, selection: redoSelection,
                             redoSelection: selection)
        }
    }
}
