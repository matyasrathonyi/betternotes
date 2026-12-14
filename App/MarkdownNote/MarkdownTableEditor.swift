import NibMarkdown
import UIKit

/// Tables edited cell by cell in Live Preview (`MDTableEditing` decides every key and command). The grid stays while
/// the caret is in a cell; the caret on the delimiter row shows the source. An edit changes only its cell's text in the
/// file (and what a new row or column needs): the rest of the table keeps its bytes.
extension MarkdownNoteViewController {
    /// A key in a grid table's cell (Tab, Return, `|`, Backspace at a cell's start, a paste): the table's rule.
    func tableCellEdit(_ key: MDKey, selection: NSRange) -> MDEdit? {
        guard mode == .livePreview else { return nil }
        return MDTableEditing.edit(key, document, selection: selection, lineEnding: lineEndingString)
    }

    /// What an edit the text view makes in a grid table's cell becomes (`MDTableEditing.cellReplacement`).
    func tableCellChange(_ range: NSRange, _ text: String) -> MDTableEditing.CellChange {
        guard mode == .livePreview else { return .allow }
        return MDTableEditing.cellReplacement(range, text, document, selection: textView.selectedRange,
                                              lineEnding: lineEndingString)
    }

    /// Whether another rule's edit (a pair, a wrap, Tab indenting lines) leaves every grid table's rows and cells as
    /// they were (`MDTableEditing.keepsGrids`). False: the key does nothing.
    func keepsTables(_ edit: MDEdit) -> Bool {
        mode != .livePreview || MDTableEditing.keepsGrids(edit, document, selection: textView.selectedRange)
    }

    /// The caret onto a cell's text when it lands on padding, a pipe or the hidden delimiter row. True when it moved.
    func snapTableCaret(from old: NSRange?) -> Bool {
        let sel = textView.selectedRange
        guard mode == .livePreview, sel.length == 0, textView.markedTextRange == nil,
              let p = MDTableEditing.snap(sel.location, from: old.flatMap { $0.length == 0 ? $0.location : nil }, document,
                                          byKey: movingByKey ?? (MarkdownTextView.arrowsSeen ? textView.arrowKeyDown : nil)),
              p != sel.location, p >= 0, p <= textView.textStorage.length else { return false }
        textView.selectedRange = NSRange(location: p, length: 0)
        return true
    }

    /// The Mac: a right-click in a grid table's cell opens the app's own menu (`PointerMenu`): Cut, Copy, Paste and the
    /// Table submenu, at the pointer. The text view's right-click asks its edit menu (`editMenuForTextIn`), never the
    /// window's pointer menus, so the pointer's place is kept here. Elsewhere in the note the system's text menu stays.
    func installTableContextMenu() {
        guard PointerMenu.isOn else { return }
        let spot = PointerSpot()
        textView.addGestureRecognizer(UIHoverGestureRecognizer(target: spot, action: #selector(PointerSpot.hover(_:))))
        objc_setAssociatedObject(textView, &PointerSpot.key, spot, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// For `editMenuForTextIn` on the Mac: with the selection in a table cell, shows the app's menu at the pointer and
    /// returns true (the system's menu then gets nothing to show).
    func presentTableContextMenu() -> Bool {
        guard PointerMenu.isOn, let table = tableMenu(),
              let spot = objc_getAssociatedObject(textView, &PointerSpot.key) as? PointerSpot, let window = textView.window
        else { return false }
        let tv = textView
        let selected = tv.selectedRange.length > 0
        let edit = UIMenu(options: .displayInline, children: [
            UIAction(title: "Cut", attributes: selected && canType ? [] : .disabled) { _ in tv.cut(nil) },
            UIAction(title: "Copy", attributes: selected ? [] : .disabled) { _ in tv.copy(nil) },
            UIAction(title: "Paste", attributes: canType && UIPasteboard.general.hasStrings ? [] : .disabled) { _ in tv.paste(nil) },
        ])
        let items = PointerMenuItem.items(from: UIMenu(children: [edit, table]))
        let point = tv.convert(spot.point, to: window)
        // After UIKit has finished asking for its menu.
        DispatchQueue.main.async { PointerMenu.present(items, at: point, in: window, identifier: "mdnote.table.context") }
        return true
    }

    /// The Table submenu of the edit menu (right-click on the Mac, a long press on touch) with the caret in a grid
    /// table's cell: the row and column commands.
    func tableMenu() -> UIMenu? {
        guard mode == .livePreview, canType,
              MDTableEditing.table(document, at: textView.selectedRange.location, selection: textView.selectedRange) != nil
        else { return nil }
        func item(_ title: String, _ symbol: String, _ c: MDTableEditing.Command, destructive: Bool = false) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol), attributes: destructive ? .destructive : []) { [weak self] _ in
                self?.runTableCommand(c)
            }
        }
        let rows = UIMenu(options: .displayInline, children: [
            item("Add Row Above", "arrow.up.to.line", .rowBefore),
            item("Add Row Below", "arrow.down.to.line", .rowAfter),
            item("Move Row Up", "arrow.up", .rowUp),
            item("Move Row Down", "arrow.down", .rowDown),
            item("Duplicate Row", "plus.square.on.square", .rowCopy),
            item("Delete Row", "trash", .rowDelete, destructive: true),
        ])
        let columns = UIMenu(options: .displayInline, children: [
            item("Add Column Before", "arrow.left.to.line", .colBefore),
            item("Add Column After", "arrow.right.to.line", .colAfter),
            item("Move Column Left", "arrow.left", .colLeft),
            item("Move Column Right", "arrow.right", .colRight),
            item("Duplicate Column", "plus.square.on.square", .colCopy),
            item("Delete Column", "trash", .colDelete, destructive: true),
        ])
        let align = UIMenu(options: .displayInline, children: [
            item("Align Left", "text.alignleft", .alignLeft),
            item("Align Center", "text.aligncenter", .alignCenter),
            item("Align Right", "text.alignright", .alignRight),
        ])
        return UIMenu(title: "Table", image: UIImage(systemName: "tablecells"), children: [rows, columns, align])
    }

    func runTableCommand(_ c: MDTableEditing.Command) {
        guard canType, let edit = MDTableEditing.command(c, document, selection: textView.selectedRange, lineEnding: lineEndingString)
        else { return }
        apply(edit)
    }
}

/// The pointer's last place over a view (the Mac), for a menu opened at it.
final class PointerSpot: NSObject {
    nonisolated(unsafe) static var key = 0
    var point = CGPoint.zero
    @MainActor @objc func hover(_ g: UIHoverGestureRecognizer) { point = g.location(in: g.view) }
}
