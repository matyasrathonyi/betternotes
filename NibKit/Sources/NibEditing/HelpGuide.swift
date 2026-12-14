import Foundation
import NibImportWording

/// The app's built-in help: a short guide per device (how to start, the kinds,
/// sync), the keyboard shortcuts generated from the menu tables, the contact route, What's New and the empty library's
/// line. Pure data, package tested; `App/Settings/HelpGuideView.swift` shows it from Help > Betternotes Help (Mac and
/// iPad menu bar) and from Settings > Help on every device. No help book, no web page.
public enum HelpGuide {
    public typealias Device = InkInputPolicy.Device

    /// One row of a topic: an optional bold name (a kind) and its text.
    public struct Row: Sendable, Hashable {
        public let title: String?
        public let text: String

        init(_ text: String) {
            self.title = nil
            self.text = text
        }

        init(_ title: String, _ text: String) {
            self.title = title
            self.text = text
        }
    }

    public struct Topic: Sendable, Hashable, Identifiable {
        public let id: String
        public let title: String
        public let rows: [Row]
    }

    /// The guide's topics on this device, in reading order.
    public static func topics(for device: Device) -> [Topic] {
        [Topic(id: "start", title: "Getting Started", rows: start(device)),
         Topic(id: "kinds", title: "What You Can Make", rows: kinds(device)),
         Topic(id: "sync", title: "Sync and Backup", rows: sync(device))]
    }

    /// "iPad", "iPhone", "Mac", as the app names the device elsewhere ("On This iPad").
    public static func name(_ device: Device) -> String {
        switch device {
        case .pad: "iPad"
        case .phone: "iPhone"
        case .mac: "Mac"
        }
    }

    private static func start(_ device: Device) -> [Row] {
        switch device {
        case .pad:
            [Row("Tap New in the library and choose Notebook to write by hand with Apple Pencil. Choose Document to type instead."),
             Row("Everything you make shows up in the library. Touch and hold an item to rename it, move it to a folder or send a copy."),
             Row(ImportWording.helpStartRow)]
        case .mac:
            [Row("Click New in the library to start a Document and type. The File menu has a New item for each kind."),
             Row("Notebooks and whiteboards written on an iPad open here, to read, search and arrange their pages. Writing by hand needs an iPad."),
             Row("Right-click an item in the library to rename it, move it to a folder or send a copy. Drag files in from Finder to add them.")]
        case .phone:
            [Row("Tap New in the library to start a Document and type."),
             Row("Tap Scan to turn paper pages into a notebook you can search."),
             Row("Notebooks and whiteboards written on an iPad open here to read. Writing by hand needs an iPad."),
             Row("To save text, a link or a picture from another app, use its Share button and choose Betternotes.")]
        }
    }

    private static func kinds(_ device: Device) -> [Row] {
        let notebook = switch device {
        case .pad: "Pages you write on by hand with Apple Pencil, on the paper you pick."
        case .mac: "Handwritten pages from an iPad. Here you read and search them, arrange pages, and add typed text and pictures."
        case .phone: "Handwritten pages from an iPad. Here you read and search them."
        }
        let whiteboard = switch device {
        case .pad: "One open space for drawing, sticky notes, shapes and pictures."
        case .mac: "One open space made on an iPad. Here you look at it, and add typed text, sticky notes and pictures."
        case .phone: "One open space made on an iPad, with drawing, sticky notes and pictures. Here you look at it."
        }
        return [Row("Notebook", notebook),
                Row("Whiteboard", whiteboard),
                Row("Document", "Typed text with headings, lists, tables, comments and pages. Exports to Word and PDF."),
                Row("Hybrid Document", "A Document where Markdown you type, like **bold** or # Heading, turns into formatting as you type."),
                Row("Markdown Note", "A plain .md text file. Formatting stays as Markdown in the text, so the file opens in any Markdown app, such as Obsidian."),
                Row("Study Set", "Flash cards with a front and a back, to learn from."),
                Row("A Document can become a Hybrid Document or a Markdown Note later, from its tab menu.")]
    }

