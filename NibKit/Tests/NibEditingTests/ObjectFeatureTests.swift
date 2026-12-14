import CoreGraphics
import Foundation
import NibFormat
import Testing
@testable import NibEditing

@Suite struct StickyNoteTests {
    @Test func toolColorsMatchTheDefaults() {
        #expect(StickyNotes.colors.count == 10)
        #expect(StickyNotes.pastels.first == RGBA(hex: "#FFAEB2FF"))
        #expect(StickyNotes.defaultColor == RGBA(hex: "#FAE778FF"))
        #expect(StickyNotes.colors.last == RGBA(hex: "#FFFFFFFF"))
    }

    @Test func tapPlacesA150PointNoteOnThePage() {
        let n = StickyNotes.note(at: CGPoint(x: 20, y: 600), color: StickyNotes.defaultColor,
                                 pageSize: CGSize(width: 455, height: 588))
        #expect(n.header.frame == Rect(x: 0, y: 438, w: 150, h: 150))
        #expect(n.isSticky && n.sticky?.collapsed == false)
        #expect(n.style.background == StickyNotes.defaultColor)
        #expect(n.style.size == 16)
    }

    @Test func sizesAndShapesResizeAboutTheCentre() {
        let n = StickyNotes.note(at: CGPoint(x: 200, y: 200), color: StickyNotes.white, pageSize: CGSize(width: 455, height: 588))
        let wide = StickyNotes.resized(n, .large, .wide)
        #expect(wide.header.frame.w == 286 && wide.header.frame.h == 165)
        #expect(abs((wide.header.frame.x + wide.header.frame.w / 2) - 200) < 0.01)
        #expect(StickyNotes.classify(wide.header.frame)! == (.large, .wide))
        #expect(StickyNotes.classify(n.header.frame)! == (.medium, .square))
    }

    @Test func collapsedNotesAreHitAtTheirIcon() throws {
        var n = StickyNotes.note(at: CGPoint(x: 200, y: 200), color: StickyNotes.white, pageSize: CGSize(width: 455, height: 588))
        n.sticky?.collapsed = true
        var o = PageObjects.empty(pageId: PageID("P"))
        try PageObjectEditing.insert(.text(n), into: &o)
        let hit = PageObjectEditing.lassoObjects(o)
        #expect(hit.first?.kind == .sticky)
        #expect(hit.first?.frame.size == CGSize(width: 24, height: 24))
        #expect(LassoFilter(stickyNotes: false).includes(.sticky) == false)
    }

    /// Lasso settings saved before the Sticky Notes row existed turn it on.
    @Test func oldLassoSettingsIncludeStickyNotes() throws {
        let old = #"{"handwriting":true,"images":false,"shapes":true,"textBoxes":true}"#
        let f = try JSONDecoder().decode(LassoFilter.self, from: Data(old.utf8))
        #expect(f.stickyNotes && !f.images)
    }
}

@Suite struct LockTests {
    func shape(_ id: String) -> ShapeObject {
        var s = ShapeToolState().shape(.rectangle, frame: CGRect(x: 10, y: 10, width: 50, height: 50))
        s.header.id = id
        return s
    }

    @Test func lockedObjectsLeaveTheLassoButNotATap() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        o.formatVersion = 1
        try PageObjectEditing.insert(.shape(shape("A")), into: &o)
        PageObjectEditing.setLocked(["A"], true, in: &o)
        #expect(o.formatVersion == 2)
        #expect(PageObjectEditing.lassoObjects(o).isEmpty)
        #expect(PageObjectEditing.lassoObjects(o, includeLocked: true).map(\.id) == ["A"])
        PageObjectEditing.setLocked(["A"], false, in: &o)
        #expect(PageObjectEditing.lassoObjects(o).count == 1)
    }

    @Test func copiesOfLockedObjectsAreUnlocked() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        var s = shape("A")
        s.header.locked = true
        try PageObjectEditing.insert(.shape(s), into: &o)
        let ids = try PageObjectEditing.duplicate(["A"], in: &o, offset: CGVector(dx: 5, dy: 5))
        guard case .shape(let copy)? = PageObjectEditing.item(ids[0], in: o) else { Issue.record("no copy"); return }
        #expect(!copy.header.locked)
    }
}

