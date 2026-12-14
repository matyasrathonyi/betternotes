import SwiftUI
import UIKit
import QuartzCore
import NibEditing

/// The Mac library's Finder-style state for one library page (pointer first, `InputStyleMode`): the selected items,
/// the item whose name is being edited in place. The iPad and the iPhone never create one; their cells see none and
/// keep tap to open and the name popover.
@MainActor @Observable
final class LibraryPointerState {
    /// The item whose title is a text field (rename in place, as in Finder).
    var renaming: URL?
    /// The selected items (Finder: a click selects, Command-click adds or removes, Shift-click extends).
    var selected: Set<URL> = []
    /// The item the keyboard last moved to; the page scrolls it into view.
    var revealed: URL?
    /// The page's key target is first responder: the Mac library tree draws the selection in the accent colour, and
    /// in grey while the sidebar or anything else has the keys (Finder's dimmed selection).
    var hasKeys = false
    /// Where Shift-click and the arrow keys start from.
    @ObservationIgnored var anchor: URL?
    /// The grid's columns (the arrow keys move up and down by a row).
    @ObservationIgnored var columns = 1
    /// The page's items as shown (a right-click menu on a selected item acts on the whole selection).
    @ObservationIgnored var order: [LibraryItem] = []
    /// The last plain click, to tell a double click.
    @ObservationIgnored private var lastClick: (id: URL, time: CFTimeInterval)?
    /// A click on a selected item's title waits one double-click interval before it renames (Finder).
    @ObservationIgnored private var pendingRename: Task<Void, Never>?

    /// macOS's default double-click interval.
    static let doubleClickInterval: CFTimeInterval = 0.5

    enum ClickResult { case none, open }

