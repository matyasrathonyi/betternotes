import Foundation
import NibFormat

/// Folder look changes after creation: colour and icon.
///
/// Both live in the folder's hidden `.nibfolder.json` (`rgba`, `icon`), which moves and syncs with the
/// folder. Writes merge into the existing JSON, so a key one build does not know is kept.
extension LibraryStore {
    /// Sets a folder's colour.
    func setFolderColor(_ item: LibraryItem, to rgba: RGBA) async {
        guard item.isFolder else { return }
        guard (try? FolderIcon.merge(["rgba": rgba.hex], into: item.url)) != nil else { return }
        await reload()
    }

    /// Sets a folder's icon: an SF Symbol name from `FolderIcon.symbols`, an emoji, or nil for none.
    func setFolderIcon(_ item: LibraryItem, to icon: String?) async {
        guard item.isFolder else { return }
        guard (try? FolderIcon.merge(["icon": icon.map { $0 as Any } ?? NSNull()], into: item.url)) != nil else { return }
        await reload()
    }

}

/// Folder icons: a 7 x 3 grid of SF Symbols (the last cell is None), or any
/// emoji. Stored as the symbol name or the emoji itself.
nonisolated enum FolderIcon {
    static let none = "none"

    /// Grid order: apple, atom, book, briefcase, calculator, bar chart, code; settings, building,
    /// banknote, beaker, graduation, scales, music note; moon and stars, file, palette, smile, compass,
    /// globe, then None.
    static let symbols = ["apple.logo", "atom", "book", "briefcase", "plusminus.circle", "chart.bar",
                          "chevron.left.forwardslash.chevron.right",
                          "gearshape", "building.2", "banknote", "flask", "graduationcap", "scalemass", "music.note",
                          "moon.stars", "doc", "paintpalette", "face.smiling", "safari", "globe"]

    static func isSymbol(_ icon: String) -> Bool { symbols.contains(icon) }

    /// A single emoji (one grapheme that renders as emoji), for the emoji field.
    static func isEmoji(_ s: String) -> Bool {
        guard s.count == 1, let c = s.first else { return false }
        return c.unicodeScalars.contains { $0.properties.isEmojiPresentation }
            || (c.unicodeScalars.count > 1 && c.unicodeScalars.first?.properties.isEmoji == true)
    }

    /// The stored icon, or nil (tiny metadata read, like `FolderStyle.read`).
    static func read(_ folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: FolderStyle.fileName)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let icon = object["icon"] as? String, icon != none, !icon.isEmpty else { return nil }
        return isSymbol(icon) || isEmoji(icon) ? icon : nil
    }

    /// Merges `values` into the folder's `.nibfolder.json` (NSNull removes a key). Atomic write.
    static func merge(_ values: [String: Any], into folder: URL) throws {
        let url = folder.appending(path: FolderStyle.fileName)
        var object = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        for (k, v) in values {
            if v is NSNull { object[k] = nil } else { object[k] = v }
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: url, options: .atomic)
    }
}
