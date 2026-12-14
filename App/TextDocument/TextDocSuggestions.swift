import UIKit
import NibFormat
import NibEditing

/// Suggested edits: the editing mode (Editing, Suggesting,
/// Viewing); in Suggesting, typed text is marked inserted and deleted text marked struck instead of removed
/// (`TextSuggesting` plans each change); each suggestion can be accepted or rejected, or all at once. Every change goes
/// through the find-and-replace edit path, which checks the text before it writes and makes one undo step.
extension TextDocumentViewController {
    enum EditingMode: String, CaseIterable {
        case editing, suggesting, viewing

        var title: String {
            switch self {
            case .editing: "Editing"
            case .suggesting: "Suggesting"
            case .viewing: "Viewing"
            }
        }

        var detail: String {
            switch self {
            case .editing: "Edit the document directly"
            case .suggesting: "Edits become suggestions"
            case .viewing: "Read only"
            }
        }

        var icon: String {
            switch self {
            case .editing: "pencil"
            case .suggesting: "text.badge.plus"
            case .viewing: "eye"
            }
        }
    }

    func setEditingMode(_ mode: EditingMode) {
        guard mode != editingMode else { return }
        // A header, footer or cell being edited commits under the old mode first (it would be refused after).
        endBandEditing()
        if formatCell != nil || mode == .viewing { view.endEditing(true) }
        editingMode = mode
        textView.isEditable = isWritable && mode != .viewing
        if mode == .viewing { textView.resignFirstResponder() }
        updateModeButton()
        updateFormatEnabled()
        updateUndo()
        // Inserting a table, image or recording adds a block: only in Editing (blocks are not suggested).
        for b in [tableButton, imageButton, audioButton] { b?.isEnabled = mode == .editing }
        reloadCommentPanels()
    }

    /// The mode menu (the tool row's mode button, More on the phone, the Mac's View menu).
    func modeMenu() -> UIMenu {
        UIMenu(title: "Mode", options: .singleSelection, children: EditingMode.allCases.map { m in
            UIAction(title: m.title, subtitle: m.detail, image: NibIcon.image(m.icon), state: m == editingMode ? .on : .off) { [weak self] _ in
                self?.setEditingMode(m)
            }
        })
    }

    func updateModeButton() {
        guard let modeButton else { return }
        var c = modeButton.configuration ?? .plain()
        c.image = NibIcon.image(editingMode.icon, configuration: UIImage.SymbolConfiguration(pointSize: 17))
        modeButton.configuration = c
        modeButton.accessibilityValue = editingMode.title
        modeButton.menu = modeMenu()
    }

    // MARK: Marks

    func suggestionMarks(in a: NSAttributedString) -> [ReviewMark] {
        var out: [ReviewMark] = []
        let all = NSRange(location: 0, length: a.length)
        a.enumerateAttribute(.nibSuggestInsert, in: all) { v, r, _ in if v != nil { out.append(ReviewMark(range: r, style: .insert)) } }
        a.enumerateAttribute(.nibSuggestDelete, in: all) { v, r, _ in if v != nil { out.append(ReviewMark(range: r, style: .delete)) } }
        return out
    }

    /// Each suggestion's ranges in the text, in order, with its kind.
    func suggestionRanges() -> [(id: String, kind: TextSuggestionKind, ranges: [NSRange])] {
        let s = textView.textStorage
        var order: [String] = []
        var found: [String: (TextSuggestionKind, [NSRange])] = [:]
        let all = NSRange(location: 0, length: s.length)
        for (key, kind) in [(NSAttributedString.Key.nibSuggestInsert, TextSuggestionKind.insert), (.nibSuggestDelete, .delete)] {
            let ns = s.string as NSString
            s.enumerateAttribute(key, in: all) { v, r, _ in
                guard let id = v as? String else { return }
                // Paragraph breaks are never part of a suggestion: accepting or rejecting does not join paragraphs.
                var pieces: [NSRange] = []
                var start = r.location
                for i in r.location ..< NSMaxRange(r) where ns.character(at: i) == 10 {
                    if i > start { pieces.append(NSRange(location: start, length: i - start)) }
                    start = i + 1
                }
                if NSMaxRange(r) > start { pieces.append(NSRange(location: start, length: NSMaxRange(r) - start)) }
                guard !pieces.isEmpty else { return }
                let k = "\(kind.rawValue):\(id)"
                if found[k] == nil { order.append(k) }
                found[k, default: (kind, [])].1.append(contentsOf: pieces)
            }
        }
        return order.compactMap { k in
            found[k].map { (String(k.split(separator: ":", maxSplits: 1)[1]), $0.0, $0.1) }
        }.sorted { ($0.ranges.first?.location ?? 0) < ($1.ranges.first?.location ?? 0) }
    }

