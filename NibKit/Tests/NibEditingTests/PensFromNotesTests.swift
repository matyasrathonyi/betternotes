import CryptoKit
import Foundation
import NibEditing
import NibFormat
import NibInkFile
import NibStroke
import Testing

/// "Pens you wrote with": the pens offered from imported strokes, how they are added to saved styles, and
/// that reading a notebook writes nothing.
struct PensFromNotesTests {
    typealias Rule = PensFromNotes.Rule

    static let black = InkColor(r: 0x1E / 255, g: 0x1B / 255, b: 0x1B / 255)
    static let red = InkColor(r: 0.85, g: 0.1, b: 0.1)
    static let blue = InkColor(r: 0.1, g: 0.3, b: 0.9)

    /// A straight stroke `length` points long on a 612 pt page.
    static func stroke(_ tool: EngineTool = .ballPen, _ color: InkColor = black, slot: Double = 2.7,
                       length: Double = 2000, pageWidth: Double = 612, dash: StrokeDash? = nil,
                       shape: Bool = false) -> EngineStroke {
        let width: Double = switch tool {
        case .ballPen: SlotWidths.ballPenWidth(slotPoints: slot, pageWidth: pageWidth)
        case .fountainPen: SlotWidths.pressurePenWidth(.fountain, slotPoints: slot, pageWidth: pageWidth)
        case .brushPen: SlotWidths.pressurePenWidth(.brush, slotPoints: slot, pageWidth: pageWidth)
        default: 10
        }
        let n = 20
        let points = (0...n).map { i in
            StrokePoint(x: 50 + length * Double(i) / Double(n), y: 100, t: Double(i) * 0.01, r: width / 2)
        }
        return EngineStroke(tool: tool, color: color, width: width, points: points,
                            dash: dash.map { StrokeDash.Pattern($0, width: width) }, shape: shape)
    }

    static func tally(_ strokes: [EngineStroke], pageWidth: Double = 612) -> PensFromNotes.Tally {
        var t = PensFromNotes.Tally()
        for s in strokes { t.add(PensFromNotes.use(of: s, pageWidth: pageWidth)) }
        return t
    }

    // MARK: Widths

    @Test func storedWidthsGoBackToTheirSlots() {
        for page in [612.0, 455.04, 834.0] {
            for (tool, type) in [(EngineTool.ballPen, ToolState.PenType.ball), (.fountainPen, .fountain), (.brushPen, .brush)] {
                for slot in [1.8, 2.7, 4.5, 3.3, 0.9] {
                    let s = Self.stroke(tool, slot: slot, pageWidth: page)
                    let back = PensFromNotes.slotWidth(s.width, penType: type, pageWidth: page)
                    #expect(abs(back - slot) <= 0.011, "\(tool) slot \(slot) on \(page): \(back)")
                }
            }
        }
    }

    @Test func widthsNearAPresetSnapToItsSlot() {
        // 0.92 mm is within 0.03 mm of the 0.90 mm slot: the middle slot exactly.
        let w = SlotWidths.pagePoints(millimetres: 0.92, pageWidth: 612)
        #expect(PensFromNotes.slotWidth(w, penType: .ball, pageWidth: 612) == 2.7)
        // Outside the slider: clamped to its ends.
        #expect(PensFromNotes.slotWidth(0.0001, penType: .ball, pageWidth: 612) == 0.5)
        #expect(PensFromNotes.slotWidth(500, penType: .ball, pageWidth: 612) == 6.0)
    }

    // MARK: Which strokes count

