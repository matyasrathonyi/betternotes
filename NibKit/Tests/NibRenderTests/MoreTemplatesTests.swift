import CoreGraphics
import Testing
import NibFormat
@testable import NibRender

@Suite struct MoreTemplatesTests {
    let size = PaperCatalog.standard.portrait

    func geometry(_ style: PaperCatalog.Style) -> PaperGeometry {
        PaperGeometry(paper: PaperCatalog.paper(style, color: PaperCatalog.white), pageSize: size)
    }

    @Test func everyNewTemplateDrawsInsideThePage() {
        let new: [PaperCatalog.Style] = PaperCatalog.common.styles + PaperCatalog.planner.styles
            + PaperCatalog.graphPapers.styles + PaperCatalog.music.styles + PaperCatalog.enclosed.styles
        #expect(new.count == 22)
        #expect(PaperCatalog.styles.count == 32)
        #expect(Set(PaperCatalog.styles.map(\.id)).count == 32)
        for style in new {
            let g = geometry(style)
            #expect(!g.segments.isEmpty || !g.dots.isEmpty, "\(style.name)")
            for seg in g.segments {
                for p in [seg.start, seg.end] {
                    #expect(p.x >= 0 && p.x <= CGFloat(size.w) && p.y >= 0 && p.y <= CGFloat(size.h), "\(style.name)")
                }
            }
            #expect(PaperCatalog.style(of: PaperCatalog.paper(style, color: PaperCatalog.white)) == style)
        }
    }

    @Test func plannerBoxes() {
        let weekly = geometry(PaperCatalog.weeklyPlanner)
        // Eight boxes of four sides each.
        #expect(weekly.segments.filter { $0.role == .structure }.count == 1 + 8 * 4)
        let monthly = geometry(PaperCatalog.monthlyPlanner)
        let vertical = monthly.segments.filter { $0.role == .structure && $0.isVertical }
        #expect(vertical.count == 8)
        let todos = geometry(PaperCatalog.todos)
        let rows = todos.segments.filter { $0.role == .rule }.count
        #expect(rows > 10 && todos.segments.filter { $0.role == .structure }.count == 1 + rows * 4)
    }

    @Test func musicStavesHaveFiveAndSixLines() {
        let music = geometry(PaperCatalog.musicPaper)
        #expect(music.ruleYs.count % 5 == 0 && music.ruleYs.count >= 25)
        let tab = geometry(PaperCatalog.guitarTab)
        #expect(tab.ruleYs.count % 6 == 0 && tab.ruleYs.count >= 24)
        let score = geometry(PaperCatalog.guitarScore)
        #expect(score.ruleYs.count % 11 == 0 && score.ruleYs.count >= 22)
        let gaps = zip(music.ruleYs.prefix(5), music.ruleYs.prefix(5).dropFirst()).map { $1 - $0 }
        #expect(gaps.allSatisfy { abs($0 - CGFloat(PaperGeometry.staffGap)) < 0.001 })
    }

    @Test func engineeringAndIsometric() {
        let e = geometry(PaperCatalog.engineering)
        let major = e.segments.filter { $0.role == .structure }
        #expect(!major.isEmpty && major.count < e.segments.count / 4)
        let iso = geometry(PaperCatalog.isometric)
        #expect(iso.dots.count > 400)
        let rows = Set(iso.dots.map { ($0.y * 100).rounded() })
        #expect(rows.count > 20)
    }

    @Test func plannerEnclosedAndColumnTemplates() {
        #expect(PaperCatalog.planner.styles.map(\.name) ==
                ["Todos", "Monthly Planner C", "Weekly Planner A", "Weekly Planner B", "Monthly Planner B"])
        #expect(PaperCatalog.enclosed.styles.map(\.name) == (1...6).map { "Enclosed \($0)" })
        // Two Column Left and Right put the column line at 30% and 70% of the inset width.
        let l = geometry(PaperCatalog.twoColumnLeft).segments.filter { $0.role == .structure && $0.isVertical }
        let r = geometry(PaperCatalog.twoColumnRight).segments.filter { $0.role == .structure && $0.isVertical }
        #expect(l.count == 1 && r.count == 1 && l[0].start.x < CGFloat(size.w) / 2 && r[0].start.x > CGFloat(size.w) / 2)
        // Monthly Planner B has 31 day rows; Weekly Planner B has seven day boxes.
        #expect(geometry(PaperCatalog.monthlyPlannerB).ruleYs.count == 31)
        let weekly = geometry(PaperCatalog.weeklyPlannerB).segments.filter { $0.role == .structure && $0.isHorizontal }
        #expect(weekly.count == 8)
        // Enclosed 1 is only its frame; Enclosed 4 is dotted inside the frame.
        #expect(geometry(PaperCatalog.enclosedStyles[0]).segments.count == 4)
        let dotted = geometry(PaperCatalog.enclosedStyles[3])
        let inset = CGFloat(size.w * PaperGeometry.enclosedInsetShare).rounded()
        #expect(dotted.dots.count > 100 && dotted.dots.allSatisfy { $0.x > inset && $0.y > inset })
        // Flashcard: two framed cards.
        #expect(geometry(PaperCatalog.flashcard).segments.filter { $0.role == .structure }.count == 9)
        // Math: a squared grid with one problem-number column line.
        let math = geometry(PaperCatalog.math)
        #expect(math.ruleXs.count > 20 && math.segments.filter { $0.role == .structure && $0.isVertical }.count == 1)
    }

    @Test func unknownReadersKeepTheTemplateName() throws {
        let p = PaperCatalog.paper(PaperCatalog.guitarTab, color: PaperCatalog.white)
        let data = try NibJSON.encode(p)
        #expect(String(decoding: data, as: UTF8.self).contains("\"guitarTab\""))
        #expect(try NibJSON.decode(Paper.self, from: data) == p)
    }
}
