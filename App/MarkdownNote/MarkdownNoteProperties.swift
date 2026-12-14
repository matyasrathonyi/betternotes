import NibMarkdown
import UIKit

/// Frontmatter as the Properties block in Live Preview (`MarkdownPropertiesView`). The YAML's lines collapse
/// (`MarkdownStyler`) and the block sits in the text view's top inset, above the first line of text. The caret never
/// rests in the YAML (`MarkdownProperties.liveSelection`) unless the person chose Edit as Source. Every change is a
/// byte-exact edit of the one value, key or line it touches (`MDFrontmatter`), applied to the storage as one undo step.
extension MarkdownNoteViewController {
    static let foldedKey = "nib.md.propertiesFolded"

    func installProperties() {
        let p = propertiesView
        p.isHidden = true
        p.onChange = { [weak self] change in self?.commitProperty(change) }
        p.onLeave = { [weak self] in self?.leaveProperties() }
        p.onEditSource = { [weak self] in self?.editPropertiesAsSource() }
        p.onResize = { [weak self] in
            guard let self else { return }
            if !p.hasNewKey, MarkdownProperties.showsBlock(self.document) == nil || self.mode != .livePreview { self.refreshProperties() }
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        p.onFold = { [weak self] folded in self?.rememberFold(folded) }
        // A property field's Undo and Redo while the note's next step is a property change (`PropertyField`): the same
        // path as the text view's own Edit > Undo (typing groups closed, the Mac's spelling-mark steps stepped over).
        p.onUndo = { [weak self] redo in
            guard let self, propertyStepNext(redo: redo) else { return }
            textView.onUndoCommand?()
            if redo { SpellMarkUndo.redo(sourceUndo) } else { SpellMarkUndo.undo(sourceUndo) }
        }
        p.canUndo = { [weak self] redo in self?.propertyStepNext(redo: redo) ?? false }
        p.onTag = { [weak self] tag, from in self?.showTagged(tag, from: from) }
        p.knownKeys = { [weak self] in self.map { Array($0.propertyTypes.keys) } ?? [] }
        textView.addSubview(p)
        textView.onAddProperty = { [weak self] in self?.addPropertyFromKeyboard() }
        // The text view's own taps (caret, links, boxes) leave the block's fields and buttons alone.
        textView.ownsTouch = { [weak p] point in
            guard let p, !p.isHidden else { return true }
            return !p.frame.contains(point)
        }
    }

    /// `.obsidian/types.json` of the note's vault, read once (never written).
    func loadPropertyTypes() {
        guard let root = vault?.rootURL else { return }
        let url = root.appending(path: ".obsidian/types.json", directoryHint: .notDirectory)
        Task {
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            guard let data else { return }
            self.propertyTypes = MDPropertyType.vaultTypes(json: data)
            self.refreshProperties()
        }
    }

    /// The frontmatter drawn as the Properties block now, if it is.
    var shownFrontmatter: MDFrontmatter? {
        guard !loading, mode == .livePreview, !propertiesSource else { return nil }
        return MarkdownProperties.showsBlock(document)
    }

    /// The block shows the note's frontmatter as it is now.
    func refreshProperties() {
        let p = propertiesView
        guard let fm = shownFrontmatter else {
            // A new property's name being typed in a note without frontmatter: the block stays until it is named.
            if p.hasNewKey, mode == .livePreview, !loading, MDFrontmatter.of(document) == nil { return }
            if !p.isHidden {
                if p.isEditingField { p.endEditing(true) }
                p.cancelNewProperty()
                p.isHidden = true
                view.setNeedsLayout()
            }
            return
        }
        if p.isHidden {
            p.isHidden = false
            let folded = (UserDefaults.standard.stringArray(forKey: Self.foldedKey) ?? []).contains(noteID)
            p.setFolded(folded)
        }
        p.show(fm.properties.enumerated().map { Self.row($0.offset, $0.element, types: propertyTypes) }, editable: isWritable)
        p.focusPending()
        view.setNeedsLayout()
    }

    /// After the text changed: the block follows once the edit has finished.
    func propertiesTextChanged(_ dirty: NSRange) {
        let touchesTop = dirty.location <= (document.blocks.first?.range.length ?? 0) + 1
        guard touchesTop || !propertiesView.isHidden != (shownFrontmatter != nil) else { return }
        guard !propertiesRefreshQueued else { return }
        propertiesRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.propertiesRefreshQueued = false
            // The edit styled the YAML for a caret at its end, inside it: style it for the real selection (hidden again
            // after a property edit or an Undo, shown while edited as source).
            if self.mode == .livePreview, self.document.blocks.first?.kind == .frontmatter {
                self.restyle(blocks: [0], selection: self.textView.selectedRange)
            }
            self.refreshProperties()
        }
    }

