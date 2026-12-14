import UIKit
import NibEditing

/// The slash menu on pointer-first devices (the Mac, `InputStyleMode`): a macOS completion menu at the "/" instead of
/// the iPad's popover. Typing after the "/" filters it, the arrow keys and the pointer move the selection, Return or
/// a click picks, Escape closes it and keeps the "/". The text view keeps first responder throughout. The iPad and
/// the iPhone keep the popover (`checkSlash`).
extension TextDocumentViewController {
    /// The rows of `SlashMenuController.sections` as a command menu, with words they are also found by.
    static func slashCommandModel() -> CommandMenuModel {
        let keywords: [String: [String]] = [
            "Paragraph": ["text", "body"], "Heading 1": ["h1", "title"], "Heading 2": ["h2", "subtitle"],
            "Heading 3": ["h3"], "Quote": ["blockquote", "citation"], "Bullet List": ["ul", "unordered"],
            "Numbered List": ["ol", "ordered"], "Toggle List": ["collapse", "fold"],
            "Check List": ["todo", "task", "checkbox"], "Table": ["grid"], "Divider": ["line", "separator", "hr", "rule"],
            "Page Break": ["break", "new page", "pagebreak"],
            "Image": ["photo", "picture"], "Table of Content": ["toc", "contents"], "Columns": ["layout"],
            "Block Equation": ["math", "latex", "formula"], "Code Block": ["pre", "snippet"],
            "Inline Equation": ["math", "latex", "formula"], "Date": ["today"],
        ]
        return CommandMenuModel(sections: SlashMenuController.sections.map { title, rows in
            CommandMenuModel.Section(title: title.capitalized, rows: rows.map {
                CommandMenuModel.Row(title: $0.title, keywords: keywords[$0.title] ?? [], enabled: $0.enabled)
            })
        })
    }

    /// The item a model row stands for.
    static func slashItem(_ i: CommandMenuModel.Index) -> SlashMenuController.Row {
        SlashMenuController.sections[i.section].1[i.row]
    }

    /// Opens the menu after a "/" typed at a paragraph start or after a space (not in the title), or, while it is
    /// open, filters it by the text between the "/" and the caret.
    func checkPointerSlash() {
        if pointerSlash != nil { return updatePointerSlash() }
        let sel = textView.selectedRange
        guard sel.length == 0, sel.location > 0 else { return }
        let ns = textView.textStorage.string as NSString
        guard ns.character(at: sel.location - 1) == 47 /* / */ else { return }
        let before = sel.location - 1
        let pr = paragraphRange(at: before)
        let atStart = before == pr.location || (before > 0 && ns.character(at: before - 1) == 32)
        guard atStart, !isDocumentTitle(before) else { return }
        slashLocation = before
        let icon = UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let menu = PointerMenuView(model: Self.slashCommandModel(), width: 248, background: SlashMenuController.background,
                                   icon: { NibIcon.image(Self.slashItem($0).symbol, configuration: icon) },
                                   identifier: { "slash.\(Self.slashItem($0).title)" })
        menu.accessibilityIdentifier = "textdoc.slashMenu"
        menu.onPick = { [weak self] i in
            guard let item = Self.slashItem(i).item else { return }
            self?.pickSlash(item)
        }
        pointerSlash = menu
        view.addSubview(menu)
        placePointerSlash()
    }

    /// Filters by the typed query; closes when the caret left the "/" behind, the "/" is gone, the query spans a line
    /// or a leading space, or nothing matches.
    func updatePointerSlash() {
        guard let menu = pointerSlash else { return }
        let sel = textView.selectedRange
        let ns = textView.textStorage.string as NSString
        guard let loc = slashLocation, sel.length == 0, loc < ns.length, ns.character(at: loc) == 47, sel.location > loc else {
            return closePointerSlash()
        }
        let query = ns.substring(with: NSRange(location: loc + 1, length: sel.location - loc - 1))
        guard query.count <= 32, !query.hasPrefix(" "), !query.contains("\n") else { return closePointerSlash() }
        menu.setQuery(query)
        if menu.model.isEmpty { return closePointerSlash() }
        placePointerSlash()
    }

    /// Closes the menu and leaves the typed text as it is.
    func closePointerSlash() {
        pointerSlash?.removeFromSuperview()
        pointerSlash = nil
        slashLocation = nil
    }

    /// Under the "/" line with the row titles lined up with the "/", like a macOS completion menu; above the line when
    /// there is more room there. Kept inside the visible text.
    func placePointerSlash() {
        guard let menu = pointerSlash, let loc = slashLocation,
              let start = textView.position(from: textView.beginningOfDocument, offset: loc) else { return }
        textView.layoutIfNeeded()
        let caret = textView.convert(textView.caretRect(for: start), to: view)
        let visible = visibleTextFrame.insetBy(dx: 8, dy: 8)
        let gap: CGFloat = 4
        let below = visible.maxY - (caret.maxY + gap)
        let above = (caret.minY - gap) - visible.minY
        let wanted = min(menu.contentHeight, 400)   // about 13 rows, like a macOS completion list
        let useBelow = below >= min(wanted, 200) || below >= above
        let height = max(menu.metrics.rowHeight + 2 * menu.metrics.inset, min(wanted, useBelow ? below : above))
        let x = min(max(visible.minX, caret.minX - menu.titleInset), visible.maxX - menu.width)
        let y = useBelow ? caret.maxY + gap : caret.minY - gap - height
        let frame = CGRect(x: x, y: y, width: menu.width, height: height).integral
        if menu.frame != frame { menu.frame = frame }
    }

    /// While the menu is open the arrows, Return, Tab and Escape drive it, ahead of the text view.
    var pointerSlashKeyCommands: [UIKeyCommand] {
        guard pointerSlash != nil else { return [] }
        let keys: [(String, Selector)] = [
            (UIKeyCommand.inputUpArrow, #selector(pointerSlashUp)), (UIKeyCommand.inputDownArrow, #selector(pointerSlashDown)),
            ("\r", #selector(pointerSlashPick)), ("\t", #selector(pointerSlashPick)),
            (UIKeyCommand.inputEscape, #selector(pointerSlashEscape)),
        ]
        return keys.map { input, action in
            let c = UIKeyCommand(input: input, modifierFlags: [], action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    @objc func pointerSlashUp() { pointerSlash?.move(-1) }
    @objc func pointerSlashDown() { pointerSlash?.move(1) }
    @objc func pointerSlashEscape() { closePointerSlash() }

    @objc func pointerSlashPick() {
        guard let menu = pointerSlash, let i = menu.model.pick, let item = Self.slashItem(i).item else { return }
        pickSlash(item)
    }
}