@Suite struct TextListTests {
    @Test func markersAndPrefixes() {
        #expect(TextLists.prefix(.bullet) == "• ")
        #expect(TextLists.prefix(.number, number: 12, indent: 2) == "\t\t12. ")
        #expect(TextLists.prefix(.check, isChecked: true) == "☑ ")
        #expect(TextLists.prefixLength("\t• item", list: .bullet) == 3)
        #expect(TextLists.prefixLength("12. item", list: .number) == 4)
        #expect(TextLists.prefixLength("12.item", list: .number) == 0)
        #expect(TextLists.prefixLength("item", list: .bullet) == 0)
        #expect(TextLists.prefixLength("☑ done", list: .check) == 2)
    }

    @Test func typingAMarkerStartsAList() {
        #expect(TextLists.autoList("- ")! == (.bullet, 2, 0))
        #expect(TextLists.autoList("\t* ")! == (.bullet, 3, 1))
        #expect(TextLists.autoList("1. ")! == (.number, 3, 0))
        #expect(TextLists.autoList("1) ")! == (.number, 3, 0))
        #expect(TextLists.autoList("2. ") == nil)
        #expect(TextLists.autoList("a- ") == nil)
    }

    @Test func numbersCountPerLevelAndRestartAfterPlainText() {
        let n = ParagraphRun(start: 0, length: 0, list: .number)
        let deep = ParagraphRun(start: 0, length: 0, list: .number, indent: 1)
        let bullet = ParagraphRun(start: 0, length: 0, list: .bullet)
        #expect(TextLists.numbers([n, n, deep, deep, n, nil, n]) == [1, 2, 1, 2, 3, nil, 1])
        #expect(TextLists.numbers([n, bullet, n]) == [1, nil, 1])
    }

    @Test func fixupsRenumberAndRestoreMarkers() {
        let text = "1. a\n1. b\nc\n5. d"
        let looks: [(range: Range<Int>, look: ParagraphRun?)] = TextParagraphs.ranges(of: text).enumerated().map { i, r in
            (r, i == 2 ? ParagraphRun(start: 0, length: 0, list: .number) : ParagraphRun(start: 0, length: 0, list: .number))
        }
        // "c" lost its marker (deleted by hand) but is still a list item: it gets "3. ".
        let fixed = TextLists.apply(TextLists.fixups(text: text, looks: looks), to: text)
        #expect(fixed == "1. a\n2. b\n3. c\n4. d")
    }

    func box(_ text: String) -> TextObject {
        TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 200, h: 50)), text: text,
                   runs: [TextRun(start: 0, length: 3, bold: true)])
    }

    @Test func togglingAListWritesAndRemovesMarkers() {
        let t = box("one\ntwo\nthree")
        let numbered = TextLists.toggledList(t, .number, on: true)
        #expect(numbered.text == "1. one\n2. two\n3. three")
        #expect(numbered.paragraphs.allSatisfy { $0.list == .number })
        #expect(numbered.paragraphs.count == 1)
        // The bold run covers its text and the marker in front of it (a marker looks like its text).
        #expect(numbered.runs.first?.start == 0 && numbered.runs.first?.length == 6)
        let bullets = TextLists.toggledList(numbered, .bullet, on: true)
        #expect(bullets.text == "• one\n• two\n• three")
        let plain = TextLists.toggledList(bullets, .bullet, on: false)
        #expect(plain.text == "one\ntwo\nthree")
        #expect(plain.paragraphs.isEmpty)
        #expect(plain.runs.first?.start == 0)
    }

    @Test func replacingKeepsRunsAndParagraphs() {
        var t = box("abc def")
        t.paragraphs = [ParagraphRun(start: 0, length: 7, align: .center)]
        let r = TextLists.replacing(t, location: 3, length: 1, with: "--")
        #expect(r.text == "abc--def")
        #expect(r.runs.first?.length == 5)
        #expect(r.paragraphs.first?.align == .center && r.paragraphs.first?.length == 8)
    }

    @Test func presetsCarryTheirLook() {
        #expect(ParagraphPresets.preset("heading1")?.size == 28)
        #expect(ParagraphPresets.preset("heading1")?.bold == true)
        #expect(ParagraphPresets.preset("nope") == nil)
    }
}