    // MARK: Marks carried by structural edits

    /// The attributes that are comment and suggestion marks (kept by Return on the text it moves, never on a break).
    static let reviewKeys: [NSAttributedString.Key] = [.nibComments, .nibSuggestInsert, .nibSuggestDelete]

    func clearReviewTyping() {
        for key in Self.reviewKeys { textView.typingAttributes[key] = nil }
    }

    /// The comment and suggestion mark runs over `range`.
    func reviewMarkRuns(in range: NSRange) -> [(NSAttributedString.Key, NSRange, Any)] {
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length else { return [] }
        var out: [(NSAttributedString.Key, NSRange, Any)] = []
        for key in Self.reviewKeys {
            s.enumerateAttribute(key, in: range) { v, r, _ in if let v { out.append((key, r, v)) } }
        }
        return out
    }

    func restoreReviewMarkRuns(_ runs: [(NSAttributedString.Key, NSRange, Any)]) {
        let s = textView.textStorage
        for (key, r, v) in runs where NSMaxRange(r) <= s.length { s.addAttribute(key, value: v, range: r) }
    }

    /// How many characters of `range` are pending insertions (Suggesting removes those for real).
    func ownInsertedLength(in range: NSRange) -> Int {
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length else { return 0 }
        let ns = s.string as NSString
        var n = 0
        s.enumerateAttribute(.nibSuggestInsert, in: range) { v, r, _ in
            guard v != nil else { return }
            for i in r.location ..< NSMaxRange(r) where ![10, 0xFFFC].contains(ns.character(at: i)) { n += 1 }
        }
        return n
    }

    // MARK: Suggesting

