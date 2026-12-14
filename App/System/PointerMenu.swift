import UIKit
import NibEditing

/// The Mac's own popup and context menus: mouse-friendly, with icons. Drawn by the app in its own panel colours, with an icon on every row, at pointer density (30 pt rows,
/// 23 Mac points; 17 pt titles, 13 Mac points; `MenuMetrics.pointerMenu`), between the iPad's touch popovers and the
/// bare system menu. The same rows the iPad panels show, the same icons.
///
/// Mouse: the hover highlight follows the pointer, the whole row is the target, press on the button, drag to a row
/// and release picks it, a click outside or Escape closes, submenus open on hover. Keys: Up, Down, Home, End, Page Up,
/// Page Down, Return, Enter, Space, Escape, Right and Left for submenus, typing jumps to a row. It never opens partly
/// off the window: it flips above its button or left of the pointer, and scrolls (wheel or trackpad) when taller than
/// the window.
///
/// On only for pointer-first devices (the Mac) and not with `-NibMacNativeMenus YES`, which brings the system menus
/// back (`PointerMenuChoice`). The iPad and the iPhone never get here.
struct PointerMenuItem {
    enum Kind {
        case action(() -> Void)
        case submenu(() -> [PointerMenuItem])
        case header
        case separator
    }

    var kind: Kind
    var title: String = ""
    var image: UIImage?
    /// The key equivalent, shown at the trailing edge in macOS's glyphs ("⇧⌘N").
    var shortcut: String?
    /// A check mark at the trailing edge (the current choice, a feature that is on).
    var checked = false
    var destructive = false
    var enabled = true
    var identifier: String?

    /// A row that runs `run`. `icon` is an icon or SF Symbol name (`NibIcon`).
    static func action(_ title: String, icon: String? = nil, shortcut: String? = nil, checked: Bool = false,
                       destructive: Bool = false, enabled: Bool = true, id: String? = nil,
                       _ run: @escaping () -> Void) -> PointerMenuItem {
        PointerMenuItem(kind: .action(run), title: title, image: icon.flatMap(PointerMenu.icon), shortcut: shortcut,
                        checked: checked, destructive: destructive, enabled: enabled, identifier: id)
    }

    /// A row that opens `children` beside it.
    static func submenu(_ title: String, icon: String? = nil, enabled: Bool = true, id: String? = nil,
                        _ children: @escaping () -> [PointerMenuItem]) -> PointerMenuItem {
        PointerMenuItem(kind: .submenu(children), title: title, image: icon.flatMap(PointerMenu.icon), enabled: enabled,
                        identifier: id)
    }

    /// A section title (small, secondary, not selectable).
    static func header(_ title: String) -> PointerMenuItem { PointerMenuItem(kind: .header, title: title) }

    static let separator = PointerMenuItem(kind: .separator)

    var entry: PointerMenuLevel.Entry {
        switch kind {
        case .action: PointerMenuLevel.Entry(.row, title: title, enabled: enabled)
        case .submenu: PointerMenuLevel.Entry(.submenu, title: title, enabled: enabled)
        case .header: PointerMenuLevel.Entry(.header, title: title)
        case .separator: PointerMenuLevel.Entry(.separator)
        }
    }

    /// Sections from groups: a separator between groups, each group's header (if any) on top. Empty groups go.
    static func sections(_ groups: [(header: String?, rows: [PointerMenuItem])]) -> [PointerMenuItem] {
        var out: [PointerMenuItem] = []
        for g in groups where !g.rows.isEmpty {
            if !out.isEmpty { out.append(.separator) }
            if let h = g.header, !h.isEmpty { out.append(.header(h)) }
            out += g.rows
        }
        return out
    }
}

@MainActor
enum PointerMenu {
    /// True on the Mac unless `-NibMacNativeMenus YES`: the app's own menus replace the system's in the windows.
    static let isOn: Bool = PointerMenuChoice.usesOwnMenus(style: InputStyleMode.style,
                                                          arguments: ProcessInfo.processInfo.arguments)

    static let metrics = MenuMetrics.pointerMenu

    /// Row icons: 15 pt symbols (11.5 Mac points) in an 18 pt column, as the slash menu's.
    static let iconConfiguration = UIImage.SymbolConfiguration(pointSize: 15)

    nonisolated static func icon(_ name: String) -> UIImage? {
        NibIcon.image(name, configuration: UIImage.SymbolConfiguration(pointSize: 15))
    }

    /// The panel colour: the slash menu's (warm dark #1F1B1A, light grouped grey), the editors' panels.
    static var background: UIColor { SlashMenuController.background }

    /// The menu open now, if any.
    static var current: PointerMenuOverlay? { PointerMenuOverlay.current }

    /// Opens `items` under (or over) `source` (`rect` in its coordinates, else its bounds), as a button's menu.
    @discardableResult
    static func present(_ items: [PointerMenuItem], from source: UIView, rect: CGRect? = nil,
                        identifier: String? = nil) -> PointerMenuOverlay? {
        guard let window = (source as? UIWindow) ?? source.window, !items.isEmpty else { return nil }
        let anchor = source.convert(rect ?? source.bounds, to: window)
        return PointerMenuOverlay.show(items, in: window, placement: .below(anchor), identifier: identifier)
    }

    /// Opens `items` with their top left at `point` (in `view`), as a context menu.
    @discardableResult
    static func present(_ items: [PointerMenuItem], at point: CGPoint, in view: UIView,
                        identifier: String? = nil) -> PointerMenuOverlay? {
        guard let window = (view as? UIWindow) ?? view.window, !items.isEmpty else { return nil }
        return PointerMenuOverlay.show(items, in: window, placement: .point(view.convert(point, to: window)),
                                       identifier: identifier)
    }

