import NibFormat

/// The built-in paper choices offered when creating a notebook, adding a page or changing a template:
/// paper templates in groups, paper colours and page sizes. Everything is drawn in code by
/// `PaperRenderer`; nothing here is a bitmap.
public enum PaperCatalog {
    /// A paper template with its line spacing and the paper colours it comes in.
    public struct Style: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let template: Paper.Template
        public let spacing: Double
        /// Margin in points, or nil for the template's own default (a share of the page width).
        public let margin: Double?
        /// The colour variants this template offers, in display order. The gallery shows the first
        /// `PaperCatalog.dotCount` as dots and the rest as `+N`.
        public let colors: [PaperColor]

        public init(id: String, name: String, template: Paper.Template, spacing: Double, margin: Double? = nil,
                    colors: [PaperColor] = PaperCatalog.colors) {
            self.id = id
            self.name = name
            self.template = template
            self.spacing = spacing
            self.margin = margin
            self.colors = colors
        }

        /// Colour variants beyond the dots, shown as `+N` (0 shows nothing).
        public var extraColorCount: Int { max(0, colors.count - PaperCatalog.dotCount) }

        /// `color` when this template comes in it or it is a custom colour (every template can be
        /// re-themed with one), else the template's first colour.
        public func color(preferring color: PaperColor) -> PaperColor {
            colors.contains(color) || color.isCustom ? color : (colors.first ?? PaperCatalog.white)
        }
    }

    /// A named row of templates in the gallery (`Essentials`, `Writing Papers`).
    public struct Group: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let styles: [Style]

        public init(id: String, name: String, styles: [Style]) {
            self.id = id
            self.name = name
            self.styles = styles
        }
    }

    /// A paper colour with the line colour that reads well on it.
    public struct PaperColor: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let paper: RGBA
        public let line: RGBA

        public init(id: String, name: String, paper: RGBA, line: RGBA) {
            self.id = id
            self.name = name
            self.paper = paper
            self.line = line
        }

        /// Ids of custom colours (Customize colors) start with this.
        public static let customPrefix = "custom-"

        /// A colour the user made (Customize colors), not one of the built-in variants.
        public var isCustom: Bool { id.hasPrefix(Self.customPrefix) }

        /// True for the dark papers, where the editor's default ink should be light.
        public var isDark: Bool {
            guard let c = paper.components else { return false }
            return (0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue) < 0.4
        }
    }

    /// A page size, stored portrait.
    public struct PageSize: Sendable, Hashable, Identifiable {
        public let id: String
        public let name: String
        public let portrait: Size

        public init(id: String, name: String, portrait: Size) {
            self.id = id
            self.name = name
            self.portrait = portrait
        }

        public func size(_ orientation: Orientation) -> Size {
            switch orientation {
            case .portrait: portrait
            case .landscape: Size(w: portrait.h, h: portrait.w)
            }
        }
    }

    public enum Orientation: String, Sendable, Hashable, CaseIterable, Identifiable {
        case portrait, landscape
        public var id: String { rawValue }
        public var name: String { self == .portrait ? "Portrait" : "Landscape" }

        /// The orientation of a stored size (square counts as portrait).
        public init(of size: Size) { self = size.w > size.h ? .landscape : .portrait }
    }

    // MARK: Colours

    /// Number of colour dots under a paper template; more variants show as `+N`.
    public static let dotCount = 3

    /// Warm cream paper, the default.
    public static let yellow = PaperColor(id: "yellow", name: "Yellow",
                                          paper: RGBA(hex: "#F8F6EBFF")!, line: RGBA(hex: "#DEDAC6FF")!)
    public static let white = PaperColor(id: "white", name: "White",
                                         paper: RGBA(hex: "#FFFFFFFF")!, line: RGBA(hex: "#D3D9E2FF")!)
    public static let black = PaperColor(id: "black", name: "Black",
                                         paper: RGBA(hex: "#2C2C2EFF")!, line: RGBA(hex: "#48484CFF")!)
    /// Near-black paper with slightly cooler lines.
    public static let spaceBlack = PaperColor(id: "space-black", name: "Space black",
                                              paper: RGBA(hex: "#121214FF")!, line: RGBA(hex: "#34353AFF")!)
    /// A pale blue paper, an extra variant of Ruled Wide.
    public static let blue = PaperColor(id: "blue", name: "Blue",
                                        paper: RGBA(hex: "#EEF3FAFF")!, line: RGBA(hex: "#C3D1E6FF")!)
    /// Older name of `black`.
    public static let dark = black

    /// The colours every template comes in, in dot order.
    public static let colors: [PaperColor] = [yellow, white, black]
    /// Every built-in paper colour, as the Color popover lists them.
    public static let allColors: [PaperColor] = [yellow, white, black, spaceBlack, blue]

    /// Paper colours written by earlier builds, so their pages still map to a catalogue colour.
    static let legacyColors: [(RGBA, PaperColor)] = [
        (RGBA(hex: "#FBF7E9FF")!, yellow),
        (RGBA(hex: "#2B2B2DFF")!, black),
    ]

    /// The catalogue colour a stored paper colour belongs to, including colours of earlier builds.
    public static func color(for rgba: RGBA?) -> PaperColor? {
        guard let rgba else { return nil }
        if let c = allColors.first(where: { $0.paper == rgba }) { return c }
        return legacyColors.first { $0.0 == rgba }?.1
    }

    // MARK: Templates

    public static let blank = Style(id: "blank", name: "Blank", template: .blank, spacing: 24)
    public static let dotted = Style(id: "dotted", name: "Dotted Paper", template: .dotted, spacing: 20)
    /// College ruled, 7.1 mm.
    public static let ruledNarrow = Style(id: "ruled-narrow", name: "Ruled Narrow", template: .lined, spacing: 20)
    public static let grid = Style(id: "grid", name: "Squared Paper", template: .grid, spacing: 20,
                                   colors: [yellow, white, black, spaceBlack])
    /// Wide ruled, 8.7 mm.
    public static let ruledWide = Style(id: "ruled-wide", name: "Ruled Wide", template: .lined, spacing: 25,
                                        colors: [yellow, white, black, spaceBlack, blue])

    public static let cornell = Style(id: "cornell", name: "Cornell", template: .cornell, spacing: 24)
    public static let legal = Style(id: "legal", name: "Legal", template: .legal, spacing: 24)
    public static let singleColumnMix = Style(id: "single-column-mix", name: "Single Column Mix",
                                              template: .singleColumnMix, spacing: 20)
    public static let singleColumn = Style(id: "single-column", name: "Single Column", template: .singleColumn,
                                           spacing: 22)
    public static let threeColumn = Style(id: "three-column", name: "Three Column", template: .threeColumn,
                                          spacing: 20)

    // More templates. Original geometry, drawn in code.
    public static let twoColumn = Style(id: "two-column", name: "Two Column", template: .twoColumn, spacing: 20)
    public static let accounting = Style(id: "accounting", name: "Accounting", template: .accounting, spacing: 20,
                                         colors: [yellow, white, black, blue])
    public static let todos = Style(id: "todos", name: "Todos", template: .todos, spacing: 22)
    public static let weeklyPlanner = Style(id: "weekly-planner", name: "Weekly Planner A", template: .weeklyPlanner,
                                            spacing: 20)
    public static let monthlyPlanner = Style(id: "monthly-planner", name: "Monthly Planner C", template: .monthlyPlanner,
                                             spacing: 22, colors: [white, yellow, black])
    public static let musicPaper = Style(id: "music-paper", name: "Music Paper", template: .music,
                                         spacing: PaperGeometry.staffGap, colors: [white, yellow, black])
    public static let guitarScore = Style(id: "guitar-score", name: "Guitar Score", template: .guitarScore,
                                          spacing: PaperGeometry.staffGap, colors: [white, yellow, black])
    public static let guitarTab = Style(id: "guitar-tablature", name: "Guitar Tablature", template: .guitarTab,
                                        spacing: PaperGeometry.staffGap, colors: [white, yellow, black])
    public static let engineering = Style(id: "engineering", name: "Engineering", template: .engineering, spacing: 10,
                                          colors: [white, yellow, black, spaceBlack])
    public static let isometric = Style(id: "isometric", name: "Isometric Dots", template: .isometric, spacing: 20,
                                        colors: [white, yellow, black, spaceBlack])

    // Further templates. Original geometry, drawn in code.
    public static let twoColumnLeft = Style(id: "two-column-left", name: "Two Column Left", template: .twoColumnLeft,
                                            spacing: 20)
    public static let twoColumnRight = Style(id: "two-column-right", name: "Two Column Right",
                                             template: .twoColumnRight, spacing: 20)
    public static let flashcard = Style(id: "flashcard", name: "Flashcard", template: .flashcard, spacing: 22,
                                        colors: [white, yellow, black])
    public static let math = Style(id: "math", name: "Math", template: .math, spacing: 16,
                                   colors: [white, yellow, black, spaceBlack])
    public static let weeklyPlannerB = Style(id: "weekly-planner-b", name: "Weekly Planner B",
                                             template: .weeklyPlannerB, spacing: 20)
    public static let monthlyPlannerB = Style(id: "monthly-planner-b", name: "Monthly Planner B",
                                              template: .monthlyPlannerB, spacing: 20, colors: [white, yellow, black])
    public static let enclosedStyles: [Style] = [
        (Paper.Template.enclosed1, 24.0), (.enclosed2, 22), (.enclosed3, 18), (.enclosed4, 18), (.enclosed5, 22),
        (.enclosed6, 20),
    ].enumerated().map { i, t in
        Style(id: "enclosed-\(i + 1)", name: "Enclosed \(i + 1)", template: t.0, spacing: t.1)
    }

    public static let essentials = Group(id: "essentials", name: "Everyday",
                                         styles: [blank, dotted, ruledNarrow, grid, ruledWide])
    public static let writingPapers = Group(id: "writing-papers", name: "Notes",
                                            styles: [cornell, legal, singleColumnMix, singleColumn, threeColumn])

    public static let common = Group(id: "common", name: "Common",
                                     styles: [twoColumn, twoColumnLeft, twoColumnRight, accounting, flashcard])
    /// Todos and Monthly Planner C first.
    public static let planner = Group(id: "planner", name: "Planner",
                                      styles: [todos, monthlyPlanner, weeklyPlanner, weeklyPlannerB, monthlyPlannerB])
    public static let graphPapers = Group(id: "graph-papers", name: "Graph Papers", styles: [engineering, isometric, math])
    public static let enclosed = Group(id: "enclosed", name: "Enclosed", styles: enclosedStyles)
    public static let music = Group(id: "music", name: "Music", styles: [musicPaper, guitarScore, guitarTab])

    /// Paper template groups in gallery order.
    public static let groups: [Group] = [essentials, writingPapers, common, planner, graphPapers, music, enclosed]

    /// Every built-in template, in gallery order.
    public static let styles: [Style] = groups.flatMap(\.styles)

    /// The template a new notebook starts with.
    public static let defaultStyle = grid
    /// The paper colour a new notebook starts with.
    public static let defaultColor = yellow

    /// The template with this id.
    public static func style(id: String) -> Style? { styles.first { $0.id == id } }

    /// The built-in template a stored paper was made from: same template and spacing, else same template.
    public static func style(of paper: Paper) -> Style? {
        if paper.kind == .blank || paper.template == .blank { return blank }
        guard paper.kind == .template else { return nil }
        return styles.first { $0.template == paper.template && $0.spacing == paper.spacing }
            ?? styles.first { $0.template == paper.template }
    }

    /// The paper for a style in a colour.
    public static func paper(_ style: Style, color: PaperColor) -> Paper {
        if style.template == .blank {
            return Paper(kind: .blank, rgba: color.paper)
        }
        return .template(style.template, spacing: style.spacing, margin: style.margin, rgba: color.paper,
                         lineRGBA: color.line)
    }

    // MARK: Sizes

    /// The default size: 455 x 588 pt (160.5 x 207.4 mm), sized for writing on a tablet screen.
    public static let standard = PageSize(id: "standard", name: "Betternotes Standard", portrait: Size(w: 455, h: 588))
    /// ISO A3, 297 x 420 mm.
    public static let a3 = PageSize(id: "a3", name: "A3", portrait: Size(w: 841.89, h: 1190.55))
    public static let a4 = PageSize(id: "a4", name: "A4", portrait: .a4)
    /// ISO A5, 148 x 210 mm.
    public static let a5 = PageSize(id: "a5", name: "A5", portrait: Size(w: 419.53, h: 595.28))
    /// ISO A6, 105 x 148 mm.
    public static let a6 = PageSize(id: "a6", name: "A6", portrait: Size(w: 297.64, h: 419.53))
    /// ISO A7, 74 x 105 mm, about a phone screen.
    public static let a7 = PageSize(id: "a7", name: "A7 (iPhone)", portrait: Size(w: 209.76, h: 297.64))
    public static let letter = PageSize(id: "letter", name: "Letter", portrait: .letter)
    /// US Tabloid, 11 x 17 in.
    public static let tabloid = PageSize(id: "tabloid", name: "Tabloid", portrait: Size(w: 792, h: 1224))

    /// Sizes in the Size popover's order (Custom comes after these).
    public static let sizes: [PageSize] = [standard, a3, a4, a5, a6, a7, letter, tabloid]

    public static let defaultSize = standard

    /// Allowed width and height of a custom size, in points.
    public static let customRange: ClosedRange<Double> = 200...5000

    /// A custom size with both sides clamped to `customRange`.
    public static func customSize(width: Double, height: Double) -> Size {
        func clamp(_ v: Double) -> Double {
            guard v.isFinite else { return customRange.lowerBound }
            return min(max(v.rounded(), customRange.lowerBound), customRange.upperBound)
        }
        return Size(w: clamp(width), h: clamp(height))
    }

    /// The named size and orientation of a stored size, or nil for a custom size.
    public static func pageSize(matching size: Size) -> (PageSize, Orientation)? {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.6 }
        for s in sizes {
            if near(s.portrait.w, size.w) && near(s.portrait.h, size.h) { return (s, .portrait) }
            if near(s.portrait.h, size.w) && near(s.portrait.w, size.h) { return (s, .landscape) }
        }
        return nil
    }

    /// The Size row's text: `Betternotes Standard, Portrait`, or `Custom, 500 x 700 pt`.
    public static func sizeLabel(_ size: Size) -> String {
        if let (s, o) = pageSize(matching: size) { return "\(s.name), \(o.name)" }
        return "Custom, \(Size.wholePoints(size.w)) x \(Size.wholePoints(size.h)) pt"
    }
}