    /// Suggesting mode's handling of one change from the text view: true when it was made as a suggestion (the text
    /// view must not make it). Text being composed (marked text) goes through as typed.
    func suggestChange(_ range: NSRange, _ typed: String) -> Bool {
        guard editingMode == .suggesting, textView.markedTextRange == nil else { return false }
        // Pasted blocks arrive as bare U+FFFC (no attachment): blocks are not suggested, so they are left out.
        let text = typed.replacingOccurrences(of: "\u{FFFC}", with: "")
        if text.isEmpty, range.length == 0 { return true }
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length else { return false }
        let ns = s.string as NSString
        let plan = TextSuggesting.plan(replacing: range, with: text, in: ns,
                                       insertID: { s.attribute(.nibSuggestInsert, at: $0, effectiveRange: nil) as? String },
                                       deleteID: { s.attribute(.nibSuggestDelete, at: $0, effectiveRange: nil) as? String },
                                       newID: { UUID().uuidString })
        // Forward delete (the range starts at the caret): the caret ends after what it struck, so the next one goes on.
        let sel = textView.selectedRange
        let forward = text.isEmpty && sel.length == 0 && range.length > 0 && range.location == sel.location
        let removed = plan.ops.reduce(0) { n, op in if case .remove(let r) = op { n + r.length } else { n } }
        let caret = forward ? NSMaxRange(range) - removed : plan.caret
        guard !plan.ops.isEmpty else {
            // Deleting over a paragraph break or struck text: the caret moves past it, nothing changes.
            textView.selectedRange = NSRange(location: min(caret, s.length), length: 0)
            return true
        }
        var typing = textView.typingAttributes
        typing[.nibSuggestDelete] = nil
        var edits: [FindEdit] = []
        for op in plan.ops {
            switch op {
            case .remove(let r):
                edits.append(.text(r, expected: ns.substring(with: r), with: NSAttributedString()))
            case .markDeleted(let r, let id):
                let marked = NSMutableAttributedString(attributedString: s.attributedSubstring(from: r))
                marked.addAttribute(.nibSuggestDelete, value: id, range: NSRange(location: 0, length: marked.length))
                edits.append(.text(r, expected: ns.substring(with: r), with: marked))
            case .insert(let at, let t, let id):
                var a = typing
                a[.nibSuggestInsert] = id
                let inserted = NSMutableAttributedString(string: t, attributes: a)
                // Paragraph breaks and attachments in pasted text are not suggested (as when typed).
                let tn = t as NSString
                for i in 0 ..< tn.length where [10, 0xFFFC].contains(tn.character(at: i)) {
                    inserted.removeAttribute(.nibSuggestInsert, range: NSRange(location: i, length: 1))
                    inserted.removeAttribute(.nibComments, range: NSRange(location: i, length: 1))
                }
                edits.append(.text(NSRange(location: at, length: 0), expected: "", with: inserted))
            }
        }
        for id in plan.newIDs { suggestions[id] = TextSuggestion() }
        let lengthBefore = s.length
        guard applyFind(edits, actionName: "Suggestion") else { return true }
        // The Mac's own replacement away from the caret (a word corrected after the space typed behind it): the
        // caret moves with the text after it instead of jumping to the correction.
        let system = SpellMarkUndo.isOn
            && SystemReplacement.isSystem(range: range, replacement: text, selection: sel, composing: false)
        if system, let moved = SystemReplacement.selection(after: range, delta: s.length - lengthBefore, selection: sel),
           NSMaxRange(moved) <= s.length {
            textView.selectedRange = moved
        } else {
            textView.selectedRange = NSRange(location: min(caret, s.length), length: 0)
        }
        textViewDidChangeSelection(textView)
        reloadCommentPanels()
        return true
    }

    // MARK: The Mac's own replacements (DocumentAutocorrect)

    /// Suggesting: a replacement the Mac made in the storage at `range` (an autocorrection, `correction` its text when it
    /// was made), tracked as typing it would be: `old` struck (or, a pending insertion, removed) and the correction
    /// inserted after it, as one edit. Nothing when the text there is no longer the correction.
    func trackSystemReplacement(_ range: NSRange, correction: String, old: NSAttributedString) {
        let s = textView.textStorage
        guard editingMode == .suggesting, canEdit, NSMaxRange(range) <= s.length,
              (s.string as NSString).substring(with: range) == correction else { return }
        let tracked = TextSuggesting.trackedReplacement(of: range, in: s, old: old, insertKey: .nibSuggestInsert,
                                                        deleteKey: .nibSuggestDelete, newID: { UUID().uuidString })
        guard replaceSystemReplacement(range, expected: correction, with: tracked.text, actionName: "Suggestion") else { return }
        for id in tracked.newIDs { suggestions[id] = TextSuggestion() }
        reloadCommentPanels()
    }

    /// A replacement the Mac made where the text keeps what was typed (code, struck text): `old` back as it was. Nothing
    /// when the text there is no longer the correction.
    func takeBackSystemReplacement(_ range: NSRange, correction: String, old: NSAttributedString) {
        guard canEdit else { return }
        replaceSystemReplacement(range, expected: correction, with: old, actionName: "Typing")
    }

