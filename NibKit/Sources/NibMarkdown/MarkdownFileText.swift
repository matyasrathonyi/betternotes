import Foundation

/// A Markdown file's bytes as editable text and back, byte for byte. Only UTF-8 (with or without a byte order mark)
/// is editable; anything else opens read only, so the app never rewrites bytes it cannot read.
public struct MarkdownFileText: Equatable, Sendable {
    public enum LineEnding: Equatable, Sendable { case lf, crlf, cr }

    /// The text without the byte order mark.
    public var text: String
    /// The file started with EF BB BF; it is written back.
    public var hasBOM: Bool

    public init(text: String, hasBOM: Bool = false) {
        self.text = text
        self.hasBOM = hasBOM
    }

    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Equal when the bytes are equal (String equality would call NFC and NFD forms the same).
    public static func == (a: MarkdownFileText, b: MarkdownFileText) -> Bool {
        a.hasBOM == b.hasBOM && a.text.utf8.elementsEqual(b.text.utf8)
    }

    /// nil when the bytes are not valid UTF-8, or hold a NUL byte (UTF-16 without a byte order mark passes as UTF-8
    /// when it is all ASCII; no Markdown note has NULs).
    public init?(data: Data) {
        let bytes = [UInt8](data)
        if bytes.contains(0) { return nil }
        let hasBOM = bytes.starts(with: Self.bom)
        let body = hasBOM ? Array(bytes.dropFirst(3)) : bytes
        guard let text = String(validating: body, as: UTF8.self) else { return nil }
        self.text = text
        self.hasBOM = hasBOM
    }

    public var data: Data {
        var out = hasBOM ? Self.bom : []
        out += Array(text.utf8)
        return Data(out)
    }

    /// The line ending most lines use (`\n` when there are none), for Return and pasted text.
    public static func dominantLineEnding(_ units: [UInt16]) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var i = 0
        while i < units.count {
            if units[i] == 13 {
                if i + 1 < units.count, units[i + 1] == 10 { crlf += 1; i += 2; continue }
                cr += 1
            } else if units[i] == 10 {
                lf += 1
            }
            i += 1
        }
        if crlf > lf && crlf >= cr { return .crlf }
        if cr > lf && cr > crlf { return .cr }
        return .lf
    }

    public static func string(for ending: LineEnding) -> String {
        switch ending {
        case .lf: "\n"
        case .crlf: "\r\n"
        case .cr: "\r"
        }
    }
}
