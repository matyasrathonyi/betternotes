import Foundation

/// Shared names and helpers for the .docx writer and reader (WordprocessingML, ECMA-376 transitional).
enum WordML {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let relsNS = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let hyperlinkType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"
    static let imageType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    static let stylesType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"
    static let numberingType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering"
    static let settingsType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings"
    static let headerType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/header"
    static let footerType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer"
    static let officeDocumentType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
    static let corePropertiesType = "http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"

    /// Style ids Nib writes and reads back.
    enum StyleID {
        static let title = "Title"
        static let subtitle = "Subtitle"
        static let heading = ["Heading1", "Heading2", "Heading3"]
        static let quote = "Quote"
        static let code = "NibCode"
        static let codeChar = "NibCodeChar"
        static let equation = "NibEquation"
        static let equationChar = "NibEquationChar"
        static let divider = "NibDivider"
        static let listParagraph = "ListParagraph"
        static let hyperlink = "Hyperlink"
    }

    /// Numbering ids: one abstract definition per list kind; numbered lists get a fresh `num` per list so each
    /// restarts at 1 (Nib numbers from the previous non-numbered block).
    enum ListKind: Int, CaseIterable {
        case bullet = 1, number = 2, uncheckedBox = 3, checkedBox = 4, toggle = 5
    }

    /// Points to twentieths of a point (twips).
    static func twips(_ pt: Double) -> Int { Int((pt * 20).rounded()) }
    /// Points to English Metric Units (drawing sizes).
    static func emu(_ pt: Double) -> Int { Int((pt * 12700).rounded()) }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            // XML 1.0 has no place for most control characters; Word refuses a file with them.
            case "\t", "\n", "\r": out.unicodeScalars.append(u)
            default:
                if u.value < 0x20 || u.value == 0xFFFE || u.value == 0xFFFF { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// Word's named highlight colours and their RGB values.
    static let highlightNames: [(name: String, hex: String)] = [
        ("yellow", "FFFF00"), ("green", "00FF00"), ("cyan", "00FFFF"), ("magenta", "FF00FF"), ("blue", "0000FF"),
        ("red", "FF0000"), ("darkBlue", "000080"), ("darkCyan", "008080"), ("darkGreen", "008000"),
        ("darkMagenta", "800080"), ("darkRed", "800000"), ("darkYellow", "808000"), ("darkGray", "808080"),
        ("lightGray", "C0C0C0"), ("black", "000000"), ("white", "FFFFFF"),
    ]
}