    @Test func onlyOpaquePenStrokesCount() {
        #expect(PensFromNotes.use(of: Self.stroke(.highlighter), pageWidth: 612) == nil)
        #expect(PensFromNotes.use(of: Self.stroke(.pencil), pageWidth: 612) == nil)
        #expect(PensFromNotes.use(of: Self.stroke(shape: true), pageWidth: 612) == nil)
        let translucent = InkColor(r: 1, g: 0.9, b: 0, a: 0.35)
        #expect(PensFromNotes.use(of: Self.stroke(.ballPen, translucent), pageWidth: 612) == nil)
        // A near-white pen covers mistakes on white paper; a pale yellow pen still writes.
        #expect(PensFromNotes.use(of: Self.stroke(.ballPen, InkColor(r: 0.988, g: 0.988, b: 0.988)), pageWidth: 612) == nil)
        #expect(PensFromNotes.use(of: Self.stroke(.ballPen, InkColor(r: 1, g: 1, b: 1)), pageWidth: 612) == nil)
        #expect(PensFromNotes.use(of: Self.stroke(.ballPen, InkColor(r: 1, g: 0.875, b: 0)), pageWidth: 612) != nil)
        let use = PensFromNotes.use(of: Self.stroke(.fountainPen, dash: .dotted), pageWidth: 612)
        #expect(use?.penType == .fountain)
        #expect(use?.dash == .dotted)
        #expect(use?.color == RGBA(hex: "#1E1B1B"))
        #expect(abs((use?.length ?? 0) - 2000) < 1e-6)
    }

    @Test func inkLengthIsScaledToTheReferencePage() {
        // The same stroke on a page twice as wide is half as much of the page.
        let use = PensFromNotes.use(of: Self.stroke(length: 2000, pageWidth: 1224), pageWidth: 1224)
        #expect(abs((use?.length ?? 0) - 1000) < 1e-6)
        #expect(use?.width == 2.7)
    }

    // MARK: Grouping

    @Test func inkLengthOutweighsStrokeCount() {
        // 300 short blue dots (3 pt each, 900 pt in all) against one long black line of 5,000 pt.
        let dots = (0..<300).map { _ in Self.stroke(.ballPen, Self.blue, length: 3) }
        let pens = PensFromNotes.pens(from: Self.tally(dots + [Self.stroke(length: 5000)]))
        #expect(pens.count == 1)
        #expect(pens.first?.style.color == RGBA(hex: "#1E1B1B"))
    }

    @Test func nearColoursAndWidthsMergeIntoTheHeaviestPen() {
        let nearBlack = InkColor(r: 0x22 / 255, g: 0x1E / 255, b: 0x1E / 255)
        let w = SlotWidths.pagePoints(millimetres: 0.97, pageWidth: 612)
        var slightlyWider = Self.stroke(length: 1500)
        slightlyWider.width = w
        let strokes = [Self.stroke(length: 4000), Self.stroke(.ballPen, nearBlack, length: 3000), slightlyWider,
                       Self.stroke(.ballPen, Self.red, length: 3000)]
        let pens = PensFromNotes.pens(from: Self.tally(strokes))
        #expect(pens.count == 2)
        #expect(pens[0].style.color == RGBA(hex: "#1E1B1B"))
        #expect(pens[0].style.width == 2.7)
        #expect(abs(pens[0].length - 8500) < 1e-6)
        #expect(pens[1].style.color == RGBA(red: 0.85, green: 0.1, blue: 0.1))
    }

    @Test func differentPensWidthsAndLineStylesStayApart() {
        let strokes = [Self.stroke(.ballPen, slot: 2.7), Self.stroke(.fountainPen, slot: 2.7),
                       Self.stroke(.ballPen, slot: 1.8), Self.stroke(.ballPen, slot: 2.7, dash: .dashed)]
        let pens = PensFromNotes.pens(from: Self.tally(strokes))
        #expect(pens.count == 4)
    }

    @Test func smallPensAndTheCapAreApplied() {
        var rule = Rule()
        rule.minLength = 1000
        // Six pens: five big ones, one at 2% of the ink.
        let colors: [InkColor] = [Self.black, Self.red, Self.blue, InkColor(r: 0.1, g: 0.6, b: 0.2),
                                  InkColor(r: 0.6, g: 0.2, b: 0.7)]
        var strokes = colors.enumerated().map { i, c in Self.stroke(.ballPen, c, length: 20000 - Double(i) * 1000) }
        strokes.append(Self.stroke(.ballPen, InkColor(r: 1, g: 0.5, b: 0), length: 1900))
        let pens = PensFromNotes.pens(from: Self.tally(strokes), rule: rule)
        #expect(pens.count == rule.maxPens)
        #expect(pens.map(\.style.color) == colors.prefix(4).map { RGBA(red: $0.r, green: $0.g, blue: $0.b) })
        #expect(pens.allSatisfy { $0.share >= rule.minShare })
        // A library with a few doodles offers nothing.
        #expect(PensFromNotes.pens(from: Self.tally([Self.stroke(length: 300)])).isEmpty)
    }

