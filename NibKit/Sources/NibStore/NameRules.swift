import Foundation
import NibFormat

/// File names for new notebooks and folders.
public enum NameRules {
    /// A title made safe as a file name: `/` and `:` become `-`, control characters go,
    /// leading dots go, whitespace is trimmed, at most 200 characters and `maxLength` units on disk (APFS takes 255
    /// UTF-16 units of the decomposed name; the rest is room for ` (abcd)`, ` 2` and the extension). Empty becomes
    /// "Untitled".
    public static func sanitize(_ title: String) -> String {
        var s = String(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 200 { s = String(s.prefix(200)).trimmingCharacters(in: .whitespaces) }
        // A Korean title is stored three letters a syllable and passes 255 well before 200 characters (a shared
        // page's title).
        if diskLength(s) > maxLength {
            var cut = "", length = 0
            for c in s {
                let n = diskLength(String(c))
                guard length + n <= maxLength else { break }
                cut.append(c)
                length += n
            }
            s = cut.trimmingCharacters(in: .whitespaces)
        }
        return s.isEmpty ? "Untitled" : s
    }

    /// The longest sanitized name in `diskLength` units.
    public static let maxLength = 230

    /// A name's length as APFS counts it: UTF-16 units of its decomposed form.
    public static func diskLength(_ name: String) -> Int {
        name.decomposedStringWithCanonicalMapping.utf16.count
    }

    /// `base`, then `base 2`, `base 3`, ... until the name (with `ext`) is not in `existing`.
    /// Comparison ignores case, as APFS does by default.
    public static func uniqueName(base: String, ext: String?, existing: Set<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        func full(_ s: String) -> String { ext.map { "\(s).\($0)" } ?? s }
        if !taken.contains(full(base).lowercased()) { return full(base) }
        var n = 2
        while taken.contains(full("\(base) \(n)").lowercased()) { n += 1 }
        return full("\(base) \(n)")
    }

    /// Package name for a new notebook. `existing` holds the folder listing (with iCloud placeholders
    /// already mapped to their real names) plus any gathered library entries for that folder.
    /// After a timed-out gather the name always gets ` (<4hex of id>)` so two devices never collide.
    public static func notebookPackageName(title: String, notebookID: String, existing: Set<String>,
                                           gather: GatherState) -> String {
        var base = sanitize(title)
        if gather == .timedOut {
            let hex = notebookID.lowercased().filter(\.isHexDigit).prefix(4)
            base += " (\(hex))"
        }
        return uniqueName(base: base, ext: NibFormat.packageExtension, existing: existing)
    }

    /// Names in a folder, with `.name.icloud` placeholders mapped to `name`. Hidden files are skipped.
    public static func existingNames(in folder: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let l = Placeholder.listing(names)
        return Set(l.present + l.placeholders)
    }
}
