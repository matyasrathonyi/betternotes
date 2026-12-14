import XCTest
@testable import NibStroke

/// The hover preview's nib per tool comes from the stroke style the engine draws with.
final class HoverNibTests: XCTestCase {
    private let ink = InkColor(r: 0, g: 0, b: 0, a: 1)

    func testRoundToolsAreAsWideAsTheirLine() {
        for tool in [EngineTool.ballPen, .brushPen, .highlighter, .pencil] {
            let nib = HoverNib.ink(StrokeStyle(tool: tool, color: ink, width: 3.4))
            XCTAssertEqual(nib.kind, .ink, "\(tool)")
            XCTAssertTrue(nib.isRound, "\(tool)")
            XCTAssertEqual(nib.width, 2 * BallPen.radius(width: 3.4), accuracy: 1e-9, "\(tool)")
        }
    }

    func testFountainIsAFlatNibAtItsAngle() {
        // Tip Flatness 33% (the default): ratio 0.6; the long axis lies across the nib angle pi/6.
        let plain = HoverNib.ink(StrokeStyle(tool: .fountainPen, color: ink, width: 2))
        XCTAssertFalse(plain.isRound)
        XCTAssertEqual(plain.ratio, 0.6, accuracy: 1e-9)
        XCTAssertEqual(plain.angle, .pi / 6 + .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(plain.angle(roll: 1.0), plain.angle, accuracy: 1e-9, "the nib turned without React to Pen Rotation")

        let flat = HoverNib.ink(StrokeStyle(tool: .fountainPen, color: ink, width: 2, feel: InkFeel(tipFlatness: 1)))
        XCTAssertEqual(flat.ratio, 0.1, accuracy: 1e-9)
        let round = HoverNib.ink(StrokeStyle(tool: .fountainPen, color: ink, width: 2, feel: InkFeel(tipFlatness: 0)))
        XCTAssertTrue(round.isRound)

        // React to Pen Rotation: the long axis turns with the Pencil Pro's roll, as the strokes' nib does.
        let rolled = HoverNib.ink(StrokeStyle(tool: .fountainPen, color: ink, width: 2, followsRoll: true))
        XCTAssertEqual(rolled.angle(roll: 1.0), 1.0 + .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(rolled.angle(roll: nil), .pi / 6 + .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(rolled.angle(roll: .nan), .pi / 6 + .pi / 2, accuracy: 1e-9)
    }

    func testEraserIsARingItsDiameter() {
        let ring = HoverNib.eraser(diameter: 24)
        XCTAssertEqual(ring.kind, .ring)
        XCTAssertTrue(ring.isRound)
        XCTAssertEqual(ring.width, 24)
        XCTAssertEqual(HoverNib.eraser(diameter: .nan).width, 0)
    }

    /// The Stroke eraser's preview is a small x, not a ring.
    func testStrokeEraserIsASmallCross() {
        XCTAssertEqual(HoverNib.strokeEraser.kind, .cross)
        XCTAssertTrue(HoverNib.strokeEraser.isRound)
        XCTAssertGreaterThan(HoverNib.strokeEraser.width, 0)
    }
}