    @Test func tallyOrderDoesNotDependOnInsertion() {
        let strokes = [Self.stroke(.ballPen, Self.red, length: 3000), Self.stroke(.ballPen, Self.blue, length: 3000)]
        let a = PensFromNotes.pens(from: Self.tally(strokes)), b = PensFromNotes.pens(from: Self.tally(strokes.reversed()))
        #expect(a.count == 2 && b.count == 2)
        // Each found pen gets a new id; everything else is the same.
        #expect(zip(a, b).allSatisfy { $0.style.matches($1.style) && $0.length == $1.length })
    }

    // MARK: Adding to saved styles

    static func style(_ hex: String, width: Double = 2.7, pen: ToolState.PenType = .ball) -> SavedPenStyle {
        SavedPenStyle(penType: pen, color: RGBA(hex: hex)!, width: width, dash: .solid)
    }

    @Test func addingKeepsTheUsersStylesAndLeavesRoom() {
        var state = ToolState()
        let mine = [Self.style("#112233FF"), Self.style("#1E1B1BFF", width: 1.8)]
        state.savedPenStyles = mine
        let found = [Self.style("#1F1C1CFF", width: 1.8), Self.style("#AA0000FF"), Self.style("#0000AAFF"),
                     Self.style("#00AA00FF"), Self.style("#AA00AAFF"), Self.style("#AAAA00FF")]
        let (next, added) = state.addingImportedPens(found)
        // The near-black thin pen is the user's own; four places are left of six (8 minus 2 kept free).
        #expect(Array(next.savedPenStyles.prefix(2)) == mine)
        #expect(added.map(\.color.hex) == ["#AA0000FF", "#0000AAFF", "#00AA00FF", "#AA00AAFF"])
        #expect(next.savedPenStyles.count == 6)
        // Again: nothing more (all present, and no room).
        #expect(next.addingImportedPens(found).added.isEmpty)
        // A full list is never touched.
        var full = ToolState()
        full.savedPenStyles = (0..<8).map { Self.style(String(format: "#%02X0000FF", $0 * 20)) }
        #expect(full.addingImportedPens(found).state == full)
    }

    @Test func mergingAddsStylesHeldElsewhereOnce() {
        var state = ToolState()
        state.savedPenStyles = [Self.style("#112233FF")]
        let added = [Self.style("#AA0000FF"), Self.style("#112233FF")]
        let merged = state.mergingSavedPenStyles(added)
        #expect(merged.savedPenStyles.map(\.color.hex) == ["#112233FF", "#AA0000FF"])
        #expect(merged.mergingSavedPenStyles(added) == merged)
    }

    // MARK: Reading a stored notebook

    /// A notebook package with two inked pages and one blank page, written by hand (manifest plus `.nibink`).
    static func makeNotebook(in folder: URL) throws -> URL {
        let pkg = folder.appending(path: "Test.nibnote", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pkg.appending(path: NibFormat.inkFolder), withIntermediateDirectories: true)
        let a = Page(size: .letter, inked: true), b = Page(size: Size(w: 1224, h: 1584), inked: true), c = Page()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        func write(_ page: Page, _ strokes: [EngineStroke]) throws {
            try NibInkFile.encode(strokes.map { NibInkFile.Stroke(stroke: $0, createdAt: date) })
                .write(to: pkg.appending(path: page.ink))
        }
        try write(a, [Self.stroke(length: 3000), Self.stroke(.highlighter, length: 3000)])
        try write(b, [Self.stroke(.fountainPen, Self.red, length: 4000, pageWidth: 1224)])
        let manifest = Manifest(title: "Test", pages: [a, b, c])
        try NibJSON.encode(manifest).write(to: pkg.appending(path: NibFormat.manifestFileName))
        return pkg
    }

