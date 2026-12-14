import CoreGraphics
import Foundation
import NibFormat
import NibShapes
import Testing
@testable import NibEditing

@Suite struct ShapeObjectsTests {
    func rect(_ id: String = "S", frame: CGRect = CGRect(x: 100, y: 100, width: 80, height: 40)) -> ShapeObject {
        var s = ShapeToolState().shape(.rectangle, frame: frame)
        s.header.id = id
        return s
    }

    @Test func toolMakesTheDefaultShape() {
        let s = ShapeToolState().shape(.ellipse, frame: CGRect(x: 10, y: 20, width: -30, height: 40))
        #expect(s.header.frame == Rect(x: -20, y: 20, w: 30, h: 40))
        #expect(s.stroke?.width == 1.7)
        #expect(s.stroke?.rgba == RGBA(hex: "#1E1B1BFF"))
        #expect(s.fill == RGBA(hex: "#1E1B1B1A"))
    }

    @Test func insertingAShapeMarksTheFileVersionOne() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        o.formatVersion = 0
        try PageObjectEditing.insert(.text(TextObject(header: ObjectHeader(z: "a0", frame: Rect(x: 0, y: 0, w: 1, h: 1)),
                                                      text: "x")), into: &o)
        #expect(o.formatVersion == 0)
        try PageObjectEditing.insert(.shape(rect()), into: &o)
        #expect(o.formatVersion == 1)
        #expect(o.minReaderFormatVersion == 0)
        #expect(PageObjectEditing.lassoObjects(o).map(\.kind).contains(.shape))
    }

    @Test func recolorKeepsFillAlpha() throws {
        var o = PageObjects.empty(pageId: PageID("P"))
        try PageObjectEditing.insert(.shape(rect()), into: &o)
        PageObjectEditing.recolor(["S"], to: RGBA(hex: "#F33F3FFF")!, in: &o)
        guard case .shape(let s)? = PageObjectEditing.item("S", in: o) else { Issue.record("missing"); return }
        #expect(s.stroke?.rgba == RGBA(hex: "#F33F3FFF"))
        #expect(s.fill == RGBA(hex: "#F33F3F1A"))
        PageObjectEditing.restyleShapes(["S"], in: &o) { $0.stroke?.dash = .dotted; $0.fill = nil }
        guard case .shape(let t)? = PageObjectEditing.item("S", in: o) else { Issue.record("missing"); return }
        #expect(t.stroke?.dash == .dotted && t.fill == nil)
    }

    @Test func hitTestsFillAndOutline() {
        let filled = rect()
        #expect(ShapeGeometry.hit(filled, at: CGPoint(x: 140, y: 120)))
        #expect(!ShapeGeometry.hit(filled, at: CGPoint(x: 300, y: 300)))
        var line = ShapeToolState().shape(.line, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        line.points = [[0, 0], [1, 1]]
        #expect(ShapeGeometry.hit(line, at: CGPoint(x: 52, y: 48)))
        #expect(!ShapeGeometry.hit(line, at: CGPoint(x: 90, y: 10)))
        var turned = rect(frame: CGRect(x: 0, y: 0, width: 100, height: 10))
        turned.header.rotation = .pi / 2
        // Turned a quarter: now a tall thin bar through the centre (50, 5).
        #expect(ShapeGeometry.hit(turned, at: CGPoint(x: 50, y: 40)))
        #expect(!ShapeGeometry.hit(turned, at: CGPoint(x: 95, y: 5)))
    }

    @Test func autoShapeTurnsFittedShapesIntoObjects() throws {
        let tool = ShapeToolState()
        let circle = try #require(AutoShape.object(from: .circle(center: CGPoint(x: 50, y: 50), radius: 20), tool: tool))
        #expect(circle.shape == .ellipse && circle.header.frame == Rect(x: 30, y: 30, w: 40, h: 40))
        let square = try #require(AutoShape.object(from: .rectangle(corners: [
            CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 50), CGPoint(x: 100, y: 50), CGPoint(x: 100, y: 0)]), tool: tool))
        #expect(square.shape == .rectangle && square.header.rotation == 0)
        #expect(square.header.frame == Rect(x: 0, y: 0, w: 100, h: 50))
        let tri = try #require(AutoShape.object(from: .triangle(corners: [
            CGPoint(x: 0, y: 100), CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 100)]), tool: tool))
        #expect(tri.shape == .polygon && tri.points == [[0, 1], [0.5, 0], [1, 1]])
        let line = try #require(AutoShape.object(from: .line(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 110, y: 10)),
                                                 tool: tool))
        #expect(line.shape == .line && line.fill == nil)
        #expect(ShapeGeometry.isOpen(line))
    }

    @Test func rotationSnapsToRightAngles() {
        let c = CGPoint(x: 0, y: 0)
        let a = SelectionTransform.rotation(about: c, from: CGPoint(x: 0, y: 10), to: CGPoint(x: -10, y: 0.3))
        #expect(abs(a - .pi / 2) < 0.0001)
        let b = SelectionTransform.rotation(about: c, from: CGPoint(x: 0, y: 10), to: CGPoint(x: -10, y: 10))
        #expect(abs(b - .pi / 4) < 0.0001)
    }

    @Test func rotatingAnObjectTurnsItAboutTheSelectionCentre() {
        let s = rect(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        let t = SelectionTransform.rotate(.pi / 2, about: CGPoint(x: 0, y: 0))
        guard case .shape(let r) = SelectionTransform.apply(t, to: .shape(s)) else { Issue.record("kind"); return }
        #expect(abs(r.header.rotation - .pi / 2) < 1e-9)
        // Centre (50, 10) turns to (-10, 50); the frame keeps its size.
        #expect(abs(r.header.frame.x - -60) < 1e-6 && abs(r.header.frame.y - 40) < 1e-6)
        #expect(abs(r.header.frame.w - 100) < 1e-6 && abs(r.header.frame.h - 20) < 1e-6)
    }

    @Test func edgeResizeScalesOneAxis() {
        let b = CGRect(x: 0, y: 0, width: 100, height: 50)
        let t = SelectionTransform.resize(b, edge: .right, to: CGPoint(x: 200, y: 999))
        #expect(b.applying(t) == CGRect(x: 0, y: 0, width: 200, height: 50))
        let p = SelectionTransform.resize(b, edge: .right, to: CGPoint(x: 200, y: 0), proportional: true)
        // Proportional: the other axis grows about the dragged edge's middle line.
        #expect(b.applying(p) == CGRect(x: 0, y: -25, width: 200, height: 100))
        let c = SelectionTransform.resize(b, edge: .bottom, to: CGPoint(x: 0, y: 75), fromCenter: true)
        #expect(b.applying(c).standardized == CGRect(x: 0, y: -25, width: 100, height: 100))
        // Never flipped through the opposite edge.
        let f = SelectionTransform.resize(b, edge: .left, to: CGPoint(x: 300, y: 0))
        #expect(b.applying(f).standardized.width >= 12 - 1e-9)
        let corner = SelectionTransform.resizeFromCenter(b, corner: .bottomRight, to: CGPoint(x: 150, y: 75))
        #expect(b.applying(corner).standardized == CGRect(x: -50, y: -25, width: 200, height: 100))
    }

    @Test func oneAxisResizeKeepsImageAspectAndTextSize() {
        let t = SelectionTransform.resize(CGRect(x: 0, y: 0, width: 100, height: 100), edge: .right,
                                          to: CGPoint(x: 400, y: 0))
        let image = PageItem.image(ImageObject(header: ObjectHeader(id: "I", z: "a0", frame: Rect(x: 0, y: 0, w: 100, h: 50)),
                                               asset: "assets/a.png", pixelSize: Size(w: 200, h: 100)))
        guard case .image(let i) = SelectionTransform.apply(t, to: image) else { Issue.record("kind"); return }
        #expect(abs(i.header.frame.w / i.header.frame.h - 2) < 1e-9)
        let text = PageItem.text(TextObject(header: ObjectHeader(id: "T", z: "a0", frame: Rect(x: 0, y: 0, w: 100, h: 30)),
                                            text: "Hi", style: TextRuns.defaultStyle))
        guard case .text(let tx) = SelectionTransform.apply(t, to: text) else { Issue.record("kind"); return }
        #expect(tx.style.size == 22)
        #expect(abs(tx.header.frame.w - 400) < 1e-9 && abs(tx.header.frame.h - 30) < 1e-9)
        let shape = PageItem.shape(rect(frame: CGRect(x: 0, y: 0, width: 100, height: 50)))
        guard case .shape(let sh) = SelectionTransform.apply(t, to: shape) else { Issue.record("kind"); return }
        #expect(abs(sh.header.frame.w - 400) < 1e-9 && sh.stroke?.width == 1.7)
    }

    @Test func lassoFilterReadsOldSettingsWithShapesOn() throws {
        let old = #"{"mode":"freehand","filter":{"handwriting":true,"images":false,"textBoxes":true}}"#
        let o = try JSONDecoder().decode(LassoOptions.self, from: Data(old.utf8))
        #expect(o.filter.shapes && !o.filter.images)
        #expect(!LassoFilter(shapes: false).includes(.shape))
    }

    @Test func textDefaultsAndSizeControls() throws {
        let d = TextToolDefaults()
        #expect(d.style.size == 22 && d.style.font == "modern" && !d.pinned)
        for size in [6.0, 12, 22, 48, 100] {
            #expect(TextToolDefaults.size(forSlider: TextToolDefaults.sliderValue(for: size)) == size)
        }
        #expect(TextToolDefaults.stepped(22, up: true) == 23)
        #expect(TextToolDefaults.stepped(22.5, up: false) == 22)
        #expect(TextToolDefaults.stepped(100, up: true) == 100)
        var style = TextRuns.defaultStyle
        TextBoxPresets.apply(TextBoxPresets.all[2], to: &style)
        #expect(TextBoxPresets.index(of: style) == 2)
        #expect(TextBoxPresets.index(of: TextRuns.defaultStyle) == 0)
        #expect(TextBoxPresets.all.count == 10)
    }
}
