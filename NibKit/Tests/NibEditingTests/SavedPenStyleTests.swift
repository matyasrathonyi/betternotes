import Foundation
import Testing
import NibEditing
import NibFormat

/// Saved pen styles.
@Suite struct SavedPenStyleTests {
    let green = RGBA(hex: "#00FF00FF")!
    let purple = RGBA(hex: "#8000FFFF")!

    /// Brush pen, a custom colour, the thick slot, Dotted (acceptance step 1).
    func brushState() -> ToolState {
        var s = ToolState()
        s.penType = .brush
        s.selectWidth(2)
        s.setSelectedColor(purple)
        s.penDash = .dotted
        return s
    }

    @Test func currentStyleIsTheSelectedSlots() {
        let s = brushState()
        let style = s.currentPenStyle
        #expect(style.penType == .brush && style.color == purple && style.width == s.pen.widths[2] && style.dash == .dotted)
    }

    @Test func savedStylesRoundTripThroughTheStore() {
        let store = ToolStateStore(key: "test")
        let defaults = TestDefaults()
        let saved = try! #require(brushState().savingCurrentPenStyle())
        store.save(saved, to: defaults)
        let loaded = store.load(from: defaults)
        #expect(loaded.savedPenStyles == saved.savedPenStyles)
        #expect(loaded.savedPenStyles.count == 1)
    }

