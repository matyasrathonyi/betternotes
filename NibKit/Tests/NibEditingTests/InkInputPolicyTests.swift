import Foundation
import Testing
@testable import NibEditing
import NibFormat

@Suite struct InkInputPolicyTests {
    @Test func iPadDrawsUnlessTheLaunchArgumentSaysNo() {
        #expect(InkInputPolicy.resolve(device: .pad, arguments: ["Nib"]).allowsInk)
        #expect(InkInputPolicy.resolve(device: .pad, arguments: ["Nib", "-NibNoInkInput", "NO"]).allowsInk)
        #expect(InkInputPolicy.resolve(device: .pad, arguments: ["Nib", "-NibNoInkInput"]).allowsInk)
        #expect(InkInputPolicy.resolve(device: .pad, arguments: ["Nib", "-NibOther", "YES"]).allowsInk)
        for value in ["YES", "yes", "1", "true"] {
            #expect(!InkInputPolicy.resolve(device: .pad, arguments: ["Nib", "-NibNoInkInput", value]).allowsInk)
        }
    }

    @Test func macAndPhoneNeverDraw() {
        for device in [InkInputPolicy.Device.mac, .phone] {
            #expect(!InkInputPolicy.resolve(device: device, arguments: []).allowsInk)
            #expect(!InkInputPolicy.resolve(device: device, arguments: ["-NibNoInkInput", "NO"]).allowsInk)
        }
    }

    @Test func withoutInkOnlyTheLassoIsATool() {
        let off = InkInputPolicy(allowsInk: false)
        let on = InkInputPolicy(allowsInk: true)
        for tool in ToolState.Tool.allCases {
            #expect(on.allows(tool))
            #expect(off.allows(tool) == (tool == .lasso), "\(tool)")
        }
    }

    @Test func permittedStateFallsBackToTheLassoAndKeepsTheRest() {
        let off = InkInputPolicy(allowsInk: false)
        var s = ToolState()
        s.select(.highlighter)
        s.select(.eraser)
        let p = off.permitted(s)
        #expect(p.tool == .lasso)
        #expect(p.lastWritingTool == .highlighter)
        #expect(p.previousTool == s.previousTool)
        var expected = s
        expected.tool = .lasso
        #expect(p == expected, "only the tool changes")
        // The Lasso stays as it is, and with ink nothing changes.
        var lasso = s
        lasso.select(.lasso)
        #expect(off.permitted(lasso) == lasso)
        #expect(InkInputPolicy(allowsInk: true).permitted(s) == s)
        // Every way back to a drawing tool lands on the Lasso again.
        for tool in ToolState.Tool.allCases {
            var t = p
            t.select(tool)
            #expect(off.permitted(t).tool == .lasso, "\(tool)")
        }
        var w = p
        w.selectWriting()
        #expect(off.permitted(w).tool == .lasso)
    }

    @Test func shortcutsAndMenuDropTheDrawingTools() {
        let off = InkInputPolicy(allowsInk: false)
        let on = InkInputPolicy(allowsInk: true)
        let dropped: Set<EditorShortcut.Action> = [.pen, .pencil, .highlighter, .eraser, .tape, .drawShape, .writingTools]
        for s in EditorShortcut.all {
            #expect(on.offers(s.action))
            #expect(off.offers(s.action) == !dropped.contains(s.action), "\(s.action)")
        }
        let tools = off.offered(MacMenuBar.groups(.tools))
        // The ink tools' group goes; the Eraser leaves the Lasso alone in its group; the object tools stay.
        #expect(tools.map { $0.items.map(\.command) } == [[.lasso], [.text, .image, .stickyNote, .shapes]])
        #expect(on.offered(MacMenuBar.groups(.tools)) == MacMenuBar.groups(.tools))
        // The page grid is offered only without ink input.
        #expect(!on.offered(MacMenuBar.groups(.view)).flatMap(\.items).contains { $0.command == .pageGrid })
        #expect(off.offered(MacMenuBar.groups(.view)).flatMap(\.items).contains { $0.command == .pageGrid })
        for m in MacMenuBar.Menu.allCases where m != .tools {
            #expect(off.offered(MacMenuBar.groups(m)) == MacMenuBar.groups(m), "\(m)")
        }
    }

    @Test func savingKeepsTheStoredToolsWithoutInk() {
        let off = InkInputPolicy(allowsInk: false)
        var stored = ToolState()
        stored.select(.highlighter)
        stored.select(.eraser)
        // In the mode the editor holds the Lasso and changes a colour.
        var current = off.permitted(stored)
        current.select(.lasso)
        current.recordRecent(RGBA(hex: "#FF0000FF")!)
        let saved = off.toSave(current, stored: stored)
        #expect(saved.tool == .eraser && saved.previousTool == stored.previousTool && saved.lastWritingTool == .highlighter)
        #expect(saved.recentColors == current.recentColors, "everything else is saved")
        #expect(InkInputPolicy(allowsInk: true).toSave(current, stored: stored) == current)
    }

