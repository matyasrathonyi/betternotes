import Testing
import NibEditing
#if canImport(AppKit)
import AppKit
#endif

@Suite struct MacMenuBarTests {
    @Test func everyCommandAppearsOnce() {
        let commands = MacMenuBar.allItems.map(\.command)
        #expect(Set(commands).count == commands.count)
        #expect(Set(commands) == Set(MacMenuBar.Command.allCases))
    }

    @Test func formatMenuIsTheMacOrder() {
        let format = MacMenuBar.groups(.format)
        #expect(format.map(\.title) == ["Paragraph Style", "Font", "Text", "Table"])
        #expect(format[1].items.map(\.title).prefix(3) == ["Bold", "Italic", "Underline"])
        #expect(format[0].items.map(\.title).prefix(6) == ["Normal Text", "Title", "Subtitle", "Heading 1", "Heading 2", "Heading 3"])
    }

    @Test func keysAreUniqueAndDoNotClashWithTheAppMenus() {
        let keys = MacMenuBar.boundKeys
        #expect(Set(keys).count == keys.count)
        // Keys the app's SwiftUI menus own on the Mac (replaced items are left out there).
        let app = AppMenu.allItems.filter { $0.menuOwnsKey && !MacMenuBar.replacedAppActions.contains($0.action) }
            .compactMap { i in i.key.map { MacMenuBar.Key($0, i.modifiers) } }
        #expect(Set(keys).isDisjoint(with: Set(app)))
    }

    @Test func boundKeysAllHaveCommandOrControl() {
        // A menu key without Command or Control would take a plain key from text fields.
        #expect(MacMenuBar.boundKeys.allSatisfy { !$0.modifiers.isDisjoint(with: [.command, .control]) })
    }

    @Test func notebookCommandsUseTheEditorsKeys() {
        // Where the notebook editor already has a key for the command, the menu shows the same one.
        for item in MacMenuBar.allItems {
            guard let action = item.command.editorAction, let key = item.key,
                  let shortcut = EditorShortcut.shortcut(for: action) else { continue }
            if action == .previousTab || action == .nextTab { continue } // the editor's Control-Tab is the alternate
            #expect(shortcut.input == key.input && shortcut.modifiers == key.modifiers, "\(item.command)")
        }
        let next = MacMenuBar.allItems.first { $0.command == .nextTab }
        #expect(next?.alternates == [MacMenuBar.Key("\t", .control)])
    }

    @Test func exportAsIsASubmenuOfTheFileMenu() {
        let export = MacMenuBar.groups(.file).first { $0.title == "Export As" }
        #expect(export?.items.map(\.command) == [.exportPDF, .exportPDFWithSuggestions, .exportWord, .exportMarkdown])
        #expect(export?.items.allSatisfy { $0.key == nil } == true)
    }

    @Test func tabIndexes() {
        #expect(MacMenuBar.Command.tab1.tabIndex == 0)
        #expect(MacMenuBar.Command.tab8.tabIndex == 7)
        #expect(MacMenuBar.Command.closeTab.tabIndex == nil)
    }

    @Test func keyLabels() {
        let close = MacMenuBar.allItems.first { $0.command == .closeTab }
        #expect(close?.key?.label == "\u{2318}W")
    }

    @Test func pagelessIsInTheViewMenuWithoutAKey() {
        let item = MacMenuBar.groups(.view).flatMap(\.items).first { $0.command == .pageless }
        #expect(item?.title == "Pageless")
        #expect(item?.key == nil && item?.alternates.isEmpty == true)
    }

    // MARK: One table for the Mac and the iPad

    /// The menu bar is the same in every window (library, notebook, whiteboard, text document, Markdown note), so a
    /// key bound twice anywhere in it is bound twice in every context: the table's keys and the app menus' own keys,
    /// together, have each key once.
    @Test func noKeyTwiceInTheMenuBar() {
        var seen: [MacMenuBar.Key: String] = [:]
        for item in MacMenuBar.allItems {
            for key in [item.key].compactMap({ $0 }) + item.alternates {
                #expect(seen.updateValue(item.title, forKey: key) == nil, "\(key.label): \(item.title)")
            }
        }
        for item in AppMenu.allItems where item.menuOwnsKey && !MacMenuBar.replacedAppActions.contains(item.action) {
            guard let k = item.key else { continue }
            let key = MacMenuBar.Key(k, item.modifiers)
            #expect(seen.updateValue(item.title, forKey: key) == nil, "\(key.label): \(item.title) and \(seen[key] ?? "")")
        }
    }

    /// In a notebook its own keys (`EditorShortcut`) come on top of the menu bar's: where both have a key it means
    /// the same command, so the iPad's menu can list the menu's item and hide the editor's.
    @Test func notebookKeysMeanTheMenusCommand() {
        let byKey = Dictionary(MacMenuBar.allItems.flatMap { i in ([i.key].compactMap { $0 } + i.alternates).map { ($0, i) } },
                               uniquingKeysWith: { a, _ in a })
        for s in EditorShortcut.all {
            guard let item = byKey[MacMenuBar.Key(s.input, s.modifiers)] else { continue }
            let same = item.command.editorAction == s.action || item.command.rawValue == s.action.rawValue
            #expect(same, "\(s.keyLabel): the editor's \(s.action), the menu's \(item.command)")
        }
    }

    /// iPadOS's own keys (Apple's list for iPadOS 26) are not in the table, except Command-W, which the app's File
    /// menu takes over from the system's Close on the iPad as on the Mac.
    @Test func iPadExceptions() {
        #expect(MacMenuBar.iPadExceptions.isEmpty)
        let taken = MacMenuBar.boundKeys.filter { MacMenuBar.iPadSystemKeys.contains($0) }
        #expect(taken == [MacMenuBar.Key("w", .command)])
    }

    @Test func toolsListTheInkToolsForTheIPad() {
        #expect(MacMenuBar.groups(.tools).flatMap(\.items).map(\.command)
                == [.pen, .pencil, .highlighter, .tape, .drawShape, .writingTools, .eraser, .lasso, .text, .image,
                    .stickyNote, .shapes])
        // Single letters stay with the editor (a menu key would take them from text fields).
        #expect(MacMenuBar.groups(.tools).flatMap(\.items).allSatisfy { $0.key == nil })
    }

    @Test func openIsInTheTableWithCommandO() {
        #expect(MacMenuBar.openItem.key == MacMenuBar.Key("o", .command))
        #expect(MacMenuBar.Command.open.selectorName == "nibOpenFiles:")
        #expect(MacMenuBar.allItems.first?.command == .open)
    }

    #if canImport(AppKit)
    @Test func everyIconIsASystemSymbol() {
        for c in MacMenuBar.Command.allCases {
            #expect(NSImage(systemSymbolName: c.symbol, accessibilityDescription: nil) != nil, "\(c): \(c.symbol)")
        }
    }
    #endif
}
