import Foundation
import Testing
import NibEditing

@Suite struct HelpGuideTests {
    private let mac = InkInputPolicy.resolve(device: .mac, arguments: [])
    private let pad = InkInputPolicy.resolve(device: .pad, arguments: [])

    private func keys(_ sections: [HelpGuide.ShortcutSection]) -> [String: String] {
        var out: [String: String] = [:]
        for s in sections { for r in s.rows { out["\(s.title)/\(r.title)"] = r.keys } }
        return out
    }

    // MARK: Shortcuts

    @Test func shortcutsComeFromTheMenuTables() {
        let list = keys(HelpGuide.shortcuts(policy: mac, newDefault: .document))
        // App menu, library menus and document commands, with the keys the menu bar binds.
        #expect(list["General/Settings\u{2026}"] == "\u{2318},")
        #expect(list["General/Betternotes Help"] == "\u{2318}?")
        #expect(list["File/New Window"] == "\u{2325}\u{2318}N")
        #expect(list["File/Open\u{2026}"] == "\u{2318}O")
        // New follows the device: a Document on the Mac, a notebook on the iPad.
        #expect(list["File/New Document"] == "\u{2318}N")
        #expect(list["File/New Notebook"] == nil)
        #expect(keys(HelpGuide.shortcuts(policy: pad))["File/New Notebook"] == "\u{2318}N")
        #expect(list["File/Close Tab"] == "\u{2318}W")
        #expect(list["Edit/Undo"] == "\u{2318}Z")
        #expect(list["Format/Bold"] == "\u{2318}B")
        #expect(list["Go/Quick Open\u{2026}"] == "\u{21E7}\u{2318}O")
        #expect(list["Go/Back"] == "\u{2325}\u{2318}\u{2190}")
        #expect(list["Window/Tab 1 to Tab 8"] == "\u{2318}1 to \u{2318}8")
        // Every key a menu item shows is listed, under some section, with that key.
        let shown = Set(list.values)
        for item in AppMenu.allItems(newDefault: .document) where item.action != .about && !MacMenuBar.replacedAppActions.contains(item.action) {
            if let label = item.keyLabel { #expect(shown.contains(label), "\(item.title) missing") }
        }
        for item in mac.offered(MacMenuBar.Menu.allCases.flatMap { MacMenuBar.groups($0) }).flatMap(\.items) {
            if let key = item.key, item.command.tabIndex == nil {
                #expect(list.values.contains(key.label), "\(item.title) missing")
            }
        }
    }

    @Test func shortcutsFollowTheDevice() {
        let macList = keys(HelpGuide.shortcuts(policy: mac, newDefault: .document))
        let padList = keys(HelpGuide.shortcuts(policy: pad))
        // The iPad's ink tools keep their single-letter keys; the Mac's reader has none of them.
        #expect(padList["Tools/Pen"] == "P")
        #expect(padList["Tools/Lasso"] == "V")
        #expect(macList["Tools/Pen"] == nil)
        #expect(macList["Tools/Lasso"] == nil)
        #expect(macList["Tools/Text"] == "T")
        // The page grid is the Mac's.
        #expect(macList["View/Page Grid"] == "\u{2303}\u{2318}G")
        #expect(padList["View/Page Grid"] == nil)
        // A command without any key is left out.
        #expect(macList["Format/Title"] == nil)
        #expect(HelpGuide.showsShortcuts(.mac) && HelpGuide.showsShortcuts(.pad) && !HelpGuide.showsShortcuts(.phone))
    }

    @Test func noShortcutListedTwiceInASection() {
        for section in HelpGuide.shortcuts(policy: pad) + HelpGuide.shortcuts(policy: mac) {
            #expect(Set(section.rows).count == section.rows.count, "\(section.title)")
            #expect(!section.rows.isEmpty)
        }
    }

    // MARK: Contact

    @Test func contactIsHiddenWhileTheAddressIsEmpty() {
        #expect(HelpContact.url(address: "") == nil)
        #expect(HelpContact.url(address: "   ") == nil)
        #expect(HelpContact.url(address: "not an address") == nil)
        #expect(HelpContact.url(address: "javascript:alert(1)") == nil)
        #expect(HelpContact.url(address: "http://example.com") == nil)
    }

    @Test func contactIsAMailtoLinkOrAnHttpsLink() {
        let mail = HelpContact.url(address: "help@example.com", subject: "Betternotes 1.0.0 (5)")
        #expect(mail?.scheme == "mailto")
        #expect(mail?.absoluteString == "mailto:help@example.com?subject=Betternotes%201.0.0%20(5)")
        #expect(HelpContact.label(address: "help@example.com") == "Email help@example.com")
        #expect(HelpContact.url(address: "https://example.com/contact")?.absoluteString == "https://example.com/contact")
        #expect(HelpContact.label(address: "https://example.com/contact") == "Contact Us")
        // The shipped address.
        #expect(HelpContact.url()?.absoluteString == "mailto:hello@trybetternotes.com")
    }

    // MARK: Copy

    @Test func copyHasNoEmDashesOrEmoji() {
        var texts: [String] = []
        for d in [HelpGuide.Device.pad, .phone, .mac] {
            texts += HelpGuide.topics(for: d).flatMap { [$0.title] + $0.rows.flatMap { [$0.title ?? "", $0.text] } }
            texts.append(HelpGuide.emptyLibraryMessage(d))
            texts += WhatsNew.release(for: "1.1.0", device: d)?.notes.map(\.text) ?? []
        }
        for t in texts {
            #expect(!t.contains("\u{2014}") && !t.contains("\u{2013}"), "\(t)")
            #expect(!t.unicodeScalars.contains { $0.properties.isEmojiPresentation }, "\(t)")
        }
    }

    @Test func eachDeviceSaysWhatAppliesThere() {
        #expect(HelpGuide.emptyLibraryMessage(.pad).contains("Notebook"))
        #expect(HelpGuide.emptyLibraryMessage(.mac).hasPrefix("Click New and start with a Document"))
        #expect(HelpGuide.emptyLibraryMessage(.phone).hasPrefix("Tap New and start with a Document"))
        let kinds = HelpGuide.topics(for: .phone).first { $0.id == "kinds" }?.rows.compactMap(\.title) ?? []
        #expect(kinds == ["Notebook", "Whiteboard", "Document", "Hybrid Document", "Markdown Note", "Study Set"])
        let macStart = HelpGuide.topics(for: .mac)[0].rows.map(\.text).joined()
        #expect(macStart.contains("Writing by hand needs an iPad"))
        #expect(!HelpGuide.topics(for: .pad)[0].rows.map(\.text).joined().contains("needs an iPad"))
    }

    @Test func whatsNewFallsBackToTheNewestRelease() {
        #expect(WhatsNew.release(for: "9.9.9", device: .pad)?.version == WhatsNew.releases.first?.version)
        let mac = WhatsNew.release(for: "1.1.0", device: .mac)?.notes ?? []
        #expect(mac.contains { $0.text.contains("Finder") })
        #expect(!(WhatsNew.release(for: "1.1.0", device: .pad)?.notes ?? []).contains { $0.text.contains("Finder") })
    }
}
