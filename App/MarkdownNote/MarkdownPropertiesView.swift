import NibMarkdown
import UIKit

/// A change the Properties block asks the note for. Each names its property by index and key; the note checks the key
/// against the text as it is now before writing (`MarkdownNoteViewController.commitProperty`).
enum PropertyChange {
    case value(index: Int, key: String, text: String, type: MDPropertyType)
    case items(index: Int, key: String, items: [String], type: MDPropertyType)
    case rename(index: Int, key: String, to: String)
    case remove(index: Int, key: String)
    case add(key: String)
}

/// One row as the block shows it.
struct PropertyRow: Equatable {
    var index: Int
    var key: String
    var type: MDPropertyType
    var text: String
    /// The pills: non-empty items, a tag without its `#`.
    var items: [String]
    /// The list as written (empty items and `#` included) and, per pill, its place in it: edits change the written
    /// list, so what is not touched stays as it was.
    var written: [String] = []
    var writtenIndex: [Int] = []
    /// YAML this block does not edit: shown as written.
    var raw: String?
}

/// The Properties block, drawn above a Markdown note's text in Live Preview in place of the frontmatter's lines
/// (which collapse; `MarkdownStyler`). Edits go to the note as byte-exact changes of the one value they touch.
///
/// Keyboard: Tab and Shift-Tab move between the fields, Return commits (and, in a list, adds the item), Escape leaves
/// for the text below without keeping what was typed in the field. Touch: tap a field, a box, a pill's cross.
final class MarkdownPropertiesView: UIView, UITextFieldDelegate {
    var onChange: ((PropertyChange) -> Void)?
    /// Leave the block for the text below (Escape, Tab past the last field).
    var onLeave: (() -> Void)?
    var onEditSource: (() -> Void)?
    var onFold: ((Bool) -> Void)?
    var onTag: ((String, UIView) -> Void)?
    /// After the rows change height.
    var onResize: (() -> Void)?
    /// Undo (false) or Redo (true) of the note's own last property change, from a field with nothing of its own to
    /// take back (`PropertyField.undoFromMenu`).
    var onUndo: ((_ redo: Bool) -> Void)?
    /// Whether the note's next Undo (false) or Redo (true) is a property change, for `onUndo`.
    var canUndo: ((_ redo: Bool) -> Bool)?
    /// Keys the vault knows, for a new property's suggestions.
    var knownKeys: () -> [String] = { [] }