    static func row(_ i: Int, _ p: MDProperty, types: [String: MDPropertyType]) -> PropertyRow {
        var t = MDPropertyType.of(p, types: types)
        let listTypes: [MDPropertyType] = [.list, .tags, .aliases]
        var raw: String?
        switch p.value {
        case .complex(let r):
            raw = r
        case .blockList, .flowList:
            if !listTypes.contains(t) { t = .list }
        case .scalar(let s):
            // A value that does not fit its type shows as text (editing it as text keeps it).
            switch t {
            case .checkbox where s.text != "true" && s.text != "false": t = .text
            case .number where Double(s.text) == nil: t = .text
            case .date where !PropertyRowView.isDate(s.text): t = .text
            case .datetime where !PropertyRowView.isDateTime(s.text): t = .text
            default: break
            }
        case .empty:
            break
        }
        let written = p.allItems
        var items: [String] = []
        var at: [Int] = []
        for (k, w) in written.enumerated() {
            let shown = t == .tags && w.hasPrefix("#") ? String(w.dropFirst()) : w
            guard !shown.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            items.append(shown)
            at.append(k)
        }
        return PropertyRow(index: i, key: p.key, type: t, text: p.text, items: items, written: written, writtenIndex: at, raw: raw)
    }

    // MARK: Writing

    func commitProperty(_ change: PropertyChange) {
        guard isWritable, !loading, mode == .livePreview else { return }
        let fm = MDFrontmatter.of(document)
        let u = document.units
        let sel = textView.selectedRange
        func current(_ i: Int, _ key: String) -> MDFrontmatter? {
            guard let fm, fm.valid, fm.properties.indices.contains(i), fm.properties[i].key == key else { return nil }
            return fm
        }
        var edit: MDEdit?
        switch change {
        case .value(let i, let key, let text, let type):
            edit = current(i, key)?.setValue(i, text, type: type, units: u, selection: sel)
        case .items(let i, let key, let items, let type):
            edit = current(i, key)?.setItems(i, items, type: type, units: u, lineEnding: lineEndingString, selection: sel)
        case .rename(let i, let key, let to):
            edit = current(i, key)?.rename(i, to: to, selection: sel)
        case .remove(let i, let key):
            edit = current(i, key)?.remove(i, selection: sel)
        case .add(let key):
            if let fm {
                if fm.valid { edit = fm.add(key: key, units: u, lineEnding: lineEndingString, selection: sel) }
            } else {
                edit = MDFrontmatter.create(key: key, lineEnding: lineEndingString, selection: sel)
            }
        }
        guard let edit, !edit.changes.isEmpty else {
            // Nothing to write (or the text moved on): the fields show the text as it is.
            propertiesView.resync()
            refreshProperties()
            return
        }
        applyPropertyEdit(edit)
    }

    /// The changes as one undo step of their own; the caret stays where it was (mapped through them).
    func applyPropertyEdit(_ edit: MDEdit) {
        var length = textView.textStorage.length
        for c in edit.changes {
            guard c.range.location >= 0, c.range.location + c.range.length <= length else { return }
            length += c.text.utf16.count - c.range.length
        }
        let oldText = NSString(string: textView.textStorage.string)
        let oldSelection = textView.selectedRange
        replaceSource { storage in
            for c in edit.changes {
                storage.replaceCharacters(in: c.range, with: NSAttributedString(string: c.text, attributes: styles.bodyAttributes))
            }
        }
        let span = Self.changedSpan(old: oldText, new: textView.textStorage.string as NSString)
        length = textView.textStorage.length
        var sel = NSRange(location: min(edit.selection.location, length),
                          length: min(edit.selection.length, max(0, length - edit.selection.location)))
        sel = MarkdownProperties.liveSelection(document, sel, source: propertiesSource)
        if textView.selectedRange != sel { textView.selectedRange = sel }
        registerSourceUndo(range: span.new, old: oldText.substring(with: span.old), selection: oldSelection, redoSelection: sel)
        // Named, so a property field's Undo knows the note's next step is one of these (`propertyStepNext`).
        sourceUndo.setActionName(Self.propertyStepName)
        // A step of its own for the key grouping too (`MDUndoGroup`): keys typed after it start a group.
        groupOpen = false
        redoGroups.removeAll()
        typingClosers.removeAll()
        refreshProperties()
    }

