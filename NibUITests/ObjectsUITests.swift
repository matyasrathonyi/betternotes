import XCTest

/// Objects: sticky notes, locked and labelled shapes, connectors, lists, crop and
/// Full-Page Typing, driven through the DEBUG scene steps (App/Debug/DebugScene.swift) so menu
/// actions run without opening menus. Screenshots stay in the result bundle.
@MainActor
final class ObjectsUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func launch(_ steps: String, extra: [String] = []) {
        app = XCUIApplication()
        // Default Settings (another test may have left a customised toolbar in the app's defaults).
        let prefs = extra.contains("-editorPreferences") ? [] : ["-editorPreferences", NibToolbarPrefs.full]
        let all = "tap:tool.writing;key:pen;wait:0.6;" + steps + ";objects:done"
        app.launchArguments = extra + prefs + ["-NibStorageRoot", "uitest-objects-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-NibOpenNotebook", "Biology", "-NibSceneSteps", all]
        app.launch()
        app.waitForSceneSteps(all)
    }

    func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Waits until the editing text box holds `text` (scene steps type it a moment after the box opens).
    func waitForText(_ text: String, _ timeout: TimeInterval = 15) -> String {
        let e = wait("text.editor")
        let typed = NSPredicate { object, _ in ((object as? XCUIElement)?.value as? String ?? "").contains(text) }
        let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: typed, object: e)], timeout: timeout) == .completed
        let value = e.value as? String ?? ""
        XCTAssertTrue(found, "text box holds \(value.debugDescription), not \(text.debugDescription)")
        return value
    }

    func wait(_ id: String, _ timeout: TimeInterval = 20) -> XCUIElement {
        let e = app.element(id)
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(id) did not appear")
        return e
    }

    /// Settings > Object Selection: with the setting on, a pen tap on a text
    /// box selects it and leaves no dot of ink.
    func testObjectSelectionPenTap() {
        launch("page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:150,170;wait:1",
               extra: ["-NibAnyInput", "-editorPreferences", "<7b226f626a65637453656c656374696f6e223a747275657d>"])
        let bar = wait("selection.actions").frame
        let box = CGPoint(x: bar.midX, y: bar.maxY + 34)
        app.element("tool.writing").tap()
        let gone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                                    object: app.element("selection.actions"))], timeout: 5)
        XCTAssertEqual(gone, .completed, "the selection stays after picking the pen")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: box.x, dy: box.y)).tap()
        XCTAssertTrue(app.element("selection.actions").waitForExistence(timeout: 5), "a pen tap on the text box did not select it")
        XCTAssertTrue(app.element("text.size").exists, "the text box bar did not show")
        shot("w3-05-object-selection")
    }

    /// Sticky notes: the pastel sub-bar, a placed note selected with its bar, typing, collapse.
    func testStickyNotePlaceTypeAndCollapse() {
        launch("tap:tool.stickyNote;wait:0.8")
        _ = wait("stickyTool.color.9")
        shot("01-sticky-subbar")
        launch("tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1")
        _ = wait("sticky.collapse")
        XCTAssertTrue(app.element("sticky.color").exists)
        XCTAssertTrue(app.element("selection.delete").exists)
        shot("02-sticky-selected")
        launch("tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1;objects:editText;wait:0.8;objects:type=Note;wait:0.6")
        _ = waitForText("Note")
        shot("03-sticky-typing")
        launch("tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1;objects:editText;wait:0.6;objects:type=Note;objects:endEditing;wait:0.6;objtap:270,370;wait:0.6;objects:collapse;wait:0.8")
        // A collapsed note is let go, no bar over its icon.
        let gone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                                    object: app.element("selection.actions"))], timeout: 8)
        XCTAssertEqual(gone, .completed, "the note bar stayed after Collapse")
        shot("04-sticky-collapsed")
    }

    /// Text inside a shape, the locked state, an elbow connector.
    func testShapeTextLockAndConnector() {
        let rect = "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,480,280,580;wait:0.8"
        launch(rect + ";objects:editText;wait:0.8;objects:type=Nib;wait:0.6")
        _ = waitForText("Nib")
        launch(rect + ";objects:editText;wait:0.8;objects:type=Nib;objects:endEditing;wait:0.8")
        shot("05-shape-with-text")
        launch(rect + ";objects:lock;wait:0.8")
        _ = wait("selection.lock")
        XCTAssertFalse(app.element("selection.cut").exists)
        shot("06-shape-locked")
        let two = rect + ";tap:tool.shapes;wait:0.5;tap:shapeTool.ellipse;drag:380,640,520,740;wait:0.8"
        launch(two + ";tap:tool.shapes;wait:0.5;tap:shapeTool.elbow;drag:280,530,380,690;wait:0.8;objtap:450,690;wait:0.6;objects:moveBy=60,40;wait:0.8")
        _ = wait("shape.color")
        shot("07-connector-follows")
    }

    /// `- ` starts a bulleted list, Return continues it; `1. ` a numbered one.
    func testTextListsFromTyping() {
        launch("tap:tool.text;wait:0.6;objtap:120,520;wait:0.8;objects:type=- milk\\neggs\\n\\n1. one\\ntwo;wait:0.8")
        let value = waitForText("two")
        XCTAssertTrue(value.contains("• milk\n• eggs"), value)
        XCTAssertTrue(value.contains("1. one\n2. two"), value)
        launch("tap:tool.text;wait:0.6;objtap:330,140;wait:0.8;objects:type=- milk\\neggs\\n\\n1. one\\ntwo;objects:endEditing;wait:0.8;objtap:340,150;wait:0.8")
        shot("08-text-lists")
    }

    /// Crop mode shows the whole image; Done keeps the inset box.
    func testImageCrop() {
        launch("page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:440,340;wait:0.8;objects:crop;wait:0.6;objects:cropInset=30;wait:0.6")
        _ = wait("crop.done")
        shot("09-image-crop")
        launch("page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:440,340;wait:0.8;objects:crop;wait:0.6;objects:cropInset=30;objects:cropDone;wait:0.8")
        _ = wait("selection.align")
        shot("10-image-cropped")
    }

    /// Start Typing opens the page's full-width text at the top.
    func testFullPageTyping() {
        launch("tap:tool.lasso;wait:0.6;objects:startTyping;wait:0.8;objects:type=Full page;wait:0.6")
        _ = waitForText("Full page")
        shot("11-full-page-typing")
    }

    // MARK: Lasso, shapes, text and elements

    /// The opaque Lasso Tool popover, Rectangular then Freehand tiles, eight rows.
    func testLassoOptionsPopover() {
        launch("tap:tool.lasso;wait:0.6")
        let lasso = app.element("tool.lasso")
        XCTAssertTrue(lasso.waitForExistence(timeout: 10))
        lasso.tap()
        for id in ["lasso.type.rectangular", "lasso.type.freehand", "lasso.handwriting", "lasso.arrows",
                   "lasso.equations", "lasso.tape", "lasso.stickyNotes"] {
            _ = wait(id, 8)
        }
        shot("12-lasso-options")
    }

    /// A new shape keeps the shapes sub-bar under the toolbar and shows the Add Link edit menu.
    func testShapeSelectionKeepsSubBar() {
        launch("tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:1")
        _ = wait("shape.color")
        XCTAssertTrue(app.element("shapeTool.ellipse").exists, "shapes sub-bar hidden while a shape is selected")
        shot("13-shape-selected-subbar")
    }

    /// The Lasso lights with the Shapes sub-bar after a shape is placed; a
    /// tap on the Lasso puts the shape down and hides that sub-bar instead of opening Lasso
    /// options over it. The next tap opens the options.
    func testLassoTapAfterShapePutsSelectionDown() {
        launch("tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:1")
        _ = wait("shape.color")
        XCTAssertTrue(app.element("shapeTool.ellipse").exists)
        app.element("tool.lasso").tap()
        sleep(1)
        XCTAssertFalse(app.element("shapeTool.ellipse").exists, "the Shapes sub-bar should go with the selection")
        XCTAssertFalse(app.element("lasso.type.rectangular").exists, "the first tap should not open Lasso options")
        app.element("tool.lasso").tap()
        _ = wait("lasso.type.rectangular", 5)
    }

    /// The coach: the Text tool shows its
    /// sub-bar, the bottom hint and the pin coach until a box is placed; the unpinned tool then hands
    /// over to the Lasso, so only the box's floating bar shows (with the highlight coach). Pinned, the
    /// Text tool and its sub-bar stay.
    func testTextToolCoachAndOneBarWhileTyping() {
        launch("tap:tool.text;wait:0.8", extra: ["-NibCoaches", "on"])
        _ = wait("text.coach")
        // One tip at a time: the pin coach follows the text tip.
        app.element("tip.gotIt").tap()
        _ = wait("coach.pin")
        XCTAssertTrue(app.element("textTool.pin").exists)
        shot("14-text-tool-coach")
        launch("tap:tool.text;wait:0.6;objtap:150,470;wait:0.8;objects:type=One bar;wait:0.6", extra: ["-NibCoaches", "on", "-NibHideSoftwareKeyboard"])
        _ = waitForText("One bar")
        XCTAssertTrue(app.element("text.format").exists)
        _ = wait("coach.highlight")
        XCTAssertFalse(app.element("textTool.pin").exists, "text sub-bar still shown while typing")
        XCTAssertFalse(app.element("coach.pin").exists)
        XCTAssertEqual(app.element("tool.lasso").value as? String, "1", "the Lasso is not selected while typing")
        XCTAssertFalse(app.element("text.coach").isHittable)
        shot("15-text-typing-one-bar")
        launch("tap:tool.text;wait:0.6;objects:pin=on;objtap:330,140;wait:0.8;objects:type=Pinned;wait:0.6")
        _ = waitForText("Pinned")
        XCTAssertTrue(app.element("textTool.pin").exists, "pinned: the text sub-bar went away while typing")
        // One bar; the sub-bar formats the box, so no floating bar over it.
        XCTAssertFalse(app.element("text.format").exists, "pinned: a second, floating bar while typing")
        XCTAssertEqual(app.element("textTool.pin").label, "Pin Text Tool")
        shot("15b-text-typing-pinned")
    }

    /// The lasso More menu in its groups.
    func testLassoMoreMenu() {
        launch("tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:1")
        let more = wait("selection.more")
        more.tap()
        XCTAssertTrue(app.buttons["Create Element"].waitForExistence(timeout: 5) || app.menuItems["Create Element"].exists)
        shot("16-lasso-more-menu")
    }

    /// Element is live: Recents (empty), Basics, an element on the page, then in Recents.
    func testElementsPopover() {
        launch("tap:tool.lasso;wait:0.6")
        let element = app.element("tool.element")
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        XCTAssertTrue(element.isEnabled)
        element.tap()
        _ = wait("elements.empty", 8)
        shot("17-elements-recents-empty")
        XCTAssertTrue(app.element("elements.tabs").exists, "no Stickers | GIFs control")
        wait("elements.category.marks").tap()
        let star = wait("elements.basic.star", 8)
        shot("18-elements-basics")
        star.tap()
        _ = wait("selection.more", 10)
        shot("19-element-on-page")
        app.element("tool.element").tap()
        _ = wait("elements.basic.star", 8)
        shot("20-elements-recents")
    }

    // MARK: Object bars

    /// Style, colour, stroke, Edit Shape in that order; Edit Shape hides the bar.
    func testShapeBarOrderAndEditPoints() {
        launch("tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:100,420,280,520;wait:1.5;objects:dismissMenu")
        let ids = ["shape.style", "shape.color", "shape.stroke", "shape.edit", "selection.cut", "selection.more"]
        let xs = ids.map { wait($0).frame.midX }
        XCTAssertEqual(xs, xs.sorted(), "shape bar order \(xs)")
        app.element("shape.edit").tap()
        let bar = app.element("selection.actions")
        let gone = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bar)], timeout: 5)
        XCTAssertEqual(gone, .completed, "the bar stays in point editing")
        shot("w3-01-shape-edit-points")
    }

    /// The list button opens Bulleted and Numbered over the bar (no on-screen keyboard).
    func testListCapsule() {
        launch("tap:tool.text;wait:0.6;objtap:120,520;wait:0.8;objects:type=milk;wait:0.4;tap:text.list",
               extra: ["-NibHideSoftwareKeyboard"])
        let bullet = wait("text.list.bullet")
        let numbered = wait("text.list.number")
        let list = wait("text.list")
        XCTAssertLessThan(bullet.frame.maxY, list.frame.minY + 1, "capsule not over the bar")
        XCTAssertLessThan(abs((bullet.frame.minX + numbered.frame.maxX) / 2 - list.frame.midX), 50, "capsule not over the list button")
        numbered.tap()
        _ = waitForText("1. milk")
        shot("w3-02-list-capsule")
    }

    /// The lasso bar's Edit Handwriting; Convert in the More menu.
    func testLassoEditHandwritingAndConvert() {
        launch("tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:1")
        XCTAssertTrue(wait("selection.editHandwriting").isHittable)
        wait("selection.more").tap()
        XCTAssertTrue(app.buttons["Convert"].waitForExistence(timeout: 5) || app.menuItems["Convert"].exists)
        shot("w3-03-lasso-convert")
    }

    /// Comment and handwriting-in-note on the note bar; the toggle lights.
    func testStickyCommentAndHandwriting() {
        launch("tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1")
        _ = wait("sticky.comment")
        let toggle = wait("sticky.handwriting")
        toggle.tap()
        // Handwriting on hands over to the writing tool, so a drag writes on the note.
        let writing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: app.element("tool.writing"))
        XCTAssertEqual(XCTWaiter().wait(for: [writing], timeout: 5), .completed, "the writing tool did not take over")
        XCTAssertFalse(app.element("sticky.handwriting").exists, "the note stayed selected under the Lasso")
        shot("w3-04-sticky-handwriting")
    }

    // MARK: Measured pass (11 inch, landscape)

    /// Captures each in-page objects state with the element tree, so bar, button and handle frames
    /// can be read in points.
    func testMeasureChrome() {
        let states: [(String, String, String)] = [
            ("m1-lasso-bar", "tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:1", "selection.more"),
            ("m2-lasso-transform", "tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:1;tap:selection.transform;wait:0.8", "selection.align"),
            ("m3-text-selected", "page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:150,170;wait:1", "selection.more"),
            ("m4-text-typing", "tap:tool.text;wait:0.6;objtap:330,140;wait:0.8;objects:type=Nib text;wait:0.6", "text.format"),
            ("m5-shape-selected", "tap:tool.shapes;wait:0.5;tap:shapeTool.rectangle;drag:120,420,300,520;wait:1", "shape.color"),
            ("m6-sticky-selected", "tap:tool.stickyNote;wait:0.8;objtap:260,360;wait:1", "sticky.collapse"),
            ("m7-image-selected", "page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:440,340;wait:1", "selection.align"),
        ]
        for (name, steps, id) in states {
            launch(steps)
            _ = wait(id)
            shot(name)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = name + "-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
    }
}