    private static func sync(_ device: Device) -> [Row] {
        [Row("With Storage set to iCloud Drive (Settings > Storage), your library syncs to your other devices signed in to the same Apple Account. No other account is needed."),
         Row("With Storage set to On This \(name(device)), everything stays on this \(name(device))."),
         Row("Settings > Storage can also save your whole library as one .zip file, now or once a week.")]
    }

    // MARK: Empty library

    /// The line under "No Documents Yet" in an empty library: what to make first on this device, named as New names it.
    public static func emptyLibraryMessage(_ device: Device) -> String {
        switch device {
        case .pad:
            "Tap New and start with a Notebook to write by hand, or a Document to type."
        case .mac:
            "Click New and start with a Document. With iCloud Drive, notebooks from your iPad show up here too."
        case .phone:
            "Tap New and start with a Document. With iCloud Drive, notebooks from your iPad show up here too."
        }
    }

    // MARK: Keyboard shortcuts

    /// The shortcut list shows on the iPad and the Mac; an iPhone is used by touch.
    public static func showsShortcuts(_ device: Device) -> Bool { device != .phone }

    public struct ShortcutRow: Sendable, Hashable {
        public let title: String
        /// As people read it: "⇧⌘N", or "⌘1 to ⌘8".
        public let keys: String
    }

    public struct ShortcutSection: Sendable, Hashable, Identifiable {
        public let title: String
        public let rows: [ShortcutRow]
        public var id: String { title }
    }

    /// Every key the menus and the editors bind on a device with `policy`, by menu, from the tables the menu bar is
    /// built from (`AppMenu`, `MacMenuBar`, `EditorShortcut`), so the list follows them. A menu item without a menu key
    /// lists the editor's own key for it (Tools' single letters, Home and End). Tab 1 to Tab 8 are one row.
    /// `newDefault`: what New makes on the device (`NewDefault`), which decides where Command-N sits.
    public static func shortcuts(policy: InkInputPolicy, newDefault: NewDefault = .notebook) -> [ShortcutSection] {
        func row(_ item: AppMenu.Item) -> ShortcutRow? {
            item.keyLabel.map { ShortcutRow(title: item.fullTitle, keys: $0) }
        }
        func rows(_ menu: MacMenuBar.Menu) -> [ShortcutRow] {
            var out: [ShortcutRow] = []
            var tabs: [String] = []
            for item in policy.offered(MacMenuBar.groups(menu)).flatMap(\.items) {
                let label = item.key?.label ?? item.command.editorAction.flatMap { action in
                    policy.offers(action) ? EditorShortcut.shortcut(for: action)?.keyLabel : nil
                }
                guard let label else { continue }
                if item.command.tabIndex != nil { tabs.append(label); continue }
                out.append(ShortcutRow(title: item.title, keys: label))
            }
            if let first = tabs.first, let last = tabs.last, tabs.count > 1 {
                out.append(ShortcutRow(title: "Tab 1 to Tab \(tabs.count)", keys: "\(first) to \(last)"))
            }
            return out
        }
        func undo(_ action: EditorShortcut.Action) -> ShortcutRow? {
            EditorShortcut.shortcut(for: action).map { ShortcutRow(title: $0.title, keys: $0.keyLabel) }
        }
        let app = (AppMenu.appItems + AppMenu.helpItems).filter { $0.action != .about }
        let replaced = MacMenuBar.replacedAppActions
        let sections: [(String, [ShortcutRow])] = [
            ("General", app.compactMap(row)),
            ("File", AppMenu.file.items(newDefault: newDefault).compactMap(row) + [MacMenuBar.openItem].compactMap { i in
                i.key.map { ShortcutRow(title: i.title, keys: $0.label) } } + rows(.file)),
            ("Edit", [undo(.undo), undo(.redo)].compactMap { $0 } + rows(.edit)),
            ("Format", rows(.format)),
            ("View", AppMenu.view.items.filter { !replaced.contains($0.action) }.compactMap(row) + rows(.view)),
            ("Go", AppMenu.go.items.filter { !replaced.contains($0.action) }.compactMap(row) + rows(.go)),
            ("Window", rows(.window)),
            ("Tools", rows(.tools)),
        ]
        return sections.compactMap { title, rows in
            var seen = Set<ShortcutRow>()
            let unique = rows.filter { seen.insert($0).inserted }
            return unique.isEmpty ? nil : ShortcutSection(title: title, rows: unique)
        }
    }
}