    /// A click on an item; `order` is the page's items as shown (for Shift-click). `onTitle`: the click was on the
    /// title of a grid tile, which renames an item that was already the only one selected. Returns `.open` for the
    /// second click of a double click.
    func click(_ item: LibraryItem, modifiers: UIKeyModifierFlags, order: [LibraryItem], onTitle: Bool = false) -> ClickResult {
        pendingRename?.cancel()
        pendingRename = nil
        if renaming != nil && renaming != item.id { renaming = nil }
        takeKeyboard()
        let now = CACurrentMediaTime()
        if modifiers.contains(.command) {
            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
            anchor = item.id
            cursor = item.id
            lastClick = nil
            return .none
        }
        if modifiers.contains(.shift), let anchor, let a = order.firstIndex(where: { $0.id == anchor }),
           let b = order.firstIndex(where: { $0.id == item.id }) {
            selected = Set(order[min(a, b)...max(a, b)].map(\.id))
            cursor = item.id
            lastClick = nil
            return .none
        }
        if let last = lastClick, last.id == item.id, now - last.time < Self.doubleClickInterval {
            lastClick = nil
            selected = [item.id]
            anchor = item.id
            return .open
        }
        let wasOnlySelected = selected == [item.id]
        lastClick = (item.id, now)
        selected = [item.id]
        anchor = item.id
        cursor = item.id
        if onTitle && wasOnlySelected && renaming == nil {
            pendingRename = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.doubleClickInterval))
                guard let self, !Task.isCancelled, self.selected == [item.id] else { return }
                self.startRename(item)
            }
        }
        return .none
    }

    /// A click on the page outside every item: nothing selected, a rename in progress keeps its name.
    func clickBackground() {
        pendingRename?.cancel()
        renaming = nil
        selected = []
        anchor = nil
        cursor = nil
        takeKeyboard()
    }

    /// Escape: nothing selected (a rename in progress keeps its own Escape).
    func clearSelection() {
        selected = []
        anchor = nil
        cursor = nil
    }

    /// The moving end of a Shift-arrow selection (Finder: the anchor stays, this end moves).
    @ObservationIgnored var cursor: URL?

    /// Moves the selection by `step` items in `order` (arrow keys); with nothing selected, the first item.
    /// `extend` (Shift-arrow): the selection runs from the anchor to the item the moving end reaches.
    func move(by step: Int, order: [LibraryItem], extend: Bool = false) {
        guard !order.isEmpty else { return }
        let from = (extend ? cursor ?? anchor : anchor).flatMap { id in order.firstIndex { $0.id == id } }
        let next = from.map { min(max(0, $0 + step), order.count - 1) } ?? 0
        let id = order[next].id
        if extend, let anchor, let a = order.firstIndex(where: { $0.id == anchor }) {
            selected = Set(order[min(a, next)...max(a, next)].map(\.id))
        } else {
            selected = [id]
            anchor = id
        }
        cursor = id
        revealed = id
    }

    /// Type-to-select: `item` alone, revealed, the start of later arrow keys.
    func select(_ item: LibraryItem) {
        selected = [item.id]
        anchor = item.id
        cursor = item.id
        revealed = item.id
    }

    /// Command-A: every item on the page.
    func selectAll(_ order: [LibraryItem]) {
        selected = Set(order.map(\.id))
        anchor = order.first?.id
        cursor = order.last?.id
    }

    /// The selected items in the page's order.
    func selectedItems(in order: [LibraryItem]) -> [LibraryItem] {
        order.filter { selected.contains($0.id) }
    }
    /// The page's keyboard target (`LibraryKeyTarget`): it takes the keyboard back when a rename ends, so the
    /// keyboard stays with the library instead of passing to the sidebar.
    @ObservationIgnored weak var keyTarget: UIView?

    /// Gives the keyboard back to the page. False when the page has no key target in a window. `fromSidebar` false (a
    /// page just shown): the Mac library tree's sidebar keeps the keys it has (its arrows showed this page).
    @discardableResult func takeKeyboard(fromSidebar: Bool = true) -> Bool {
        guard let keyTarget, let window = keyTarget.window else { return false }
        if !fromSidebar, LibraryOutlineList.holdsKeyboard(in: window) { return false }
        // The Mac's Tab ring holds the keys (a sidebar row chosen with the arrows showed this page): it keeps them.
        if MacTabRing.holdsKeyboard(in: window) { return false }
        // The sidebar list keeps the keyboard focus (and with it the arrow keys) until something else takes it, as
        // Finder moves focus from its sidebar to the files on a click there.
        if let focus = keyTarget.window?.windowScene?.focusSystem { focus.requestFocusUpdate(to: keyTarget) }
        return keyTarget.becomeFirstResponder()
    }

    func startRename(_ item: LibraryItem) {
        pendingRename?.cancel()
        selected = [item.id]
        anchor = item.id
        renaming = item.id
    }

    /// The field closed: keeps the new name (nil: Escape, or nothing changed).
    func finishRename(_ item: LibraryItem, name: String?, actions: ItemActions) {
        if renaming == item.id { renaming = nil }
        if let name { actions.renameTo(item, name) }
    }
}

/// Gives a library page's pointer state to its cells on pointer-first devices; the iPad and iPhone get none.
struct PointerStateScope: ViewModifier {
    let state: LibraryPointerState

    func body(content: Content) -> some View {
        if InputStyleMode.isPointerFirst {
            content.environment(state)
        } else {
            content
        }
    }
}

/// A library cell's title as a text field while its item is renamed in place (the Mac): the name selected, Return
/// keeps the new name, Escape keeps the old one; when the field goes (another item clicked, the page left) the new
/// name is kept, as in Finder.
struct InlineRenameField: UIViewRepresentable {
    let item: LibraryItem
    let font: UIFont
    let alignment: NSTextAlignment
    /// Takes the keyboard from the field when the rename ends (the page's key target); false: the field resigns it.
    var handOff: () -> Bool = { false }
    /// Called once, with the new name (nil: cancelled or unchanged).
    let finish: (String?) -> Void

