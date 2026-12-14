import UIKit
import NibFormat

/// Comments on text ranges (FORMAT.md section 11 `comments`):
/// select text, Add Comment, the range is highlighted, the comments panel lists the threads (a column beside the text
/// on wide windows, a sheet at phone width) with reply, resolve, reopen and delete. Anchors are the `nib.comments`
/// attribute of the text storage, so TextKit moves them with every edit; the records live in `comments`.
/// Posting, replying, resolving and deleting are not on the text's undo stack.
extension TextDocumentViewController {
    /// A thread as the panel shows it.
    struct CommentItem {
        var id: String
        var comment: TextComment
        /// The text it marks now; nil when the text is gone (the panel shows the quote).
        var anchored: String?
    }

    // MARK: Anchors in the text

    /// Every comment's ranges in the text storage, in order.
    func commentRanges() -> [String: [NSRange]] {
        let s = textView.textStorage
        var out: [String: [NSRange]] = [:]
        s.enumerateAttribute(.nibComments, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            for id in v as? [String] ?? [] {
                if let last = out[id]?.last, NSMaxRange(last) == r.location {
                    out[id]![out[id]!.count - 1] = NSUnionRange(last, r)
                } else {
                    out[id, default: []].append(r)
                }
            }
        }
        return out
    }