@Suite struct ConnectorTests {
    func box(_ id: String, _ r: CGRect) -> ShapeObject {
        var s = ShapeToolState().shape(.rectangle, frame: r)
        s.header.id = id
        return s
    }

    @Test func endsSnapToTheNearestConnectionPoint() {
        let t = Connectors.Target(id: "A", frame: Rect(x: 0, y: 0, w: 100, h: 50), rotation: 0)
        let (a, p) = Connectors.attachment(near: CGPoint(x: 104, y: 22), targets: [t], tolerance: 12)!
        #expect(a == ShapeAttachment(objectId: "A", at: [1, 0.5]))
        #expect(p == CGPoint(x: 100, y: 25))
        #expect(Connectors.attachment(near: CGPoint(x: 300, y: 300), targets: [t], tolerance: 12) == nil)
    }

    /// m04: a mostly vertical curved connector arrives vertically, and its head lies along the curve.
    @Test func curvedConnectorsArriveAlongTheCurve() {
        let stroke = ShapeStroke(rgba: RGBA(hex: "#000000FF")!, width: 1)
        let loose = Connectors.shape(from: CGPoint(x: 300, y: 100), to: CGPoint(x: 220, y: 400), route: .curved,
                                     start: nil, end: nil, stroke: stroke)
        let r = CGRect(loose.header.frame)
        let (tip, d) = Connectors.arrival(loose, in: r, back: 9)!
        #expect(tip == CGPoint(x: 220, y: 400))
        #expect(d.dy > 0.9)
        // Attached to the right edge of an image, the line arrives moving left.
        let side = Connectors.shape(from: CGPoint(x: 400, y: 100), to: CGPoint(x: 300, y: 300), route: .curved,
                                    start: ShapeAttachment(objectId: "A", at: [0, 0.5]),
                                    end: ShapeAttachment(objectId: "B", at: [1, 0.5]), stroke: stroke)
        let (_, e) = Connectors.arrival(side, in: CGRect(side.header.frame), back: 9)!
        #expect(e.dx < -0.7)
        // The head's base point lies on the drawn curve (within a point).
        let len = Connectors.headLength(width: 1)
        let (t2, d2) = Connectors.arrival(side, in: CGRect(side.header.frame), back: len)!
        let base = CGPoint(x: t2.x - d2.dx * len, y: t2.y - d2.dy * len)
        let path = Connectors.path(side, in: CGRect(side.header.frame))!
        #expect(path.copy(strokingWithWidth: 2, lineCap: .round, lineJoin: .round, miterLimit: 4).contains(base))
    }