    @Test func stateWithoutTheFieldOrWithUnknownFieldsLoads() throws {
        // Saved by a build before saved styles: the field is missing.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ToolState())) as! [String: Any]
        json.removeValue(forKey: "savedPenStyles")
        var s = try JSONDecoder().decode(ToolState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(s.savedPenStyles.isEmpty)
        // A style with a field from a newer build still loads.
        let style: [String: Any] = ["id": UUID().uuidString, "penType": "ball", "color": "#00FF00FF", "width": 2.7,
                                    "dash": "dashed", "name": "later"]
        json["savedPenStyles"] = [style]
        s = try JSONDecoder().decode(ToolState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(s.savedPenStyles.count == 1 && s.savedPenStyles[0].dash == .dashed && s.savedPenStyles[0].penType == .ball)
        // A list that cannot be read is dropped, the rest of the state stays.
        json["savedPenStyles"] = "nonsense"
        json["penType"] = "brush"
        s = try JSONDecoder().decode(ToolState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(s.savedPenStyles.isEmpty && s.penType == .brush)
    }

    @Test func applySelectsMatchingSlots() {
        let saved = try! #require(brushState().savingCurrentPenStyle())
        var other = saved
        other.penType = .ball
        other.selectWidth(0)
        other.selectColor(2)
        other.penDash = .solid
        other.select(.highlighter)
        let applied = other.applying(saved.savedPenStyles[0])
        #expect(applied.tool == .pen && applied.penType == .brush)
        // Purple and the thick width are still in their slots: selected, nothing overwritten.
        #expect(applied.pen.widthIndex == 2 && applied.pen.colorIndex == saved.pen.colorIndex)
        #expect(applied.pen.colors == other.pen.colors && applied.pen.widths == other.pen.widths)
        #expect(applied.penDash == .dotted)
        #expect(applied.selectedPenStyleID == saved.savedPenStyles[0].id)
    }

    @Test func applyOverwritesOnlyTheSelectedSlots() {
        let style = SavedPenStyle(penType: .fountain, color: green, width: 6.25, dash: .dashed)
        var s = ToolState()
        s.selectWidth(0)
        s.selectColor(1)
        let before = s
        let applied = s.applying(style)
        #expect(applied.pen.colors[1] == green && applied.pen.widths[0] == 6.25)
        #expect(applied.pen.colorIndex == 1 && applied.pen.widthIndex == 0)
        for i in applied.pen.colors.indices where i != 1 { #expect(applied.pen.colors[i] == before.pen.colors[i]) }
        for i in applied.pen.widths.indices where i != 0 { #expect(applied.pen.widths[i] == before.pen.widths[i]) }
    }

    @Test func dashLandsOnTheSelectedSlot() {
        var s = ToolState()
        s.penDashes = [.solid, .dashed, .solid]
        let thick = SavedPenStyle(penType: .ball, color: s.pen.colors[0], width: s.pen.widths[2], dash: .dotted)
        let applied = s.applying(thick)
        #expect(applied.penDashes == [.solid, .dashed, .dotted])
        // D1's Dash-Dot is a style like the others.
        let dashDot = SavedPenStyle(penType: .fountain, color: s.pen.colors[0], width: s.pen.widths[0], dash: .dashDotted)
        #expect(s.applying(dashDot).penDashes == [.dashDotted, .dashed, .solid])
        // The width matches within the tolerance only.
        let near = SavedPenStyle(penType: .ball, color: s.pen.colors[0], width: s.pen.widths[0] + 0.004, dash: .solid)
        #expect(s.applying(near).pen.widthIndex == 0 && s.applying(near).pen.widths == s.pen.widths)
    }

    @Test func duplicateAndCapAreRefused() {
        var s = brushState()
        s = try! #require(s.savingCurrentPenStyle())
        #expect(s.savePenStyleBlock == .alreadySaved)
        #expect(s.savingCurrentPenStyle() == nil)
        // A width within the tolerance is the same style.
        var near = s
        near.setSelectedWidth(s.pen.width + 0.004)
        #expect(near.savingCurrentPenStyle() == nil)
        // Other widths fill the list up to the cap.
        var w = 1.0
        while s.savedPenStyles.count < ToolState.maxSavedPenStyles {
            s.setSelectedWidth(w)
            s = try! #require(s.savingCurrentPenStyle())
            w += 1
        }
        s.setSelectedWidth(w)
        #expect(s.savePenStyleBlock == .full)
        #expect(s.savingCurrentPenStyle() == nil)
    }

    @Test func removeAndMove() {
        var s = ToolState()
        for i in 0..<4 {
            s.setSelectedWidth(Double(i + 1))
            s = try! #require(s.savingCurrentPenStyle())
        }
        let ids = s.savedPenStyles.map(\.id)
        let moved = s.movingPenStyle(from: 0, to: 2)
        #expect(moved.savedPenStyles.map(\.id) == [ids[1], ids[2], ids[0], ids[3]])
        #expect(s.movingPenStyle(from: 3, to: 0).savedPenStyles.map(\.id) == [ids[3], ids[0], ids[1], ids[2]])
        #expect(s.movingPenStyle(from: 9, to: 0) == s)
        let removed = moved.removingPenStyle(id: ids[2])
        #expect(removed.savedPenStyles.map(\.id) == [ids[1], ids[0], ids[3]])
    }

    @Test func noSelectionOffThePen() {
        var s = try! #require(brushState().savingCurrentPenStyle())
        #expect(s.selectedPenStyleID != nil)
        s.select(.pencil)
        #expect(s.selectedPenStyleID == nil)
    }

    @Test func normalizeRepairsTheList() {
        var s = ToolState()
        let bad = RGBA(hex: "#00FF00FF")!
        var styles = (0..<12).map { SavedPenStyle(penType: .ball, color: bad, width: Double($0 + 1), dash: .solid) }
        styles[0].width = 400
        styles[1].width = .nan
        styles[3].id = styles[2].id
        s.savedPenStyles = styles
        let n = s.normalized().savedPenStyles
        #expect(n.count == ToolState.maxSavedPenStyles)
        #expect(n[0].width == ToolState.widthRange(for: .pen).upperBound)
        #expect(!n.contains { !$0.width.isFinite })
        #expect(Set(n.map(\.id)).count == n.count)
        // An invalid colour (as a newer build or a damaged file might write it) is dropped on load.
        var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(ToolState())) as! [String: Any]
        json["savedPenStyles"] = [["id": UUID().uuidString, "penType": "ball", "color": "green", "width": 2.7, "dash": "solid"]]
        let loaded = try! JSONDecoder().decode(ToolState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(loaded.savedPenStyles.isEmpty)
    }
}