    /// The threads the panel lists, in reading order; resolved ones only while Show Resolved Comments is on.
    func commentItems() -> [CommentItem] {
        let ranges = commentRanges()
        let ns = textView.textStorage.string as NSString
        let showResolved = CommentMarks.showResolved
        return comments.compactMap { id, c -> (Int, Date, CommentItem)? in
            guard !c.resolved || showResolved else { return nil }
            let rs = ranges[id] ?? []
            let anchored = rs.isEmpty ? nil : rs.map { ns.substring(with: $0) }.joined(separator: "\n")
            return (rs.first?.location ?? Int.max, c.created ?? .distantPast, CommentItem(id: id, comment: c, anchored: anchored))
        }
        .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 != $1.1 ? $0.1 < $1.1 : $0.2.id < $1.2.id }
        .map(\.2)
    }

    /// The comment the caret or selection is in (the panel outlines its card).
    var activeCommentID: String? {
        let s = textView.textStorage, sel = textView.selectedRange
        guard s.length > 0 else { return nil }
        let loc = min(sel.location, s.length - 1)
        let ids = (s.attribute(.nibComments, at: loc, effectiveRange: nil) as? [String])
            ?? (loc > 0 ? s.attribute(.nibComments, at: loc - 1, effectiveRange: nil) as? [String] : nil) ?? []
        return ids.first { comments[$0].map { !$0.resolved || CommentMarks.showResolved } ?? false }
    }

    /// The marks a paragraph draws (BlockLayoutFragment): open comments, and resolved ones while the setting is on.
    func reviewMarks(in a: NSAttributedString) -> [ReviewMark] {
        guard a.length > 0 else { return [] }
        var out: [ReviewMark] = suggestionMarks(in: a)
        guard !comments.isEmpty else { return out }
        let showResolved = CommentMarks.showResolved
        a.enumerateAttribute(.nibComments, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            let records = (v as? [String] ?? []).compactMap { comments[$0] }
            if records.contains(where: { !$0.resolved }) {
                out.append(ReviewMark(range: r, style: .comment))
            } else if showResolved, !records.isEmpty {
                out.append(ReviewMark(range: r, style: .resolved))
            }
        }
        return out
    }

    /// The comment marks over `range` as they are now, to put back after its attributes are replaced wholesale.
    func commentMarks(in range: NSRange) -> [(NSRange, [String])] {
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length else { return [] }
        var out: [(NSRange, [String])] = []
        s.enumerateAttribute(.nibComments, in: range) { v, r, _ in
            if let ids = v as? [String], !ids.isEmpty { out.append((r, ids)) }
        }
        return out
    }

    /// Puts `marks` back over `range` (nothing else there carries a comment afterwards).
    func restoreCommentMarks(_ marks: [(NSRange, [String])], in range: NSRange) {
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length else { return }
        s.removeAttribute(.nibComments, range: range)
        for (r, ids) in marks where NSMaxRange(r) <= s.length { s.addAttribute(.nibComments, value: ids, range: r) }
    }

    /// Typing carries a comment only between two characters that both have it (TextCommentTyping): inside a commented
    /// range it grows the range, at either end it does not. Text that replaces characters takes the comments of the
    /// first one (autocorrect of a commented word keeps its comment), as an attributed string's replace does.
    func applyCommentTyping(replacing range: NSRange) {
        let s = textView.textStorage
        func ids(_ i: Int) -> [String] { i >= 0 && i < s.length ? (s.attribute(.nibComments, at: i, effectiveRange: nil) as? [String] ?? []) : [] }
        let carried = range.length > 0 ? ids(range.location)
            : TextCommentTyping.ids(before: ids(range.location - 1), after: ids(NSMaxRange(range)))
        // Typed text is never a pending deletion, and is an insertion only through suggesting (TextDocSuggestions).
        if textView.typingAttributes[.nibSuggestDelete] != nil || textView.typingAttributes[.nibSuggestInsert] != nil {
            textView.typingAttributes[.nibSuggestDelete] = nil
            textView.typingAttributes[.nibSuggestInsert] = nil
        }
        let current = textView.typingAttributes[.nibComments] as? [String] ?? []
        guard carried != current else { return }
        textView.typingAttributes[.nibComments] = carried.isEmpty ? nil : carried
    }

    // MARK: Commands

    /// The text's edit menu gets Comment when the selection can take one, and a conflict copy's actions first
    /// (Keep This Version, Keep Both; TextDocSync.swift). Nil keeps the system menu.
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let conflicts = conflictMenuItems(at: range.location)
        // The Mac: without the system's Transformations, which skip validation (`MacMenu.appTransformations`).
        guard canAddComment || !conflicts.isEmpty || InputStyleMode.isPointerFirst else { return nil }
        var children = MacMenu.appTransformations(suggestedActions, allowed: false)
        if canAddComment {
            children.append(UIAction(title: "Comment", image: NibIcon.image("plus.bubble")) { [weak self] _ in self?.addComment() })
        }
        if !conflicts.isEmpty { children.insert(UIMenu(options: .displayInline, children: conflicts), at: 0) }
        return UIMenu(children: children)
    }

    /// Add Comment (the panel, the text's edit menu, Cmd-Option-M, the Mac's Edit menu): needs selected text.
    var canAddComment: Bool {
        canEdit && formatCell == nil && textView.selectedRange.length > 0
            && !commentableRanges(in: textView.selectedRange).isEmpty
    }

    /// The parts of `range` a comment can mark: text characters, not paragraph breaks or block attachments.
    private func commentableRanges(in range: NSRange) -> [NSRange] {
        let s = textView.textStorage
        let ns = s.string as NSString
        guard NSMaxRange(range) <= s.length else { return [] }
        var out: [NSRange] = []
        var start: Int?
        for i in range.location ..< NSMaxRange(range) {
            let c = ns.character(at: i)
            let ok = c != 10 && c != 0xFFFC
            if ok, start == nil { start = i }
            if !ok, let st = start { out.append(NSRange(location: st, length: i - st)); start = nil }
        }
        if let st = start { out.append(NSRange(location: st, length: NSMaxRange(range) - st)) }
        return out
    }

    func addComment() {
        guard canAddComment else { return }
        let range = textView.selectedRange
        let quote = (textView.textStorage.string as NSString).substring(with: range)
        showComments(true)
        askForText(title: "Add Comment", placeholder: "Comment", action: "Comment", id: "textdoc.comment.field") { [weak self] text in
            self?.postComment(text, over: range, expecting: quote)
        }
    }

    /// Posts a comment over `range` when the text there is still `quote` (the alert does not stop typing elsewhere).
    func postComment(_ text: String, over range: NSRange, expecting quote: String) {
        let s = textView.textStorage
        guard NSMaxRange(range) <= s.length, (s.string as NSString).substring(with: range) == quote else {
            showError("The text changed, so the comment was not added. Select the text again.")
            return
        }
        let id = UUID().uuidString
        s.beginEditing()
        for r in commentableRanges(in: range) {
            s.enumerateAttribute(.nibComments, in: r) { v, sub, _ in
                s.addAttribute(.nibComments, value: ((v as? [String] ?? []) + [id]).sorted(), range: sub)
            }
        }
        s.endEditing()
        comments[id] = TextComment(text: text, quote: String(quote.replacingOccurrences(of: "\u{FFFC}", with: "").prefix(500)))
        commentsChanged(relayout: true)
        textView.selectedRange = NSRange(location: NSMaxRange(range), length: 0)
    }

    func replyToComment(_ id: String) {
        guard canEdit, comments[id] != nil else { return }
        askForText(title: "Reply", placeholder: "Reply", action: "Reply", id: "textdoc.comment.replyField") { [weak self] text in
            guard let self, comments[id] != nil else { return }
            comments[id]?.replies[UUID().uuidString] = TextCommentReply(text: text)
            commentsChanged(relayout: false)
        }
    }

    func setCommentResolved(_ id: String, _ resolved: Bool) {
        guard canEdit, comments[id] != nil, comments[id]?.resolved != resolved else { return }
        comments[id]?.resolved = resolved
        commentsChanged(relayout: true)
    }

    /// Delete asks first ("Delete this comment thread?"); the marks go with the record.
    func deleteComment(_ id: String) {
        guard canEdit, comments[id] != nil else { return }
        let alert = UIAlertController(title: "Delete this comment thread?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            comments[id] = nil
            let s = textView.textStorage
            s.beginEditing()
            s.enumerateAttribute(.nibComments, in: NSRange(location: 0, length: s.length)) { v, r, _ in
                guard let ids = v as? [String], ids.contains(id) else { return }
                let left = ids.filter { $0 != id }
                if left.isEmpty { s.removeAttribute(.nibComments, range: r) } else { s.addAttribute(.nibComments, value: left, range: r) }
            }
            s.endEditing()
            commentsChanged(relayout: true)
        })
        presentOnTop(alert)
    }

    /// Selects the comment's text and scrolls to it.
    func selectComment(_ id: String) {
        guard let ranges = commentRanges()[id], let r = ranges.first else { return }
        let all = ranges.reduce(r) { NSUnionRange($0, $1) }
        textView.selectedRange = all
        textView.scrollRangeToVisible(all)
        reloadCommentPanels()
    }

    /// After a change to the records: save, redraw the marks, reload the panels.
    func commentsChanged(relayout redraw: Bool) {
        markEdited()
        if redraw { redrawMarks() }
        reloadCommentPanels()
    }

    /// The paragraphs' fragments read their marks when TextKit makes them; an attributes-only edit notice makes it make
    /// them again (layout is invalidated too, which alone keeps the old fragments).
    func redrawMarks() {
        let s = textView.textStorage
        guard s.length > 0 else { return }
        s.beginEditing()
        s.edited(.editedAttributes, range: NSRange(location: 0, length: s.length), changeInLength: 0)
        s.endEditing()
        relayout()
    }

    func reloadCommentPanels() {
        commentsColumn?.reload()
        commentsSheet?.panel.reload()
        commentsButton?.isSelected = isCommentsShown
    }

    private func askForText(title: String, placeholder: String, action: String, id: String, done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = placeholder
            f.autocapitalizationType = .sentences
            f.accessibilityIdentifier = id
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let post = UIAlertAction(title: action, style: .default) { [weak alert] _ in
            let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { done(text) }
        }
        alert.addAction(post)
        alert.preferredAction = post
        presentOnTop(alert)
    }

    // MARK: The panel: a column on wide windows, a sheet at phone width

    static let commentsColumnWidth: CGFloat = 300
    /// The narrowest text column left beside the comments column; narrower windows get the sheet.
    static let commentsMinimumText: CGFloat = 420

    var isCommentsShown: Bool { commentsColumn != nil || commentsSheet != nil }

    func toggleComments() { showComments(!isCommentsShown) }

    func showComments(_ shown: Bool) {
        if !shown {
            hideCommentsColumn()
            commentsSheet?.dismiss(animated: true)
            commentsSheet = nil
            reloadCommentPanels()
            return
        }
        guard !isCommentsShown else { return reloadCommentPanels() }
        let sidebar = isSidebarShown && !PhoneLayout.isOn ? TextDocSidebar.width : 0
        if PhoneLayout.isOn || view.bounds.width - sidebar - Self.commentsColumnWidth < Self.commentsMinimumText {
            // The keyboard would cover the sheet's cards (a tap on Reject would type a letter): put it away.
            textView.resignFirstResponder()
            let sheet = CommentsSheetController(editor: self)
            commentsSheet = sheet
            presentOnTop(sheet)
        } else {
            let panel = TextCommentsPanel(editor: self, closable: true)
            panel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(panel)
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: commentsTopAnchor),
                panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                panel.widthAnchor.constraint(equalToConstant: Self.commentsColumnWidth),
            ])
            commentsColumn = panel
            setTextTrailing(-Self.commentsColumnWidth)
        }
        reloadCommentPanels()
    }

    private func hideCommentsColumn() {
        guard let panel = commentsColumn else { return }
        panel.removeFromSuperview()
        commentsColumn = nil
        setTextTrailing(0)
    }

    /// The sheet went away by a swipe.
    func commentsSheetClosed() {
        commentsSheet = nil
        reloadCommentPanels()
    }
}