    @Test func connectorsFollowTheirObjects() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        try PageObjectEditing.insert(.shape(box("A", CGRect(x: 0, y: 0, width: 100, height: 50))), into: &o)
        try PageObjectEditing.insert(.shape(box("B", CGRect(x: 300, y: 200, width: 100, height: 50))), into: &o)
        var c = Connectors.shape(from: CGPoint(x: 100, y: 25), to: CGPoint(x: 300, y: 225), route: .elbow,
                                 start: ShapeAttachment(objectId: "A", at: [1, 0.5]),
                                 end: ShapeAttachment(objectId: "B", at: [0, 0.5]),
                                 stroke: ShapeStroke(rgba: RGBA(hex: "#000000FF")!, width: 2))
        c.header.id = "C"
        try PageObjectEditing.insert(.shape(c), into: &o)
        #expect(o.formatVersion >= 2)
        // Move B down by 100.
        guard case .shape(var b)? = PageObjectEditing.item("B", in: o) else { Issue.record("no B"); return }
        b.header.frame.y += 100
        PageObjectEditing.replace([.shape(b)], in: &o)
        let followed = Connectors.follow(["B"], in: o)
        #expect(followed.count == 1)
        guard case .shape(let moved)? = followed.first, let (s, e) = Connectors.ends(moved) else { Issue.record("no ends"); return }
        #expect(s == CGPoint(x: 100, y: 25))
        #expect(e == CGPoint(x: 300, y: 325))
        // The elbow runs across, down, across.
        let path = Connectors.path(moved, in: CGRect(moved.header.frame))!
        #expect(path.boundingBox.width == 200 && path.boundingBox.height == 300)
    }

    @Test func duplicatedDiagramsStayConnected() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        try PageObjectEditing.insert(.shape(box("A", CGRect(x: 0, y: 0, width: 100, height: 50))), into: &o)
        var c = Connectors.shape(from: CGPoint(x: 100, y: 25), to: CGPoint(x: 300, y: 225), route: .curved,
                                 start: ShapeAttachment(objectId: "A", at: [1, 0.5]), end: nil,
                                 stroke: ShapeStroke(rgba: RGBA(hex: "#000000FF")!, width: 2))
        c.header.id = "C"
        try PageObjectEditing.insert(.shape(c), into: &o)
        let ids = try PageObjectEditing.duplicate(["A", "C"], in: &o, offset: CGVector(dx: 10, dy: 10))
        guard case .shape(let copy)? = PageObjectEditing.item(ids[1], in: o) else { Issue.record("no copy"); return }
        #expect(copy.start?.objectId == ids[0])
        // Only the connector copied: its end comes loose.
        let alone = try PageObjectEditing.duplicate(["C"], in: &o, offset: CGVector(dx: 10, dy: 10))
        guard case .shape(let loose)? = PageObjectEditing.item(alone[0], in: o) else { Issue.record("no copy"); return }
        #expect(loose.start == nil)
    }
}

@Suite struct AlignmentGuideTests {
    @Test func edgesAndCentresSnap() {
        let page = CGSize(width: 455, height: 588)
        let other = CGRect(x: 100, y: 100, width: 80, height: 40)
        // Left edge 3 pt right of the other's left edge: snaps back, solid guide.
        let r = AlignmentGuides.snap(CGRect(x: 103, y: 300, width: 50, height: 50), to: [other], page: page, tolerance: 6)
        #expect(r.offset.dx == -3)
        #expect(r.guides.first?.isCenter == false)
        #expect(r.guides.first?.axis == .vertical)
        // Centre near the page's centre: dashed guide.
        let c = AlignmentGuides.snap(CGRect(x: 200, y: 400, width: 50, height: 20), to: [], page: page, tolerance: 6)
        #expect(c.offset.dx == 2.5)
        #expect(c.guides.first?.isCenter == true)
        // Nothing near: no change.
        let n = AlignmentGuides.snap(CGRect(x: 10, y: 10, width: 20, height: 20), to: [other], page: page, tolerance: 4)
        #expect(n.offset == .zero && n.guides.isEmpty)
    }
}

/// The eight "Included in Selection" rows.
@Suite struct LassoFilterRowTests {
    func line(arrow: Bool?) -> PageItem {
        .shape(ShapeObject(header: ObjectHeader(z: "a0", frame: Rect(CGRect(x: 0, y: 0, width: 100, height: 10))),
                           shape: .line, points: [[0, 0.5], [1, 0.5]], stroke: nil, fill: nil, arrowEnd: arrow))
    }

    @Test func arrowsAreTheirOwnKind() {
        #expect(PageObjectEditing.kind(of: line(arrow: true)) == .arrow)
        #expect(PageObjectEditing.kind(of: line(arrow: nil)) == .shape)
        var f = LassoFilter.all
        f.arrows = false
        #expect(!f.includes(.arrow))
        #expect(f.includes(.shape))
    }

    @Test func settingsSavedBeforeTheNewRowsTurnThemOn() throws {
        let old = #"{"handwriting":true,"images":false,"shapes":true,"textBoxes":true,"stickyNotes":true}"#
        let f = try JSONDecoder().decode(LassoFilter.self, from: Data(old.utf8))
        #expect(!f.images && f.arrows && f.equations && f.tape)
    }
}
