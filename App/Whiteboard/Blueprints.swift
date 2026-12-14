import UIKit
import NibFormat
import NibEditing

/// Whiteboard templates: Nib's own names and Nib's own art
/// built from ordinary objects (sticky notes, shapes, text), so a template added to a board is plain,
/// editable content in the open format. Every item of one placement shares a `groupId`.
struct Blueprint: Identifiable, Hashable {
    enum Category: String, CaseIterable {
        case planning = "Planning"
        case diagramming = "Diagramming"
        case collaboration = "Collaboration"
        // Brainstorming before Education.
        case brainstorming = "Brainstorming"
        case education = "Education"
    }

    let id: String
    let name: String
    let category: Category
    /// Items at their own origin (0, 0 top-left), before placement.
    let build: @MainActor () -> [PageItem]

    static func == (a: Blueprint, b: Blueprint) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// The Add popover's five suggestions, in order.
    static let suggested = ["spider-map", "idea-poster", "flowchart", "brainstorming-large", "icebreaker"]

    static func named(_ id: String) -> Blueprint? { all.first { $0.id == id } }

    /// Symbol of a suggestion row.
    var symbol: String {
        switch id {
        case "flowchart": "point.3.connected.trianglepath.dotted"
        case "icebreaker": "person"
        default: "stickyNote"
        }
    }

    /// Items placed with their top-left at `origin`, new ids, one group, z keys after `after`.
    @MainActor func place(at origin: CGPoint, after z: String?) -> [PageItem] {
        let group = UUID().uuidString
        let items = build()
        let keys = (try? FractionalIndex.keys(between: z, and: nil, count: items.count)) ?? items.map { _ in "a1" }
        return zip(items, keys).map { item, key in
            BoardItems.withHeader(item) { h in
                h.id = UUID().uuidString
                h.groupId = group
                h.z = key
                h.frame.x += origin.x
                h.frame.y += origin.y
            }
        }
    }

    /// Bounds of the unplaced items.
    @MainActor var size: CGSize {
        let r = build().compactMap(PageObjectEditing.header(of:)).reduce(CGRect.null) { $0.union(CGRect($1.frame)) }
        return r.isNull ? .zero : CGSize(width: r.maxX, height: r.maxY)
    }
}

// MARK: Art

@MainActor
private enum Art {
    static let yellow = RGBA(hex: "#FFE58AFF")!, blue = RGBA(hex: "#A9D8F5FF")!, green = RGBA(hex: "#B6E3A8FF")!
    static let pink = RGBA(hex: "#F7B8C8FF")!, purple = RGBA(hex: "#CDB8F0FF")!, orange = RGBA(hex: "#FFC99AFF")!
    static let teal = RGBA(hex: "#A8E6E0FF")!, ink = RGBA(hex: "#1E1B1BFF")!, grey = RGBA(hex: "#8E8E93FF")!
    static let line = RGBA(hex: "#3A3A3CFF")!

    static func header(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ObjectHeader {
        ObjectHeader(z: "a1", frame: Rect(x: x, y: y, w: w, h: h))
    }

    static func sticky(_ x: Double, _ y: Double, _ w: Double = 160, _ h: Double = 160, _ color: RGBA, _ text: String = "") -> PageItem {
        .text(TextObject(header: header(x, y, w, h), text: text,
                         style: TextStyle(size: 18, background: color, padding: 12, cornerRadius: 2, shadow: true),
                         sticky: StickyNote()))
    }

    static func title(_ x: Double, _ y: Double, _ w: Double, _ text: String, size: Double = 40) -> PageItem {
        var style = TextStyle(size: size)
        style.autoHeight = true
        return .text(TextObject(header: header(x, y, w, size * 1.5), text: text, style: style,
                                runs: [TextRun(start: 0, length: (text as NSString).length, bold: true)]))
    }

    static func label(_ x: Double, _ y: Double, _ w: Double, _ text: String, size: Double = 22, color: RGBA = ink) -> PageItem {
        .text(TextObject(header: header(x, y, w, size * 1.6), text: text, style: TextStyle(size: size, rgba: color),
                         runs: [TextRun(start: 0, length: (text as NSString).length, bold: true)]))
    }

    static func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, fill: RGBA? = nil, stroke: RGBA? = line,
                    kind: ShapeObject.Kind = .roundedRectangle, text: String? = nil, width: Double = 2) -> PageItem {
        .shape(ShapeObject(header: header(x, y, w, h), shape: kind, cornerRadius: kind == .roundedRectangle ? 16 : nil,
                           stroke: stroke.map { ShapeStroke(rgba: $0, width: width) }, fill: fill,
                           label: text.map { ShapeLabel(text: $0, style: TextStyle(size: 20, align: .center)) }))
    }