/// A mark drawn under or over a paragraph's characters (BlockLayoutFragment): not stored, no layout change.
nonisolated struct ReviewMark: Sendable, Equatable {
    enum Style: Sendable, Equatable { case comment, resolved, insert, delete }
    var range: NSRange
    var style: Style
}

// MARK: Panel

/// The comment threads in reading order, each a card: the text it marks (or the quote when that is gone), the comment,
/// its replies, Reply, Resolve or Reopen, Delete. A tap on a card selects its text.
final class TextCommentsPanel: UIView {
    private weak var editor: TextDocumentViewController?
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let empty = UILabel()
    private let addButton = UIButton(type: .system)

    init(editor: TextDocumentViewController, closable: Bool) {
        self.editor = editor
        super.init(frame: .zero)
        backgroundColor = EditorPalette.panel
        accessibilityIdentifier = "textdoc.comments"
        let title = UILabel()
        title.text = "Comments"
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        var add = UIButton.Configuration.plain()
        add.image = NibIcon.image("plus.bubble", configuration: UIImage.SymbolConfiguration(pointSize: 15))
        add.title = "Add"
        add.imagePadding = 4
        addButton.configuration = add
        addButton.accessibilityIdentifier = "textdoc.comments.add"
        addButton.addAction(UIAction { [weak self] _ in self?.editor?.addComment() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, UIView(), addButton])
        header.alignment = .center
        header.spacing = 8
        if closable {
            let close = UIButton(type: .system)
            close.setImage(NibIcon.image("xmark", configuration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
            close.accessibilityLabel = "Close Comments"
            close.accessibilityIdentifier = "textdoc.comments.close"
            close.addAction(UIAction { [weak self] _ in self?.editor?.showComments(false) }, for: .touchUpInside)
            header.addArrangedSubview(close)
        }
        stack.axis = .vertical
        stack.spacing = 12
        empty.text = "No comments or suggestions. Select text, then Add."
        empty.font = .systemFont(ofSize: 14)
        empty.textColor = .secondaryLabel
        empty.numberOfLines = 0
        let border = UIView()
        border.backgroundColor = .separator
        for v in [header, scroll, border] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        scroll.alwaysBounceVertical = true
        NSLayoutConstraint.activate([
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.topAnchor.constraint(equalTo: topAnchor),
            border.bottomAnchor.constraint(equalTo: bottomAnchor),
            border.widthAnchor.constraint(equalToConstant: closable ? 1 / UIScreen.main.scale : 0),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            header.heightAnchor.constraint(equalToConstant: 36),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func updateAdd() { addButton.isEnabled = editor?.canAddComment ?? false }

    func reload() {
        guard let editor else { return }
        updateAdd()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = editor.commentItems()
        let suggestions = editor.suggestionRanges()
        if items.isEmpty && suggestions.isEmpty { stack.addArrangedSubview(empty) }
        // Suggested edits (TextDocSuggestions.swift) first, with Accept All and Reject All.
        if !suggestions.isEmpty {
            let ns = editor.textView.textStorage.string as NSString
            if editor.canEdit {
                func button(_ title: String, _ ax: String, _ act: @escaping () -> Void) -> UIButton {
                    var conf = UIButton.Configuration.gray()
                    conf.title = title
                    conf.buttonSize = .small
                    let b = UIButton(configuration: conf)
                    b.accessibilityIdentifier = ax
                    b.addAction(UIAction { _ in act() }, for: .touchUpInside)
                    return b
                }
                let all = UIStackView(arrangedSubviews: [
                    button("Accept All", "textdoc.suggestions.acceptAll") { [weak editor] in editor?.resolveSuggestions(nil, accept: true) },
                    button("Reject All", "textdoc.suggestions.rejectAll") { [weak editor] in editor?.resolveSuggestions(nil, accept: false) },
                    UIView(),
                ])
                all.spacing = 8
                stack.addArrangedSubview(all)
            }
            for item in suggestions {
                let text = item.ranges.map { ns.substring(with: $0) }.joined(separator: " ")
                stack.addArrangedSubview(SuggestionCard(id: item.id, kind: item.kind, text: text, editable: editor.canEdit, editor: editor))
            }
        }
        let active = editor.activeCommentID
        for item in items {
            stack.addArrangedSubview(CommentCard(item: item, active: item.id == active, editable: editor.canEdit, editor: editor))
        }
    }
}

/// One thread's card.
private final class CommentCard: UIView {
    init(item: TextDocumentViewController.CommentItem, active: Bool, editable: Bool, editor: TextDocumentViewController) {
        super.init(frame: .zero)
        accessibilityIdentifier = "textdoc.comment.card"
        layer.cornerRadius = 10
        layer.borderWidth = active ? 2 : 1 / UIScreen.main.scale
        layer.borderColor = (active ? UIColor.systemYellow : UIColor.separator).cgColor
        backgroundColor = EditorPalette.panelRow
        let c = item.comment
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 6
        let quote = UILabel()
        quote.numberOfLines = 2
        quote.font = .systemFont(ofSize: 13)
        quote.textColor = .secondaryLabel
        if let anchored = item.anchored {
            quote.text = "\u{201C}\(anchored.replacingOccurrences(of: "\n", with: " "))\u{201D}"
        } else {
            quote.text = "Text deleted: \u{201C}\(c.quote.replacingOccurrences(of: "\n", with: " "))\u{201D}"
        }
        quote.accessibilityIdentifier = "textdoc.comment.quote"
        rows.addArrangedSubview(quote)
        rows.addArrangedSubview(Self.entry(c.text, date: c.created, id: "textdoc.comment.text"))
        for (_, reply) in c.orderedReplies {
            let r = Self.entry(reply.text, date: reply.created, id: "textdoc.comment.replyText")
            r.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
            r.isLayoutMarginsRelativeArrangement = true
            rows.addArrangedSubview(r)
        }
        if c.resolved {
            let tag = UILabel()
            tag.text = "Resolved"
            tag.font = .systemFont(ofSize: 12, weight: .semibold)
            tag.textColor = .systemGreen
            rows.addArrangedSubview(tag)
        }
        if editable {
            let id = item.id
            func button(_ title: String, _ ax: String, _ role: UIButton.Configuration = .plain(), _ act: @escaping () -> Void) -> UIButton {
                var conf = role
                conf.title = title
                conf.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 12)
                conf.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
                    var a = $0
                    a.font = .systemFont(ofSize: 14, weight: .medium)
                    return a
                }
                let b = UIButton(configuration: conf)
                b.accessibilityIdentifier = ax
                b.addAction(UIAction { _ in act() }, for: .touchUpInside)
                return b
            }
            let actions = UIStackView(arrangedSubviews: [
                button("Reply", "textdoc.comment.reply") { [weak editor] in editor?.replyToComment(id) },
                c.resolved ? button("Reopen", "textdoc.comment.reopen") { [weak editor] in editor?.setCommentResolved(id, false) }
                           : button("Resolve", "textdoc.comment.resolve") { [weak editor] in editor?.setCommentResolved(id, true) },
                button("Delete", "textdoc.comment.delete") { [weak editor] in editor?.deleteComment(id) },
                UIView(),
            ])
            actions.spacing = 0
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
        let id = item.id
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        onTap = { [weak editor] in editor?.selectComment(id) }
        alpha = c.resolved ? 0.7 : 1
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var onTap: (() -> Void)?
    @objc private func tapped() { onTap?() }

    private static func entry(_ text: String, date: Date?, id: String) -> UIStackView {
        let body = UILabel()
        body.text = text
        body.font = .systemFont(ofSize: 15)
        body.numberOfLines = 0
        body.accessibilityIdentifier = id
        let when = UILabel()
        when.text = date.map { $0.formatted(date: .abbreviated, time: .shortened) }
        when.font = .systemFont(ofSize: 12)
        when.textColor = .secondaryLabel
        let s = UIStackView(arrangedSubviews: [body, when])
        s.axis = .vertical
        s.spacing = 2
        return s
    }
}

/// The panel in a sheet (phone width and narrow windows).
final class CommentsSheetController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private weak var editor: TextDocumentViewController?
    let panel: TextCommentsPanel

    init(editor: TextDocumentViewController) {
        self.editor = editor
        panel = TextCommentsPanel(editor: editor, closable: false)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        presentationController?.delegate = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = EditorPalette.panel
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        panel.reload()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        editor?.commentsSheetClosed()
    }
}