    /// One edit over the Mac's replacement (refused when `expected` is no longer there); the caret stays with the text
    /// around it.
    @discardableResult
    private func replaceSystemReplacement(_ range: NSRange, expected: String, with text: NSAttributedString,
                                          actionName: String) -> Bool {
        let s = textView.textStorage
        let sel = textView.selectedRange
        let lengthBefore = s.length
        guard applyFind([.text(range, expected: expected, with: text)], actionName: actionName) else { return false }
        if let moved = SystemReplacement.selection(after: range, delta: s.length - lengthBefore, selection: sel),
           NSMaxRange(moved) <= s.length {
            textView.selectedRange = moved
        }
        textViewDidChangeSelection(textView)
        return true
    }

    // MARK: Accept and reject

    var hasSuggestionMarks: Bool { !suggestionRanges().isEmpty }

    /// Accepts or rejects the suggestions in `ids` (all when nil) as one undo step.
    func resolveSuggestions(_ ids: Set<String>?, accept: Bool) {
        guard canEdit else { return }
        let s = textView.textStorage
        let ns = s.string as NSString
        var edits: [FindEdit] = []
        for item in suggestionRanges() where ids?.contains(item.id) ?? true {
            let removeText = (item.kind == .insert) != accept
            for r in item.ranges {
                if removeText {
                    edits.append(.text(r, expected: ns.substring(with: r), with: NSAttributedString()))
                } else {
                    let kept = NSMutableAttributedString(attributedString: s.attributedSubstring(from: r))
                    kept.removeAttribute(item.kind == .insert ? .nibSuggestInsert : .nibSuggestDelete, range: NSRange(location: 0, length: kept.length))
                    edits.append(.text(r, expected: ns.substring(with: r), with: kept))
                }
            }
        }
        guard !edits.isEmpty else { return }
        let name = ids == nil ? (accept ? "Accept All" : "Reject All") : (accept ? "Accept Suggestion" : "Reject Suggestion")
        if !applyFind(edits, actionName: name) { showError("The text changed, so the suggestion was not applied.") }
        reloadCommentPanels()
    }

    /// The document without pending suggestions (insertions left out, deletions kept): what export draws unless asked
    /// to show suggestions.
    func exportDocument(showingSuggestions: Bool = false) -> TextDocument {
        let doc = currentDocument()
        return showingSuggestions ? doc.markingSuggestions : doc.withoutSuggestions
    }
}

// MARK: Panel cards

/// One suggestion's card in the comments panel: what it adds or deletes, Accept, Reject.
final class SuggestionCard: UIView {
    init(id: String, kind: TextSuggestionKind, text: String, editable: Bool, editor: TextDocumentViewController) {
        super.init(frame: .zero)
        accessibilityIdentifier = "textdoc.suggestion.card"
        layer.cornerRadius = 10
        layer.borderWidth = 1
        layer.borderColor = (kind == .insert ? UIColor.systemGreen : UIColor.systemRed).withAlphaComponent(0.6).cgColor
        backgroundColor = EditorPalette.panelRow
        let label = UILabel()
        label.numberOfLines = 3
        label.font = .systemFont(ofSize: 15)
        let shown = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\u{FFFC}", with: "")
        label.text = (kind == .insert ? "Add: " : "Delete: ") + "\u{201C}\(shown)\u{201D}"
        label.accessibilityIdentifier = "textdoc.suggestion.text"
        let rows = UIStackView(arrangedSubviews: [label])
        rows.axis = .vertical
        rows.spacing = 6
        if editable {
            func button(_ title: String, _ ax: String, _ act: @escaping () -> Void) -> UIButton {
                var conf = UIButton.Configuration.plain()
                conf.title = title
                conf.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 12)
                let b = UIButton(configuration: conf)
                b.accessibilityIdentifier = ax
                b.addAction(UIAction { _ in act() }, for: .touchUpInside)
                return b
            }
            let actions = UIStackView(arrangedSubviews: [
                button("Accept", "textdoc.suggestion.accept") { [weak editor] in editor?.resolveSuggestions([id], accept: true) },
                button("Reject", "textdoc.suggestion.reject") { [weak editor] in editor?.resolveSuggestions([id], accept: false) },
                UIView(),
            ])
            rows.addArrangedSubview(actions)
        }
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