    func makeUIView(context: Context) -> InlineNameField {
        let field = InlineNameField()
        field.text = item.title
        field.font = font
        field.textAlignment = alignment
        field.tintColor = NibPalette.accent
        field.borderStyle = .none
        field.backgroundColor = .systemBackground
        field.layer.cornerRadius = 4
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 2
        field.layer.borderColor = NibPalette.accent.withAlphaComponent(0.6).cgColor
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.returnKeyType = .done
        field.accessibilityIdentifier = "\(itemIdentifier(item)).renameField"
        field.accessibilityLabel = "Name"
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.onEscape = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.end(field, keep: false)
        }
        // Leaving the page, clicking another item or renaming another one removes the field: the typed name is
        // kept, as when Finder's field loses focus.
        field.onRemove = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.end(field, keep: true)
        }
        return field
    }

    func updateUIView(_ field: InlineNameField, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: InlineRenameField
        private var finished = false

        init(parent: InlineRenameField) { self.parent = parent }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            end(field, keep: true)
            return false
        }

        /// The field keeps showing when it loses the keyboard (the menu that asked for Rename takes the keyboard back
        /// as it closes): only Return, Escape or the field's removal end the rename. Lost right after it began, the
        /// keyboard is taken back once.
        func textFieldDidEndEditing(_ field: UITextField) {
            guard !finished, let field = field as? InlineNameField, !field.retried,
                  CACurrentMediaTime() - field.began < 0.6 else { return }
            field.retried = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak field] in
                guard let field, field.window != nil else { return }
                field.becomeFirstResponder()
                field.selectAll(nil)
            }
        }

        func end(_ field: UITextField, keep: Bool) {
            guard !finished else { return }
            finished = true
            let name = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let result = keep && !name.isEmpty && name != parent.item.title ? name : nil
            if field.isFirstResponder, !parent.handOff() { field.resignFirstResponder() }
            parent.finish(result)
        }
    }
}

/// The rename field: takes the keyboard when it lands in the window, with the whole name selected; Escape cancels.
final class InlineNameField: UITextField {
    var onEscape: () -> Void = {}
    var onRemove: () -> Void = {}
    /// When the field first took the keyboard, and whether it took it back once (`textFieldDidEndEditing`).
    var began: CFTimeInterval = 0
    var retried = false
    private var tookKeyboard = false

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, window != nil { onRemove() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !tookKeyboard else { return }
        tookKeyboard = true
        // After the menu that asked for Rename has closed and given the window its keyboard back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.window != nil else { return }
            self.began = CACurrentMediaTime()
            self.becomeFirstResponder()
            self.selectAll(nil)
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escapePressed() { onEscape() }

    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 4, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 4, dy: 0) }
}

/// The library page's keyboard target on the Mac: a view behind the page that holds the keyboard while the page is
/// used with the pointer, so Finder's keys reach the library instead of the sidebar list (which takes the arrow keys
/// to switch sections): the arrows, Return (rename), Space and Command-Down (open), Delete and Command-Delete (Move to
/// Trash), Command-Up (Enclosing Folder) and type-to-select. It is first responder only after a click in the page or a
/// rename; a text field, a sheet or the editor takes the keyboard from it as usual. File > Move to Trash and Go >
/// Enclosing Folder come from the command table (`AppMenu`), which leaves their keys to this view.
struct LibraryKeyTarget: UIViewRepresentable {
    enum Key: Equatable {
        case left, right, up, down, rename, open, trash, openFiles, selectAll, home, end, pageUp, pageDown
        /// Shift-arrow: the selection grows or shrinks from its anchor.
        case extendLeft, extendRight, extendUp, extendDown
        /// Command-Up: the enclosing folder.
        case parent
        /// Mac library tree: Command-[ and Command-] (`LibraryNavigator`).
        case back, forward
        /// Escape: the selection goes.
        case clear
        /// Letters typed in quick succession: the item they name (`TypeSelect`).
        case typeSelect(String)
    }

    /// The table's library commands this view binds the keys of, and what each sends.
    static let tableKeys: [(action: AppMenu.Action, key: Key)] = [(.moveToTrash, .trash), (.enclosingFolder, .parent)]

    let state: LibraryPointerState
    /// Mac library tree: Command-[ and Command-] and Go > Back and Forward go here (nil: not offered).
    var navigator: LibraryNavigator? = nil
    let handle: (Key) -> Void

    func makeUIView(context: Context) -> KeyTargetView {
        let view = KeyTargetView()
        view.backgroundColor = .clear
        view.focusEffect = nil
        return view
    }

