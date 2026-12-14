/// Checks a built menu bar against the command tables: every item the app adds comes from
/// `MacMenuBar` (document commands, File > Open) or `AppMenu` (the app and library commands), with the table's title
/// and key. The app writes its built menu bar as `Leaf`s in debug builds (`-NibMenuDump <path>`, `MenuDump`); the
/// package tests check captures of the Mac's and the iPad's menu bars with `strays(_:)`.
public enum MenuBarAudit {
    /// One item of the built menu bar.
    public struct Leaf: Codable, Hashable, Sendable {
        /// The menus above it, top first ("File", "Export As").
        public let path: [String]
        public let title: String
        /// The item's selector name ("nibMenu_bold:", "copy:"); empty for an item without one.
        public let action: String
        /// The key, as UIKit's input; nil without one.
        public let input: String?
        /// `EditorShortcut.Modifiers` raw value.
        public let modifiers: Int
        public let hidden: Bool

        public init(path: [String], title: String, action: String, input: String?, modifiers: Int, hidden: Bool) {
            self.path = path
            self.title = title
            self.action = action
            self.input = input
            self.modifiers = modifiers
            self.hidden = hidden
        }

        var key: MacMenuBar.Key? { input.map { MacMenuBar.Key($0, EditorShortcut.Modifiers(rawValue: modifiers)) } }
    }

    /// Selectors the app's own UIKit items use; everything else is the system's or SwiftUI's.
    static func isAppSelector(_ action: String) -> Bool { action.hasPrefix("nib") }

    /// The items the app added that neither table has, or that differ from their table row (title or key). System
    /// items (Copy, Minimize...) pass; a SwiftUI item passes when `AppMenu` has its title and key.
    public static func strays(_ leaves: [Leaf]) -> [Leaf] {
        let tableItems = MacMenuBar.allItems
        // The Mac's File menu puts Command-N on New Document (`NewDefault.document`); the iPad's on New Notebook.
        let appItems = AppMenu.allItems + AppMenu.allCases.flatMap { $0.items(newDefault: .document, menuOwnsNewKey: true) }
        return leaves.filter { leaf in
            if isAppSelector(leaf.action) {
                let item: MacMenuBar.Item?
                if leaf.action.hasPrefix("nibMenu_"), leaf.action.hasSuffix(":") {
                    let name = String(leaf.action.dropFirst(8).dropLast())
                    item = tableItems.first { $0.command.rawValue == name && $0.command.selectorName == nil }
                } else {
                    item = tableItems.first { $0.command.selectorName == leaf.action }
                }
                guard let item, item.title == leaf.title else { return true }
                let keys = ([item.key] + item.alternates.map { Optional($0) }).compactMap { $0 }
                if let key = leaf.key { return !keys.contains(key) }
                return item.key != nil
            }
            // SwiftUI's buttons: actions (no selector) and, with a key, UIKit's main menu key command selector. Those
            // are the app's `AppMenu` items.
            guard isSwiftUISelector(leaf.action) else { return false }
            let rows = appItems.filter { $0.title == leaf.title }
            guard !rows.isEmpty else { return true }
            if let key = leaf.key {
                return !rows.contains { row in row.key.map { MacMenuBar.Key($0, row.modifiers) } == key }
            }
            return false
        }
    }

    /// Shown items that share a key with another shown item of a different action: the menu bar would run only one of
    /// them (a system item such as Use Selection for Find must give up a key the app's table binds).
    public static func keyClashes(_ leaves: [Leaf]) -> [[Leaf]] {
        var byKey: [MacMenuBar.Key: [Leaf]] = [:]
        for leaf in leaves where !leaf.hidden {
            if let key = leaf.key { byKey[key, default: []].append(leaf) }
        }
        return byKey.values.filter { Set($0.map(\.action)).count > 1 }.sorted { $0[0].title < $1[0].title }
    }

    /// The selectors SwiftUI's `Commands` buttons and toggles carry (seen in the Mac and iPad dumps): none
    /// (a `UIAction`) without a key, UIKit's main menu key command with one.
    public static let swiftUISelectors: Set<String> = ["", "_performMainMenuShortcutKeyCommand:"]

    static func isSwiftUISelector(_ action: String) -> Bool { swiftUISelectors.contains(action) }
}
