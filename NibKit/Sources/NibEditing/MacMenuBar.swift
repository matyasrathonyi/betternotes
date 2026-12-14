/// The document command table (shared with the iPad): everything the open tab can do, with its name, icon and key, in
/// the menus (File, Edit, Format, View, Go, Window, Tools). One table for the Mac menu bar, the iPad's menu bar and
/// keyboard (an iPad with a hardware keyboard gets the same keys), and the Command Palette. Pure data, unit tested;
/// `App/System/MacMenuBar.swift` builds the UIKit menus from it and the responder chain runs and validates each
/// command: the active tab's editor (notebook, whiteboard, text document or Markdown note) answers the ones it can do,
/// the rest are dimmed. The library's commands (New Notebook, Import, Go > Library...) stay in `AppMenu`.
///
/// To add a command: a case, an item in `groups(_:)`, its `symbol`, and the editor's handler for it
/// (`MacMenuCommandHandling`).
public enum MacMenuBar {
    public enum Command: String, CaseIterable, Sendable {
        // File
        case open, newPage, closeTab, closeAllTabs, closeWindow, versionHistory
        case exportPDF, exportPDFWithSuggestions, exportWord, exportMarkdown
        // Edit
        case duplicate, addComment, acceptAllSuggestions, rejectAllSuggestions
        // Edit, typed notes: a picture from a file into the note at the caret.
        case insertPicture
        // Format, text documents
        case paragraph, title, subtitle, heading1, heading2, heading3, bulletList, numberedList, checkList, toggleList, codeBlock
        case bold, italic, underline, strikethrough, inlineCode, highlight, link
        case alignLeft, alignCenter, alignRight, justify, indent, outdent, biggerText, smallerText
        case insertTable, addTableRow, addTableColumn, deleteTableRow, deleteTableColumn, repeatTableHeader
        // View
        case zoomIn, zoomOut, actualSize, zoomToFit, toggleSidebar, showComments
        // Notebooks on the Mac: the page grid for arranging pages (PROPOSAL Mac row 6).
        case pageGrid
        case modeEditing, modeSuggesting, modeViewing, pageless
        // Go
        case jumpToPage, firstPage, previousPage, nextPage, lastPage
        // Go, Markdown notes: back and forward through the notes visited by following links.
        case back, forward
        // Window
        case previousTab, nextTab, tab1, tab2, tab3, tab4, tab5, tab6, tab7, tab8
        // Tools, notebooks. The ink tools are only where there is ink input (the iPad; `InkInputPolicy.offered`).
        case pen, pencil, highlighter, tape, drawShape, writingTools, eraser
        case lasso, text, image, stickyNote, shapes

        /// Cmd-1 to Cmd-8: the tab at this index.
        public var tabIndex: Int? {
            switch self {
            case .tab1: 0
            case .tab2: 1
            case .tab3: 2
            case .tab4: 3
            case .tab5: 4
            case .tab6: 5
            case .tab7: 6
            case .tab8: 7
            default: nil
            }
        }

        /// The notebook editor's own shortcut action for this command, when it has one.
        public var editorAction: EditorShortcut.Action? {
            switch self {
            case .newPage: .newPage
            case .closeTab: .closeNotebook
            case .closeAllTabs: .closeAllTabs
            case .zoomIn: .zoomIn
            case .zoomOut: .zoomOut
            case .actualSize: .actualSize
            case .zoomToFit: .zoomToFit
            case .toggleSidebar: .toggleSidebar
            case .firstPage: .firstPage
            case .previousPage: .previousPage
            case .nextPage: .nextPage
            case .lastPage: .lastPage
            case .link: .link
            case .previousTab: .previousTab
            case .nextTab: .nextTab
            case .tab1: .tab1
            case .tab2: .tab2
            case .tab3: .tab3
            case .tab4: .tab4
            case .tab5: .tab5
            case .tab6: .tab6
            case .tab7: .tab7
            case .tab8: .tab8
            case .pen: .pen
            case .pencil: .pencil
            case .highlighter: .highlighter
            case .tape: .tape
            case .drawShape: .drawShape
            case .writingTools: .writingTools
            case .eraser: .eraser
            case .lasso: .lasso
            case .text: .text
            case .image: .image
            case .stickyNote: .stickyNote
            case .shapes: .shapes
            default: nil
            }
        }

        /// The action a command's menu item sends when it is not `nibMenu_<command>:` (File > Open goes to the
        /// library page or the app delegate, which are not command handlers).
        public var selectorName: String? { self == .open ? "nibOpenFiles:" : nil }

