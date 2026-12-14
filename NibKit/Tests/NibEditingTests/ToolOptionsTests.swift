import Foundation
import Testing
import NibEditing
import NibFormat

@Suite struct ToolSlotTests {
    let green = RGBA(hex: "#00FF00FF")!
    let purple = RGBA(hex: "#8000FFFF")!

    @Test func pencilHasItsOwnPaletteAndWidths() {
        var s = ToolState()
        s.select(.pencil)
        #expect(s.activePreset == ToolState.defaultPencil)
        s.selectWidth(2)
        s.setSelectedColor(green)
        #expect(s.pencil.widthIndex == 2 && s.pencil.color == green)
        #expect(s.pen == ToolState.defaultPen)
        #expect(s.highlighter == ToolState.defaultHighlighter)
    }

    @Test func addSlotAppendsAndSelectsUpToTwelve() {
        var s = ToolState()
        do { let r = s.addColorSlot(green); #expect(r) }
        #expect(s.pen.colors.count == 4 && s.pen.colorIndex == 3 && s.pen.color == green)
        // Without a colour, the new slot copies the current one.
        do { let r = s.addColorSlot(); #expect(r) }
        #expect(s.pen.colors[4] == green)
        while s.addColorSlot(purple) {}
        #expect(s.pen.colors.count == ToolState.maxColorSlots)
        #expect(!s.pen.canAddColor)
        do { let r = s.addColorSlot(); #expect(!r) }
        s.select(.eraser)
        do { let r = s.addColorSlot(); #expect(!r) }
        s.select(.lasso)
        do { let r = s.addColorSlot(); #expect(!r) }
    }

    @Test func removeSlotKeepsTheSelectionSensible() {
        var s = ToolState()
        s.addColorSlot(green)   // [red, blue, black, green], green selected
        s.selectColor(2)        // black
        do { let r = s.removeColorSlot(0); #expect(r) }
        #expect(s.pen.colors.count == 3 && s.pen.color == ToolState.defaultPen.colors[2])
        s.selectColor(2)        // green, the last
        do { let r = s.removeColorSlot(2); #expect(r) }
        #expect(s.pen.colorIndex == 1 && s.pen.color == ToolState.defaultPen.colors[2])
        do { let r = s.removeColorSlot(0); #expect(r) }
        do { let r = s.removeColorSlot(0); #expect(!r) }
        #expect(s.pen.colors.count == 1)
        do { let r = s.removeColorSlot(5); #expect(!r) }
    }

    @Test func selectColorIgnoresMissingSlots() {
        var s = ToolState()
        s.selectColor(5)
        #expect(s.pen.colorIndex == 2)
        s.addColorSlot(green)
        s.addColorSlot(purple)
        s.selectColor(4)
        #expect(s.pen.color == purple)
    }

    @Test func thicknessSliderEditsTheSelectedSlotWithinRange() {
        var s = ToolState()
        s.selectWidth(1)
        s.setSelectedWidth(7.25)
        #expect(s.pen.widths == [ToolState.defaultPen.widths[0], 7.25, ToolState.defaultPen.widths[2]])
        s.setSelectedWidth(100)
        #expect(s.pen.widths[1] == ToolState.widthRange(for: .pen).upperBound)
        s.setSelectedWidth(.nan)
        #expect(s.pen.widths[1] == ToolState.widthRange(for: .pen).upperBound)
        s.select(.highlighter)
        s.setSelectedWidth(1)
        #expect(s.highlighter.widths[1] == ToolState.widthRange(for: .highlighter).lowerBound)
    }

    @Test func recentColorsAreNewestFirstDedupedAndCapped() {
        var s = ToolState()
        s.setSelectedColor(green)
        s.setSelectedColor(purple)
        s.setSelectedColor(green)
        #expect(s.recentColors == [green, purple])
        for i in 0..<40 { s.recordRecent(RGBA(red: Double(i) / 40, green: 0, blue: 0)) }
        #expect(s.recentColors.count == ToolState.recentColorLimit)
        #expect(s.recentColors.first == RGBA(red: 39.0 / 40, green: 0, blue: 0))
        // The eraser has no colours: nothing changes, nothing is recorded.
        s.select(.eraser)
        let before = s
        s.setSelectedColor(RGBA(hex: "#123456FF")!)
        #expect(s == before)
    }
}

@Suite struct EraserBehaviourTests {
    @Test func autoDeselectReturnsToTheToolBeforeTheEraser() {
        var s = ToolState()
        s.select(.highlighter)
        s.select(.eraser)
        #expect(s.previousTool == .highlighter)
        do { let r = s.finishedErasing(); #expect(!r) }   // off by default
        #expect(s.tool == .eraser)
        s.eraserAutoDeselect = true
        do { let r = s.finishedErasing(); #expect(r) }
        #expect(s.tool == .highlighter)
        do { let r = s.finishedErasing(); #expect(!r) }   // not erasing any more
    }

    @Test func previousToolSkipsTheEraserAndSurvivesReselect() {
        var s = ToolState()
        s.select(.pencil)
        s.select(.eraser)
        s.select(.eraser)
        #expect(s.previousTool == .pencil)
        s.select(.lasso)
        #expect(s.previousTool == .pencil)
        s.select(.eraser)
        #expect(s.previousTool == .lasso)
    }

    @Test func eraserSizesStayInsidePencilKitsRange() {
        var s = ToolState()
        s.eraserSizes = [1, 50, 500]
        s = s.normalized()
        #expect(s.eraserSizes == [ToolState.eraserSizeRange.lowerBound, 50, ToolState.eraserSizeRange.upperBound])
    }
}

@Suite struct ToolStatePersistenceTests {
    func freshDefaults() throws -> (TestDefaults, TestDefaults) {
        let test = TestDefaults()
        return (test.defaults, test)
    }

    @Test func everyNewFieldRoundTrips() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let store = ToolStateStore(key: "tools")
        var s = ToolState()
        s.select(.pencil)
        s.addColorSlot(RGBA(hex: "#112233FF")!)
        s.selectWidth(2)
        s.setSelectedWidth(9)
        s.select(.highlighter)
        s.highlighterStraightLine = false
        s.select(.eraser)
        s.eraserAutoDeselect = true
        s.eraserMode = .stroke
        s.penType = .brush
        store.save(s, to: defaults)
        let loaded = store.load(from: defaults)
        #expect(loaded == s)
        // The pencil has three sizes only: 9 snaps to 1.5 mm (7 pt).
        #expect(loaded.pencil.colors.count == 4 && loaded.pencil.widths[2] == 7)
        #expect(loaded.previousTool == .highlighter)
    }

    /// Exactly what the first build (before pen options) wrote: no version, no pencil, no new flags.
    @Test func migratesVersion1State() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let old = ##"{"tool":"highlighter","penType":"ball","pen":{"widths":[1.5,3,5],"colors":["#F33F3FFF","#53AAFFFF","#1E1B1BFF"],"widthIndex":1,"colorIndex":0},"highlighter":{"widths":[10,18,28],"colors":["#F6E34FFF","#7EDC74FF","#123456FF"],"widthIndex":2,"colorIndex":2},"eraserMode":"stroke","eraserSizes":[8,18,36],"eraserSizeIndex":0,"fingerDraws":false}"##
        defaults.set(Data(old.utf8), forKey: "tools")
        let s = ToolStateStore(key: "tools").load(from: defaults)
        #expect(s.version == ToolState.currentVersion)
        #expect(s.tool == .highlighter && s.previousTool == .highlighter)
        #expect(s.penType == .ball && s.pen.widthIndex == 1 && s.pen.colorIndex == 0)
        #expect(s.highlighter.color == RGBA(hex: "#123456FF") && s.highlighter.widthIndex == 2)
        #expect(s.pencil == ToolState.defaultPencil)
        #expect(s.highlighterStraightLine && !s.eraserAutoDeselect)
        #expect(s.eraserMode == .stroke && !s.fingerDraws)
        // The old sizes were meant for the bitmap eraser, which ignores widths: replaced.
        #expect(s.eraserSizes == ToolState.defaultEraserSizes && s.eraserSizeIndex == 0)
        #expect(s.recentColors.isEmpty)
    }

    /// Version 2 pen widths were tuned for `.fountainPen`; untouched ones move to the stroke feel defaults.
    @Test func migratesVersion2PenWidths() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let old = ##"{"version":2,"tool":"pen","penType":"fountain","pen":{"widths":[1.5,3,5],"colors":["#F33F3FFF","#53AAFFFF","#1E1B1BFF"],"widthIndex":0,"colorIndex":2}}"##
        defaults.set(Data(old.utf8), forKey: "tools")
        let s = ToolStateStore(key: "tools").load(from: defaults)
        #expect(s.version == ToolState.currentVersion)
        #expect(s.pen.widths == ToolState.defaultPen.widths)
        #expect(s.pen.widthIndex == ToolState.defaultPen.widthIndex)
        #expect(s.pen.width == 2.7)
    }

    @Test func customVersion2PenWidthsAreKept() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let old = ##"{"version":2,"tool":"pen","pen":{"widths":[1.2,3,5],"colors":["#1E1B1BFF"],"widthIndex":2,"colorIndex":0}}"##
        defaults.set(Data(old.utf8), forKey: "tools")
        let s = ToolStateStore(key: "tools").load(from: defaults)
        #expect(s.pen.widths == [1.2, 3, 5] && s.pen.widthIndex == 2)
        // A version 3 state with the old numbers chose them: not migrated again.
        var v3 = s
        v3.pen.widths = [1.5, 3, 5]
        v3.pen.widthIndex = 0
        defaults.set(try JSONEncoder().encode(v3), forKey: "tools")
        let again = ToolStateStore(key: "tools").load(from: defaults)
        #expect(again.pen.widths == [1.5, 3, 5] && again.pen.widthIndex == 0)
    }

    @Test func customVersion1EraserSizesAreKeptButClamped() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let old = ##"{"tool":"pen","eraserSizes":[10,40,70]}"##
        defaults.set(Data(old.utf8), forKey: "tools")
        let s = ToolStateStore(key: "tools").load(from: defaults)
        #expect(s.eraserSizes == [16.4, 40, 70])
    }

    @Test func unknownValuesFromANewerBuildFallBack() throws {
        let (defaults, suite) = try freshDefaults()
        defer { suite.cleanUp() }
        let newer = ##"{"version":7,"tool":"laser","previousTool":"ruler","penType":"quill","eraserMode":"segment","pencil":{"widths":[3,4,5],"colors":["#FF0000FF"],"widthIndex":0,"colorIndex":4},"recentColors":["nope","#00FF00FF"],"futureField":1}"##
        defaults.set(Data(newer.utf8), forKey: "tools")
        let s = ToolStateStore(key: "tools").load(from: defaults)
        #expect(s.tool == .pen && s.previousTool == .pen)
        #expect(s.penType == .fountain && s.eraserMode == .standard)
        #expect(s.pencil.colors == [RGBA(hex: "#FF0000FF")!] && s.pencil.colorIndex == 0)
        #expect(s.recentColors == [RGBA(hex: "#00FF00FF")!])
    }

    /// The pencil's thickness offers only 0.3, 0.9 and
    /// 1.5 mm (2.4, 4 and 7 pt); a slot snaps to the nearest, and saved slots of other widths reset to the defaults.
    @Test func pencilThicknessSnapsToSlotSizes() {
        #expect(ToolState.widthRange(for: .pencil) == 2.4...7)
        var s = ToolState()
        s.select(.pencil)
        for (asked, got) in [(2.0, 2.4), (3.0, 2.4), (4.2, 4.0), (6.0, 7.0), (9.0, 7.0), (16.0, 7.0)] {
            s.setSelectedWidth(asked)
            #expect(s.pencil.widths[s.pencil.widthIndex] == got, "\(asked) pt drew \(s.pencil.widths[s.pencil.widthIndex])")
        }
        var saved = ToolState()
        saved.pencil.widths = [3, 4, 5]
        #expect(saved.normalized().pencil.widths == [2.4, 4, 7])
        saved.pencil.widths = [7, 2.4, 4]
        #expect(saved.normalized().pencil.widths == [7, 2.4, 4])
    }

    @Test func tooManyColoursAreTrimmedToTwelve() {
        var s = ToolState()
        s.pen.colors = Array(repeating: RGBA(hex: "#000000FF")!, count: 20)
        s.pen.colorIndex = 19
        s = s.normalized()
        #expect(s.pen.colors.count == 12 && s.pen.colorIndex == 11)
    }
}

@Suite struct ColorPaletteTests {
    @Test func presetsMatchTheSlots() {
        #expect(ColorPalette.presets.count == 21)
        #expect(ColorPalette.presets.first == RGBA(hex: "#F33F3FFF"))
        #expect(ColorPalette.presets.last == RGBA(hex: "#1E1B1BFF"))
        #expect(Set(ColorPalette.presets).count == 21)
    }

    @Test func customGridIsTwelveByTenWithAGreyColumn() {
        let grid = ColorPalette.customGrid
        #expect(grid.count == 10 && grid.allSatisfy { $0.count == 12 })
        #expect(grid[0][0] == RGBA.black && grid[9][0] == RGBA.white)
        // Column 1 is red at full saturation in the darker rows.
        let c = grid[4][1].components!
        #expect(c.red > 0.6 && c.green < 0.05 && c.blue < 0.05)
        #expect(Set(grid.flatMap { $0 }).count > 100)
    }

    @Test func hexFieldAcceptsCommonSpellings() {
        #expect(ColorPalette.parseHexField("1e1b1b") == RGBA(hex: "#1E1B1BFF"))
        #expect(ColorPalette.parseHexField(" #1E1B1B ") == RGBA(hex: "#1E1B1BFF"))
        #expect(ColorPalette.parseHexField("1E1B1B80") == RGBA(hex: "#1E1B1BFF"))
        #expect(ColorPalette.parseHexField("12345") == nil)
        #expect(ColorPalette.parseHexField("GGGGGG") == nil)
        #expect(ColorPalette.hexField(RGBA(hex: "#53AAFFFF")!) == "53AAFF")
    }

    @Test func hsbCoversThePrimaries() {
        #expect(ColorPalette.hsb(hue: 0, saturation: 1, brightness: 1) == RGBA(hex: "#FF0000FF"))
        #expect(ColorPalette.hsb(hue: 1.0 / 3, saturation: 1, brightness: 1) == RGBA(hex: "#00FF00FF"))
        #expect(ColorPalette.hsb(hue: 2.0 / 3, saturation: 1, brightness: 1) == RGBA(hex: "#0000FFFF"))
        #expect(ColorPalette.hsb(hue: 0.5, saturation: 0, brightness: 0.5) == RGBA(red: 0.5, green: 0.5, blue: 0.5))
    }
}

@Suite struct EditorShortcutTests {
    @Test func noTwoShortcutsShareAKey() {
        var seen = Set<String>()
        for s in EditorShortcut.all {
            let key = "\(s.input)|\(s.modifiers.rawValue)"
            #expect(!seen.contains(key), "duplicate \(key)")
            seen.insert(key)
        }
    }

    @Test func toolKeysFollowTheDefaults() {
        let keys = Dictionary(uniqueKeysWithValues: EditorShortcut.all.compactMap { s in
            s.action.tool.map { ($0, s) }
        })
        #expect(keys[.pen]?.input == "p")
        #expect(keys[.pencil]?.input == "2")
        #expect(keys[.highlighter]?.input == "h")
        #expect(keys[.eraser]?.input == "e")
        #expect(keys[.lasso]?.input == "v")
        #expect(keys.values.allSatisfy { $0.modifiers.isEmpty })
        #expect(Set(keys.keys) == Set(ToolState.Tool.allCases))
    }

    @Test func everyActionHasOneVisibleShortcut() {
        for action in EditorShortcut.Action.allCases {
            let visible = EditorShortcut.all.filter { $0.action == action && !$0.isAlternate }
            #expect(visible.count == 1, "\(action)")
        }
        #expect(EditorShortcut.shortcut(for: .undo)?.modifiers == [.command])
        #expect(EditorShortcut.shortcut(for: .redo)?.modifiers == [.command, .shift])
        #expect(EditorShortcut.shortcut(for: .closeNotebook)?.input == "w")
    }

    @Test func textImageAndTabKeysFollowTheDefaults() {
        #expect(EditorShortcut.shortcut(for: .text)?.input == "t")
        #expect(EditorShortcut.shortcut(for: .text)?.modifiers == [])
        #expect(EditorShortcut.shortcut(for: .image)?.input == "i")
        let tabs = EditorShortcut.all.filter { $0.action.tabIndex != nil }
        #expect(tabs.map(\.input) == ["1", "2", "3", "4", "5", "6", "7", "8"])
        #expect(tabs.allSatisfy { $0.modifiers == [.command] })
        #expect(tabs.map { $0.action.tabIndex } == Array(0..<8))
        #expect(EditorShortcut.Action.pen.tabIndex == nil)
        // Cmd-9 stays Zoom to Fit.
        #expect(EditorShortcut.all.filter { $0.input == "9" }.map(\.action) == [.zoomToFit])
    }

    @Test func tooltipsNameTheKey() {
        #expect(EditorShortcut.tooltip("Pen", for: .pen) == "Pen (P)")
        #expect(EditorShortcut.tooltip("Undo", for: .undo) == "Undo (\u{2318}Z)")
        #expect(EditorShortcut.tooltip("Redo", for: .redo) == "Redo (\u{21E7}\u{2318}Z)")
        #expect(EditorShortcut.tooltip("Sidebar", for: .toggleSidebar) == "Sidebar (\u{2303}\u{2318}S)")
        #expect(EditorShortcut.tooltip("Share", for: nil) == "Share")
    }

    @Test func zoomStepsStayInRange() {
        #expect(EditorShortcut.zoomedIn(from: 1, max: 5) == 1.25)
        #expect(EditorShortcut.zoomedIn(from: 4.5, max: 5) == 5)
        #expect(EditorShortcut.zoomedOut(from: 1.25) == 1)
        #expect(EditorShortcut.zoomedOut(from: 1.1) == 1)
    }
}

@Suite struct ColorNameTests {
    @Test func presetsHaveTheirNames() {
        #expect(ColorPalette.name(of: RGBA(hex: "#4CC64EFF")!) == "Green")
        #expect(ColorPalette.name(of: RGBA(hex: "#1E1B1B")!) == "Black")
        #expect(ColorPalette.name(of: RGBA(hex: "#305BB080")!) == "Dark Blue")
    }

    @Test func customColoursGetAHueName() {
        #expect(ColorPalette.name(of: RGBA(hex: "#FF0000")!) == "Red")
        #expect(ColorPalette.name(of: RGBA(hex: "#003300")!) == "Dark Green")
        #expect(ColorPalette.name(of: RGBA(hex: "#FFB3D9")!) == "Light Pink")
        #expect(ColorPalette.name(of: RGBA(hex: "#808080")!) == "Grey")
        #expect(ColorPalette.name(of: RGBA(hex: "#FAFAFA")!) == "White")
    }

    @Test func everyGridColourHasAName() {
        for row in ColorPalette.customGrid {
            for c in row { #expect(!ColorPalette.name(of: c).hasPrefix("#")) }
        }
    }
}
