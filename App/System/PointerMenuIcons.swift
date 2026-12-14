import UIKit

/// Icons for menu rows that come without one (`PointerMenuItem.items(from:)` with a `UIMenu` whose actions have no
/// image; the system Mac menu shows none anyway). Keyed by the row's title, the symbols the iPad panels and the slash
/// menu use for the same action where there is one (`NibIcon` names, else SF Symbols).
enum PointerMenuIcons {
    static func symbol(for title: String) -> String? {
        if let s = byTitle[title] { return s }
        let plain = title.replacingOccurrences(of: "\u{2026}", with: "").replacingOccurrences(of: "...", with: "")
        return byTitle[plain]
    }

    static let byTitle: [String: String] = [
        // Text styles (the slash menu's)
        "Paragraph": "text.alignleft", "Body": "text.alignleft", "Heading 1": "heading1", "Heading 2": "heading2",
        "Heading 3": "heading3", "Quote": "quote.opening", "Code": "chevron.left.forwardslash.chevron.right",
        "Code Block": "chevron.left.forwardslash.chevron.right", "Bullet List": "list.bullet", "Bulleted List": "list.bullet",
        "Numbered List": "list.number", "Toggle List": "toggleList", "Check List": "checklist", "Checklist": "checklist",
        "Table": "tablecells", "Insert Table": "tablecells", "Divider": "divider", "Page Break": "page",
        "Table of Content": "list.bullet.rectangle", "Table of Contents": "list.bullet.rectangle", "Columns": "rectangle.split.3x1",
        "Block Equation": "function", "Inline Equation": "x.squareroot", "Date": "calendar",
        "Bold": "bold", "Italic": "italic", "Underline": "underline", "Strikethrough": "strikethrough",
        "Highlight": "highlighter", "Text Colour": "paintpalette", "Text Color": "paintpalette",
        "Increase Indent": "increase.indent", "Decrease Indent": "decrease.indent", "Indent": "increase.indent",
        "Outdent": "decrease.indent", "Align Left": "text.alignleft", "Align Center": "text.aligncenter",
        "Align Centre": "text.aligncenter", "Align Right": "text.alignright", "Justify": "text.justify",
        "Font": "textformat", "Text Size": "textformat.size", "Line Spacing": "arrow.up.and.down.text.horizontal",
        // Editing
        "Cut": "scissors", "Copy": "doc.on.doc", "Paste": "doc.on.clipboard", "Duplicate": "duplicate", "Delete": "trash",
        "Remove": "minus.circle", "Rename": "pencil", "Edit": "pencil", "Select": "checkmark.circle", "Select All": "checkmark.circle",
        "Undo": "arrow.uturn.backward", "Redo": "arrow.uturn.forward", "Add Link": "link", "Link": "link", "Comment": "text.bubble",
        "Add Comment": "text.bubble", "Lock": "lock", "Remove Lock": "lock.open", "Unlock": "lock.open",
        "Start Typing": "text.cursor", "Zoom": "arrow.up.left.and.arrow.down.right",
        // Moving and order
        "Move Up": "arrow.up", "Move Down": "arrow.down", "Move Left": "arrow.left", "Move Right": "arrow.right",
        "Move Tab Left": "arrow.left", "Move Tab Right": "arrow.right", "Move to Folder": "move", "Move to": "move",
        "Move": "move", "Bring to Front": "square.3.layers.3d.top.filled", "Send to Back": "square.3.layers.3d.bottom.filled",
        // Tables
        "Add Row Above": "arrow.up.to.line", "Add Row Below": "arrow.down.to.line", "Add Column Left": "arrow.left.to.line",
        "Add Column Right": "arrow.right.to.line", "Delete Row": "minus.square", "Delete Column": "minus.square",
        "Delete Table": "trash", "Insert Row Above": "arrow.up.to.line", "Insert Row Below": "arrow.down.to.line",
        "Insert Column Left": "arrow.left.to.line", "Insert Column Right": "arrow.right.to.line",
        // Documents and windows
        "Close Tab": "xmark", "Close": "xmark", "Close Other Tabs": "xmark.square", "Close All Tabs": "xmark.square",
        "Open in New Window": "macwindow.badge.plus", "New Window": "macwindow.badge.plus", "Open": "arrow.up.right.square",
        "Send a Copy": "square.and.arrow.up", "Share": "square.and.arrow.up", "Export": "square.and.arrow.up",
        "Export as PDF": "square.and.arrow.up", "Print": "printer", "Present": "presenter", "Presentation": "presenter",
        "Settings": "sliders", "Editor Settings": "sliders", "About Betternotes": "info.circle", "Trash Bin": "trash",
        "Move to Trash": "trash", "Restore": "restore", "Put Back": "restore", "Delete Permanently": "trash",
        "Delete Immediately": "trash", "Empty Trash": "trash", "Bookmark": "bookmark", "Remove Bookmark": "bookmark.slash",
        "Word Count": "character.textbox", "Find": "search", "Search": "search", "Versions": "snapshots",
        "Page Setup": "page", "Template": "template", "Templates": "template", "Change Template": "template",
        "Rotate Left": "rotate.left", "Rotate Right": "rotate.right", "Crop": "crop",
        // Pages
        "Add Page": "addPage", "Add Page Before": "addPage", "Add Page After": "addPage", "New Page": "addPage",
        "Insert Page": "addPage", "Page": "page", "Pages": "page", "Clear Page": "xmark.rectangle.portrait",
        "Copy Page": "doc.on.doc", "Duplicate Page": "duplicate", "Delete Page": "trash", "Go to Page": "arrow.right.square",
        // Insert sources
        "Photos": "image", "Photo Library": "image", "Image": "image", "Images": "image", "Files": "folder",
        "Import from Files": "square.and.arrow.down", "Import": "square.and.arrow.down", "Camera": "camera",
        "Take Photo": "camera", "Scan Document": "doc.viewfinder", "Scan Documents": "doc.viewfinder", "Sticker": "sticker",
        "Stickers": "sticker", "Sticky Note": "stickyNote", "Text Box": "text", "Text": "text", "Shape": "shapes",
        "Shapes": "shapes", "Audio": "audio", "Record Audio": "record", "Recording": "record", "Tape": "tape",
        // Views and modes
        "Grid": "square.grid.2x2", "List": "list.bullet", "Thumbnails": "square.grid.2x2", "Outline": "list.bullet.indent",
        "Bookmarks": "bookmark", "Bookmarks Only": "bookmark", "All Pages": "page", "Editing": "editingMode",
        "Suggesting": "checkmark.bubble", "Viewing": "eye", "Reading": "eye", "Auto Detect": "sparkles",
        "Zoom In": "plus.magnifyingglass", "Zoom Out": "minus.magnifyingglass", "Fit": "arrow.down.right.and.arrow.up.left",
        "Zoom to Fit": "arrow.down.right.and.arrow.up.left", "Actual Size": "1.magnifyingglass",
        "Search Handwriting": "handwriting", "Left": "sidebar.left", "Right": "sidebar.right",
        // Sorting
        "Name": "textformat", "Title": "textformat", "Date Edited": "calendar", "Normal text": "text.alignleft", "Zoom to Fit Content": "arrow.up.left.and.arrow.down.right", "Zoom to 100%": "1.magnifyingglass", "Add Row": "plus", "Add Column": "plus", "Repeat Header Row": "tablecells", "Subtitle": "textformat.size.smaller", "Date Modified": "calendar", "Date Created": "calendar",
        "Last Modified": "calendar", "Date Deleted": "calendar", "Kind": "doc", "Type": "doc", "Size": "textformat.size",
        "Newest First": "arrow.down", "Oldest First": "arrow.up", "Ascending": "arrow.up", "Descending": "arrow.down",
        "Shuffle": "shuffle", "Study": "studyset", "Reset": "arrow.counterclockwise", "Reset Progress": "arrow.counterclockwise",
        "Export as CSV": "tablecells", "Accept": "checkmark", "Reject": "xmark", "Accept All": "checkmark.circle",
        "Reject All": "xmark.circle", "Resolve": "checkmark.circle", "Reply": "arrowshape.turn.up.left",
    ]
}

extension PointerMenuItem {
    /// Rows without an icon get one from `PointerMenuIcons` (by title), so every row of the app's menus has one.
    func withFallbackIcon() -> PointerMenuItem {
        guard image == nil else { return self }
        switch kind {
        case .action, .submenu:
            var copy = self
            copy.image = PointerMenuIcons.symbol(for: title).flatMap(PointerMenu.icon)
            return copy
        default: return self
        }
    }
}
