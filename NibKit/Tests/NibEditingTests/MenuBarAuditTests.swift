import Foundation
import Testing
import NibEditing

/// Every item the app adds to the menu bar comes from the command tables (`MacMenuBar`, `AppMenu`), on the Mac and on
/// the iPad. The fixtures are the menu bars the app built (`-NibMenuDump`): the iPad's from
/// `SharedCommandsUITests` (run with `TEST_RUNNER_NIB_WRITE_FIXTURE=1`), the Mac's from the Mac build launched with
/// `-NibMenuDump <path>`.
@Suite struct MenuBarAuditTests {
    private static func fixture(_ name: String) throws -> [MenuBarAudit.Leaf] {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)")
        return try JSONDecoder().decode([MenuBarAudit.Leaf].self, from: Data(contentsOf: url))
    }

    private func leaf(_ title: String, _ action: String, _ input: String? = nil, _ m: EditorShortcut.Modifiers = [],
                      path: [String] = ["File"]) -> MenuBarAudit.Leaf {
        MenuBarAudit.Leaf(path: path, title: title, action: action, input: input, modifiers: m.rawValue, hidden: false)
    }

    @Test func tableItemsPassAndOthersAreStrays() {
        let ok = [leaf("Bold", "nibMenu_bold:", "b", .command), leaf("Open\u{2026}", "nibOpenFiles:", "o", .command),
                  leaf("Copy", "copy:", "c", .command), leaf("Show Previous Tab", "nibMenu_previousTab:", "\t", [.control, .shift])]
        #expect(MenuBarAudit.strays(ok).isEmpty)
        // A hand-made item, a table item with another key, and one with another title.
        let bad = [leaf("Open Recent", "nibOpenRecent:"), leaf("Bold", "nibMenu_bold:", "b", [.command, .shift]),
                   leaf("Boldface", "nibMenu_bold:", "b", .command)]
        #expect(MenuBarAudit.strays(bad) == bad)
    }

    /// Apple's menu bar guideline, Edit menu: Find, Spelling and Grammar, Substitutions, Transformations and Speech, the
    /// system's own items (its actions), on the Mac. The iPad's menu bar stays as it was.
    @Test func macEditMenuHasTheStandardSubmenus() throws {
        let mac = try Self.fixture("menubar-mac.json")
        func items(_ submenu: String) -> [String: String] {
            Dictionary(mac.filter { $0.path == ["Edit", submenu] }.map { ($0.title, $0.action) }, uniquingKeysWith: { a, _ in a })
        }
        #expect(items("Find")["Find\u{2026}"] == "find:")
        #expect(items("Find")["Find Next"] == "findNext:")
        #expect(items("Find")["Find Previous"] == "findPrevious:")
        #expect(items("Find")["Use Selection for Find"] == "useSelectionForFind:")
        #expect(items("Spelling and Grammar")["Correct Spelling Automatically"] == "toggleAutomaticSpellingCorrection:")
        #expect(items("Substitutions")["Smart Quotes"] == "toggleAutomaticQuoteSubstitution:")
        #expect(items("Transformations")["Make Upper Case"] == "makeUpperCase:")
        #expect(items("Speech")["Start Speaking"] == "startSpeaking:")
        // Command-E stays Format > Inline Code: the system's Use Selection for Find gives it up.
        #expect(mac.first { $0.title == "Use Selection for Find" }?.input == nil)
        let pad = try Self.fixture("menubar-ipad.json")
        #expect(!pad.contains { $0.path.first == "Edit" && $0.path.count > 1 })
    }

    @Test(arguments: ["menubar-ipad.json", "menubar-mac.json"])
    func noTwoShownItemsShareAKey(_ name: String) throws {
        #expect(MenuBarAudit.keyClashes(try Self.fixture(name)).isEmpty)
    }

    @Test(arguments: ["menubar-ipad.json", "menubar-mac.json"])
    func builtMenuBarComesFromTheTables(_ name: String) throws {
        let leaves = try Self.fixture(name)
        #expect(MenuBarAudit.strays(leaves).isEmpty, "\(MenuBarAudit.strays(leaves))")
        // Every document command the device offers is in it, once.
        let commands = leaves.compactMap { l -> String? in
            l.action.hasPrefix("nibMenu_") ? String(l.action.dropFirst(8).dropLast()) : nil
        }
        let shown = leaves.filter { !$0.hidden && $0.action.hasPrefix("nibMenu_") }.map(\.action)
        #expect(Set(shown).count == shown.count, "an item twice")
        // The Mac has no ink tools, and its notebooks are a reader by default (no Lasso or Shapes).
        let notOnMac: Set<MacMenuBar.Command> = [.pen, .pencil, .highlighter, .tape, .drawShape, .writingTools, .eraser,
                                                 .lasso, .shapes]
        // The page grid is the Mac's (no ink input there).
        let notOnPad: Set<MacMenuBar.Command> = [.pageGrid]
        for c in MacMenuBar.Command.allCases where c.selectorName == nil {
            if name.contains("mac"), notOnMac.contains(c) { #expect(!commands.contains(c.rawValue)); continue }
            if name.contains("ipad"), notOnPad.contains(c) { #expect(!commands.contains(c.rawValue)); continue }
            #expect(commands.contains(c.rawValue), "\(name) has no \(c)")
        }
        #expect(leaves.contains { $0.action == "nibOpenFiles:" })
    }
}
