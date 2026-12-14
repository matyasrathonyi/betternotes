import UIKit
import NibEditing
import NibStore

/// What a responder that answers Mac menu commands implements (the notebook, whiteboard and text document
/// editors). `MacMenu.canPerform` and `MacMenu.validate` route UIKit's validation here.
@MainActor
protocol MacMenuCommandHandling: AnyObject {
    /// True when the command applies now (the item is dimmed otherwise and its key passes on).
    func canRunMenuCommand(_ command: MacMenuBar.Command) -> Bool
    func runMenuCommand(_ command: MacMenuBar.Command)
    /// A title for the item now (a tab's document name), or nil to keep the menu's.
    func menuTitle(for command: MacMenuBar.Command) -> String?
    /// A check in front of the item (the current tab).
    func menuIsChecked(_ command: MacMenuBar.Command) -> Bool
}

extension MacMenuCommandHandling {
    func menuIsChecked(_ command: MacMenuBar.Command) -> Bool { false }
}

/// The menu bar, on the Mac and on the iPad (an iPad's menu bar and hardware keyboard get the Mac's document commands
/// and keys; the iPhone has the same code). The one place the menu bar is built:
/// `AppCommands` (SwiftUI) adds the app and library commands, this builder adds every document command from
/// `MacMenuBar` and tidies the system's menus. UIKit validates each item through the responder chain, so an item is
/// dimmed unless the focused editor can run it now.
///
/// Other surfaces add commands here: a case and an item in `MacMenuBar` (NibKit), and a handler in the responder
/// that owns it (`MacMenuCommandHandling`).
@MainActor
enum MacMenu {
    // Each command has a selector of its own, `nibMenu_<command>:`: during validation UIKit asks
    // `canPerformAction` with AppKit's menu item as the sender, which does not carry the command's property list.
    static func selector(_ command: MacMenuBar.Command) -> Selector { NSSelectorFromString("nibMenu_\(command.rawValue):") }

    static func command(for action: Selector) -> MacMenuBar.Command? {
        let name = NSStringFromSelector(action)
        guard name.hasPrefix("nibMenu_"), name.hasSuffix(":") else { return nil }
        return MacMenuBar.Command(rawValue: String(name.dropFirst(8).dropLast()))
    }

    /// Adds the commands' methods to a handler class (once per class, at launch): each runs its command when
    /// the handler can run it now.
    static func install(on type: AnyClass) {
        for c in MacMenuBar.Command.allCases {
            let block: @convention(block) (AnyObject, Any?) -> Void = { object, _ in
                MainActor.assumeIsolated {
                    guard let handler = object as? MacMenuCommandHandling, handler.canRunMenuCommand(c) else { return }
                    handler.runMenuCommand(c)
                }
            }
            class_addMethod(type, selector(c), imp_implementationWithBlock(block), "v@:@")
        }
    }

    /// The handlers' methods, at launch; on the Mac also the window tabbing switch.
    static func prepare() {
        for type in [EditorViewController.self, KindEditorController.self, NibAppDelegate.self] as [AnyClass] {
            install(on: type)
        }
        if InputStyleMode.isPointerFirst { turnOffWindowTabbing() }
    }

    // MARK: Building

