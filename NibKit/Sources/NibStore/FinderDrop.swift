import Foundation
import NibFormat
import UniformTypeIdentifiers

/// Files dragged from Finder onto the Mac library (`LibraryFinder` in the app): what each one becomes, and whether a
/// drag is taken at all while it is still over the window (a drag nothing in can be imported shows the no-drop
/// cursor instead of an alert after the drop).
public enum FinderDrop {
    public enum Kind: Equatable, Sendable {
        /// A plain folder: a new library folder with what it holds.
        case folder
        /// Markdown or plain text: a Markdown note (the file as it is, a `.txt` renamed to `.md`).
        case markdownNote
        /// What File > Import takes: PDF, images, Betternotes notebooks, notebooks for the import, Word.
        case importable
        case unsupported
    }

    /// Extensions that become Markdown notes.
    public static let markdownNoteExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]

    /// What a dropped file becomes, by its name and whether it is a folder or a package (a folder macOS shows as one
    /// file, like a Betternotes notebook).
    public static func kind(fileName: String, isDirectory: Bool, isPackage: Bool) -> Kind {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == NibFormat.packageExtension { return .importable }
        if isDirectory { return isPackage ? .unsupported : .folder }
        if markdownNoteExtensions.contains(ext) { return .markdownNote }
        // No ZIPs: a backup imports from Settings, and Office files and EPUBs are ZIPs too.
        if ["docx", "goodnotes"].contains(ext) { return .importable }
        guard let type = UTType(filenameExtension: ext) else { return .unsupported }
        if type.conforms(to: .pdf) || type.conforms(to: .image) { return .importable }
        return .unsupported
    }

    /// Types that say what a dragged file is, as Finder lists them for a drag: the ones above.
    static let supportedTypes: [UTType] = [.pdf, .image, .folder]

    /// Types matched by name (an app's own type is unknown to a process that does not declare it), and exactly these
    /// text types (not everything that is plain text, such as source code).
    static let supportedIdentifiers: Set<String> = [
        "org.openxmlformats.wordprocessingml.document", "com.matyasrathonyi.nib.notebook",
        "com.goodnotesapp.goodnotes.v5", "public.plain-text", "net.daringfireball.markdown", "public.markdown",
    ]

    /// Types that say nothing about what the file is.
    static let genericTypes: Set<String> = [
        UTType.fileURL.identifier, UTType.url.identifier, UTType.data.identifier, UTType.item.identifier,
        UTType.content.identifier, UTType.utf8PlainText.identifier,
    ]

    /// One dragged item's registered types: true when it can be imported, false when its types say it cannot,
    /// nil when they say nothing (only a file URL): the drop decides. `fileName` (the drag's suggested name), when it
    /// names a file that imports, wins over its types (a `.md` another app gave its own type).
    public static func accepts(typeIdentifiers: [String], fileName: String? = nil) -> Bool? {
        if let fileName, !(fileName as NSString).pathExtension.isEmpty,
           kind(fileName: fileName, isDirectory: false, isPackage: false) != .unsupported {
            return true
        }
        var concrete = false
        for id in typeIdentifiers {
            if supportedIdentifiers.contains(id) { return true }
            if id.hasPrefix("dyn.") || genericTypes.contains(id) { continue }
            guard let type = UTType(id) else { continue }
            if supportedTypes.contains(where: { type.conforms(to: $0) }) {
                // A package type conforms to neither folder nor the file types above, unless it is a notebook.
                return true
            }
            concrete = true
        }
        return concrete ? false : nil
    }

    /// A whole drag: taken unless every item is known not to import.
    public static func accepts(items: [[String]]) -> Bool {
        accepts(named: items.map { ($0, nil) })
    }

    /// The same with each item's suggested file name.
    public static func accepts(named items: [(types: [String], fileName: String?)]) -> Bool {
        guard !items.isEmpty else { return false }
        return items.contains { accepts(typeIdentifiers: $0.types, fileName: $0.fileName) != false }
    }
}