    private(set) var rows: [PropertyRow] = []
    private(set) var folded = false
    private var editable = true
    private let header = UIButton(type: .system)
    private let addButton = UIButton(type: .system)
    private var rowViews: [PropertyRowView] = []
    private var newKey: NewKeyRow?
    private let bodySize: CGFloat = InputStyleMode.isPointerFirst ? 15 : 17
    private var keyWidth: CGFloat { PhoneLayout.isOn ? 104 : 150 }
    static let rowHeight: CGFloat = InputStyleMode.isPointerFirst ? 30 : 36

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "mdnote.properties"
        var h = UIButton.Configuration.plain()
        h.contentInsets = .zero
        h.imagePlacement = .trailing
        h.imagePadding = 6
        h.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        h.baseForegroundColor = .label
        header.configuration = h
        header.contentHorizontalAlignment = .leading
        header.accessibilityIdentifier = "mdnote.properties.header"
        header.addAction(UIAction { [weak self] _ in self?.toggleFold() }, for: .primaryActionTriggered)
        addSubview(header)
        var a = UIButton.Configuration.plain()
        a.contentInsets = .zero
        a.image = UIImage(systemName: "plus")
        a.imagePadding = 8
        a.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12)
        a.baseForegroundColor = .secondaryLabel
        a.attributedTitle = AttributedString("Add property", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: bodySize)]))
        addButton.configuration = a
        addButton.contentHorizontalAlignment = .leading
        addButton.accessibilityIdentifier = "mdnote.properties.add"
        addButton.addAction(UIAction { [weak self] _ in self?.beginNewProperty() }, for: .primaryActionTriggered)
        addSubview(addButton)
        updateHeader()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateHeader() {
        var c = header.configuration ?? .plain()
        c.attributedTitle = AttributedString("Properties", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: bodySize + 2, weight: .semibold)]))
        c.image = UIImage(systemName: folded ? "chevron.right" : "chevron.down")
        c.baseForegroundColor = .label
        header.configuration = c
        header.menu = UIMenu(children: [
            UIAction(title: "Add Property", image: UIImage(systemName: "plus")) { [weak self] _ in self?.beginNewProperty() },
            UIAction(title: "Edit as Source", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in
                self?.onEditSource?()
            },
        ])
        header.showsMenuAsPrimaryAction = false
        header.accessibilityValue = folded ? "collapsed" : "expanded"
    }

    func toggleFold() {
        folded.toggle()
        if folded { endEditing(true); cancelNewProperty() }
        updateHeader()
        for r in rowViews { r.isHidden = folded }
        addButton.isHidden = folded
        onFold?(folded)
        setNeedsLayout()
        onResize?()
    }

    func setFolded(_ f: Bool) {
        guard f != folded else { return }
        toggleFold()
    }

    /// Shows `rows`. A row whose key and type did not change is updated in place, so a field being typed in keeps
    /// its text and focus.
    func show(_ new: [PropertyRow], editable: Bool) {
        self.editable = editable
        addButton.isEnabled = editable
        guard new != rows || rowViews.count != new.count else { return }
        rows = new
        var reuse = Dictionary(grouping: rowViews, by: { "\($0.row.key)\u{0}\($0.row.type.rawValue)" })
        var next: [PropertyRowView] = []
        for r in new {
            let id = "\(r.key)\u{0}\(r.type.rawValue)"
            if var pool = reuse[id], !pool.isEmpty {
                let v = pool.removeFirst()
                reuse[id] = pool
                v.update(r, editable: editable)
                next.append(v)
            } else {
                let v = PropertyRowView(row: r, owner: self, size: bodySize, editable: editable)
                addSubview(v)
                next.append(v)
            }
        }
        for v in reuse.values.flatMap({ $0 }) { v.removeFromSuperview() }
        rowViews = next
        for v in rowViews { v.isHidden = folded }
        setNeedsLayout()
        onResize?()
    }

    // MARK: Layout

    func height(for width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        y += 28
        if folded { return y + 4 }
        y += 6
        for v in rowViews { y += v.height(for: width, keyWidth: keyWidth) }
        if let newKey { y += newKey.height(for: width) }
        y += Self.rowHeight
        return y + 4
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        header.frame = CGRect(x: 0, y: 0, width: min(w, 220), height: 28)
        var y: CGFloat = 34
        guard !folded else { return }
        for v in rowViews {
            let h = v.height(for: w, keyWidth: keyWidth)
            v.frame = CGRect(x: 0, y: y, width: w, height: h)
            v.keyWidth = keyWidth
            y += h
        }
        if let newKey {
            let h = newKey.height(for: w)
            newKey.frame = CGRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        addButton.frame = CGRect(x: 2, y: y, width: min(w, 220), height: Self.rowHeight)
    }

    // MARK: Focus

    /// The fields in Tab order.
    private var focusables: [UIResponder] {
        var out: [UIResponder] = []
        if folded { return out }
        for v in rowViews { out += v.focusables }
        if let k = newKey?.field { out.append(k) }
        return out
    }

    func focusNext(from r: UIResponder, backwards: Bool) {
        let all = focusables
        guard let k = all.firstIndex(where: { $0 === r }) else { return }
        let n = k + (backwards ? -1 : 1)
        if n < 0 { return }
        if n >= all.count { leave(); return }
        all[n].becomeFirstResponder()
    }

    /// The first field (Command-; with a property already there focuses the new key instead).
    func focusFirst() {
        if folded { toggleFold() }
        focusables.first?.becomeFirstResponder()
    }

    func leave() {
        cancelNewProperty()
        onLeave?()
    }

    var isEditingField: Bool { focusables.contains { $0.isFirstResponder } }
    var hasNewKey: Bool { newKey != nil }

    /// Every row shows the text again (a change that could not be written).
    func resync() {
        for v in rowViews { v.update(v.row, editable: editable, force: true) }
    }

    // MARK: New property

    func beginNewProperty() {
        guard editable else { return }
        if folded { toggleFold() }
        if newKey == nil {
            let k = NewKeyRow(owner: self, size: bodySize)
            addSubview(k)
            newKey = k
            setNeedsLayout()
            onResize?()
        }
        layoutIfNeeded()
        newKey?.field.becomeFirstResponder()
        newKey?.refresh()
    }

    func cancelNewProperty() {
        guard let k = newKey else { return }
        newKey = nil
        k.removeFromSuperview()
        setNeedsLayout()
        onResize?()
    }

    func commitNewProperty(_ key: String) {
        cancelNewProperty()
        let k = key.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        if let i = rows.firstIndex(where: { $0.key.lowercased() == k.lowercased() }) {
            // The property that is already there takes the focus.
            rowViews[i].focusables.first?.becomeFirstResponder()
            return
        }
        onChange?(.add(key: k))
        // The new row appears when the note's text comes back through `show`: focus its value then.
        pendingFocusKey = k
    }

    private var pendingFocusKey: String?

    /// After `show`: the property just added gets the focus (on its value).
    func focusPending() {
        guard let k = pendingFocusKey else { return }
        pendingFocusKey = nil
        layoutIfNeeded()
        rowViews.first { $0.row.key == k }?.focusables.first?.becomeFirstResponder()
    }

    func suggestions(for typed: String) -> [String] {
        MDFrontmatter.keySuggestions(typed, known: knownKeys(), existing: rows.map(\.key))
    }

    func rowResized() {
        setNeedsLayout()
        onResize?()
    }
}