    /// Every file under `url`, with its bytes' hash and modification date.
    static func snapshot(_ url: URL) -> [String: String] {
        var out: [String: String] = [:]
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey])
        while let u = e?.nextObject() as? URL {
            let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
            let hash = (try? Data(contentsOf: u)).map { SHA256.hash(data: $0).description } ?? "dir"
            out[u.path] = "\(hash) \(date)"
        }
        return out
    }

    @Test func readsStoredPagesAndWritesNothing() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "pens-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pkg = try Self.makeNotebook(in: tmp)
        let before = Self.snapshot(tmp)
        let tally = PensFromNotes.tally(notebook: pkg)
        #expect(Self.snapshot(tmp) == before)
        #expect(tally.pages == 2)
        #expect(tally.unreadablePages == 0)
        #expect(tally.strokes == 3)
        #expect(tally.penStrokes == 2)
        let pens = PensFromNotes.pens(from: tally)
        // The fountain line is 4,000 pt on a page twice as wide: 2,000, less than the black 3,000.
        #expect(pens.map(\.style.penType) == [.ball, .fountain])
        #expect(pens.map(\.style.width) == [2.7, 2.7])
        #expect(abs(pens[1].length - 2000) < 0.5)
        // The page limit reads fewer pages.
        #expect(PensFromNotes.tally(notebook: pkg, pageLimit: 1).pages == 1)
    }

    @Test func damagedPagesAreCountedNotFatal() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "pens-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pkg = try Self.makeNotebook(in: tmp)
        let manifest = try NibJSON.decode(Manifest.self, from: Data(contentsOf: pkg.appending(path: NibFormat.manifestFileName)))
        try Data("not ink".utf8).write(to: pkg.appending(path: manifest.pages[1].ink))
        let tally = PensFromNotes.tally(notebook: pkg)
        #expect(tally.pages == 2)
        #expect(tally.unreadablePages == 1)
        #expect(PensFromNotes.tally(notebook: tmp.appending(path: "missing.nibnote")) == PensFromNotes.Tally())
    }

    @Test func spreadPicksEvenlyInOrder() {
        #expect(PensFromNotes.spread(Array(0..<10), limit: 5) == [0, 2, 4, 6, 8])
        #expect(PensFromNotes.spread(Array(0..<3), limit: 5) == [0, 1, 2])
        #expect(PensFromNotes.spread(Array(0..<3), limit: nil) == [0, 1, 2])
        #expect(PensFromNotes.spread(Array(0..<3), limit: 0) == [])
    }

    // MARK: Row labels

    @Test func penLabelsNameTheColourAndTheRealWidth() {
        let w = SlotWidths.slotKnots
        // The import fixture's pens: slot 2.03 pt, 0.453 mm in the file (a tenth would round it to 0.5).
        let thin = 2.03
        let styles = [
            SavedPenStyle(penType: .ball, color: RGBA(hex: "#000000FF")!, width: thin, dash: .solid),
            SavedPenStyle(penType: .ball, color: RGBA(hex: "#D20000FF")!, width: thin, dash: .solid),
            SavedPenStyle(penType: .ball, color: RGBA(hex: "#007AFFFF")!, width: thin, dash: .solid),
            SavedPenStyle(penType: .ball, color: RGBA(hex: "#F59A23FF")!, width: thin, dash: .solid),
            SavedPenStyle(penType: .ball, color: RGBA(hex: "#239CFFFF")!, width: thin, dash: .solid),
            SavedPenStyle(penType: .fountain, color: RGBA(hex: "#007355FF")!, width: w[1].points, dash: .dashed),
        ]
        let labels = ImportedPenLabel.labels(styles)
        #expect(labels == [
            "Black Ball Pen, 0.45 mm, Solid",
            "Red Ball Pen, 0.45 mm, Solid",
            "Blue Ball Pen, 0.45 mm, Solid",
            "Orange Ball Pen, 0.45 mm, Solid",
            // Two blues the names cannot tell apart are numbered.
            "Blue Ball Pen (2), 0.45 mm, Solid",
            "Teal \(ToolState.PenType.fountain.title), \(ImportedPenLabel.millimetresText(w[1].millimetres)), Dashed",
        ])
        #expect(Set(labels).count == labels.count)
        #expect(ImportedPenLabel.millimetresText(0.9) == "0.9 mm")
        #expect(ImportedPenLabel.millimetresText(1.5) == "1.5 mm")
        #expect(ImportedPenLabel.millimetresText(0.4533) == "0.45 mm")
    }
}
