import UIKit
import NibFormat
import NibStore
import NibEditing
import NibTextLayout

/// Another device's edits in an open text document (FORMAT.md section 11 "Merging"). The package's presenter reports a
/// changed file; the editor merges it with what it shows (saved or not) and replaces only the blocks that changed. The
/// caret and selection stay in their block. Undo history is kept when no text in the editor changed and cleared
/// otherwise (an undo step recorded before the merge would write old text over the other device's), and the badge
/// says so. Conflict copies (a block both devices edited) carry a tinted bar; the edit menu resolves them.
extension TextDocumentViewController {
    /// Runs `op` after every save or merge queued before it, so each reads the editor only after the previous one is shown.
    func inSyncOrder(_ op: @escaping @MainActor () async throws -> Void) async throws {
        let previous = syncTail
        let task = Task { @MainActor in
            await previous?.value
            try await op()
        }
        syncTail = Task { _ = try? await task.value }
        try await task.value
    }

    func startRemoteChanges(_ pkg: TextDocumentPackage) {
        // Only the stream is held here: the package (and its presenter) goes when the editor lets it go.
        let stream = pkg.remoteChanges
        remoteTask?.cancel()
        Task { await pkg.watchRemoteChanges() }
        remoteTask = Task { [weak self] in
            for await note in stream {
                guard let self else { return }
                self.remoteChanged(note)
            }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(syncDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(syncWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// The presenter must not stay registered in the background; changes made meanwhile are read on return.
    @objc func syncDidEnterBackground() {
        guard let package else { return }
        Task { await package.stopWatching() }
    }

    @objc func syncWillEnterForeground() {
        // A kept (hidden) editor resumes when its tab shows again (`keptResume`).
        guard let package, !didFinish, !isParked, remoteTask != nil else { return }
        Task { [weak self] in
            await package.watchRemoteChanges()
            self?.remoteChanged(TextRemoteNote(versions: true))
        }
    }

    /// Closing the document: the presenter is unregistered at once (a presenter left registered in a suspended app
    /// makes other processes wait).
    func stopRemoteChanges() {
        remoteTask?.cancel()
        remoteTask = nil
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        guard let package else { return }
        Task { await package.closeWatching() }
    }

    /// Waits while an input method composes (marked text): replacing text under it would break the composition.
    func waitForComposition() async {
        var waited = 0
        while textView.markedTextRange != nil || bandEditor?.isComposing == true, waited < 600 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
    }

    func remoteChanged(_ note: TextRemoteNote) {
        Task { try? await inSyncOrder { [weak self] in await self?.remoteStep(note) } }
    }

    private func remoteStep(_ note: TextRemoteNote) async {
        guard let package, isWritable, !loading, !didFinish, !isParked, !evictsWithoutWrite else { return }
        if let root, root.mode == .iCloud {
            // Conflict versions first (as on open), whatever the note says: a versions message can arrive late or be
            // folded into a plain change. A losing version made here is merged into the file before it is read.
            _ = note
            let current = await package.url
            _ = try? await CloudVersions.resolveConflicts(at: current, root: root)
        }
        await waitForComposition()
        // A header or footer being typed is part of the document the merge starts from (else a page change from the
        // other device would load over it).
        bandEditor?.commit(silently: true)
        let generation = editGeneration
        let captured = currentDocumentWithStamps()
        // With nothing unsaved, the merge starts from the document as read, not the editor's rebuild of it: a rebuild
        // that is not exact (a block holding a line break, a lone empty block) would count as our change, be saved and
        // stamp a document 1.0.0 wrote, which then opens read-only there although nobody edited it here.
        let ours = editGeneration == savedGeneration ? await package.document : captured
        guard let remote = try? await package.takeRemote(ours: ours) else { return }
        await waitForComposition()
        FieldPerf.emit("textRemoteMerge", ["conflicts": remote.result.conflicts.count, "save": remote.needsSave ? 1 : 0])
        let changed = await showMerged(remote.result, captured: captured)
        if changed { previewEdits.edited() }
        debugNote("sync: merged conflicts=\(remote.result.document.blocks.filter { $0.conflict != nil }.count) changed=\(changed ? 1 : 0) undo=\(activeUndo.canUndo ? 1 : 0)")
        // Local edits the file does not have yet are saved; otherwise the editor now matches the file.
        if remote.needsSave || editGeneration != generation {
            markEdited()
        } else {
            savedGeneration = editGeneration
        }
    }

    /// Shows `merged` (a merge made from `captured`). Edits typed since `captured` are merged on top first; conflict
    /// copies that merge makes go to the package (`adoptEditorCopies`) once the editor shows them. Returns whether text
    /// in the editor changed.
    @discardableResult
    func showMerged(_ merged: TextMerge.Result, captured: TextDocument) async -> Bool {
        let (changedText, copies) = showMergedNow(merged, captured: captured)
        if !copies.isEmpty, let package { await package.adoptEditorCopies(copies) }
        return changedText
    }

    /// `showMerged` up to the package step, in one main-actor turn (typing must not land between reading the editor
    /// and replacing its blocks).
    private func showMergedNow(_ merged: TextMerge.Result, captured: TextDocument) -> (Bool, [TextBlock]) {
        var target = merged.document
        var copies: [TextBlock] = []
        bandEditor?.commit(silently: true)
        let now = currentDocument()
        if !Self.sameBlocks(now.blocks, captured.blocks) || now.page != captured.page
            || now.markdownTyping != captured.markdownTyping {
            let typed = TextMerge.merge(base: captured, ours: now, theirs: target)
            target = typed.document
            copies = typed.conflicts.compactMap { id in target.blocks.first { $0.id == id } }
        }
        let changedText = replaceBlocks(now: now, target: target)
        baseDocument = target
        // Comment records come with the merge too (a save writes `comments`, and anchors without a record are dropped).
        if target.comments != comments || target.suggestions != suggestions {
            comments = target.comments
            suggestions = target.suggestions
            redrawMarks()
            reloadCommentPanels()
        }
        // Another device switched the document between Word-style and Hybrid (`markdownTyping` merges per key).
        if target.markdownTyping != markdownTypingMode {
            markdownTypingMode = target.markdownTyping
            applyMarkdownTypingSetting()
        }
        let pageChanged = target.page != pageFormat
        if pageChanged {
            bandEditor?.forgetUndoBase()
            pageFormat = target.page
            // Another device turned the document pageless or back (`page.pageless` merges like every page field).
            if !updatePageMode(), pageView?.setSetup(PageSetup(target.page)) == true {
                view.setNeedsLayout()
                view.layoutIfNeeded()
                relayout()
            }
            NotificationCenter.default.post(name: Self.pageFormatChanged, object: self)
        }
        let conflicts = target.blocks.filter { $0.conflict != nil }.count
        // A Page Setup undo step holds the whole old setup: undoing it would put back what the other device changed.
        if pageChanged && !changedText {
            activeUndo.removeAllActions()
            SpellMarkUndo.cleared(activeUndo)
            ownUndo.removeAllActions()
            updateUndo()
        }
        let fieldNote = TextMerge.fieldConflictNote(merged.fieldConflicts).map { " " + $0 } ?? ""
        guard changedText || !merged.conflicts.isEmpty || !fieldNote.isEmpty else { return (false, copies) }
        if changedText {
            activeUndo.removeAllActions()
            SpellMarkUndo.cleared(activeUndo)
            ownUndo.removeAllActions()
            updateUndo()
        }
        let undoNote = changedText ? " Undo history was cleared: undoing an earlier step could write over them." : ""
        let badge: SaveBadge
        if conflicts > 0 {
            badge = SaveBadge(text: "Edited on two devices", tone: .warning,
                              detail: "Changes from another device were merged. \(conflicts == 1 ? "One paragraph was" : "\(conflicts) paragraphs were") "
                                + "edited on both devices: both versions are kept, one of them marked with a bar "
                                + "(it can be this device's own; the text cursor stays in the text you were typing). "
                                + "Select it and choose Keep This Version or Keep Both." + fieldNote + undoNote)
        } else {
            badge = SaveBadge(text: "Merged", tone: fieldNote.isEmpty ? .quiet : .warning,
                              detail: "Changes from another device were merged." + fieldNote + undoNote)
        }
        saveBadge.update(badge)
        let until = Date().addingTimeInterval(conflicts > 0 || !fieldNote.isEmpty ? 30 : 6)
        mergeNoticeUntil = until
        DispatchQueue.main.asyncAfter(deadline: .now() + until.timeIntervalSinceNow + 0.1) { [weak self] in
            guard let self, mergeNoticeUntil == until else { return }
            mergeNoticeUntil = nil
            if editGeneration == savedGeneration { saveBadge.update(.hidden) }
        }
        return (changedText, copies)
    }

    static func sameBlocks(_ a: [TextBlock], _ b: [TextBlock]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { TextMerge.same($0, $1) }
    }

    /// The text storage's paragraph ranges, one per block of `currentDocument()` (with the empty paragraph after a
    /// final newline).
    private func paragraphRanges() -> [NSRange] {
        let ns = textView.textStorage.string as NSString
        var out: [NSRange] = []
        var location = 0
        repeat {
            let pr = ns.paragraphRange(for: NSRange(location: location, length: 0))
            out.append(pr)
            location = NSMaxRange(pr)
        } while location < ns.length
        if ns.length > 0, ns.character(at: ns.length - 1) == 10 { out.append(NSRange(location: ns.length, length: 0)) }
        return out
    }

    /// Replaces the blocks between the common head and tail of `now` and `target` in one edit. Returns whether the
    /// text changed. The selection stays in its block (same offset, clamped); in a block that went, it moves to where
    /// the replaced blocks start.
    @discardableResult
    private func replaceBlocks(now: TextDocument, target: TextDocument) -> Bool {
        let storage = textView.textStorage
        let ranges = paragraphRanges()
        guard ranges.count == now.blocks.count else {
            rebuild(target)
            return true
        }
        let a = now.blocks, b = target.blocks
        var head = 0
        while head < a.count, head < b.count, TextMerge.same(a[head], b[head]) { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, TextMerge.same(a[a.count - 1 - tail], b[b.count - 1 - tail]) { tail += 1 }
        let endA = a.count - tail, endB = b.count - tail
        if head == endA && head == endB { return false }

        // Where each selection end sits: (block id, offset in the block).
        let sel = textView.selectedRange
        // A block whose text this merge moved into a conflict copy (without a common base the other device's version
        // can keep the id): the caret follows the text into the copy.
        let targetByID = Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let nowIDs = Set(a.map(\.id))
        func anchor(_ loc: Int) -> (Int, String, Int) {
            let k = ranges.lastIndex { $0.location <= loc } ?? 0
            var id = a[k].id
            if let kept = targetByID[id], kept.text != a[k].text,
               let copy = b.first(where: { $0.conflict?.of == id && $0.text == a[k].text && !nowIDs.contains($0.id) }) {
                id = copy.id
            }
            return (k, id, loc - ranges[k].location)
        }
        let selStart = anchor(sel.location), selEnd = anchor(NSMaxRange(sel))

        var start = head < ranges.count ? ranges[head].location : storage.length
        let end = endA < ranges.count ? ranges[endA].location : storage.length
        let piece = NSMutableAttributedString()
        var newStarts: [String: (Int, Int)] = [:]
        let toEnd = endA == a.count
        if toEnd && endB == head && head > 0 {
            // Blocks removed at the end: the newline before them goes too.
            start -= 1
        }
        for (n, block) in b[head..<endB].enumerated() {
            let para = TextStyles.paragraph(block, assetRoot: url)
            if toEnd && head > 0 && n == 0 && start == storage.length {
                // Appending after the last paragraph: it gets its newline first.
                piece.append(NSAttributedString(string: "\n", attributes: TextStyles.attributes(for: b[head - 1])))
            }
            newStarts[block.id] = (piece.length, para.length)
            piece.append(para)
            let last = n == endB - head - 1
            if !last || !toEnd {
                piece.append(NSAttributedString(string: "\n", attributes: TextStyles.attributes(for: block)))
            }
        }
        let replaced = NSRange(location: start, length: end - start)
        let offset = textView.contentOffset
        storage.beginEditing()
        storage.replaceCharacters(in: replaced, with: piece)
        storage.endEditing()
        if let last = b.last, b.count > 1, last.text.isEmpty, !last.type.isAtomic {
            trailingAttributes = TextStyles.attributes(for: last)
        }

        let delta = piece.length - replaced.length
        func place(_ p: (Int, String, Int)) -> Int {
            let (k, id, off) = p
            if k < head { return ranges[k].location + off }
            if k >= endA { return ranges[k].location + off + delta }
            if let (s, len) = newStarts[id] { return start + s + min(off, len) }
            return start
        }
        let from = min(place(selStart), storage.length)
        let to = max(from, min(place(selEnd), storage.length))
        textView.selectedRange = NSRange(location: from, length: to - from)
        textView.contentOffset = offset
        afterExternalEdit()
        return true
    }

    private func rebuild(_ target: TextDocument) {
        let offset = textView.contentOffset
        let sel = textView.selectedRange
        textView.attributedText = TextStyles.attributedString(target, assetRoot: url)
        if target.blocks.count > 1, let last = target.blocks.last, last.text.isEmpty, !last.type.isAtomic {
            trailingAttributes = TextStyles.attributes(for: last)
        }
        let length = textView.textStorage.length
        textView.selectedRange = NSRange(location: min(sel.location, length), length: 0)
        textView.contentOffset = offset
        afterExternalEdit()
    }

    /// What a typed edit refreshes, after text changed from outside the keyboard.
    private func afterExternalEdit() {
        attachHosts()
        lastParagraphCount = paragraphCount
        relayout()
        pageView?.setNeedsPaginate(after: .zero)
        updateHint()
        liveCount.setNeedsUpdate()
        docSidebar.setNeedsReload()
        finder.documentChanged()
    }

    // MARK: Conflict copies

    /// The block whose paragraph holds `location`, with its range.
    private func block(at location: Int) -> (TextBlock, NSRange)? {
        let doc = currentDocument()
        let ranges = paragraphRanges()
        guard ranges.count == doc.blocks.count else { return nil }
        guard let k = ranges.lastIndex(where: { $0.location <= location }) else { return nil }
        return (doc.blocks[k], ranges[k])
    }

    /// Edit menu items for a conflict copy (Keep This Version, Keep Both) or a block that has copies (Keep This
    /// Version).
    func conflictMenuItems(at location: Int) -> [UIMenuElement] {
        guard isWritable, let (block, _) = block(at: location) else { return [] }
        if let mark = block.conflict {
            return [
                UIAction(title: "Keep This Version", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                    self?.resolveConflict(copy: block.id, original: mark.of, keepCopy: true)
                },
                UIAction(title: "Keep Both", image: UIImage(systemName: "square.on.square")) { [weak self] _ in
                    self?.resolveConflict(copy: block.id, original: mark.of, keepCopy: false)
                },
            ]
        }
        let copies = currentDocument().blocks.filter { $0.conflict?.of == block.id }
        guard !copies.isEmpty else { return [] }
        return [UIAction(title: "Keep This Version", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
            self?.keepOriginal(block.id)
        }]
    }

    /// Keep This Version on a copy: its content replaces the block it conflicts with (which keeps its id and type when
    /// it is the title), and the copy goes. Keep Both: the copy stays as an ordinary block.
    private func resolveConflict(copy id: String, original: String, keepCopy: Bool) {
        var doc = currentDocument()
        guard let ci = doc.blocks.firstIndex(where: { $0.id == id }) else { return }
        var copy = doc.blocks[ci]
        copy.conflict = nil
        if keepCopy, let oi = doc.blocks.firstIndex(where: { $0.id == original }) {
            absorb(into: original, copies: [id])
            let wasTitle = doc.blocks[oi].type == .title
            copy.id = original
            if wasTitle && !copy.type.isAtomic { copy.type = .title }
            doc.blocks[oi] = copy
            doc.blocks.remove(at: ci)
        } else {
            doc.blocks[ci] = copy
            // Now a paragraph of its own: its comments and suggestions stop being its original's.
            doc = doc.detachingSharedMarks(ofBlock: id)
        }
        let records = doc.comments != comments || doc.suggestions != suggestions
        comments = doc.comments
        suggestions = doc.suggestions
        applyLocalEdit(doc)
        if records {
            redrawMarks()
            reloadCommentPanels()
        }
    }

    /// Keep This Version on the block itself: its conflict copies go.
    private func keepOriginal(_ id: String) {
        var doc = currentDocument()
        absorb(into: id, copies: doc.blocks.filter { $0.conflict?.of == id }.map(\.id))
        doc.blocks.removeAll { $0.conflict?.of == id }
        applyLocalEdit(doc)
    }

    /// The kept block's stamp takes in the discarded copies' (`TextDocumentPackage.absorbConflict`), in save order.
    private func absorb(into id: String, copies: [String]) {
        guard let package else { return }
        // Copies a merge in the editor made (typing during a remote read) reach the package in that step's sync turn;
        // their stamps are passed as well.
        let stamps = copies.compactMap { cid in baseDocument.blocks.first { $0.id == cid }.flatMap(TextMerge.valid) }
        Task { try? await inSyncOrder { await package.absorbConflict(into: id, copies: copies, stamps: stamps) } }
    }

    private func applyLocalEdit(_ doc: TextDocument) {
        let now = currentDocument()
        replaceBlocks(now: now, target: doc)
        // Like the other block commands, not on the undo stack; earlier typing steps could no longer find their text.
        activeUndo.removeAllActions()
        SpellMarkUndo.cleared(activeUndo)
        ownUndo.removeAllActions()
        markEdited()
    }
}

/// Carries a block's conflict mark (`conflict`) through the text storage.
nonisolated final class ConflictMarkBox: NSObject, @unchecked Sendable {
    let value: TextConflictMark
    init(_ value: TextConflictMark) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? ConflictMarkBox)?.value == value }
    override var hash: Int { value.hashValue }
}