/// A text field in the block: Tab, Shift-Tab and Escape as the block's keys.
final class PropertyField: UITextField {
    weak var block: MarkdownPropertiesView?
    var onEscape: (() -> Void)?
    var onBackspaceEmpty: (() -> Void)?
    var onArrow: ((Int) -> Bool)?

    override var keyCommands: [UIKeyCommand]? {
        func k(_ input: String, _ flags: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        return [k("\t", [], #selector(tabKey)), k("\t", .shift, #selector(shiftTabKey)),
                k(UIKeyCommand.inputEscape, [], #selector(escapeKey)),
                k(UIKeyCommand.inputUpArrow, [], #selector(upKey)), k(UIKeyCommand.inputDownArrow, [], #selector(downKey))]
            + (super.keyCommands ?? [])
    }

    // Edit > Undo and Redo (Command-Z, Shift-Command-Z), on the Mac. An added tag clears the field, but the field's own
    // history still holds the typing of that tag, so its Undo took back nothing visible and the tag stayed (a key
    // command loses to the menu's Undo, which the field keeps enabled). So while nothing was typed in the field since it
    // was last given its text (the row shown, a tag added) and the note's next Undo or Redo is a property change, they
    // are the note's. Anything else (typing in the field, a body edit on top of the note's history) keeps UIKit's Undo
    // of the field, as before: the field never takes back the note's body text. The iPad keeps the field's own Undo, as
    // the note's text view does there (`SpellMarkUndo.isOn`).

    /// Whether the field was typed in since its text was last set (typing does not go through the setter).
    private var typed = false
    override var text: String? {
        didSet { typed = false }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(fieldEdited), for: .editingChanged)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func fieldEdited() { typed = true }

    private var undoesNote: Bool { SpellMarkUndo.isOn && !typed && markedTextRange == nil }

    @objc(undo:) func undoFromMenu(_ sender: Any?) {
        if undoesNote { block?.onUndo?(false) } else { callInherited(#selector(undoFromMenu(_:)), sender) }
    }

    @objc(redo:) func redoFromMenu(_ sender: Any?) {
        if undoesNote { block?.onUndo?(true) } else { callInherited(#selector(redoFromMenu(_:)), sender) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if undoesNote, action == #selector(undoFromMenu(_:)) { return block?.canUndo?(false) == true }
        if undoesNote, action == #selector(redoFromMenu(_:)) { return block?.canUndo?(true) == true }
        // Otherwise as if this class had no Undo of its own: UIKit's, or the next responder's when UITextField has none.
        if action == #selector(undoFromMenu(_:)) || action == #selector(redoFromMenu(_:)),
           !UITextField.instancesRespond(to: action) { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    /// UITextField's own implementation of `undo:` or `redo:` (what this class replaces).
    private func callInherited(_ action: Selector, _ sender: Any?) {
        guard let method = class_getInstanceMethod(UITextField.self, action) else { return }
        typealias Imp = @convention(c) (AnyObject, Selector, Any?) -> Void
        unsafeBitCast(method_getImplementation(method), to: Imp.self)(self, action, sender)
    }

    @objc func tabKey() { block?.focusNext(from: self, backwards: false) }
    @objc func shiftTabKey() { block?.focusNext(from: self, backwards: true) }
    @objc func escapeKey() { onEscape?() }
    @objc func upKey() { _ = onArrow?(-1) }
    @objc func downKey() { _ = onArrow?(1) }

    override func deleteBackward() {
        if (text ?? "").isEmpty, let f = onBackspaceEmpty { f(); return }
        super.deleteBackward()
    }
}

/// A checkbox that takes the keyboard focus: Space toggles it, Tab moves on.
final class PropertyCheck: UIControl {
    weak var block: MarkdownPropertiesView?
    var isOn = false { didSet { setNeedsDisplay(); accessibilityValue = isOn ? "1" : "0" } }
    var onToggle: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isAccessibilityElement = true
        accessibilityTraits = .button
        // A plain control sends no primary action: a touch lifted inside toggles it.
        addAction(UIAction { [weak self] _ in self?.toggle() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFirstResponder: Bool { isEnabled }

    func toggle() {
        guard isEnabled else { return }
        isOn.toggle()
        onToggle?(isOn)
    }

    override var keyCommands: [UIKeyCommand]? {
        func k(_ input: String, _ flags: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        return [k(" ", [], #selector(spaceKey)), k("\r", [], #selector(spaceKey)), k("\t", [], #selector(tabKey)),
                k("\t", .shift, #selector(shiftTabKey)), k(UIKeyCommand.inputEscape, [], #selector(escapeKey))]
    }

    @objc func spaceKey() { toggle() }
    @objc func tabKey() { block?.focusNext(from: self, backwards: false) }
    @objc func shiftTabKey() { block?.focusNext(from: self, backwards: true) }
    @objc func escapeKey() { block?.leave() }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        setNeedsDisplay()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        setNeedsDisplay()
        return ok
    }

    override func draw(_ rect: CGRect) {
        let side: CGFloat = 16
        let box = CGRect(x: 2, y: (bounds.height - side) / 2, width: side, height: side)
        let path = UIBezierPath(roundedRect: box, cornerRadius: 4)
        if isOn {
            UIColor.tintColor.setFill()
            path.fill()
            let check = UIBezierPath()
            check.move(to: CGPoint(x: box.minX + side * 0.24, y: box.minY + side * 0.52))
            check.addLine(to: CGPoint(x: box.minX + side * 0.43, y: box.minY + side * 0.71))
            check.addLine(to: CGPoint(x: box.minX + side * 0.77, y: box.minY + side * 0.31))
            UIColor.white.setStroke()
            check.lineWidth = 1.8
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()
        } else {
            UIColor.secondaryLabel.setStroke()
            path.lineWidth = 1.3
            path.stroke()
        }
        if isFirstResponder {
            let ring = UIBezierPath(roundedRect: box.insetBy(dx: -3, dy: -3), cornerRadius: 6)
            UIColor.tintColor.withAlphaComponent(0.5).setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}

/// One property: its icon and key on the left, its value on the right.
final class PropertyRowView: UIView, UITextFieldDelegate {
    private(set) var row: PropertyRow
    private weak var owner: MarkdownPropertiesView?
    private let size: CGFloat
    private var editable: Bool
    var keyWidth: CGFloat = 150

    private let keyButton = UIButton(type: .system)
    private var field: PropertyField?
    private var check: PropertyCheck?
    private var pills: [UIButton] = []
    private var rawLabel: UILabel?
    private var dateButton: UIButton?
    /// What the field showed when it got the focus: Escape puts it back.
    private var shownText = ""
    private var renaming: PropertyField?

    init(row: PropertyRow, owner: MarkdownPropertiesView, size: CGFloat, editable: Bool) {
        self.row = row
        self.owner = owner
        self.size = size
        self.editable = editable
        super.init(frame: .zero)
        accessibilityIdentifier = "mdnote.property.\(row.key)"
        var c = UIButton.Configuration.plain()
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 4)
        c.imagePadding = 8
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13)
        c.baseForegroundColor = .secondaryLabel
        c.titleLineBreakMode = .byTruncatingTail
        keyButton.configuration = c
        keyButton.contentHorizontalAlignment = .leading
        keyButton.showsMenuAsPrimaryAction = true
        addSubview(keyButton)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    static func icon(_ t: MDPropertyType) -> String {
        switch t {
        case .text: "text.alignleft"
        case .list: "list.bullet"
        case .number: "number"
        case .checkbox: "checkmark.square"
        case .date: "calendar"
        case .datetime: "clock"
        case .tags: "tag"
        case .aliases: "arrow.turn.up.right"
        }
    }

    var focusables: [UIResponder] {
        if let renaming { return [renaming] }
        return [field, check].compactMap { $0 }
    }

    func update(_ r: PropertyRow, editable: Bool, force: Bool = false) {
        let changed = force || r != row || editable != self.editable
        let valueChanged = r.text != row.text
        row = r
        self.editable = editable
        guard changed else { return }
        if !force, let field, field.isFirstResponder, r.raw == nil, !isList {
            // Being typed in: the field keeps the focus. A value changed under it (an Undo, another app) replaces
            // what it shows, so leaving the field does not write the old text back.
            if valueChanged {
                field.text = r.text
                shownText = r.text
            }
            refreshKey()
            return
        }
        build()
    }

    /// The fields are being replaced (`build`): ending their editing commits nothing.
    private var rebuilding = false

    private var isList: Bool { [.list, .tags, .aliases].contains(row.type) }

    private func refreshKey() {
        var c = keyButton.configuration ?? .plain()
        c.image = UIImage(systemName: Self.icon(row.type))
        c.attributedTitle = AttributedString(row.key, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: size)]))
        keyButton.configuration = c
        keyButton.isEnabled = editable
        keyButton.menu = UIMenu(children: [
            UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.beginRename() },
            UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                self.owner?.onChange?(.remove(index: self.row.index, key: self.row.key))
            },
        ])
    }

    private func build() {
        let refocus = field?.isFirstResponder == true || check?.isFirstResponder == true
        // The row changed under the field (an Undo, another app): the field goes without committing what it held,
        // which would write over the change as a step of its own.
        rebuilding = true
        field?.removeFromSuperview(); field = nil
        rebuilding = false
        check?.removeFromSuperview(); check = nil
        rawLabel?.removeFromSuperview(); rawLabel = nil
        dateButton?.removeFromSuperview(); dateButton = nil
        for p in pills { p.removeFromSuperview() }
        pills = []
        refreshKey()
        if let raw = row.raw {
            let l = UILabel()
            l.text = raw
            l.font = .monospacedSystemFont(ofSize: size * 0.9, weight: .regular)
            l.textColor = .secondaryLabel
            l.numberOfLines = 3
            l.isUserInteractionEnabled = true
            l.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(rawTapped)))
            addSubview(l)
            rawLabel = l
            return
        }
        switch row.type {
        case .checkbox:
            let c = PropertyCheck()
            c.block = owner
            c.isOn = row.text == "true"
            c.isEnabled = editable
            c.accessibilityIdentifier = "mdnote.property.\(row.key).value"
            c.onToggle = { [weak self] on in
                guard let self else { return }
                self.owner?.onChange?(.value(index: self.row.index, key: self.row.key, text: on ? "true" : "false", type: .checkbox))
            }
            addSubview(c)
            check = c
            if refocus { c.becomeFirstResponder() }
        case .list, .tags, .aliases:
            for item in row.items {
                let p = UIButton(type: .system)
                var c = UIButton.Configuration.filled()
                c.cornerStyle = .capsule
                c.baseBackgroundColor = row.type == .tags ? UIColor.systemIndigo.withAlphaComponent(0.14) : .tertiarySystemFill
                c.baseForegroundColor = row.type == .tags ? .systemIndigo : .label
                c.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 6)
                c.attributedTitle = AttributedString(item, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: size - 2)]))
                c.image = editable ? UIImage(systemName: "xmark") : nil
                c.imagePlacement = .trailing
                c.imagePadding = 5
                c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
                c.titleLineBreakMode = .byTruncatingTail
                p.configuration = c
                p.accessibilityIdentifier = "mdnote.property.\(row.key).item"
                p.accessibilityLabel = item
                p.addAction(UIAction { [weak self, weak p] _ in
                    guard let self, let p else { return }
                    // The cross removes the item; the rest of a tag opens the notes with it.
                    let x = p.convert(p.bounds, to: self).maxX
                    let tapAtCross = self.lastTouch.map { $0.x > x - 24 } ?? false
                    if tapAtCross, self.editable { self.removeItem(item); return }
                    if self.row.type == .tags { self.owner?.onTag?(item, p) }
                }, for: .primaryActionTriggered)
                addSubview(p)
                pills.append(p)
            }
            let f = makeField(placeholder: row.items.isEmpty ? "Empty" : "")
            f.onBackspaceEmpty = { [weak self] in
                guard let self, let last = self.row.items.last else { return }
                self.removeItem(last)
            }
            if refocus { f.becomeFirstResponder() }
        default:
            let f = makeField(placeholder: row.type == .date ? "YYYY-MM-DD" : row.type == .datetime ? "YYYY-MM-DDTHH:mm" : "Empty")
            f.text = row.text
            if row.type == .number { f.keyboardType = .numbersAndPunctuation }
            if row.type == .date || row.type == .datetime {
                let b = UIButton(type: .system)
                b.setImage(UIImage(systemName: "calendar"), for: .normal)
                b.tintColor = .secondaryLabel
                b.isEnabled = editable
                b.accessibilityIdentifier = "mdnote.property.\(row.key).picker"
                b.addAction(UIAction { [weak self] _ in self?.pickDate() }, for: .primaryActionTriggered)
                addSubview(b)
                dateButton = b
            }
            if refocus { f.becomeFirstResponder() }
        }
        setNeedsLayout()
    }

    private var lastTouch: CGPoint?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        lastTouch = point
        return super.hitTest(point, with: event)
    }

    private func makeField(placeholder: String) -> PropertyField {
        let f = PropertyField()
        f.block = owner
        f.delegate = self
        f.font = .systemFont(ofSize: size)
        f.placeholder = placeholder
        f.borderStyle = .none
        f.returnKeyType = .done
        f.autocorrectionType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.autocapitalizationType = .none
        f.isEnabled = editable
        f.accessibilityIdentifier = "mdnote.property.\(row.key).value"
        f.onEscape = { [weak self] in
            guard let self, let f = self.field else { return }
            f.text = self.isList ? "" : self.shownText
            self.owner?.leave()
        }
        addSubview(f)
        field = f
        return f
    }

    // MARK: Committing

    func textFieldDidBeginEditing(_ textField: UITextField) {
        if textField === renaming { return }
        shownText = textField.text ?? ""
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === renaming { endRename(commit: true); return false }
        if isList {
            commitItem()
            return false
        }
        commitValue()
        owner?.leave()
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if textField === renaming { endRename(commit: true); return }
        guard !rebuilding else { return }
        if isList { commitItem() } else { commitValue() }
    }

    private func commitValue() {
        guard let f = field, editable else { return }
        var t = (f.text ?? "").trimmingCharacters(in: .whitespaces)
        switch row.type {
        case .number:
            if !t.isEmpty, Double(t) == nil { f.text = row.text; return }
        case .date:
            if !t.isEmpty, !Self.isDate(t) { f.text = row.text; return }
        case .datetime:
            if !t.isEmpty, !Self.isDateTime(t) { f.text = row.text; return }
        default:
            t = f.text ?? ""
        }
        guard t != row.text else { return }
        shownText = t
        owner?.onChange?(.value(index: row.index, key: row.key, text: t, type: row.type))
    }

    private func commitItem() {
        guard let f = field, editable else { return }
        var t = (f.text ?? "").trimmingCharacters(in: .whitespaces)
        if row.type == .tags, t.hasPrefix("#") { t.removeFirst() }
        guard !t.isEmpty else { return }
        f.text = ""
        guard !row.items.contains(t) else { return }
        owner?.onChange?(.items(index: row.index, key: row.key, items: row.written + [t], type: row.type))
    }

    private func removeItem(_ item: String) {
        guard let k = row.items.firstIndex(of: item), row.writtenIndex.indices.contains(k) else { return }
        var items = row.written
        items.remove(at: row.writtenIndex[k])
        owner?.onChange?(.items(index: row.index, key: row.key, items: items, type: row.type))
    }

    @objc private func rawTapped() { owner?.onEditSource?() }

    static func isDate(_ t: String) -> Bool { t.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }
    static func isDateTime(_ t: String) -> Bool { t.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil }

    private func pickDate() {
        guard let button = dateButton, let host = owner?.window?.rootViewController else { return }
        let picker = UIDatePicker()
        picker.preferredDatePickerStyle = .inline
        picker.datePickerMode = row.type == .datetime ? .dateAndTime : .date
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = row.type == .datetime ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd"
        if let d = f.date(from: row.text) ?? f.date(from: String(row.text.prefix(16))) { picker.date = d }
        let vc = UIViewController()
        vc.view = picker
        vc.preferredContentSize = picker.sizeThatFits(CGSize(width: 340, height: 1000))
        vc.modalPresentationStyle = .popover
        vc.popoverPresentationController?.sourceView = button
        vc.popoverPresentationController?.sourceRect = button.bounds
        vc.popoverPresentationController?.delegate = PopoverAlways.shared
        picker.addAction(UIAction { [weak self, weak picker] _ in
            guard let self, let picker else { return }
            let t = f.string(from: picker.date)
            self.field?.text = t
            self.commitValue()
        }, for: .valueChanged)
        var top = host
        while let p = top.presentedViewController { top = p }
        top.present(vc, animated: true)
    }

    // MARK: Rename

    private func beginRename() {
        let f = PropertyField()
        f.block = owner
        f.delegate = self
        f.font = .systemFont(ofSize: size)
        f.text = row.key
        f.borderStyle = .roundedRect
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.accessibilityIdentifier = "mdnote.property.\(row.key).rename"
        f.onEscape = { [weak self] in self?.endRename(commit: false) }
        addSubview(f)
        renaming = f
        keyButton.isHidden = true
        setNeedsLayout()
        layoutIfNeeded()
        f.becomeFirstResponder()
        f.selectAll(nil)
    }

    private func endRename(commit: Bool) {
        guard let f = renaming else { return }
        renaming = nil
        let new = (f.text ?? "").trimmingCharacters(in: .whitespaces)
        f.delegate = nil
        f.removeFromSuperview()
        keyButton.isHidden = false
        let taken = owner?.rows.contains { $0.index != row.index && $0.key.lowercased() == new.lowercased() } ?? false
        if commit, !new.isEmpty, new != row.key, !taken {
            owner?.onChange?(.rename(index: row.index, key: row.key, to: new))
        }
    }

    // MARK: Layout

    /// Pills wrap to more lines; every other value is one row.
    func height(for width: CGFloat, keyWidth: CGFloat) -> CGFloat {
        let h = MarkdownPropertiesView.rowHeight
        guard isList, row.raw == nil else {
            if let rawLabel {
                let s = rawLabel.sizeThatFits(CGSize(width: width - keyWidth - 8, height: 200))
                return max(h, s.height + 10)
            }
            return h
        }
        return max(h, layoutPills(width: width, keyWidth: keyWidth, apply: false))
    }

    @discardableResult
    private func layoutPills(width: CGFloat, keyWidth: CGFloat, apply: Bool) -> CGFloat {
        let h = MarkdownPropertiesView.rowHeight
        let x0 = keyWidth + 8
        var x = x0, y: CGFloat = 0
        let pillH = h - 8
        for p in pills {
            let w = min(width - x0, p.sizeThatFits(CGSize(width: 400, height: pillH)).width)
            if x > x0, x + w > width { x = x0; y += h }
            if apply { p.frame = CGRect(x: x, y: y + 4, width: w, height: pillH) }
            x += w + 6
        }
        let fieldMin: CGFloat = 80
        if x > x0, x + fieldMin > width { x = x0; y += h }
        if apply { field?.frame = CGRect(x: x, y: y, width: max(fieldMin, width - x), height: h) }
        return y + h
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = MarkdownPropertiesView.rowHeight
        keyButton.frame = CGRect(x: 0, y: 0, width: keyWidth, height: h)
        renaming?.frame = CGRect(x: 0, y: 3, width: keyWidth - 6, height: h - 6)
        let x0 = keyWidth + 8
        let w = bounds.width - x0
        if let rawLabel {
            let s = rawLabel.sizeThatFits(CGSize(width: w, height: 200))
            rawLabel.frame = CGRect(x: x0, y: 5, width: w, height: max(h - 10, s.height))
            return
        }
        if let check { check.frame = CGRect(x: x0, y: 0, width: 28, height: h) }
        if isList {
            layoutPills(width: bounds.width, keyWidth: keyWidth, apply: true)
            return
        }
        if let dateButton {
            dateButton.frame = CGRect(x: bounds.width - 32, y: 0, width: 32, height: h)
            field?.frame = CGRect(x: x0, y: 0, width: w - 36, height: h)
        } else {
            field?.frame = CGRect(x: x0, y: 0, width: w, height: h)
        }
    }
}

/// A new property's key, with suggestions under it: Return takes the highlighted one (the first, while
/// nothing typed matches nothing), Up and Down move the highlight, Escape drops the new row.
final class NewKeyRow: UIView, UITextFieldDelegate {
    let field = PropertyField()
    private weak var owner: MarkdownPropertiesView?
    private let size: CGFloat
    private var list: [String] = []
    private var highlighted: Int?
    private var buttons: [UIButton] = []
    /// Named (or dropped) once: the end of editing that removing the row causes does not name it again.
    private var finished = false
    private static let maxShown = 6

    init(owner: MarkdownPropertiesView, size: CGFloat) {
        self.owner = owner
        self.size = size
        super.init(frame: .zero)
        field.block = owner
        field.delegate = self
        field.font = .systemFont(ofSize: size)
        field.placeholder = "Property name"
        field.borderStyle = .none
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .done
        field.accessibilityIdentifier = "mdnote.properties.newkey"
        field.onEscape = { [weak self] in
            self?.finished = true
            self?.owner?.leave()
        }
        field.onArrow = { [weak self] d in self?.move(d) ?? false }
        field.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .editingChanged)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let typed = field.text ?? ""
        list = Array((owner?.suggestions(for: typed) ?? []).prefix(Self.maxShown))
        let q = typed.trimmingCharacters(in: .whitespaces).lowercased()
        highlighted = list.isEmpty ? nil : (q.isEmpty || list[0].lowercased().hasPrefix(q) ? 0 : nil)
        for b in buttons { b.removeFromSuperview() }
        buttons = list.enumerated().map { k, s in
            let b = UIButton(type: .system)
            var c = UIButton.Configuration.plain()
            c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
            c.attributedTitle = AttributedString(s, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: size - 1)]))
            c.baseForegroundColor = .label
            b.configuration = c
            b.contentHorizontalAlignment = .leading
            b.accessibilityIdentifier = "mdnote.properties.suggestion"
            b.addAction(UIAction { [weak self] _ in self?.finish(s) }, for: .primaryActionTriggered)
            b.layer.cornerRadius = 6
            addSubview(b)
            _ = k
            return b
        }
        paint()
        owner?.rowResized()
    }

    private func paint() {
        for (k, b) in buttons.enumerated() {
            b.backgroundColor = k == highlighted ? UIColor.tintColor.withAlphaComponent(0.15) : .clear
        }
    }

    private func move(_ d: Int) -> Bool {
        guard !list.isEmpty else { return false }
        highlighted = max(0, min(list.count - 1, (highlighted ?? -1) + d))
        paint()
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let typed = (field.text ?? "").trimmingCharacters(in: .whitespaces)
        finish(highlighted.map { list[$0] } ?? typed)
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        // Focus went elsewhere without Return: a typed name is kept, an empty row goes.
        guard superview != nil, !finished else { return }
        finish((field.text ?? "").trimmingCharacters(in: .whitespaces))
    }

    /// Names the property (or drops the row for an empty name), once.
    private func finish(_ key: String) {
        guard !finished else { return }
        finished = true
        if key.isEmpty { owner?.cancelNewProperty() } else { owner?.commitNewProperty(key) }
    }

    func height(for width: CGFloat) -> CGFloat {
        MarkdownPropertiesView.rowHeight + CGFloat(list.count) * (MarkdownPropertiesView.rowHeight - 4) + (list.isEmpty ? 0 : 6)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = MarkdownPropertiesView.rowHeight
        field.frame = CGRect(x: 24, y: 0, width: min(bounds.width - 24, 260), height: h)
        var y = h + 2
        for b in buttons {
            b.frame = CGRect(x: 20, y: y, width: min(bounds.width - 20, 260), height: h - 6)
            y += h - 4
        }
    }
}

/// Popovers stay popovers on the iPhone (a date picker in a sheet is too much).
final class PopoverAlways: NSObject, UIPopoverPresentationControllerDelegate {
    static let shared = PopoverAlways()
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