    static func bar(_ x: Double, _ y: Double, _ w: Double, _ color: RGBA) -> PageItem {
        box(x, y, w, 14, fill: color, stroke: nil, kind: .roundedRectangle)
    }

    static func connector(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, arrow: Bool = true) -> PageItem {
        let x = min(x1, x2), y = min(y1, y2), w = max(abs(x2 - x1), 1), h = max(abs(y2 - y1), 1)
        return .shape(ShapeObject(header: header(x, y, w, h), shape: .line,
                                  points: [[(x1 - x) / w, (y1 - y) / h], [(x2 - x) / w, (y2 - y) / h]],
                                  stroke: ShapeStroke(rgba: line, width: 2), fill: nil, arrowEnd: arrow))
    }

    /// A column of `rows` x `cols` sticky notes.
    static func grid(_ x: Double, _ y: Double, rows: Int, cols: Int, size: Double = 120, gap: Double = 16, _ color: RGBA) -> [PageItem] {
        var out: [PageItem] = []
        for r in 0..<rows { for c in 0..<cols {
            out.append(sticky(x + Double(c) * (size + gap), y + Double(r) * (size + gap), size, size, color))
        } }
        return out
    }
}

extension Blueprint {
    static let all: [Blueprint] = [
        // Planning (two cards; Kanban Board is under Collaboration and Timeline under Diagramming)
        Blueprint(id: "project-planning", name: "Project Planning", category: .planning) {
            var items = [Art.title(0, 0, 900, "Project Planning")]
            for (i, (name, color)) in [("To Do", Art.purple), ("Doing", Art.green), ("Done", Art.blue)].enumerated() {
                let x = Double(i) * 320
                items += [Art.bar(x, 90, 280, color), Art.label(x, 112, 280, name),
                          Art.box(x, 160, 280, 620, fill: color.withAlpha(0.35), stroke: nil)]
                items += Art.grid(x + 20, 180, rows: 3, cols: 2, size: 110, gap: 20, color)
            }
            return items
        },
        Blueprint(id: "swot", name: "SWOT Analysis", category: .planning) {
            var items = [Art.title(0, 0, 820, "SWOT Analysis")]
            for (i, (name, color)) in [("Strengths", Art.yellow), ("Weaknesses", Art.blue), ("Opportunities", Art.green),
                                       ("Threats", Art.purple)].enumerated() {
                let x = Double(i % 2) * 420, y = 90 + Double(i / 2) * 420
                items += [Art.box(x, y, 400, 400, fill: color.withAlpha(0.45), stroke: nil),
                          Art.label(x + 20, y + 16, 360, name, size: 28)]
            }
            return items
        },
        // Diagramming
        Blueprint(id: "venn-2", name: "2-Venn Diagram", category: .diagramming) {
            [Art.title(0, 0, 700, "2-Venn Diagram"),
             Art.box(0, 90, 420, 420, fill: Art.yellow.withAlpha(0.7), stroke: nil, kind: .ellipse),
             Art.box(260, 90, 420, 420, fill: Art.purple.withAlpha(0.6), stroke: nil, kind: .ellipse),
             Art.label(80, 280, 160, "A"), Art.label(500, 280, 160, "B")]
        },
        Blueprint(id: "venn-3", name: "3-Venn Diagram", category: .diagramming) {
            [Art.title(0, 0, 700, "3-Venn Diagram"),
             Art.box(150, 90, 380, 380, fill: Art.blue.withAlpha(0.65), stroke: nil, kind: .ellipse),
             Art.box(0, 330, 380, 380, fill: Art.yellow.withAlpha(0.65), stroke: nil, kind: .ellipse),
             Art.box(300, 330, 380, 380, fill: Art.purple.withAlpha(0.6), stroke: nil, kind: .ellipse),
             Art.label(300, 160, 120, "A"), Art.label(90, 560, 120, "B"), Art.label(500, 560, 120, "C")]
        },
        Blueprint(id: "concept-map", name: "Concept Map", category: .diagramming) {
            var items = [Art.box(380, 0, 240, 70, fill: Art.blue, stroke: nil, text: "Main idea")]
            for i in 0..<3 {
                let x = Double(i) * 340
                items += [Art.connector(500, 70, x + 120, 160, arrow: false),
                          Art.box(x, 160, 240, 70, fill: nil, text: "Concept"),
                          Art.connector(x + 120, 230, x + 60, 320, arrow: false), Art.connector(x + 120, 230, x + 180, 320, arrow: false),
                          Art.box(x, 320, 110, 60, fill: nil, text: "Detail"), Art.box(x + 130, 320, 110, 60, fill: nil, text: "Detail")]
            }
            return items
        },
        Blueprint(id: "flowchart", name: "Flowchart", category: .diagramming) {
            [Art.box(160, 0, 240, 80, fill: Art.green, stroke: nil, text: "Start"),
             Art.connector(280, 80, 280, 140),
             Art.box(160, 140, 240, 90, fill: nil, kind: .rectangle, text: "Step"),
             Art.connector(280, 230, 280, 290),
             Art.box(150, 290, 260, 160, fill: Art.yellow.withAlpha(0.6), kind: .diamond, text: "Decision?"),
             Art.connector(410, 370, 520, 370), Art.box(520, 325, 200, 90, fill: nil, kind: .rectangle, text: "Yes"),
             Art.connector(280, 450, 280, 520), Art.box(160, 520, 240, 80, fill: Art.pink, stroke: nil, text: "End")]
        },
        Blueprint(id: "mind-map", name: "Mind Map", category: .diagramming) {
            var items = [Art.box(380, 300, 240, 100, fill: Art.yellow, stroke: nil, kind: .ellipse, text: "Topic")]
            let spots: [(Double, Double)] = [(40, 60), (720, 60), (40, 560), (720, 560), (0, 310), (760, 310)]
            for (i, (x, y)) in spots.enumerated() {
                items += [Art.connector(500, 350, x + 110, y + 40, arrow: false),
                          Art.box(x, y, 220, 80, fill: [Art.blue, Art.green, Art.pink, Art.purple, Art.orange, Art.teal][i], stroke: nil, text: "Idea")]
            }
            return items
        },
        Blueprint(id: "timeline", name: "Timeline", category: .diagramming) {
            var items = [Art.title(0, 0, 1000, "Timeline"), Art.connector(0, 300, 1100, 300)]
            for i in 0..<5 {
                let x = Double(i) * 220
                items += [Art.box(x + 90, 288, 24, 24, fill: Art.blue, stroke: nil, kind: .ellipse),
                          Art.sticky(x + 22, i % 2 == 0 ? 100 : 340, 160, 160, [Art.yellow, Art.pink, Art.green, Art.blue, Art.orange][i])]
            }
            return items
        },
        // Collaboration
        Blueprint(id: "daily-standup", name: "Daily Check-in", category: .collaboration) {
            var items = [Art.title(0, 0, 900, "Daily Check-in")]
            for (i, (name, color)) in [("Yesterday", Art.blue), ("Today", Art.green), ("Blockers", Art.pink)].enumerated() {
                let x = Double(i) * 320
                items += [Art.bar(x, 90, 300, color), Art.label(x, 112, 300, name)]
                items += Art.grid(x + 20, 170, rows: 3, cols: 2, size: 120, gap: 20, color)
            }
            return items
        },
        Blueprint(id: "icebreaker", name: "Meet the Team", category: .collaboration) {
            var items = [Art.title(0, 0, 900, "Meet the Team"), Art.label(0, 64, 900, "Introduce yourself with a sticky note", size: 20, color: Art.grey)]
            for (i, q) in ["Name", "Favourite food", "A fun fact", "Hobby"].enumerated() {
                let x = Double(i) * 240
                items += [Art.label(x, 120, 220, q, size: 20), Art.sticky(x, 170, 200, 200, [Art.yellow, Art.green, Art.pink, Art.blue][i])]
            }
            return items
        },
        Blueprint(id: "retrospective", name: "Retrospective", category: .collaboration) {
            var items = [Art.title(0, 0, 900, "Retrospective")]
            for (i, (name, color)) in [("Went well", Art.green), ("To improve", Art.orange), ("Actions", Art.blue)].enumerated() {
                let x = Double(i) * 320
                items += [Art.label(x, 90, 300, name), Art.box(x, 140, 300, 500, fill: color.withAlpha(0.3), stroke: nil)]
                items += Art.grid(x + 20, 160, rows: 2, cols: 2, size: 120, gap: 20, color)
            }
            return items
        },
        Blueprint(id: "kanban", name: "Kanban Board", category: .collaboration) {
            var items = [Art.title(0, 0, 1000, "Kanban Board")]
            for (i, name) in ["Backlog", "To Do", "In Progress", "Review", "Done"].enumerated() {
                let x = Double(i) * 220
                items += [Art.label(x, 90, 200, name), Art.box(x, 140, 200, 600, fill: Art.grey.withAlpha(0.12), stroke: nil)]
                items.append(Art.sticky(x + 20, 160, 160, 120, [Art.yellow, Art.blue, Art.orange, Art.purple, Art.green][i]))
            }
            return items
        },
        // Education
        Blueprint(id: "kwl", name: "KWL Chart", category: .education) {
            var items = [Art.box(0, 0, 1000, 90, fill: nil, text: "Topic")]
            for (i, (name, color)) in [("K: What I Know", Art.purple), ("W: What I Want to Know", Art.blue),
                                       ("L: What I Learned", Art.green)].enumerated() {
                let x = Double(i) * 345
                items += [Art.label(x, 120, 320, name, size: 20)]
                items += Art.grid(x, 170, rows: 3, cols: 2, size: 150, gap: 15, color)
            }
            items += [Art.box(0, 700, 1000, 150, fill: Art.grey.withAlpha(0.12), stroke: nil), Art.label(20, 716, 400, "Quick Links", size: 20)]
            return items
        },
        Blueprint(id: "study-board", name: "Study Board", category: .education) {
            [Art.title(0, 0, 900, "Study Board"),
             Art.box(0, 90, 520, 360, fill: Art.blue.withAlpha(0.3), stroke: nil), Art.label(20, 106, 480, "Key Concepts"),
             Art.box(540, 90, 360, 360, fill: Art.yellow.withAlpha(0.4), stroke: nil), Art.label(560, 106, 320, "Questions"),
             Art.box(0, 470, 900, 260, fill: Art.green.withAlpha(0.3), stroke: nil), Art.label(20, 486, 480, "Summary"),
             Art.sticky(560, 160, 150, 150, Art.yellow), Art.sticky(730, 160, 150, 150, Art.yellow)]
        },
        // Brainstorming
        Blueprint(id: "brainstorming", name: "Brainstorm", category: .brainstorming) {
            var items = [Art.title(0, 0, 700, "Brainstorm")]
            items += Art.grid(0, 90, rows: 2, cols: 2, size: 140, gap: 16, Art.yellow)
            items += Art.grid(320, 90, rows: 2, cols: 2, size: 140, gap: 16, Art.blue)
            items += Art.grid(640, 90, rows: 2, cols: 2, size: 140, gap: 16, Art.pink)
            return items
        },
        Blueprint(id: "brainstorming-large", name: "Big Brainstorm", category: .brainstorming) {
            var items = [Art.title(0, 0, 900, "Big Brainstorm")]
            for (i, color) in [Art.yellow, Art.blue, Art.green].enumerated() {
                let x = Double(i) * 460
                items += [Art.bar(x, 90, 420, color), Art.label(x, 112, 420, "Column \(i + 1)")]
                items += Art.grid(x, 170, rows: 3, cols: 3, size: 128, gap: 18, color)
            }
            return items
        },
        Blueprint(id: "crazy-8s", name: "Crazy 8s", category: .brainstorming) {
            var items = [Art.title(0, 0, 900, "Crazy 8s")]
            for i in 0..<8 {
                items.append(Art.box(Double(i % 4) * 250, 90 + Double(i / 4) * 250, 230, 230, fill: nil, kind: .rectangle, text: "\(i + 1)"))
            }
            return items
        },
        Blueprint(id: "spider-map", name: "Topic Web", category: .brainstorming) {
            var items = [Art.box(360, 280, 280, 120, fill: Art.purple, stroke: nil, kind: .ellipse, text: "Main Topic")]
            let legs: [(Double, Double)] = [(60, 40), (720, 40), (60, 560), (720, 560)]
            for (i, (x, y)) in legs.enumerated() {
                items += [Art.connector(500, 340, x + 110, y + 110, arrow: false),
                          Art.sticky(x, y, 220, 220, [Art.yellow, Art.blue, Art.green, Art.pink][i], "Subtopic")]
            }
            return items
        },
        Blueprint(id: "idea-poster", name: "Idea Wall", category: .brainstorming) {
            [Art.title(0, 0, 800, "Big Idea", size: 56),
             Art.box(0, 110, 800, 300, fill: Art.yellow.withAlpha(0.5), stroke: nil),
             Art.label(20, 126, 760, "The idea in one sentence"),
             Art.sticky(0, 440, 250, 200, Art.blue, "Why"), Art.sticky(275, 440, 250, 200, Art.green, "How"),
             Art.sticky(550, 440, 250, 200, Art.pink, "Next steps")]
        },
    ]
}