        /// The icon (an SF Symbol name), shown in the Command Palette.
        public var symbol: String {
            switch self {
            case .open: "folder"
            case .newPage: "doc.badge.plus"
            case .closeTab: "xmark"
            case .closeAllTabs: "xmark.square"
            case .closeWindow: "macwindow"
            case .versionHistory: "clock.arrow.circlepath"
            case .exportPDF, .exportPDFWithSuggestions: "doc.richtext"
            case .exportWord: "doc.text"
            case .exportMarkdown: "doc.plaintext"
            case .duplicate: "plus.square.on.square"
            case .addComment: "text.bubble"
            case .acceptAllSuggestions: "checkmark.circle"
            case .rejectAllSuggestions: "xmark.circle"
            case .paragraph: "text.alignleft"
            case .title, .subtitle: "textformat.size"
            case .heading1: "1.square"
            case .heading2: "2.square"
            case .heading3: "3.square"
            case .bulletList: "list.bullet"
            case .numberedList: "list.number"
            case .checkList: "checklist"
            case .toggleList: "chevron.right.square"
            case .codeBlock: "curlybraces"
            case .bold: "bold"
            case .italic: "italic"
            case .underline: "underline"
            case .strikethrough: "strikethrough"
            case .inlineCode: "chevron.left.forwardslash.chevron.right"
            case .highlight: "highlighter"
            case .link: "link"
            case .alignLeft: "text.alignleft"
            case .alignCenter: "text.aligncenter"
            case .alignRight: "text.alignright"
            case .justify: "text.justify"
            case .indent: "increase.indent"
            case .outdent: "decrease.indent"
            case .biggerText: "textformat.size.larger"
            case .smallerText: "textformat.size.smaller"
            case .insertTable, .addTableRow, .addTableColumn, .deleteTableRow, .deleteTableColumn, .repeatTableHeader:
                "tablecells"
            case .zoomIn: "plus.magnifyingglass"
            case .zoomOut: "minus.magnifyingglass"
            case .actualSize: "1.magnifyingglass"
            case .zoomToFit: "arrow.up.left.and.arrow.down.right"
            case .toggleSidebar: "sidebar.left"
            case .pageGrid: "square.grid.3x3"
            case .showComments: "text.bubble"
            case .modeEditing: "pencil"
            case .modeSuggesting: "pencil.and.list.clipboard"
            case .modeViewing: "eye"
            case .pageless: "doc"
            case .jumpToPage: "arrow.turn.down.right"
            case .firstPage: "arrow.up.to.line"
            case .previousPage: "arrow.up"
            case .nextPage: "arrow.down"
            case .lastPage: "arrow.down.to.line"
            case .back: "chevron.left"
            case .forward: "chevron.right"
            case .previousTab: "chevron.left.square"
            case .nextTab: "chevron.right.square"
            case .tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8: "square.on.square"
            case .pen: "pencil.tip"
            case .pencil: "pencil"
            case .highlighter: "highlighter"
            case .tape: "rectangle.dashed"
            case .drawShape: "scribble"
            case .writingTools: "pencil.and.scribble"
            case .eraser: "eraser"
            case .lasso: "lasso"
            case .text: "textformat"
            case .image: "photo"
            case .insertPicture: "photo.badge.plus"
            case .stickyNote: "note.text"
            case .shapes: "square.on.circle"
            }
        }
    }

    public struct Key: Sendable, Hashable {
        /// As in `EditorShortcut.input`: a lowercase letter or character, `"\t"`, or an `EditorShortcut.Key` name.
        public let input: String
        public let modifiers: EditorShortcut.Modifiers

        public init(_ input: String, _ modifiers: EditorShortcut.Modifiers) {
            self.input = input
            self.modifiers = modifiers
        }

        /// The key as people read it (`⇧⌘]`).
        public var label: String { EditorShortcut(.undo, input, modifiers, "").keyLabel }
    }

    public struct Item: Sendable, Hashable, Identifiable {
        public let command: Command
        public let title: String
        /// The key the menu binds and shows. Nil for commands whose key has no Command modifier (Home, Page Down,
        /// single letters): a menu key would take them from text fields, so the editor's own key command keeps them.
        /// Also nil where the library's menu owns the same key (Shift-Command-L, E, N): the editor's key command
        /// keeps those too.
        public let key: Key?
        /// More keys for the same command, not shown (Safari's Control-Tab next to Shift-Command-]).
        public let alternates: [Key]
        public var id: Command { command }

        init(_ command: Command, _ title: String, _ key: Key? = nil, alternates: [Key] = []) {
            self.command = command
            self.title = title
            self.key = key
            self.alternates = alternates
        }
    }

    /// Items shown together between separators; with a title they are a submenu.
    public struct Group: Sendable, Hashable {
        public let title: String?
        public let items: [Item]

        init(_ title: String, _ items: [Item]) {
            self.title = title
            self.items = items
        }