    func updateUIView(_ view: KeyTargetView, context: Context) {
        view.handle = handle
        view.navigator = navigator
        view.state = state
        state.keyTarget = view
    }

    final class KeyTargetView: UIView {
        var handle: (Key) -> Void = { _ in }
        weak var navigator: LibraryNavigator?
        weak var state: LibraryPointerState? {
            didSet {
                if oldValue !== state, let state, state.hasKeys != isFirstResponder { state.hasKeys = isFirstResponder }
            }
        }

        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            if took, state?.hasKeys == false { state?.hasKeys = true }
            return took
        }

        override func resignFirstResponder() -> Bool {
            let gave = super.resignFirstResponder()
            if gave, state?.hasKeys == true { state?.hasKeys = false }
            return gave
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil, state?.hasKeys == true { state?.hasKeys = false }
        }

        override var canBecomeFirstResponder: Bool { true }
        /// Focusable so a click in the page can take the focus (and the arrow keys) from the sidebar list; never by
        /// Tab or the arrows themselves, and never hit by the pointer.
        override var canBecomeFocused: Bool { true }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override var keyCommands: [UIKeyCommand]? {
            func command(_ input: String, _ flags: UIKeyModifierFlags = [], _ title: String? = nil) -> UIKeyCommand {
                let c = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(key(_:)))
                c.wantsPriorityOverSystemBehavior = true
                if let title { c.discoverabilityTitle = title }
                // Held, only the arrow and page keys repeat. The others act once: a held Command-Up (or Command-Down
                // on a folder) replaced this page, and UIKit kept repeating it into the page that was gone, as the key's
                // release never reached it (seen with real keys).
                if flags.contains(.command) || !Self.repeating.contains(input) { c.repeatBehavior = .nonRepeatable }
                return c
            }
            // Space opens; while letters are being typed it is part of a name (type-to-select).
            let space = typeSelect.typed.isEmpty || CACurrentMediaTime() - lastTyped > TypeSelect.pause
            return [
                command(UIKeyCommand.inputLeftArrow), command(UIKeyCommand.inputRightArrow),
                command(UIKeyCommand.inputUpArrow), command(UIKeyCommand.inputDownArrow),
                command(UIKeyCommand.inputLeftArrow, .shift), command(UIKeyCommand.inputRightArrow, .shift),
                command(UIKeyCommand.inputUpArrow, .shift), command(UIKeyCommand.inputDownArrow, .shift),
                command("\r", [], "Rename"),
                command(UIKeyCommand.inputDownArrow, .command, "Open"), command("\u{8}", [], "Move to Trash"),
                command(UIKeyCommand.inputHome), command(UIKeyCommand.inputEnd),
                command(UIKeyCommand.inputPageUp), command(UIKeyCommand.inputPageDown),
            ] + (space ? [command(" ", [], "Open")] : [])
                + (navigator != nil ? [command("[", .command, "Back"), command("]", .command, "Forward"),
                                       command(UIKeyCommand.inputEscape, [])] : [])
                + LibraryKeyTarget.tableKeys.compactMap { entry in
                    AppMenu.allItems.first { $0.action == entry.action }.flatMap { item in
                        item.key.map { command($0, Self.flags(item.modifiers), item.title) }
                    }
                }
        }

        static func flags(_ m: EditorShortcut.Modifiers) -> UIKeyModifierFlags {
            var f: UIKeyModifierFlags = []
            if m.contains(.command) { f.insert(.command) }
            if m.contains(.shift) { f.insert(.shift) }
            if m.contains(.option) { f.insert(.alternate) }
            if m.contains(.control) { f.insert(.control) }
            return f
        }

        private static let repeating: Set<String> = [
            UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow,
            UIKeyCommand.inputDownArrow, UIKeyCommand.inputPageUp, UIKeyCommand.inputPageDown,
        ]

        private var typeSelect = TypeSelect()
        private var lastTyped: CFTimeInterval = -.infinity

        /// Type-to-select (Finder): a key no command took, with no modifier but Shift, that types a name's character.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if presses.count == 1, let k = presses.first?.key,
               k.modifierFlags.intersection([.command, .control, .alternate]).isEmpty {
                let now = CACurrentMediaTime()
                let continuing = !typeSelect.typed.isEmpty && now - lastTyped <= TypeSelect.pause
                if TypeSelect.accepts(k.characters, continuing: continuing) {
                    lastTyped = now
                    handle(.typeSelect(typeSelect.add(k.characters, at: now)))
                    return
                }
            }
            super.pressesBegan(presses, with: event)
        }

        /// File > Open (Command-O, `MacMenu`): the selected item, or the open panel when nothing is selected.
        @objc func nibOpenFiles(_ sender: Any?) { handle(.openFiles) }

        /// Edit > Select All (Command-A): every item on the page.
        override func selectAll(_ sender: Any?) { handle(.selectAll) }
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(selectAll(_:)) { return isFirstResponder }
            return super.canPerformAction(action, withSender: sender)
        }

        @objc private func key(_ command: UIKeyCommand) {
            let cmd = command.modifierFlags.contains(.command)
            let shift = command.modifierFlags.contains(.shift)
            // Another key ends a typed name: Space opens again.
            typeSelect = TypeSelect()
            for entry in LibraryKeyTarget.tableKeys {
                guard let item = AppMenu.allItems.first(where: { $0.action == entry.action }),
                      item.key == command.input, Self.flags(item.modifiers) == command.modifierFlags else { continue }
                return handle(entry.key)
            }
            switch command.input {
            case UIKeyCommand.inputLeftArrow: handle(shift ? .extendLeft : .left)
            case UIKeyCommand.inputRightArrow: handle(shift ? .extendRight : .right)
            case UIKeyCommand.inputUpArrow: handle(cmd ? .parent : shift ? .extendUp : .up)
            case UIKeyCommand.inputDownArrow: handle(cmd ? .open : shift ? .extendDown : .down)
            case UIKeyCommand.inputHome: handle(.home)
            case UIKeyCommand.inputEnd: handle(.end)
            case UIKeyCommand.inputPageUp: handle(.pageUp)
            case UIKeyCommand.inputPageDown: handle(.pageDown)
            case "\r": handle(.rename)
            case "[": handle(.back)
            case "]": handle(.forward)
            case UIKeyCommand.inputEscape: handle(.clear)
            case " ": handle(.open)
            case "\u{8}": handle(.trash)
            default: break
            }
        }
    }
}