    @Test func toolbarDropsWritingEraserZoomWindowAndRuler() {
        let off = InkInputPolicy(allowsInk: false)
        let layout = ChromeLayout(tools: EditorToolbar.Item.customizable, accessories: ChromeLayout.Accessory.allCases)
        let f = off.filtered(layout)
        #expect(!f.tools.contains(.writing) && !f.tools.contains(.eraser))
        #expect(f.tools == layout.tools.filter { $0 != .writing && $0 != .eraser }, "the rest keeps its order")
        #expect(f.accessories == [.showRecordings, .timeKeeper])
        #expect(f.writingTools == layout.writingTools && f.toolsAtBottom == layout.toolsAtBottom)
        #expect(InkInputPolicy(allowsInk: true).filtered(layout) == layout)
        let slots = EditorToolbar.slots(layout: f, overflow: 0, lastOverflow: nil)
        #expect(slots.first == .item(.lasso), "the Lasso stays first")
        #expect(!slots.contains(.item(.writing)) && !slots.contains(.item(.eraser)))
        #expect(!slots.contains(.accessory(.zoomWindow)) && !slots.contains(.accessory(.ruler)))
        // While presenting, the laser still joins (it draws nothing).
        #expect(off.filtered(layout.presenting(true)).tools.contains(.laser))
        #expect(off.shows(EditorToolbar.Item.text) && !off.shows(EditorToolbar.Item.writing))
        #expect(off.shows(ChromeLayout.Accessory.timeKeeper) && !off.shows(ChromeLayout.Accessory.ruler))
    }

    @Test func theMacIsAReaderUnlessTheLaunchArgumentGivesTheToolsBack() {
        #expect(InkInputPolicy.resolve(device: .mac, arguments: ["Nib"]).isReader)
        #expect(InkInputPolicy.resolve(device: .mac, arguments: ["Nib", "-NibMacNotebookTools", "NO"]).isReader)
        #expect(!InkInputPolicy.resolve(device: .mac, arguments: ["Nib", "-NibMacNotebookTools", "YES"]).isReader)
        // The iPad and the iPhone never change, whatever the arguments.
        for device in [InkInputPolicy.Device.pad, .phone] {
            #expect(!InkInputPolicy.resolve(device: device, arguments: []).isReader)
            #expect(!InkInputPolicy.resolve(device: device, arguments: ["-NibMacNotebookTools", "NO"]).isReader)
        }
        #expect(InkInputPolicy.resolve(device: .pad, arguments: []) == InkInputPolicy(allowsInk: true))
        #expect(InkInputPolicy.resolve(device: .phone, arguments: []) == InkInputPolicy(allowsInk: false))
    }

    @Test func theReaderRowHasNoLassoShapesOrLaser() {
        let reader = InkInputPolicy(allowsInk: false, isReader: true)
        let layout = ChromeLayout(tools: EditorToolbar.Item.customizable, accessories: ChromeLayout.Accessory.allCases)
        let f = reader.filtered(layout)
        #expect(f.tools == layout.tools.filter { ![.writing, .eraser, .shapes, .laser].contains($0) })
        #expect(f.accessories == [.showRecordings, .timeKeeper])
        #expect(!f.showsLasso && InkInputPolicy(allowsInk: false).filtered(layout).showsLasso)
        let slots = EditorToolbar.slots(layout: f, overflow: 0, lastOverflow: nil)
        #expect(slots.first == .item(.text), "the row starts with the first tool, no Lasso and no divider")
        #expect(slots.filter { $0 == .divider }.count == 1)
        #expect(!slots.contains(.item(.lasso)) && !slots.contains(.item(.shapes)) && !slots.contains(.item(.laser)))
        // Nib's default row: Text, Image, Sticky Note | Record, Accessories.
        let d = EditorToolbar.slots(layout: reader.filtered(ChromeLayout()), overflow: 0, lastOverflow: nil)
        #expect(d == [.item(.text), .item(.image), .item(.stickyNote), .divider, .item(.record), .item(.accessories)])
        // Presenting adds no laser, and the row keeps its centre.
        let presenting = reader.filtered(ChromeLayout().presenting(true))
        #expect(!presenting.tools.contains(.laser) && !presenting.showsPresentingLaser)
        // The one divider is the wide one before Record.
        #expect(EditorToolbar.dividerHalfGap(index: 0, in: d) == 7.5)
        #expect(EditorToolbar.dividerHalfGap(index: 0, in: EditorToolbar.slots(folded: false, lastOverflow: nil)) == 3.5)
        // Folding counts no Lasso: the reader's row fits where the same row with the Lasso folds.
        let withLasso = InkInputPolicy(allowsInk: false).filtered(layout)
        let room = Double(withLasso.tools.count + 1) * EditorToolbar.toolPitch + 9 + 9 + 41 + 57 - 1
        #expect(EditorToolbar.overflowCount(available: room, layout: withLasso, lastOverflow: nil) > 0)
        #expect(EditorToolbar.overflowCount(available: room, layout: f, lastOverflow: nil) == 0)
    }

    @Test func theReaderDropsTheLassoAndShapesKeysAndMenuItems() {
        let reader = InkInputPolicy(allowsInk: false, isReader: true)
        #expect(!reader.offers(.lasso) && !reader.offers(.shapes) && !reader.offers(.pen))
        #expect(reader.offers(.text) && reader.offers(.image) && reader.offers(.stickyNote) && reader.offers(.nextPage))
        #expect(reader.allows(.lasso), "the page stays under the Lasso")
        let tools = reader.offered(MacMenuBar.groups(.tools))
        #expect(tools.map { $0.items.map(\.command) } == [[.text, .image, .stickyNote]])
        for m in MacMenuBar.Menu.allCases where m != .tools {
            #expect(reader.offered(MacMenuBar.groups(m)) == MacMenuBar.groups(m), "\(m)")
        }
        // Without the reader (and without ink) the Tools menu keeps the Lasso and the object tools.
        #expect(InkInputPolicy(allowsInk: false).offered(MacMenuBar.groups(.tools)).map { $0.items.map(\.command) }
                == [[.lasso], [.text, .image, .stickyNote, .shapes]])
    }
}
