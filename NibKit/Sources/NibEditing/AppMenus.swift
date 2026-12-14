/// What New makes by default: Command-N, the iPhone's round New button, the New widget and Home Screen action, the
/// New panel's Quick Note. A handwriting notebook on the iPad; a Document (rich text) on the Mac and the iPhone, which
/// cannot write ink. The other kinds stay in the New panel and the File menu.
public enum NewDefault: Sendable, Equatable {
    case notebook
    case document

    public static func resolve(device: InkInputPolicy.Device) -> NewDefault {
        device == .pad ? .notebook : .document
    }
}

/// The Mac and iPad keyboard menus: File, Go and View, plus Settings and About in the app
/// menu. Pure data, unit tested; `App/System/AppCommands.swift` builds the SwiftUI commands from it and
/// sends each action to the focused window's `NibMenuTarget` (the library or an editor).
public enum AppMenu: String, Sendable, CaseIterable, Identifiable {
    case file, go, view
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .file: "File"
        case .go: "Go"
        case .view: "View"
        }
    }

    public enum Action: String, Sendable, CaseIterable, Identifiable {
        // App menu
        case about, settings
        // File
        case newWindow, newNotebook, newDocument, newHybridDocument, newMarkdownNote, newFolder, importDocument, openVaultFolder, convertMarkdownToWord, convertWordToMarkdown, rename, moveTo,
             moveToTrash, export, print
        // Go
        case library, favorites, enclosingFolder, search, quickOpen, jumpToPage
        // View
        case toggleSidebar, sidebarLeft, sidebarRight, commandPalette, customizeToolbar
        // Help
        case help
        public var id: String { rawValue }
    }

    public struct Item: Sendable, Hashable, Identifiable {
        public let action: Action
        public let title: String
        /// Lowercase key, or nil.
        public let key: String?
        public let modifiers: EditorShortcut.Modifiers
        /// False while a library or editor view still binds this key itself (the menu shows the item
        /// without the key so a press is not handled twice). It flips once that view moves the
        /// shortcut into its `NibMenuTarget`.
        public let menuOwnsKey: Bool
        /// A divider goes before this item.
        public let startsSection: Bool
        /// The submenu this item sits in (File > Convert), or nil for a row of the menu itself.
        public let submenu: String?
        public var id: Action { action }

        init(_ action: Action, _ title: String, _ key: String? = nil, _ modifiers: EditorShortcut.Modifiers = [],
             owns: Bool = true, section: Bool = false, in submenu: String? = nil) {
            self.action = action
            self.title = title
            self.key = key
            self.modifiers = modifiers
            self.menuOwnsKey = owns
            self.startsSection = section
            self.submenu = submenu
        }

        /// The title with its submenu's, for lists without the menu around it (the command palette):
        /// "Convert Markdown to Word...".
        public var fullTitle: String { submenu.map { "\($0) \(title)" } ?? title }

        /// The key as people read it (`⌥⌘N`), or nil.
        public var keyLabel: String? {
            guard let key else { return nil }
            return EditorShortcut(.undo, key, modifiers, title).keyLabel
        }
    }

    /// The items with the iPad's New (Command-N makes a notebook).
    public var items: [Item] { items(newDefault: .notebook) }

    /// The items for a device whose New makes `newDefault` (`NewDefault`): Command-N sits on that kind's New item.
    /// `menuOwnsNewKey`: the menu takes Command-N itself (the Mac, where it must work with a document open too);
    /// otherwise the library page binds it, as it always did.
    public func items(newDefault: NewDefault, menuOwnsNewKey: Bool = false) -> [Item] {
        switch self {
        case .file:
            let notebookKey = newDefault == .notebook
            return [Item(.newWindow, "New Window", "n", [.command, .option]),
             notebookKey ? Item(.newNotebook, "New Notebook", "n", [.command], owns: false, section: true)
                         : Item(.newNotebook, "New Notebook", section: true),
             notebookKey ? Item(.newDocument, "New Document")
                         : Item(.newDocument, "New Document", "n", [.command], owns: menuOwnsNewKey),
             Item(.newHybridDocument, "New Hybrid Document"),
             Item(.newMarkdownNote, "New Markdown Note"),
             Item(.newFolder, "New Folder", "n", [.command, .shift], owns: false),
             Item(.importDocument, "Import\u{2026}", "i", [.command, .shift]),
             // An Obsidian vault (or any folder of Markdown files), shown under Vaults without being copied.
             Item(.openVaultFolder, "Open Vault Folder\u{2026}"),
             Item(.convertMarkdownToWord, "Markdown to Word\u{2026}", section: true, in: "Convert"),
             Item(.convertWordToMarkdown, "Word to Markdown\u{2026}", in: "Convert"),
             Item(.rename, "Rename\u{2026}", section: true),
             Item(.moveTo, "Move to\u{2026}"),
             // Finder's keys; the library page's keyboard target binds them (`LibraryKeyTarget`), so a text field keeps
             // Command-Delete and Command-Up.
             Item(.moveToTrash, "Move to Trash", EditorShortcut.Key.delete, [.command], owns: false),
             Item(.export, "Export\u{2026}", "e", [.command, .shift], section: true),
             Item(.print, "Print\u{2026}", "p", [.command])]
        case .go:
            return [Item(.library, "Library", "l", [.command, .shift]),
             Item(.favorites, "Favorites", "b", [.command, .shift]),
             Item(.enclosingFolder, "Enclosing Folder", EditorShortcut.Key.up, [.command], owns: false),
             Item(.search, "Search", "f", [.command], owns: false),
             // Shift-Command-O, unused (Command-O is File > Open).
             Item(.quickOpen, "Quick Open\u{2026}", "o", [.command, .shift]),
             Item(.jumpToPage, "Jump to Page\u{2026}", "g", [.command, .option], section: true)]
        case .view:
            return [Item(.toggleSidebar, "Show Sidebar", "s", [.command, .control], owns: false),
             Item(.sidebarLeft, "Sidebar on the Left", section: true),
             Item(.sidebarRight, "Sidebar on the Right"),
             // Shift-Command-P, unused (Command-P is Print; no Page Setup item).
             Item(.commandPalette, "Command Palette\u{2026}", "p", [.command, .shift], section: true),
             Item(.customizeToolbar, "Customize Toolbar\u{2026}", section: true)]
        }
    }

    /// Settings and About, in the app menu.
    public static let appItems: [Item] = [
        Item(.about, "About Betternotes"),
        Item(.settings, "Settings\u{2026}", ",", [.command]),
    ]

    /// Help > Betternotes Help, the system's title and key: the app's own help screen (`HelpGuide`), not a help book.
    public static let helpItems: [Item] = [Item(.help, "Betternotes Help", "?", [.command])]

    /// A menu's rows: an item, or a submenu holding the consecutive items that name it.
    public struct Entry: Sendable, Hashable, Identifiable {
        public let submenu: String?
        public let items: [Item]
        public var startsSection: Bool { items.first?.startsSection ?? false }
        public var id: Action { items[0].action }
    }

    public static func entries(_ items: [Item]) -> [Entry] {
        var out: [Entry] = []
        for item in items {
            if let title = item.submenu, let last = out.last, last.submenu == title {
                out[out.count - 1] = Entry(submenu: title, items: last.items + [item])
            } else {
                out.append(Entry(submenu: item.submenu, items: [item]))
            }
        }
        return out
    }

    /// Every item of every menu.
    public static var allItems: [Item] { allItems(newDefault: .notebook) }

    /// Every item of every menu on a device whose New makes `newDefault`.
    public static func allItems(newDefault: NewDefault, menuOwnsNewKey: Bool = false) -> [Item] {
        appItems + allCases.flatMap { $0.items(newDefault: newDefault, menuOwnsNewKey: menuOwnsNewKey) } + helpItems
    }

    /// The Mac with a document of any kind open: what its window's File menu sends to the editor (Export and Print go
    /// up the responder chain to it, each kind answering with its own Share items).
    public static let openDocumentActions: Set<Action> = [.export, .print, .quickOpen, .commandPalette]
    /// The editor's own commands among `openDocumentActions` (the command palette lists these).
    public static let documentCommands: Set<Action> = [.export, .print]

    /// Actions the app handles itself, with no window target: New Window, the sidebar side, the file conversions
    /// (a file in, a file out, nothing in the library), Help.
    public static let appHandled: Set<Action> = [.newWindow, .sidebarLeft, .sidebarRight, .convertMarkdownToWord,
                                                 .convertWordToMarkdown, .help]
}
