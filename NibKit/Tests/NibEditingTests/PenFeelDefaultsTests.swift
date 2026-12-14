import Foundation
import Testing
@testable import NibEditing

/// fix/pen-sliders-nib-ink: the brush's Tip Flatness flattens its nib now, so its default is Round (what it drew);
/// a brush feel saved before goes Round once. The ball pen's popover shows Stroke Stabilization only.
@Suite struct PenFeelDefaultsTests {
    @Test func brushStartsRoundTheOthersAsBefore() {
        let s = ToolState()
        #expect(s.feel(for: .brush).tipFlatness == 0)
        #expect(s.feel(for: .fountain) == ToolState.PenFeel())
        #expect(s.feel(for: .ball) == ToolState.PenFeel())
        var t = s
        t.setFeel(ToolState.PenFeel(tipFlatness: 0), for: .brush)
        #expect(t.penFeel.isEmpty, "the brush's default is not stored")
    }

    @Test func savedBrushFlatnessGoesRoundOnce() throws {
        let saved = #"{"version":4,"penFeel":{"brush":{"tipSharpness":0.75,"pressureSensitivity":0.5,"tipFlatness":0.3333333333333333,"stabilization":0.4},"fountain":{"tipSharpness":0.5,"pressureSensitivity":0.5,"tipFlatness":0.6666666666666666,"stabilization":0}}}"#
        let s = try JSONDecoder().decode(ToolState.self, from: Data(saved.utf8)).normalized()
        #expect(s.feel(for: .brush).tipFlatness == 0)
        #expect(s.feel(for: .brush).tipSharpness == 0.75 && s.feel(for: .brush).stabilization == 0.4)
        #expect(s.feel(for: .fountain).tipFlatness == 2.0 / 3, "only the brush is reset")
        // Saved again (version 5), a brush flattened on purpose stays flat.
        var flat = s
        flat.setFeel(ToolState.PenFeel(tipFlatness: 2.0 / 3), for: .brush)
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(flat)).normalized()
        #expect(back.feel(for: .brush).tipFlatness == 2.0 / 3)
    }

    @Test func eachPenShowsItsSliders() {
        #expect(ToolState.PenType.ball.sliders == [.stabilization])
        #expect(ToolState.PenType.fountain.sliders == [.tipSharpness, .pressureSensitivity, .tipFlatness, .stabilization])
        #expect(ToolState.PenType.brush.sliders == ToolState.PenType.fountain.sliders)
    }
}