extension RGBA {
    func withAlpha(_ a: Double) -> RGBA {
        let c = uiColor
        return RGBA(c.withAlphaComponent(a))
    }
}

/// Small edits on board items (the notebook's are internal to NibEditing).
enum BoardItems {
    static func withHeader(_ item: PageItem, _ change: (inout ObjectHeader) -> Void) -> PageItem {
        switch item {
        case .text(var t): change(&t.header); return .text(t)
        case .image(var i): change(&i.header); return .image(i)
        case .shape(var s): change(&s.header); return .shape(s)
        default: return item
        }
    }

    static func frame(_ item: PageItem) -> CGRect? {
        PageObjectEditing.header(of: item).map { CGRect($0.frame) }
    }

    /// `item` moved by (dx, dy) with nothing else changed (not even `modifiedAt`): the board's items
    /// in the objects controller's content coordinates and back.
    static func offset(_ item: PageItem, dx: Double, dy: Double) -> PageItem {
        switch item {
        case .text(var t): t.header.frame.x += dx; t.header.frame.y += dy; return .text(t)
        case .image(var i): i.header.frame.x += dx; i.header.frame.y += dy; return .image(i)
        case .shape(var s): s.header.frame.x += dx; s.header.frame.y += dy; return .shape(s)
        default: return item
        }
    }

    static func moved(_ item: PageItem, by d: CGVector) -> PageItem {
        withHeader(item) { h in
            h.frame.x += d.dx
            h.frame.y += d.dy
            h.modifiedAt = .nibNow()
        }
    }
}