    // MARK: Shortcut glyphs

    /// "⇧⌘N" for Shift-Command-N, as macOS menus write key equivalents.
    /// A system menu row's subtitle shown at the row's trailing edge, when it is short (a style's keys, a current value);
    /// a longer one is left out rather than widening the menu.
    static func trailing(_ subtitle: String?) -> String? {
        guard let subtitle, !subtitle.isEmpty, subtitle.count <= 24 else { return nil }
        return subtitle
    }

    static func shortcut(_ input: String, _ flags: UIKeyModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.alternate) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        let key: String = switch input {
        case UIKeyCommand.inputUpArrow: "↑"
        case UIKeyCommand.inputDownArrow: "↓"
        case UIKeyCommand.inputLeftArrow: "←"
        case UIKeyCommand.inputRightArrow: "→"
        case UIKeyCommand.inputEscape: "⎋"
        case UIKeyCommand.inputDelete, "\u{8}", "\u{7f}": "⌫"
        case "\r": "↩"
        case "\t": "⇥"
        case " ": "Space"
        default: input.uppercased()
        }
        return s + key
    }
}

// MARK: - UIMenu

extension PointerMenuItem {
    /// The rows of a UIKit menu, as macOS draws it: an inline submenu is a section (separators around it, its title as
    /// a header), any other submenu a row that opens beside it; hidden elements are left out; a deferred element
    /// made with `UIDeferredMenuElement.nibUncached` is resolved now.
    @MainActor
    static func items(from menu: UIMenu) -> [PointerMenuItem] {
        var out: [PointerMenuItem] = []
        var needsSeparator = false
        func appendSeparatorIfNeeded() {
            if needsSeparator, !out.isEmpty, !out.last!.isSeparator { out.append(.separator) }
            needsSeparator = false
        }
        func add(_ elements: [UIMenuElement]) {
            for element in elements {
                if let sub = element as? UIMenu {
                    if sub.options.contains(.displayInline) || sub.options.contains(.displayAsPalette) {
                        let rows = items(from: sub)
                        guard !rows.isEmpty else { continue }
                        if !out.isEmpty, !out.last!.isSeparator { out.append(.separator) }
                        if !sub.title.isEmpty { out.append(.header(sub.title)) }
                        out += rows
                        needsSeparator = true
                    } else {
                        appendSeparatorIfNeeded()
                        out.append(PointerMenuItem(kind: .submenu({ items(from: sub) }), title: sub.title,
                                                   image: sized(sub.image), shortcut: PointerMenu.trailing(sub.subtitle),
                                                   enabled: !sub.children.isEmpty)
                            .withFallbackIcon())
                    }
                } else if let deferred = element as? UIDeferredMenuElement {
                    if let resolved = deferred.nibResolve() { add(resolved) }
                } else if let leaf = element as? UIMenuLeaf {
                    if leaf.attributes.contains(.hidden) { continue }
                    appendSeparatorIfNeeded()
                    var shortcut: String?
                    if let key = element as? UIKeyCommand, let input = key.input { shortcut = PointerMenu.shortcut(input, key.modifierFlags) }
                    // A short subtitle (a style's keys, a current value) shows where a shortcut would.
                    if shortcut == nil { shortcut = PointerMenu.trailing(leaf.subtitle) }
                    // A command's action reads its sender (the key command) to tell its rows apart.
                    let sender: Any? = element is UICommand ? element : nil
                    out.append(PointerMenuItem(kind: .action({ leaf.performWithSender(sender, target: nil) }), title: leaf.title,
                                               image: sized(leaf.image), shortcut: shortcut, checked: leaf.state == .on,
                                               destructive: leaf.attributes.contains(.destructive),
                                               enabled: !leaf.attributes.contains(.disabled)).withFallbackIcon())
                }
            }
        }
        add(menu.children)
        if out.last?.isSeparator == true { out.removeLast() }
        return out
    }

    @MainActor
    private static func sized(_ image: UIImage?) -> UIImage? {
        guard let image else { return nil }
        return image.isSymbolImage ? image.applyingSymbolConfiguration(PointerMenu.iconConfiguration) ?? image : image
    }

    var isSeparator: Bool { if case .separator = kind { true } else { false } }
}

extension UIDeferredMenuElement {
    /// `uncached(_:)` whose rows the app's own menus can also read (`PointerMenuItem.items(from:)`); the system menu
    /// gets exactly the same element.
    static func nibUncached(_ provider: @escaping @MainActor (@escaping ([UIMenuElement]) -> Void) -> Void) -> UIDeferredMenuElement {
        let element = UIDeferredMenuElement.uncached { completion in
            MainActor.assumeIsolated { provider(completion) }
        }
        objc_setAssociatedObject(element, &deferredKey, DeferredProvider(provider), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return element
    }

    /// The rows now, when the provider answers at once (every provider in the app does).
    @MainActor
    func nibResolve() -> [UIMenuElement]? {
        guard let box = objc_getAssociatedObject(self, &deferredKey) as? DeferredProvider else { return nil }
        var result: [UIMenuElement]?
        box.provider { result = $0 }
        return result
    }
}

private nonisolated(unsafe) var deferredKey: UInt8 = 0

private final class DeferredProvider: NSObject {
    let provider: @MainActor (@escaping ([UIMenuElement]) -> Void) -> Void
    init(_ provider: @escaping @MainActor (@escaping ([UIMenuElement]) -> Void) -> Void) { self.provider = provider }
}