    static func build(_ builder: UIMenuBuilder) {
        guard builder.system == .main else { return }
        // System items the app has no use for, which only ever showed dimmed: document Duplicate, Move, Rename and
        // Export As (the app has its own), Open and Open Recent, the toolbar and sidebar items (the app's are in
        // View) and the window tab bar (the app has document tabs of its own).
        // The system's Close (Command-W, closes the window) gives way to Close Tab and Close Window below.
        for id: UIMenu.Identifier in [.document, .openRecent, .close, UIMenu.Identifier("com.apple.menu.open"), .toolbar,
                                      .sidebar] {
            builder.remove(menu: id)
        }
        tidyTextMenus(builder)
        builder.insertSibling(menu(.format, title: "Format"), afterMenu: .edit)
        insertOpen(builder)
        builder.insertChild(inline(.file), atEndOfMenu: .file)
        builder.insertChild(inline(.edit), atEndOfMenu: .edit)
        builder.insertChild(inline(.view), atStartOfMenu: .view)
        builder.insertSibling(inline(.window, id: "nib.window.tabs"), afterMenu: .minimizeAndZoom)
        // The app's own SwiftUI menus (Go, Tools) have no fixed identifiers: found by title.
        let top = builder.menu(for: .root)?.children.compactMap { $0 as? UIMenu } ?? []
        if let go = top.first(where: { $0.title == AppMenu.go.title }) {
            builder.insertChild(inline(.go), atEndOfMenu: go.identifier)
        }
        // SwiftUI leaves out its Tools menu when it is empty (the Mac lists none of its drawing tools): ours.
        if let tools = top.first(where: { $0.title == "Tools" }) {
            builder.insertChild(inline(.tools), atEndOfMenu: tools.identifier)
        } else if let go = top.first(where: { $0.title == AppMenu.go.title }) {
            builder.insertSibling(menu(.tools, title: "Tools"), afterMenu: go.identifier)
        }
        #if DEBUG
        MenuDump.write(builder)
        #endif
    }

    /// The system's text menus in Edit (`TextEditingCommands`): Find, Spelling and Grammar, Substitutions,
    /// Transformations, Speech. The Mac keeps them (Apple's menu bar guideline), with the keys of the app's own items
    /// left to those items: Use Selection for Find gives up Command-E to Format > Inline Code. The iPad's menu bar stays
    /// as it was.
    private static func tidyTextMenus(_ builder: UIMenuBuilder) {
        let ids: [UIMenu.Identifier] = [.find, .spelling, .substitutions, .transformations, .speech]
        guard InputStyleMode.isPointerFirst else {
            for id in ids { builder.remove(menu: id) }
            return
        }
        func freeingKeys(_ element: UIMenuElement) -> UIMenuElement {
            if let menu = element as? UIMenu { return menu.replacingChildren(menu.children.map(freeingKeys)) }
            guard let key = element as? UIKeyCommand, let input = key.input, let action = key.action,
                  bindsKey(input, key.modifierFlags) else { return element }
            let plain = UICommand(title: key.title, image: key.image, action: action, propertyList: key.propertyList,
                                  alternates: key.alternates, discoverabilityTitle: key.discoverabilityTitle,
                                  attributes: key.attributes, state: key.state)
            return plain
        }
        for id in ids where builder.menu(for: id) != nil {
            builder.replaceChildren(ofMenu: id) { $0.map(freeingKeys) }
        }
        // Transformations: the app's own actions, which UIKit validates in the responder chain (the system's bypass
        // it and rewrote a document's paragraph attributes; `SpellMarkTextView.makeUpperCase`).
        if builder.menu(for: .transformations) != nil {
            builder.replaceChildren(ofMenu: .transformations) { _ in transformationItems() }
        }
    }