        init(_ items: [Item]) {
            self.title = nil
            self.items = items
        }

        init(title: String?, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    /// Where a block of document commands goes. File, Edit, View and Go add to the app's menus of that name; Format
    /// and Window are their own (Format between Edit and View).
    public enum Menu: String, Sendable, CaseIterable {
        case file, edit, format, view, go, window, tools
    }

    private static let cmd: EditorShortcut.Modifiers = .command
    private static let cmdShift: EditorShortcut.Modifiers = [.command, .shift]
    private static let cmdOption: EditorShortcut.Modifiers = [.command, .option]

    public static func groups(_ menu: Menu) -> [Group] {
        switch menu {
        case .file:
            // New Page keeps its key in the editor: Shift-Command-N is the library's New Folder.
            [Group([Item(.newPage, "New Page")]),
             // Text documents.
             Group([Item(.versionHistory, "Version History\u{2026}")]),
             // Text documents: each format straight to a folder through the save panel. File > Export... (Shift-
             // Command-E) stays the PDF it was.
             Group("Export As", [Item(.exportPDF, "PDF\u{2026}"),
                                 Item(.exportPDFWithSuggestions, "PDF with Suggestions\u{2026}"),
                                 Item(.exportWord, "Word\u{2026}"),
                                 Item(.exportMarkdown, "Markdown\u{2026}")]),
             Group([Item(.closeTab, "Close Tab", Key("w", cmd)),
                    Item(.closeAllTabs, "Close All Tabs", Key("w", cmdOption)),
                    Item(.closeWindow, "Close Window", Key("w", cmdShift))])]
        case .edit:
            [Group([Item(.duplicate, "Duplicate", Key("d", cmd))]),
             // Typed notes: a picture file into the note at the caret (paste and drop work too).
             Group([Item(.insertPicture, "Insert Picture\u{2026}")]),
             // Text documents: the key for a comment on the selected text.
             Group([Item(.addComment, "Add Comment", Key("m", cmdOption)),
                    Item(.acceptAllSuggestions, "Accept All Suggestions"),
                    Item(.rejectAllSuggestions, "Reject All Suggestions")])]
        case .format:
            [Group("Paragraph Style", [
                // Named styles and keys: Normal Text, Title, Subtitle, Headings 1 to 3.
                Item(.paragraph, "Normal Text", Key("0", cmdOption)),
                Item(.title, "Title"),
                Item(.subtitle, "Subtitle"),
                Item(.heading1, "Heading 1", Key("1", cmdOption)),
                Item(.heading2, "Heading 2", Key("2", cmdOption)),
                Item(.heading3, "Heading 3", Key("3", cmdOption)),
                Item(.bulletList, "Bulleted List", Key("4", cmdOption)),
                Item(.numberedList, "Numbered List", Key("5", cmdOption)),
                Item(.checkList, "Checklist", Key("6", cmdOption)),
                Item(.toggleList, "Toggle List", Key("7", cmdOption)),
                Item(.codeBlock, "Code Block", Key("8", cmdOption))]),
             Group("Font", [
                Item(.bold, "Bold", Key("b", cmd)),
                Item(.italic, "Italic", Key("i", cmd)),
                Item(.underline, "Underline", Key("u", cmd)),
                Item(.strikethrough, "Strikethrough"),
                Item(.inlineCode, "Inline Code", Key("e", cmd)),
                Item(.highlight, "Highlight", Key("h", cmdShift)),
                // The notebook editor's Link key too (text boxes): the same command in both.
                Item(.link, "Link\u{2026}", Key("k", cmd)),
                Item(.biggerText, "Bigger", Key(".", cmdShift)),
                Item(.smallerText, "Smaller", Key(",", cmdShift))]),
             // Shift-Command-L and E are Go > Library and File > Export: the text document's own keys keep them.
             Group("Text", [
                Item(.alignLeft, "Align Left"),
                Item(.alignCenter, "Center"),
                Item(.alignRight, "Align Right", Key("r", cmdShift)),
                Item(.justify, "Justify", Key("j", cmdShift)),
                Item(.indent, "Increase Indent", Key("]", cmd)),
                Item(.outdent, "Decrease Indent", Key("[", cmd))]),
             // The row and column commands act on the table cell being typed in (also its long-press menu).
             Group("Table", [Item(.insertTable, "Insert Table", Key("t", cmdOption)),
                             Item(.addTableRow, "Add Row"),
                             Item(.addTableColumn, "Add Column"),
                             Item(.deleteTableRow, "Delete Row"),
                             Item(.deleteTableColumn, "Delete Column"),
                             Item(.repeatTableHeader, "Repeat Header Row")])]
        case .view:
            [Group([Item(.zoomIn, "Zoom In", Key("+", cmd), alternates: [Key("=", cmd)]),
                    Item(.zoomOut, "Zoom Out", Key("-", cmd)),
                    Item(.actualSize, "Actual Size", Key("0", cmd)),
                    Item(.zoomToFit, "Zoom to Fit", Key("9", cmd))]),
             // Control-Command-S is also the library's sidebar key (its own key command): listed here, bound there.
             // Page Grid: notebooks on the Mac (`InkInputPolicy.offered` leaves it out where there is ink input).
             Group([Item(.toggleSidebar, "Show Sidebar"), Item(.showComments, "Show Comments"),
                    Item(.pageGrid, "Page Grid", Key("g", [.command, .control]))]),
             // Text documents: editing modes.
             Group("Mode", [Item(.modeEditing, "Editing"), Item(.modeSuggesting, "Suggesting"), Item(.modeViewing, "Viewing")]),
             // Text documents: Pageless, checked while the document is pageless. No key.
             Group([Item(.pageless, "Pageless")])]
        case .go:
            [Group([Item(.jumpToPage, "Jump to Page\u{2026}", Key("g", cmdOption))]),
             Group([Item(.firstPage, "First Page"), Item(.previousPage, "Previous Page"),
                    Item(.nextPage, "Next Page"), Item(.lastPage, "Last Page")]),
             // Markdown notes: back and forward through followed links.
             Group([Item(.back, "Back", Key(EditorShortcut.Key.left, cmdOption)),
                    Item(.forward, "Forward", Key(EditorShortcut.Key.right, cmdOption))])]
        case .window:
            [Group([Item(.previousTab, "Show Previous Tab", Key("[", cmdShift), alternates: [Key("\t", [.control, .shift])]),
                    Item(.nextTab, "Show Next Tab", Key("]", cmdShift), alternates: [Key("\t", .control)])]),
             Group([Item(.tab1, "Tab 1", Key("1", cmd)), Item(.tab2, "Tab 2", Key("2", cmd)),
                    Item(.tab3, "Tab 3", Key("3", cmd)), Item(.tab4, "Tab 4", Key("4", cmd)),
                    Item(.tab5, "Tab 5", Key("5", cmd)), Item(.tab6, "Tab 6", Key("6", cmd)),
                    Item(.tab7, "Tab 7", Key("7", cmd)), Item(.tab8, "Tab 8", Key("8", cmd))])]
        case .tools:
            // The notebook's tools: single-letter keys stay with the editor. The ink tools only where there is ink
            // input (`InkInputPolicy.offered`: the Mac lists Lasso and the object tools).
            [Group([Item(.pen, "Pen"), Item(.pencil, "Pencil"), Item(.highlighter, "Highlighter"), Item(.tape, "Tape"),
                    Item(.drawShape, "Draw Shape"), Item(.writingTools, "Writing Tools")]),
             Group([Item(.eraser, "Eraser"), Item(.lasso, "Lasso")]),
             Group([Item(.text, "Text"), Item(.image, "Image\u{2026}"), Item(.stickyNote, "Sticky Note"),
                    Item(.shapes, "Shapes")])]
        }
    }

    /// `AppMenu` items the Mac menu bar leaves out because a document command here replaces them (the editor's
    /// Jump to Page and sidebar went through the focused SwiftUI value, which the UIKit editor never set).
    public static let replacedAppActions: Set<AppMenu.Action> = [.jumpToPage, .toggleSidebar]

    /// File > Open (Command-O), placed after the library's New Folder (`AppMenu`), not in a group of its own.
    public static let openItem = Item(.open, "Open\u{2026}", Key("o", cmd))

    public static var allItems: [Item] { [openItem] + Menu.allCases.flatMap { groups($0).flatMap(\.items) } }

    /// Keys iPadOS keeps for itself or for its own menus (Apple's "Learn iPad keyboard shortcuts", iPadOS 26: system
    /// commands, window management and the screenshots; the Globe keys are not listed, the app cannot bind them).
    /// The table binds none of them except Command-W: there, as on the Mac, the app's File menu replaces the
    /// system's Close with Close Tab (Close Window moves to Shift-Command-W).
    public static let iPadSystemKeys: [Key] = [Key(" ", cmd), Key("\t", cmd), Key("3", cmdShift), Key("4", cmdShift),
                                               Key("m", cmd), Key("w", cmd), Key("h", cmd)]

    /// The table's keys that iPadOS takes first, so the iPad has the menu item without its key: none today.
    public static var iPadExceptions: [Key] {
        boundKeys.filter { iPadSystemKeys.contains($0) && $0 != Key("w", cmd) }
    }

    /// Every key the document menus bind, shown and alternate.
    public static var boundKeys: [Key] { allItems.flatMap { ($0.key.map { [$0] } ?? []) + $0.alternates } }
}