    /// The action name of a property change in the note's undo history (Edit > Undo Property Change).
    static let propertyStepName = "Property Change"

    /// Whether the note's next Undo (or Redo) takes back (or puts back) a property change and can run now.
    func propertyStepNext(redo: Bool) -> Bool {
        guard isWritable, !loading, mode == .livePreview else { return false }
        let m = sourceUndo
        if redo {
            return m.redoActionName == Self.propertyStepName && (SpellMarkUndo.canRedo(m) ?? m.canRedo)
        }
        return m.undoActionName == Self.propertyStepName && (SpellMarkUndo.canUndo(m) ?? m.canUndo)
    }

    // MARK: Focus

    /// Escape, Tab past the last field, Return in a value: back to the text below the block.
    func leaveProperties() {
        refreshProperties()
        let start = MarkdownProperties.showsBlock(document)?.bodyStart ?? 0
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: min(start, textView.textStorage.length), length: 0)
    }

    /// Command-; (Add Property): a new property's name, with suggestions.
    func addPropertyFromKeyboard() {
        guard isWritable, !loading else { return }
        if mode != .livePreview { setMode(.livePreview) }
        if propertiesSource { propertiesSource = false; restyleAll() }
        if let fm = MDFrontmatter.of(document), !fm.valid { return }
        if MarkdownProperties.showsBlock(document) == nil {
            // No frontmatter yet: the block shows empty with the new name's field; the YAML is written once it is named.
            propertiesView.isHidden = false
            propertiesView.show([], editable: isWritable)
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        propertiesView.beginNewProperty()
    }

    /// Edit as Source: the YAML shows in place and the caret goes into it; leaving it brings the block back.
    func editPropertiesAsSource() {
        guard let fm = MDFrontmatter.of(document) else { return }
        propertiesSource = true
        refreshProperties()
        textView.becomeFirstResponder()
        let first = fm.body.location
        textView.selectedRange = NSRange(location: min(first, textView.textStorage.length), length: 0)
        view.setNeedsLayout()
    }

    /// Live Preview keeps the caret out of the YAML; leaving the YAML after Edit as Source shows the block again.
    /// True when the selection was moved (the move comes back through the delegate).
    func settlePropertiesSelection(_ new: NSRange) -> Bool {
        guard mode == .livePreview, textView.markedTextRange == nil else { return false }
        if propertiesSource {
            let inside = document.blocks.first.map { $0.kind == .frontmatter && new.location < $0.range.length } ?? false
            guard !inside else { return false }
            propertiesSource = false
            refreshProperties()
            return false
        }
        let fixed = MarkdownProperties.liveSelection(document, new)
        guard fixed != new else { return false }
        textView.selectedRange = fixed
        return true
    }

    /// Live Preview with the block shown: an edit that would reach into the hidden YAML from below (Backspace or
    /// Option-Backspace at the text's start) is refused. Nil: allowed as it is. Otherwise the range it may change.
    func propertiesGuard(_ range: NSRange) -> NSRange? {
        guard mode == .livePreview, !propertiesSource, let fm = MarkdownProperties.showsBlock(document) else { return nil }
        let start = fm.bodyStart
        guard range.location < start else { return nil }
        let end = range.location + range.length
        return end > start ? NSRange(location: start, length: end - start) : NSRange(location: start, length: 0)
    }

    /// Text typed right after a closing `---` that ends the file without a line break goes on a new line.
    func propertiesNeedLineBreak(at location: Int) -> Bool {
        guard mode == .livePreview, !propertiesSource, let fm = MarkdownProperties.showsBlock(document),
              location == fm.bodyStart, location == document.length, location > 0 else { return false }
        let last = document.units[location - 1]
        return last != 10 && last != 13
    }

    private func rememberFold(_ folded: Bool) {
        var all = UserDefaults.standard.stringArray(forKey: Self.foldedKey) ?? []
        all.removeAll { $0 == noteID }
        if folded { all.append(noteID) }
        UserDefaults.standard.set(Array(all.suffix(200)), forKey: Self.foldedKey)
    }

    /// Lays the block out in the top inset; returns the inset the text starts below.
    func layOutProperties(top: CGFloat, side: CGFloat) -> CGFloat {
        let p = propertiesView
        guard !p.isHidden else { return top }
        let padding = textView.textContainer.lineFragmentPadding
        let w = max(120, textView.bounds.width - 2 * side - 2 * padding)
        let h = p.height(for: w)
        let frame = CGRect(x: side + padding, y: top, width: w, height: h)
        if p.frame != frame { p.frame = frame }
        return top + h + 16
    }
}