    /// Edit > Transformations: the app's own commands (`SpellMarkTextView.makeUpperCase`).
    private static func transformationItems() -> [UIMenuElement] {
        [UICommand(title: "Make Upper Case", action: #selector(SpellMarkTextView.makeUpperCase(_:))),
         UICommand(title: "Make Lower Case", action: #selector(SpellMarkTextView.makeLowerCase(_:))),
         UICommand(title: "Capitalize", action: #selector(SpellMarkTextView.capitalize(_:)))]
    }

    /// A text view's right-click menu (its edit menu, the Mac): a Transformations submenu from the system goes, as in
    /// the menu bar (`tidyTextMenus`); the app's commands take its place where `allowed` (Markdown notes). Elsewhere the
    /// elements are returned as they are.
    static func appTransformations(_ elements: [UIMenuElement], allowed: Bool) -> [UIMenuElement] {
        guard InputStyleMode.isPointerFirst else { return elements }
        return elements.compactMap { element in
            guard let menu = element as? UIMenu else { return element }
            if menu.identifier == .transformations || menu.title == "Transformations" {
                return allowed ? menu.replacingChildren(transformationItems()) : nil
            }
            return menu.replacingChildren(appTransformations(menu.children, allowed: allowed))
        }
    }

    /// File > Open (Command-O), after New Folder in the app's New group. The library page opens its selection or
    /// shows the open panel (`LibraryKeyTarget`); elsewhere the app delegate shows the panel (`LibraryFinder`).
    /// Added here, after the system's Open is gone: a SwiftUI button with Command-O clashed with it and UIKit dropped
    /// the whole New group.
    private static func insertOpen(_ builder: UIMenuBuilder) {
        let opening: [UIMenuElement] = [keyCommand(MacMenuBar.openItem, MacMenuBar.openItem.key!)]
            + (InputStyleMode.isPointerFirst ? [openRecentMenu()] : [])
        func adding(_ element: UIMenuElement) -> UIMenuElement? {
            guard let menu = element as? UIMenu else { return nil }
            if let i = menu.children.firstIndex(where: { $0.title == "New Folder" }) {
                var children = menu.children
                children.insert(contentsOf: opening, at: i + 1)
                return menu.replacingChildren(children)
            }
            for (i, child) in menu.children.enumerated() {
                if let changed = adding(child) {
                    var children = menu.children
                    children[i] = changed
                    return menu.replacingChildren(children)
                }
            }
            return nil
        }
        builder.replaceChildren(ofMenu: .file) { children in
            var out = children
            if let i = out.firstIndex(where: { $0.title == "New Folder" }) {
                out.insert(contentsOf: opening, at: i + 1)
                return out
            }
            for (i, child) in out.enumerated() {
                if let changed = adding(child) {
                    out[i] = changed
                    return out
                }
            }
            return out + opening
        }
    }

    /// File > Open Recent (the Mac): the app's own recents (`OpenRecentMenu`), read each time the menu opens, then Clear
    /// Menu. A document opens as File > Open opens one: a tab of the window in front, or its tab where it is open.
    private static func openRecentMenu() -> UIMenu {
        let rows = UIDeferredMenuElement.uncached { done in
            MainActor.assumeIsolated {
                guard let store = StorageSession.current?.store else { return done([]) }
                // The library's Recents order (`recentLibraryItems`: locked and unread documents left out), only the
                // documents opened on this Mac, so Clear Menu empties it (Recents also lists documents edited elsewhere).
                let opened = Set(store.recents.ids)
                let docs = store.recentLibraryItems().compactMap { item -> OpenRecentMenu.Document? in
                    guard let id = item.notebookID, opened.contains(id) else { return nil }
                    return OpenRecentMenu.Document(id: id, title: item.title,
                                                   folder: LibraryMoveRules.parent(of: item.entry.relativePath))
                }
                let rows = OpenRecentMenu.rows(recentIDs: docs.map(\.id), documents: docs)
                var out: [UIMenuElement] = rows.map { row in
                    UIAction(title: row.title) { _ in
                        MainActor.assumeIsolated { openRecent(id: row.id) }
                    }
                }
                let clear = UIAction(title: OpenRecentMenu.clearTitle,
                                     attributes: rows.isEmpty ? .disabled : []) { _ in
                    MainActor.assumeIsolated { StorageSession.current?.store?.clearRecents() }
                }
                out.append(UIMenu(title: "", options: .displayInline, children: [clear]))
                done(out)
            }
        }
        return UIMenu(title: OpenRecentMenu.title, identifier: UIMenu.Identifier("com.matyasrathonyi.nib.menu.openRecent"),
                      children: [rows])
    }

    private static func openRecent(id: String) {
        guard let store = StorageSession.current?.store,
              let item = store.items.first(where: { $0.notebookID == id }) else { return }
        // Open in another window already: that window comes to the front, showing it (as Open in New Window does).
        if let owner = store.owner(notebookID: item.notebookID, path: item.entry.relativePath, except: nil),
           MacWindows.focus(owner) {
            return store.open(item, in: owner)
        }
        let scene = keyWindowScene()
        guard let seam = store.liveSeams.first(where: { $0.windowScene === scene }) ?? store.liveSeams.first else { return }
        store.open(item, in: seam)
    }

    private static func menu(_ place: MacMenuBar.Menu, title: String) -> UIMenu {
        UIMenu(title: title, identifier: UIMenu.Identifier("com.matyasrathonyi.nib.menu.\(place.rawValue)"),
               children: elements(place))
    }

    private static func inline(_ place: MacMenuBar.Menu, id: String? = nil) -> UIMenu {
        UIMenu(title: "", identifier: UIMenu.Identifier(id ?? "com.matyasrathonyi.nib.menu.\(place.rawValue)"),
               options: .displayInline, children: elements(place))
    }

    /// Each group a section (inline, with separators) or a submenu when it has a title. Without ink input the ink
    /// tools are left out (`InkInputPolicy.offered`).
    private static func elements(_ place: MacMenuBar.Menu) -> [UIMenuElement] {
        // The Mac's reader leaves out the Lasso and Shapes (`InkInputPolicy.isReader`).
        InkInputMode.policy.offered(MacMenuBar.groups(place)).map { group in
            let items = group.items.flatMap(commands)
            if let title = group.title {
                return UIMenu(title: title, children: items)
            }
            return UIMenu(title: "", options: .displayInline, children: items)
        }
    }

    private static func commands(_ item: MacMenuBar.Item) -> [UIMenuElement] {
        guard let key = item.key else {
            return [UICommand(title: item.title, action: action(item.command))]
        }
        let shown = keyCommand(item, key)
        // Alternate keys: hidden items that still answer their key.
        let alternates = item.alternates.enumerated().map { n, alt in
            let c = keyCommand(item, alt, tag: "#\(n + 1)")
            c.attributes = .hidden
            return c
        }
        return [shown] + alternates
    }

    private static func keyCommand(_ item: MacMenuBar.Item, _ key: MacMenuBar.Key, tag: String = "") -> UIKeyCommand {
        var flags: UIKeyModifierFlags = []
        if key.modifiers.contains(.command) { flags.insert(.command) }
        if key.modifiers.contains(.shift) { flags.insert(.shift) }
        if key.modifiers.contains(.option) { flags.insert(.alternate) }
        if key.modifiers.contains(.control) { flags.insert(.control) }
        // An alternate needs a property list of its own: UIKit refuses two commands with one action and list.
        let c = UIKeyCommand(title: item.title, action: action(item.command), input: key.input,
                             modifierFlags: flags, propertyList: tag.isEmpty ? nil : item.command.rawValue + tag)
        c.discoverabilityTitle = item.title
        // A menu key wins over a text field's own handling of the same key (Command-[ in a text view).
        c.wantsPriorityOverSystemBehavior = true
        return c
    }

    /// The item's action: its own selector, or the one the table names (File > Open).
    private static func action(_ command: MacMenuBar.Command) -> Selector {
        command.selectorName.map(NSSelectorFromString) ?? selector(command)
    }

    // MARK: Keys listed once

    /// Every key the menu bar binds: the table's (shown and alternate) and the app menus' own.
    private static let menuKeys: Set<KeyID> = {
        var out = Set(MacMenuBar.boundKeys.map { KeyID($0.input, $0.modifiers) })
        for i in AppMenu.allItems where i.menuOwnsKey { if let k = i.key { out.insert(KeyID(k, i.modifiers)) } }
        return out
    }()

    private struct KeyID: Hashable {
        let input: String
        let flags: Int
        init(_ input: String, _ m: EditorShortcut.Modifiers) {
            var f: UIKeyModifierFlags = []
            if m.contains(.command) { f.insert(.command) }
            if m.contains(.shift) { f.insert(.shift) }
            if m.contains(.option) { f.insert(.alternate) }
            if m.contains(.control) { f.insert(.control) }
            self.init(input, f)
        }
        init(_ input: String, _ f: UIKeyModifierFlags) {
            self.input = input.lowercased()
            flags = f.intersection([.command, .shift, .alternate, .control]).rawValue
        }
    }

    /// True when the menu bar binds this key.
    static func bindsKey(_ input: String, _ flags: UIKeyModifierFlags) -> Bool {
        menuKeys.contains(KeyID(input, flags))
    }

    /// An editor's own key commands with the ones the menu bar also binds hidden: they still answer their key (the
    /// nearest responder's command comes first), and the iPad's menu bar and key list show each key once, under its
    /// menu.
    static func listOnce(_ commands: [UIKeyCommand]) -> [UIKeyCommand] {
        for c in commands where c.input.map({ bindsKey($0, c.modifierFlags) }) == true {
            c.attributes.insert(.hidden)
        }
        return commands
    }

    // MARK: Validation, for responders

    /// For `canPerformAction(_:withSender:)`: nil when the action is not a menu command (ask `super`). On the Mac a
    /// handler claims every menu command, so it is the command's target, and dims the ones it cannot run in
    /// `validate`: the menu item follows the command's attributes, and an item nobody claims stays enabled. On the
    /// iPad a handler claims only what it can run now, so a key it cannot use goes on to the next responder and the
    /// system's own menus (Command-B in a text field), and an item nobody claims is dimmed.
    static func canPerform(_ action: Selector, handler: MacMenuCommandHandling) -> Bool? {
        guard let c = command(for: action) else { return nil }
        return InputStyleMode.isPointerFirst ? true : handler.canRunMenuCommand(c)
    }

    /// For `validate(_:)`: dimmed unless the handler can run it now, and a dynamic title.
    static func validate(_ command: UICommand, handler: MacMenuCommandHandling) {
        guard let c = Self.command(for: command.action) else { return }
        let ok = handler.canRunMenuCommand(c)
        if ok { command.attributes.remove(.disabled) } else { command.attributes.insert(.disabled) }
        // Tab 1 to 8 list only the window's tabs, with a check on the current one (as the Window menu lists windows).
        if c.tabIndex != nil {
            if ok { command.attributes.remove(.hidden) } else { command.attributes.insert(.hidden) }
            command.state = handler.menuIsChecked(c) ? .on : .off
        }
        if let title = handler.menuTitle(for: c) { command.title = title }
    }

    // MARK: Tabs, shared by every editor

    /// Whether a tab or window command applies to the editor of tab `tabID` (nil: not one).
    static func canRunTab(_ command: MacMenuBar.Command, host: EditorTabsHost?, tabID: String, enabled: Bool) -> Bool? {
        let tabs = host?.tabs.tabs ?? []
        switch command {
        case .closeWindow: return true
        case .closeTab: return enabled || topSheet() != nil
        case .closeAllTabs: return enabled
        case .previousTab, .nextTab: return enabled && tabs.count > 1
        default:
            guard let i = command.tabIndex else { return nil }
            return enabled && tabs.indices.contains(i)
        }
    }

    /// Where a tab command goes (nil: not a tab command, or nothing to do). Close Window closes the window here.
    static func tabExit(_ command: MacMenuBar.Command, host: EditorTabsHost?, tabID: String) -> EditorExit? {
        let tabs = host?.tabs.tabs ?? []
        switch command {
        case .closeWindow:
            // As the window's close button: the editor saves as its window goes.
            closeWindow()
            return nil
        case .closeTab:
            // A sheet over the editor (Settings, Export...) closes first, as Escape does.
            return dismissTopSheet() ? nil : .closeTab
        case .closeAllTabs:
            host?.editorCloseOtherTabs()
            return .closeTab
        case .previousTab, .nextTab:
            guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
            let j = (i + (command == .nextTab ? 1 : tabs.count - 1)) % tabs.count
            return .switchTo(tabs[j].id)
        default:
            guard let i = command.tabIndex, tabs.indices.contains(i), tabs[i].id != tabID else { return nil }
            return .switchTo(tabs[i].id)
        }
    }

    /// True for the Tab command of the tab `tabID`.
    static func isCurrentTab(_ command: MacMenuBar.Command, host: EditorTabsHost?, tabID: String) -> Bool {
        guard let i = command.tabIndex, let tabs = host?.tabs.tabs, tabs.indices.contains(i) else { return false }
        return tabs[i].id == tabID
    }

    /// Close Tab's title: Close while a sheet is up (Command-W closes the sheet).
    static func closeTitle(_ command: MacMenuBar.Command) -> String? {
        command == .closeTab && topSheet() != nil ? "Close" : nil
    }

    /// Tab 1 to Tab 8 show the tab's document name, as the Mac's Window menu lists windows.
    static func tabTitle(_ command: MacMenuBar.Command, host: EditorTabsHost?) -> String? {
        guard let i = command.tabIndex, let tabs = host?.tabs.tabs, tabs.indices.contains(i) else { return nil }
        return tabs[i].title
    }

    // MARK: Windows

    /// The top sheet of the key window's scene (Settings, Export, Templates, Move to Folder...), not an alert or a
    /// popover.
    static func topSheet() -> UIViewController? {
        let scene = keyWindowScene()
        var top = scene?.keyWindow?.rootViewController
        var sheet: UIViewController?
        while let next = top?.presentedViewController {
            top = next
            // The open notebook is the window's content (the library's full-screen cover), not a sheet: Cmd-W there
            // closes the tab through the editor, never by dismissing the cover.
            if !(next is UIAlertController), next.modalPresentationStyle != .popover, !coversWindow(next) { sheet = next }
        }
        // A sheet's own window can be the key window: its root is the sheet.
        if sheet == nil, let root = scene?.keyWindow?.rootViewController, root.presentingViewController != nil { sheet = root }
        return sheet
    }

    /// A full-screen presentation (the open notebook over the library): window content, not a sheet.
    static func coversWindow(_ controller: UIViewController) -> Bool {
        [.fullScreen, .overFullScreen].contains(controller.modalPresentationStyle)
    }

    /// Closes the top sheet; false when there is none.
    @discardableResult
    static func dismissTopSheet() -> Bool {
        guard let sheet = topSheet() else { return false }
        sheet.dismiss(animated: true)
        return true
    }

    /// Close Window: the scene of the key window.
    static func closeWindow() {
        guard let scene = keyWindowScene() else { return }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
    }

    /// The scene of the window in front. On the Mac every open window's scene reports itself active with a key
    /// window of its own, so UIKit alone picked the first one (Command-W with Settings in front closed the library
    /// window): AppKit's key window names its UIKit windows. Without that, the first active scene, as before.
    static func keyWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        #if targetEnvironment(macCatalyst)
        if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
           let key = app.value(forKey: "keyWindow") as? NSObject,
           key.responds(to: NSSelectorFromString("uiWindows")),
           let windows = key.value(forKey: "uiWindows") as? [UIWindow],
           let scene = windows.lazy.compactMap(\.windowScene).first(where: { scenes.contains($0) }) {
            return scene
        }
        #endif
        return scenes.first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
            ?? scenes.first { $0.activationState == .foregroundActive }
    }

    /// The Mac's automatic window tabs (View > Show Tab Bar) would put whole windows in tabs next to the app's own
    /// document tabs: off, as in apps with tabs of their own.
    /// The Mac's automatic window tabs (View > Show Tab Bar, Window > Merge All Windows) would put whole windows in
    /// tabs next to the app's own document tabs: off, as in apps with tabs of their own. UIKit sets the class switch
    /// back on while it launches and the windows' own mode later, so it is applied again whenever a window becomes
    /// key or a scene activates (the menus are rebuilt then).
    static func disallowWindowTabs() {
        guard InputStyleMode.isPointerFirst,
              let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject
        else { return }
        (NSClassFromString("NSWindow") as? NSObject.Type)?.setValue(false, forKey: "allowsAutomaticWindowTabbing")
        for w in app.value(forKey: "windows") as? [NSObject] ?? [] where w.responds(to: NSSelectorFromString("setTabbingMode:")) {
            w.setValue(2, forKey: "tabbingMode") // NSWindowTabbingModeDisallowed
        }
    }

    private static func turnOffWindowTabbing() {
        for name in [UIWindow.didBecomeKeyNotification, UIScene.didActivateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { disallowWindowTabs() }
                DispatchQueue.main.async { disallowWindowTabs() }
            }
        }
    }
}
