import UIKit
import NibEditing
import NibVault

/// `[[` and `#` completion in a Markdown note: typing `[[` opens a compact list at the
/// caret (the Mac's completion menu, `PointerMenuView`, on every device; rows are taller on touch) with the vault's
/// notes by fuzzy match, then `#` headings, `#^` blocks and `|` aliases of the chosen note; `#` completes tags.
/// Return or Tab accepts, Escape closes, arrows move. Accepting writes plain source text, with `]]` after it when
/// it is not there yet. The text view keeps first responder throughout.
extension MarkdownNoteViewController {
    private static var stateKey = 0

    private final class CompletionState {
        let menu: PointerMenuView
        var context: VaultCompletion.Context
        var suggestions: [VaultCompletion.Suggestion]
        init(menu: PointerMenuView, context: VaultCompletion.Context, suggestions: [VaultCompletion.Suggestion]) {
            self.menu = menu
            self.context = context
            self.suggestions = suggestions
        }
    }

    private var completion: CompletionState? {
        get { objc_getAssociatedObject(self, &Self.stateKey) as? CompletionState }
        set { objc_setAssociatedObject(self, &Self.stateKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var isCompleting: Bool { completion != nil }

    /// After every edit and caret move: opens, filters or closes the list.
    func updateCompletion() {
        guard !loading, isWritable, textView.isFirstResponder, textView.markedTextRange == nil,
              textView.selectedRange.length == 0, let vault, vault.isReady,
              let source = vault.relativePath(of: file?.url ?? url),
              let ctx = VaultCompletion.context(document.units, caret: textView.selectedRange.location),
              !inCode(ctx.range.location)
        else { return closeCompletion() }
        let items = VaultCompletion.suggestions(ctx, index: vault.index, source: source)
        guard !items.isEmpty else { return closeCompletion() }
        let model = CommandMenuModel(sections: [CommandMenuModel.Section(title: "", rows: items.map { item in
            CommandMenuModel.Row(title: item.detail.map { "\(item.title)  \($0)" } ?? item.title)
        })])
        if let state = completion {
            state.context = ctx
            state.suggestions = items
            state.menu.setModel(model)
        } else {
            let icon = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            let symbol: String = switch ctx.kind {
            case .note: "doc.plaintext"
            case .heading: "number"
            case .block: "text.alignleft"
            case .alias: "person.text.rectangle"
            case .tag: "tag"
            }
            let menu = PointerMenuView(model: model, width: PhoneLayout.isOn ? min(view.bounds.width - 32, 340) : 300,
                                       background: SlashMenuController.background,
                                       icon: { _ in UIImage(systemName: symbol, withConfiguration: icon) },
                                       identifier: { "vault.complete.\($0.row)" })
            menu.accessibilityIdentifier = "vault.completion"
            menu.onPick = { [weak self] i in self?.acceptCompletion(i.row) }
            view.addSubview(menu)
            completion = CompletionState(menu: menu, context: ctx, suggestions: items)
        }
        placeCompletion()
    }

    /// No completion inside code, math, comments or frontmatter.
    private func inCode(_ location: Int) -> Bool {
        guard let bi = document.blockIndex(at: max(0, location - 1)) else { return false }
        let b = document.blocks[bi]
        switch b.kind {
        case .fence, .indentedCode, .mathBlock, .comment, .frontmatter: return true
        default: break
        }
        return b.tokens.contains { t in
            switch t.kind {
            case .code, .math, .comment:
                let r = NSRange(location: b.range.location + t.range.location, length: t.range.length)
                return location > r.location && location < r.location + r.length
            default: return false
            }
        }
    }

    func closeCompletion() {
        completion?.menu.removeFromSuperview()
        completion = nil
    }

    private func placeCompletion() {
        guard let state = completion,
              let start = textView.position(from: textView.beginningOfDocument, offset: state.context.range.location) else { return }
        let menu = state.menu
        let caret = textView.convert(textView.caretRect(for: start), to: view)
        let visible = textView.frame.inset(by: UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8))
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let bottom = min(visible.maxY, keyboardTop > visible.minY ? keyboardTop - 8 : visible.maxY)
        let gap: CGFloat = 4
        let below = bottom - (caret.maxY + gap)
        let above = (caret.minY - gap) - visible.minY
        let wanted = min(menu.contentHeight, 320)
        let useBelow = below >= min(wanted, 160) || below >= above
        let height = max(menu.metrics.rowHeight + 2 * menu.metrics.inset, min(wanted, useBelow ? below : above))
        let x = min(max(visible.minX, caret.minX - menu.titleInset), visible.maxX - menu.width)
        let y = useBelow ? caret.maxY + gap : caret.minY - gap - height
        let frame = CGRect(x: x, y: y, width: menu.width, height: height).integral
        if menu.frame != frame { menu.frame = frame }
    }

    /// Replaces what was typed with the suggestion; a link gets its `]]` and the caret goes after it.
    func acceptCompletion(_ row: Int? = nil) {
        guard let state = completion else { return }
        let index = row ?? state.menu.model.pick?.row ?? 0
        guard index < state.suggestions.count else { return closeCompletion() }
        let s = state.suggestions[index]
        let r = state.context.range
        let ns = textView.textStorage.string as NSString
        let end = r.location + r.length
        let closed = end + 2 <= ns.length && ns.substring(with: NSRange(location: end, length: 2)) == "]]"
        var insert = s.insert
        if s.closes, !closed { insert += "]]" }
        guard let a = textView.position(from: textView.beginningOfDocument, offset: r.location),
              let b = textView.position(from: a, offset: r.length), let range = textView.textRange(from: a, to: b) else { return }
        closeCompletion()
        textView.replace(range, withText: insert)
        let caret = r.location + (insert as NSString).length + (s.closes && closed ? 2 : 0)
        textView.selectedRange = NSRange(location: min(caret, textView.textStorage.length), length: 0)
        closeCompletion()
    }

    /// Return typed on the software keyboard while the list is open accepts; true when it was taken.
    func completionTakesReturn(_ text: String) -> Bool {
        guard completion != nil, text == "\n" || text == "\r" || text == "\t" else { return false }
        acceptCompletion()
        return true
    }

    var completionKeyCommands: [UIKeyCommand] {
        guard completion != nil else { return [] }
        let keys: [(String, Selector)] = [
            (UIKeyCommand.inputUpArrow, #selector(completionUp)), (UIKeyCommand.inputDownArrow, #selector(completionDown)),
            ("\r", #selector(completionPick)), ("\t", #selector(completionPick)),
            (UIKeyCommand.inputEscape, #selector(completionEscape)),
        ]
        return keys.map { input, action in
            let c = UIKeyCommand(input: input, modifierFlags: [], action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    @objc func completionUp() { completion?.menu.move(-1) }
    @objc func completionDown() { completion?.menu.move(1) }
    @objc func completionPick() { acceptCompletion() }
    @objc func completionEscape() { closeCompletion() }
}