/// A click with the modifier keys held (Command, Shift), for Finder-style selection on the Mac: SwiftUI's tap gesture
/// does not tell them, the UIKit recognizer does.
/// `PointerClick` with the click's place in the view's own space.
/// The Mac: tooltips on the library bar's icon buttons. SwiftUI's `.help` on a toolbar item does not reach the bar's
/// UIKit button, so they are named here (their spoken names; the menu's is More, as its `.help`), again whenever the
/// page updates (the bar's buttons are rebuilt with it). The iPad and iPhone install nothing.
struct LibraryBarTooltips: UIViewRepresentable {
    /// What the bar's buttons depend on (open tabs, editor shown, select mode): a change names them again.
    var state = ""

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.nameSoon() }

    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            nameSoon()
        }

        func nameSoon() {
            guard InputStyleMode.isPointerFirst, window != nil else { return }
            for delay in [0.1, 0.8] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.name() }
            }
        }

        private func name() {
            guard let window else { return }
            func walk(_ v: UIView) {
                if let bar = v as? UINavigationBar {
                    PointerChrome.nameIconButtons(in: bar, renaming: ["Menu": "More"])
                    return
                }
                v.subviews.forEach(walk)
            }
            walk(window)
        }
    }
}

struct PointerClickAt: UIGestureRecognizerRepresentable {
    let action: (UIKeyModifierFlags, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        UITapGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action(recognizer.modifierFlags, context.converter.localLocation) }
    }
}

struct PointerClick: UIGestureRecognizerRepresentable {
    let action: (UIKeyModifierFlags) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        UITapGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action(recognizer.modifierFlags) }
    }
}

