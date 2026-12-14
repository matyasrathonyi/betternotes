import Foundation

/// What a `.nibnote` package holds (FORMAT.md section 9): the manifest's optional `kind`.
public enum DocumentKind: OpenStringEnum {
    case notebook
    case whiteboard
    case textDocument
    /// A study set (FORMAT.md section 13).
    case studySet
    /// A plain `.md` file in the library, edited as Markdown source (no package, no manifest).
    case markdown
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "notebook": self = .notebook
        case "whiteboard": self = .whiteboard
        case "textDocument": self = .textDocument
        case "studySet": self = .studySet
        case "markdown": self = .markdown
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .notebook: "notebook"
        case .whiteboard: "whiteboard"
        case .textDocument: "textDocument"
        case .studySet: "studySet"
        case .markdown: "markdown"
        case .other(let s): s
        }
    }

    /// Folder whose presence marks the kind when the manifest cannot be read yet (iCloud placeholder).
    public static let whiteboardFolder = "boards"
    public static let textFolder = "text"
    public static let studySetFolder = "cards"
}

extension Manifest {
    /// The document kind (absent means notebook). Kept in `extra`, so the notebook writer, which does
    /// not know the field, writes it back unchanged.
    public var kind: DocumentKind {
        get {
            if case .string(let s)? = extra["kind"] { return DocumentKind(rawValue: s) }
            return .notebook
        }
        set {
            if newValue == .notebook { extra["kind"] = nil } else { extra["kind"] = .string(newValue.rawValue) }
        }
    }
}

extension DocumentKind {
    /// The kind of the package at `url`: a Markdown note by its extension, else the manifest's `kind` when it is
    /// readable, else the marker folder. Reads one small file; callers off the main thread or for a local file only.
    public static func of(package url: URL) -> DocumentKind {
        if NibFormat.isMarkdown(url) { return .markdown }
        if let data = try? PackageFiles.read(url.appending(path: NibFormat.manifestFileName)),
           let m = try? NibJSON.decode(Manifest.self, from: data) {
            return m.kind
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appending(path: whiteboardFolder).path) { return .whiteboard }
        if fm.fileExists(atPath: url.appending(path: textFolder).path) { return .textDocument }
        if fm.fileExists(atPath: url.appending(path: studySetFolder).path) { return .studySet }
        return .notebook
    }
}