/// The contact route in Help (a mailto link, nothing sent by the app). One constant; while it is
/// empty the Contact item is hidden everywhere (`url` is nil).
public enum HelpContact {
    /// An email address, or an https link.
    public static let address = "hello@trybetternotes.com"

    /// What Contact opens: a mailto link with `subject` for an address, the link itself for an https URL, nil (Contact
    /// hidden) when `address` is empty or neither.
    public static func url(address: String = address, subject: String? = nil) -> URL? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !a.contains(where: \.isWhitespace) else { return nil }
        if a.lowercased().hasPrefix("https://") { return URL(string: a) }
        guard a.contains("@"), !a.contains("/"), !a.contains(":") else { return nil }
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = a
        if let subject, !subject.isEmpty { c.queryItems = [URLQueryItem(name: "subject", value: subject)] }
        return c.url
    }

    /// The row's label: "Email hello@...", or "Contact Us" for a link.
    public static func label(address: String = address) -> String {
        url(address: address)?.scheme == "mailto" ? "Email \(address)" : "Contact Us"
    }
}

/// What's New, shown from Help only (nothing pops up by itself). Notes per version, newest first; the app shows the
/// running version's notes, or the newest when the running version has none.
public enum WhatsNew {
    public struct Note: Sendable, Hashable {
        public let text: String
        /// The devices the note is about; nil for every device.
        public let devices: Set<HelpGuide.Device>?

        init(_ text: String, only devices: Set<HelpGuide.Device>? = nil) {
            self.text = text
            self.devices = devices
        }
    }

    public struct Release: Sendable, Hashable {
        public let version: String
        public let notes: [Note]
    }

    /// Written from the merged pull requests after 1.0.0, only what a user notices.
    public static let releases: [Release] = [
        Release(version: "1.1.0", notes: [
            Note("Betternotes now runs on iPhone: write Documents and Markdown notes, scan pages, and read your notebooks.", only: [.phone]),
            Note("Betternotes now runs on the Mac, with the same library through iCloud.", only: [.mac]),
            Note("Markdown Notes: plain .md files with live formatting, tables, callouts, links between notes and backlinks."),
            Note("Open an Obsidian vault, or any folder of Markdown files, and work on its notes where they are."),
            Note("Documents have comments, suggested edits, version history, headers and footers, and page numbers. Word files keep their comments and tracked changes."),
            Note("Share text, links, pictures and files from other apps to Betternotes.", only: [.pad, .phone]),
            Note("Scanned pages can be searched.", only: [.pad, .phone]),
            Note("A full menu bar with keyboard shortcuts, a folder tree in the library, and drag and drop with Finder.", only: [.mac]),
            Note("Notebooks and whiteboards open here to read, and New makes a Document.", only: [.mac, .phone]),
            Note("Quick Note from Control Center and Shortcuts, and Append to Note.", only: [.pad, .phone]),
            Note("Tags across the library, and Recents."),
            Note("Spotlight finds your notes, and a search result opens at the match."),
            Note("Files and Quick Look show a notebook's first page."),
            Note("Templates for typed notes, Print, and text size and fonts for Documents and Markdown notes."),
        ]),
    ]

    /// The notes for `version` on `device`, or the newest release's when `version` has none.
    public static func release(for version: String, device: HelpGuide.Device) -> Release? {
        guard let r = releases.first(where: { $0.version == version }) ?? releases.first else { return nil }
        return Release(version: r.version, notes: r.notes.filter { $0.devices?.contains(device) ?? true })
    }
}
