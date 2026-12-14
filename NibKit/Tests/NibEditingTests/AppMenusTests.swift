import Testing
import NibEditing

@Suite struct AppMenusTests {
    @Test func menusAndOrder() {
        #expect(AppMenu.allCases.map(\.title) == ["File", "Go", "View"])
        #expect(AppMenu.file.items.map(\.title) == ["New Window", "New Notebook", "New Document", "New Hybrid Document", "New Markdown Note", "New Folder", "Import\u{2026}",
                                                    "Open Vault Folder\u{2026}",
                                                    "Markdown to Word\u{2026}", "Word to Markdown\u{2026}",
                                                    "Rename\u{2026}", "Move to\u{2026}", "Move to Trash", "Export\u{2026}", "Print\u{2026}"])
        #expect(AppMenu.go.items.map(\.action) == [.library, .favorites, .enclosingFolder, .search, .quickOpen, .jumpToPage])
        #expect(AppMenu.view.items.map(\.action) == [.toggleSidebar, .sidebarLeft, .sidebarRight, .commandPalette, .customizeToolbar])
        #expect(AppMenu.appItems.map(\.action) == [.about, .settings])
    }

    @Test func everyActionAppearsOnce() {
        let actions = AppMenu.allItems.map(\.action)
        #expect(Set(actions).count == actions.count)
        #expect(Set(actions) == Set(AppMenu.Action.allCases))
    }

    @Test func keysAreUniqueAndDoNotClashWithTheEditor() {
        struct Key: Hashable { let key: String; let mods: Int }
        let menuKeys = AppMenu.allItems.compactMap { i in i.key.map { Key(key: $0, mods: i.modifiers.rawValue) } }
        #expect(Set(menuKeys).count == menuKeys.count)
        // Keys the menu binds itself must not be editor keys (those the views still bind are shared on purpose).
        let owned = AppMenu.allItems.filter { $0.menuOwnsKey }.compactMap { i in i.key.map { Key(key: $0, mods: i.modifiers.rawValue) } }
        let editor = Set(EditorShortcut.all.map { Key(key: $0.input, mods: $0.modifiers.rawValue) })
        #expect(owned.allSatisfy { !editor.contains($0) })
        // The shared ones match what the views bind today.
        let shared = AppMenu.allItems.filter { !$0.menuOwnsKey && $0.key != nil }.map(\.keyLabel)
        #expect(shared == ["\u{2318}N", "\u{21E7}\u{2318}N", "\u{2318}\u{232B}", "\u{2318}\u{2191}", "\u{2318}F",
                           "\u{2303}\u{2318}S"])
        #expect(AppMenu.file.items[0].keyLabel == "\u{2325}\u{2318}N")
    }

    /// The Mac and the iPhone: Command-N moves to New Document; the order and titles stay.
    @Test func newDefaultMovesCommandN() {
        #expect(NewDefault.resolve(device: .pad) == .notebook)
        #expect(NewDefault.resolve(device: .phone) == .document)
        #expect(NewDefault.resolve(device: .mac) == .document)
        let pad = AppMenu.file.items(newDefault: .notebook)
        #expect(pad == AppMenu.file.items)
        let mac = AppMenu.file.items(newDefault: .document, menuOwnsNewKey: true)
        #expect(mac.map(\.title) == pad.map(\.title))
        #expect(mac.map(\.startsSection) == pad.map(\.startsSection))
        let doc = mac.first { $0.action == .newDocument }
        #expect(doc?.keyLabel == "\u{2318}N" && doc?.menuOwnsKey == true)
        #expect(mac.first { $0.action == .newNotebook }?.key == nil)
        // The iPhone: the library page binds Command-N, as the iPad does for New Notebook.
        let phone = AppMenu.file.items(newDefault: .document)
        #expect(phone.first { $0.action == .newDocument }?.menuOwnsKey == false)
        for (newDefault, owns) in [(NewDefault.document, true), (.document, false), (.notebook, false)] {
            struct Key: Hashable { let key: String; let mods: Int }
            let items = AppMenu.allItems(newDefault: newDefault, menuOwnsNewKey: owns)
            let keys = items.compactMap { i in i.key.map { Key(key: $0, mods: i.modifiers.rawValue) } }
            #expect(Set(keys).count == keys.count)
            let editor = Set(EditorShortcut.all.map { Key(key: $0.input, mods: $0.modifiers.rawValue) })
            #expect(items.filter(\.menuOwnsKey).compactMap { i in i.key.map { Key(key: $0, mods: i.modifiers.rawValue) } }
                .allSatisfy { !editor.contains($0) })
        }
    }

    @Test func convertIsOneSubmenuOfFile() {
        let entries = AppMenu.entries(AppMenu.file.items)
        let convert = entries.filter { $0.submenu == "Convert" }
        #expect(convert.count == 1)
        #expect(convert.first?.items.map(\.action) == [.convertMarkdownToWord, .convertWordToMarkdown])
        #expect(convert.first?.startsSection == true)
        #expect(entries.filter { $0.submenu == nil }.allSatisfy { $0.items.count == 1 })
        #expect(AppMenu.file.items.first { $0.action == .convertWordToMarkdown }?.fullTitle == "Convert Word to Markdown\u{2026}")
        #expect(AppMenu.file.items.first { $0.action == .rename }?.fullTitle == "Rename\u{2026}")
    }

    /// File > Print is Command-P, bound by the menu itself, and a window with an open document of any kind offers it
    /// with Export (the editor prints its own kind); the command palette lists both.
    @Test func printIsCommandPAndOfferedWithAnOpenDocument() {
        let print = AppMenu.file.items.first { $0.action == .print }
        #expect(print?.keyLabel == "\u{2318}P")
        #expect(print?.menuOwnsKey == true)
        #expect(AppMenu.openDocumentActions.isSuperset(of: [.export, .print]))
        #expect(AppMenu.documentCommands == [.export, .print])
        #expect(AppMenu.documentCommands.isSubset(of: AppMenu.openDocumentActions))
        #expect(!AppMenu.appHandled.contains(.print))
    }

    @Test func sectionsStartWithDividers() {
        #expect(AppMenu.file.items.filter(\.startsSection).map(\.action) == [.newNotebook, .convertMarkdownToWord, .rename,
                                                                                .export])
        #expect(!AppMenu.allCases.contains { $0.items.first?.startsSection == true })
    }
}
