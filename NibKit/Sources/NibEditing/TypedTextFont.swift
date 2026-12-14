/// The font Markdown notes are shown in: Settings > Editor > Text Size. A view
/// preference of this device (UserDefaults); the `.md` files have no font, so nothing is written to them. Code, tables
/// in source and other monospaced text stay monospaced whatever the choice.
public enum TypedTextFont: Hashable, Sendable {
    /// The system font (San Francisco), today's look.
    case system
    /// The system's serif design (New York).
    case serif
    /// The system's monospaced design (SF Mono).
    case mono
    /// One of the families the Document format bar offers (NibTextLayout `TextFonts.families`, passed in).
    case family(String)

    public static let defaultsKey = "NibMarkdownFont"

    /// Every choice, in the picker's order: the three designs, then the format bar's families.
    public static func all(families: [String]) -> [TypedTextFont] { [.system, .serif, .mono] + families.map(TypedTextFont.family) }

    /// What is stored for the choice.
    public var stored: String {
        switch self {
        case .system: "system"
        case .serif: "serif"
        case .mono: "mono"
        case .family(let f): f
        }
    }

    /// A stored value, or the system font for none or a family this build does not offer.
    public init(stored: String?, families: [String]) {
        switch stored {
        case "serif": self = .serif
        case "mono": self = .mono
        case let f? where families.contains(f): self = .family(f)
        default: self = .system
        }
    }

    /// The name the picker shows.
    public var title: String {
        switch self {
        case .system: "System"
        case .serif: "Serif"
        case .mono: "Monospaced"
        case .family(let f): f
        }
    }
}
