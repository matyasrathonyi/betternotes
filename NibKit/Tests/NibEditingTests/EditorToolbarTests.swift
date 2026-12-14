import Foundation
import Testing
import NibEditing
import NibFormat

@Suite struct EditorToolbarTests {
    @Test func rowHasTheStandardOrder() {
        let full = EditorToolbar.slots(folded: false, lastOverflow: nil)
        #expect(full == [.item(.lasso), .divider, .item(.writing), .item(.eraser), .item(.text), .item(.element),
                         .item(.image), .item(.shapes), .item(.stickyNote), .item(.laser), .divider,
                         .item(.record), .item(.accessories)])
        #expect(EditorToolbar.Item.lasso.title == "Lasso Selection")
        #expect(EditorToolbar.Item.lasso.identifier == "tool.lasso")
        #expect(EditorToolbar.Item.stickyNote.overflowTitle == "Sticky Notes")
    }

    @Test func foldedRowMovesStickyNoteAndLaserIntoMoreTools() {
        let folded = EditorToolbar.slots(folded: true, lastOverflow: nil)
        #expect(!folded.contains(.item(.stickyNote)) && !folded.contains(.item(.laser)))
        #expect(folded.firstIndex(of: .moreTools) == folded.firstIndex(of: .item(.shapes))! + 1)
        // The overflow tool used last stays in the row, just before More Tools.
        let tracked = EditorToolbar.slots(folded: true, lastOverflow: .laser)
        #expect(tracked.firstIndex(of: .item(.laser))! + 1 == tracked.firstIndex(of: .moreTools))
        #expect(!tracked.contains(.item(.stickyNote)))
        // Only overflow items are tracked.
        #expect(EditorToolbar.slots(folded: true, lastOverflow: .text) == folded)
    }

    @Test func foldsInPortraitOnly() {
        // Space between Nib's left group (128) and right group (128) on an iPad Pro 11.
        #expect(EditorToolbar.shouldFold(available: 834 - 256 - 16))
        #expect(!EditorToolbar.shouldFold(available: 1210 - 256 - 16))
    }

    @Test func stickyAndOneShotTools() {
        for item in [EditorToolbar.Item.lasso, .writing, .eraser, .laser] { #expect(item.isSticky) }
        for item in [EditorToolbar.Item.text, .element, .image, .shapes, .stickyNote] { #expect(!item.isSticky) }
        #expect(EditorToolbar.Item.lasso.hasOptionsChevron && EditorToolbar.Item.laser.hasOptionsChevron)
        #expect(!EditorToolbar.Item.writing.hasOptionsChevron)
    }

    @Test func writingButtonReturnsToTheLastWritingTool() {
        var s = ToolState()
        #expect(s.toolbarItem == .writing && s.lastWritingTool == .pen)
        s.select(.highlighter)
        s.select(.eraser)
        #expect(s.toolbarItem == .eraser)
        s.selectWriting()
        #expect(s.tool == .highlighter)
        s.select(.lasso)
        s.selectWriting()
        #expect(s.tool == .highlighter)
        #expect(WritingTool(.pencil) == .pencil && WritingTool(.lasso) == nil)
        #expect(WritingTool.tape.tool == .tape && WritingTool.drawShape.tool == .drawShape)
    }

    @Test func lastWritingToolSurvivesCodingAndOldState() throws {
        var s = ToolState()
        s.select(.pencil)
        s.select(.lasso)
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(ToolState.self, from: data).lastWritingTool == .pencil)
        // State saved before the field existed: the current inking tool, or Pen.
        let old = Data(#"{"tool":"highlighter"}"#.utf8)
        #expect(try JSONDecoder().decode(ToolState.self, from: old).lastWritingTool == .highlighter)
        let lasso = Data(#"{"tool":"lasso","lastWritingTool":"eraser"}"#.utf8)
        #expect(try JSONDecoder().decode(ToolState.self, from: lasso).normalized().lastWritingTool == .pen)
    }

    @Test func dragReordersColourSlotsAndKeepsTheSelection() {
        var s = ToolState()            // red, blue, black; black selected
        do { let r = s.moveColorSlot(from: 2, to: 0); #expect(r) }
        #expect(s.pen.colors.map(\.hex) == ["#1E1B1B", "#F33F3F", "#53AAFF"].map { RGBA(hex: $0 + "FF")!.hex })
        #expect(s.pen.colorIndex == 0)
        s.selectColor(2)               // blue
        do { let r = s.moveColorSlot(from: 0, to: 2); #expect(r) }
        #expect(s.pen.color == RGBA(hex: "#53AAFFFF")! && s.pen.colorIndex == 1)
        do { let r = s.moveColorSlot(from: 1, to: 1); #expect(!r) }
        do { let r = s.moveColorSlot(from: 7, to: 0); #expect(!r) }
        s.select(.eraser)
        do { let r = s.moveColorSlot(from: 0, to: 1); #expect(!r) }
    }

    @Test func hsbRoundTripsForTheWheel() {
        for hex in ["#F33F3FFF", "#53AAFFFF", "#4CC64EFF", "#1E1B1BFF", "#FFFFFFFF", "#000000FF", "#95356FFF"] {
            let c = RGBA(hex: hex)!
            let hsb = ColorPalette.hsbComponents(of: c)
            #expect(ColorPalette.hsb(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness) == c)
        }
        #expect(ColorPalette.hsbComponents(of: RGBA(hex: "#FF0000FF")!).hue == 0)
        #expect(abs(ColorPalette.hsbComponents(of: RGBA(hex: "#0000FFFF")!).hue - 2.0 / 3) < 0.001)
    }

    @Test func addToPresetsAppendsOnceUpToTheLimit() throws {
        var s = ToolState()
        let teal = RGBA(hex: "#118899FF")!
        do { let r = s.addPreset(teal); #expect(r) }
        do { let r = s.addPreset(teal); #expect(!r) }
        do { let r = s.addPreset(ColorPalette.presets[0]); #expect(!r) }
        #expect(s.presets.count == ColorPalette.presets.count + 1 && s.presets.last == teal)
        let back = try JSONDecoder().decode(ToolState.self, from: JSONEncoder().encode(s))
        #expect(back.userPresets == [teal])
        var i = 0
        while s.addPreset(ColorPalette.hsb(hue: Double(i) / 40, saturation: 0.5, brightness: 0.5)) { i += 1 }
        #expect(s.userPresets.count == ToolState.userPresetLimit)
    }

    @Test func portraitTabsAreNarrower() {
        #expect(TabInfo.tabWidth(barWidth: 1210) == 226)
        #expect(TabInfo.tabWidth(barWidth: 834) == 196)
    }
}

@Suite struct ChromeLayoutTests {
    @Test func defaultsWithoutSettings() {
        let l = ChromeLayout.decode(nil)
        #expect(l == ChromeLayout())
        #expect(EditorToolbar.slots(layout: l, overflow: 0, lastOverflow: nil)
                == [.item(.lasso), .divider, .item(.writing), .item(.eraser), .item(.text), .item(.image), .item(.shapes),
                    .item(.stickyNote), .divider, .item(.record), .item(.accessories)])
        let full = EditorToolbar.standardRow
        #expect(EditorToolbar.slots(layout: full, overflow: 0, lastOverflow: nil) == EditorToolbar.slots(folded: false, lastOverflow: nil))
        #expect(EditorToolbar.slots(layout: full, overflow: 2, lastOverflow: .laser) == EditorToolbar.slots(folded: true, lastOverflow: .laser))
    }

    @Test func readsSettingsJSON() {
        let json = ##"{"version":1,"toolbar":{"tools":["eraser","writing","shapes","future"],"writingTools":["tape","pen","pen"],"accessories":["ruler"]},"toolPosition":"bottom","undoRedoPosition":"right"}"##
        let l = ChromeLayout.decode(Data(json.utf8))
        #expect(l.tools == [.eraser, .writing, .shapes])
        #expect(l.writingTools == [.tape, .pen])
        #expect(l.accessories == [.ruler] && l.toolsAtBottom && l.undoOnRight)
        let row = EditorToolbar.slots(layout: l, overflow: 0, lastOverflow: nil)
        #expect(row == [.item(.lasso), .divider, .item(.eraser), .item(.writing), .item(.shapes), .divider,
                        .item(.record), .accessory(.ruler), .item(.accessories)])
        // An empty list never empties the row.
        let empty = ChromeLayout.decode(Data(##"{"toolbar":{"tools":[],"writingTools":[]}}"##.utf8))
        #expect(empty.tools == ChromeLayout.defaultTools && empty.writingTools == WritingTool.defaultVisible)
    }

    @Test func foldsAsManyAsNeeded() {
        let l = EditorToolbar.standardRow
        #expect(EditorToolbar.overflowCount(available: 2000, layout: l, lastOverflow: nil) == 0)
        #expect(EditorToolbar.overflowCount(available: 834 - 256 - 16, layout: l, lastOverflow: nil) == 2)
        let tight = EditorToolbar.overflowCount(available: 380, layout: l, lastOverflow: nil)
        #expect(tight > 2 && tight < l.tools.count)
        #expect(EditorToolbar.overflowed(layout: l, overflow: 2) == [.stickyNote, .laser])
    }
}

/// The gap between pages follows the page width.
@Suite struct PageGapTests {
    @Test func gapIsAboutOnePercentOfThePageWidth() {
        // A 455 pt page: 5.1 page points (5.5 pt on screen at the 1.08 landscape fit).
        #expect(abs(PageLayout.standardGap(widestPage: 455) - 5.14) < 0.01)
        // A Letter page shows the same 5.5 pt on screen when it is fit to the same width.
        let letter = PageLayout.standardGap(widestPage: 612)
        #expect(abs(letter * (491.0 / 612.0) - 5.55) < 0.05)
        #expect(PageLayout.standardGap(widestPage: 0) == PageLayout.standardGap)
    }
}

/// Defaults: Align Objects off, and the fresh toolbar.
@Suite struct AlignAndToolbarDefaultsTests {
    @Test func alignObjectsIsOffUntilTurnedOn() {
        let defaults = TestDefaults()
        #expect(AlignObjectsSetting.load(from: defaults) == false)
        AlignObjectsSetting.save(true, to: defaults)
        #expect(AlignObjectsSetting.load(from: defaults))
    }

    /// The fresh toolbar without the shape pen, stickers and laser
    /// pointer: Writing Tools, Eraser, Text, Images, Shapes, Sticky Notes; Pen, Pencil,
    /// Highlighter and Tape; Record as the only accessory.
    @Test func defaultToolbarLeavesOutShapePenStickersAndLaser() {
        let layout = ChromeLayout.decode(nil)
        #expect(layout.tools == [.writing, .eraser, .text, .image, .shapes, .stickyNote])
        #expect(layout.writingTools == [.pen, .pencil, .highlighter, .tape])
        #expect(layout.accessories.isEmpty && layout.showsRecord && !layout.showsPresentingLaser)
        // Toolbar Customization lists the three under More Tools and More Writing Tools.
        let t = EditorPreferences().toolbar
        #expect(t.hiddenTools == [.element, .laser] && t.hiddenWritingTools == [.drawShape])
        // A saved toolbar stays as the user left it.
        var prefs = EditorPreferences()
        prefs.toolbar.show(.laser)
        prefs.toolbar.hide(.text)
        let saved = try! JSONEncoder().encode(prefs)
        #expect(ChromeLayout.decode(saved).tools == [.writing, .eraser, .image, .shapes, .stickyNote, .laser])
    }
}

/// The shape pen and stickers show once the user adds them, the laser only while mirroring.
@Suite struct ToolbarDefaultsTests {
    private func layout(_ t: ToolbarLayout) -> ChromeLayout {
        var p = EditorPreferences()
        p.toolbar = t
        return ChromeLayout(p)
    }

    /// Toolbar Customization adds each of the three at the end and removes it again.
    @Test func customizeAddsAndRemovesTheThree() {
        var t = ToolbarLayout()
        t.show(.element)
        t.show(.laser)
        t.show(.drawShape)
        #expect(t.tools == [.writing, .eraser, .text, .image, .shapes, .stickyNote, .element, .laser])
        #expect(t.writingTools == [.pen, .pencil, .highlighter, .tape, .drawShape])
        #expect(t.hiddenTools.isEmpty && t.hiddenWritingTools.isEmpty)
        let shown = layout(t)
        #expect(EditorToolbar.slots(layout: shown, overflow: 0, lastOverflow: nil).contains(.item(.element)))
        #expect(shown.writingTools.last == .drawShape)
        t.hide(.element)
        t.hide(.laser)
        t.hide(.drawShape)
        #expect(t == ToolbarLayout())
        // The writing reset goes back to the four, without Draw Shape.
        t.show(.drawShape)
        t.resetWritingTools()
        #expect(t.writingTools == WritingTool.defaultVisible)
    }

    /// While mirroring or presenting the laser takes the last tool slot; everything before it stays.
    @Test func laserJoinsWhilePresentingAndLeavesAfter() {
        let l = ChromeLayout()
        let on = l.presenting(true)
        #expect(on.tools == l.tools + [.laser] && on.showsPresentingLaser)
        let before = EditorToolbar.slots(layout: l, overflow: 0, lastOverflow: nil)
        let during = EditorToolbar.slots(layout: on, overflow: 0, lastOverflow: nil)
        let lastTool = before.lastIndex(of: .item(.stickyNote))!
        #expect(Array(during.prefix(lastTool + 1)) == Array(before.prefix(lastTool + 1)))
        #expect(during[lastTool + 1] == .item(.laser))
        #expect(Array(during.suffix(from: lastTool + 2)) == Array(before.suffix(from: lastTool + 1)))
        #expect(on.presenting(true) == on)
        #expect(l.presenting(false) == l)
        // Added by hand it stays where the user put it, presenting or not.
        var t = ToolbarLayout()
        t.show(.laser)
        t.tools.insert(t.tools.removeLast(), at: 1)
        let byHand = layout(t)
        #expect(byHand.presenting(true) == byHand && !byHand.presenting(true).showsPresentingLaser)
        #expect(byHand.tools[1] == .laser)
        // The default row with the laser still fits a portrait iPad Pro 11 without folding.
        #expect(EditorToolbar.overflowCount(available: 834 - 256 - 16, layout: on, lastOverflow: nil) == 0)
    }
}

/// The narrow bar: at 320 pt the left and right groups left 42 pt for a tool row that needs about 200, and
/// the buttons drew over each other. What does not fit leaves the bar instead.
@Suite struct NarrowBarTests {
    let layouts = [ChromeLayout(), EditorToolbar.standardRow, ChromeLayout().presenting(true),
                   ChromeLayout(tools: [.writing], accessories: ChromeLayout.Accessory.allCases)]

    @Test func wideRowsKeepEveryButton() {
        for l in [ChromeLayout(), EditorToolbar.standardRow, ChromeLayout().presenting(true)] {
            for row in [1366.0, 1210, 1024, 834, 744, 678, 600] {
                #expect(EditorToolbar.barFolds(row: row, layout: l, pageActions: true).isEmpty, "\(row)")
            }
        }
        // Nothing folded: the same row as before this change.
        let l = ChromeLayout(accessories: [.ruler])
        #expect(EditorToolbar.slots(layout: l, overflow: 2, lastOverflow: .shapes, bar: [])
                == [.item(.lasso), .divider, .item(.writing), .item(.eraser), .item(.text), .item(.image),
                    .item(.shapes), .moreTools, .divider, .item(.record), .accessory(.ruler), .item(.accessories)])
        #expect(EditorToolbar.overflowCount(available: 834 - 256 - 16, layout: EditorToolbar.standardRow,
                                            lastOverflow: nil, bar: []) == 2)
    }

    @Test func narrowRowFitsAfterFolding() {
        for l in layouts {
            for row in stride(from: 300.0, through: 1366, by: 2) {
                let bar = EditorToolbar.barFolds(row: row, layout: l, pageActions: true)
                guard row >= 320 else { continue }
                #expect(EditorToolbar.narrowestRowWidth(layout: l, bar: bar) <= EditorToolbar.available(row: row, bar: bar),
                        "\(row) \(l.tools) \(bar)")
                // Folding only grows as the row narrows, in the fixed order.
                let k = bar.count
                #expect(bar == Set(EditorToolbar.barFoldOrder.prefix(k)))
            }
        }
    }

    @Test func at320EverythingButTheEssentialsFolds() {
        let bar = EditorToolbar.barFolds(row: 320, layout: ChromeLayout(), pageActions: true)
        #expect(bar == Set(EditorToolbar.BarItem.allCases))
        let slots = EditorToolbar.slots(layout: ChromeLayout(), overflow: 5, lastOverflow: nil, bar: bar)
        #expect(slots == [.item(.lasso), .divider, .item(.writing), .moreTools])
        // Record and Accessories in More Tools: More Tools shows even with no tool folded.
        let one = ChromeLayout(tools: [.writing])
        #expect(EditorToolbar.slots(layout: one, overflow: 0, lastOverflow: nil, bar: [.accessories])
                == [.item(.lasso), .divider, .item(.writing), .moreTools, .divider, .item(.record)])
        #expect(EditorToolbar.overflowCount(available: EditorToolbar.available(row: 320, bar: bar), layout: ChromeLayout(),
                                            lastOverflow: nil, bar: bar) == 5)
    }

    @Test func aTapInMoreToolsNeverChangesTheFold() {
        // The overflow tool used last is counted in the row whether or not one was used.
        for row in stride(from: 320.0, through: 700, by: 1) {
            let bar = EditorToolbar.barFolds(row: row, layout: ChromeLayout(), pageActions: true)
            let n = ChromeLayout().tools.count - 1
            for last in EditorToolbar.overflowed(layout: ChromeLayout(), overflow: n) {
                let s = EditorToolbar.slots(layout: ChromeLayout(), overflow: n, lastOverflow: last, bar: bar)
                #expect(EditorToolbar.rowWidth(s) <= EditorToolbar.available(row: row, bar: bar), "\(row) \(last)")
            }
        }
    }

    @Test func withoutPanelRowsPageActionsStay() {
        let bar = EditorToolbar.barFolds(row: 320, layout: ChromeLayout(), pageActions: false)
        #expect(bar == [.accessories, .record])
    }
}
