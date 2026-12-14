import XCTest

/// Automated layout checks. Four checks over the key screens, on the
/// showcase library (dark, landscape, 11 inch simulator):
/// - toggle sweep: a button that opens a popover, panel or menu closes it on a second tap, a tap
///   outside closes it too, and that dismissing tap does not ink;
/// - bounds: every element lies inside the window and inside its container's visible frame (the m01
///   folder tile and the m02 sub-bar tile kinds of cut-off);
/// - overlap: popovers, coach tips and menus leave their own button, the editing bars and the
///   keyboard free;
/// - jumps: persistent elements (titles, tool rows, filter row, the page) stay within 1 pt across a
///   transition.
///
/// Run all of it with `-only-testing:NibUITests/LayoutChecksUITests` (about five minutes). Each test
/// attaches its findings as `layout-<test>.txt` and writes them to `$NIB_LAYOUT_REPORT/` when set
/// (`TEST_RUNNER_NIB_LAYOUT_REPORT=<folder>`). A test fails on a finding that is not in
/// `knownIssues`: those are listed for the next wave, with the element and screen.
@MainActor
final class LayoutChecksUITests: XCTestCase {
    var app: XCUIApplication!
    private var findings: [Finding] = []

    struct Finding: CustomStringConvertible {
        let check: String
        let screen: String
        let element: String
        let detail: String
        var key: String { "\(check)|\(screen)|\(element)" }
        var description: String { "[\(check)] \(screen) :: \(element) :: \(detail)" }
    }

    /// Known findings not yet fixed (`check|screen|element`, a trailing `*` matches a prefix). Each
    /// line says why it is not fixed here.
    nonisolated static let knownIssues: [String] = [
        // None open (the + New panel's frame and the Image tool's menu are fixed).
    ]

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        findings = []
    }

    override func tearDown() async throws {
        report()
    }

    // MARK: Launch

    private func launch(_ extra: [String], ready: String, timeout: TimeInterval = 25, root: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", root ?? "layout-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", "dark", "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                               "-editorPreferences", NibToolbarPrefs.full, "-NibCoaches", "off"] + extra
        app.launch()
        XCTAssertTrue(app.element(ready).waitForExistence(timeout: timeout), "\(ready) did not appear")
        settle(0.5)
        baselineCollections = app.collectionViews.count
    }

    private func launchEditor(dock: String? = nil, root: String? = nil) {
        launch(["-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibAnyInput"]
               + (dock.map { ["-NibSubBarDockStart", $0] } ?? []), ready: "canvas.0", root: root)
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1)
        app.typeKey("p", modifierFlags: [])
        ensureWritingSubBar()
    }

    private func ensureWritingSubBar() {
        if !app.element("tool.pen").exists { app.element("tool.writing").tap() }
        if !app.element("tool.pen").waitForExistence(timeout: 2) { app.element("tool.writing").tap() }
    }

    private func settle(_ seconds: TimeInterval = 0.4) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Snapshot helpers

    private struct Node {
        let type: XCUIElement.ElementType
        let id: String
        let label: String
        let frame: CGRect
        let enabled: Bool
        var name: String { id.isEmpty ? "\(typeName(type)) '\(label.prefix(40))'" : id }
    }

    nonisolated private static func typeName(_ t: XCUIElement.ElementType) -> String {
        switch t {
        case .button: "button"
        case .staticText: "text"
        case .cell: "cell"
        case .textField: "field"
        case .switch: "switch"
        case .slider: "slider"
        case .image: "image"
        case .segmentedControl: "segments"
        case .menuItem: "menuItem"
        case .popover: "popover"
        default: "element(\(t.rawValue))"
        }
    }

    /// Walks one snapshot of the app: (node, its ancestors nearest first).
    private func walk(_ visit: (Node, [Node]) -> Void) {
        guard let root = try? app.snapshot() else { return XCTFail("no snapshot") }
        func node(_ s: XCUIElementSnapshot) -> Node {
            Node(type: s.elementType, id: s.identifier, label: s.label, frame: s.frame, enabled: s.isEnabled)
        }
        func go(_ s: XCUIElementSnapshot, _ ancestors: [Node]) {
            let n = node(s)
            visit(n, ancestors)
            for c in s.children { go(c, [n] + ancestors) }
        }
        go(root, [])
    }

    private var window: CGRect { app.windows.firstMatch.frame }

    private func frames(_ ids: [String]) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        walk { n, _ in
            if ids.contains(n.id), out[n.id] == nil, n.frame.width > 0 { out[n.id] = n.frame }
        }
        // Titles without identifiers: large titles found by label (`title:<text>`).
        for id in ids where id.hasPrefix("title:") {
            let text = String(id.dropFirst(6))
            let e = app.staticTexts[text].firstMatch
            if e.exists { out[id] = e.frame }
        }
        return out
    }

    private func add(_ check: String, _ screen: String, _ element: String, _ detail: String) {
        let f = Finding(check: check, screen: screen, element: element, detail: detail)
        guard !findings.contains(where: { $0.key == f.key }) else { return }
        findings.append(f)
    }

    // MARK: Check: bounds

    private static let leafTypes: Set<XCUIElement.ElementType> = [
        .button, .staticText, .textField, .secureTextField, .searchField, .switch, .slider, .cell,
        .segmentedControl, .menuItem, .link, .stepper, .toggle, .textView,
    ]
    private static let scrollTypes: Set<XCUIElement.ElementType> = [.scrollView, .table, .collectionView]

    /// Every visible element inside the window; inside its popover or identified container; inside its
    /// scroll container across the scroll axis (rows may be part scrolled along it).
    func checkBounds(_ screen: String) {
        let win = window
        let tol: CGFloat = 1
        func inside(_ r: CGRect, _ c: CGRect, x: Bool = true, y: Bool = true) -> Bool {
            (!x || (r.minX >= c.minX - tol && r.maxX <= c.maxX + tol)) && (!y || (r.minY >= c.minY - tol && r.maxY <= c.maxY + tol))
        }
        walk { n, ancestors in
            guard Self.leafTypes.contains(n.type), n.frame.width >= 2, n.frame.height >= 2 else { return }
            // Content scrolled fully off screen is not cut off.
            guard n.frame.intersects(win) else { return }
            // Inside a scroll view, rows run past the window's top and bottom edges as they scroll.
            let scrolls = ancestors.contains { Self.scrollTypes.contains($0.type) }
            // In a strip that scrolls sideways (the portrait tab row) items run past the side
            // edges as they scroll; the strip rule below still checks them across it.
            let nearestScroll = ancestors.first { Self.scrollTypes.contains($0.type) && $0.frame.width >= 2 }
            let inStrip = nearestScroll.map { $0.frame.width > $0.frame.height * 2.5 && $0.frame.height < 220 } ?? false
            if !inside(n.frame, win, x: !inStrip, y: !scrolls) {
                add("bounds", screen, n.name, "outside the window: \(fmt(n.frame)) in \(fmt(win))")
                return
            }
            // Its nearest container with a frame of its own.
            for a in ancestors where a.frame.width >= 2 && a.frame.height >= 2 && a.frame != n.frame {
                if Self.scrollTypes.contains(a.type) {
                    guard n.frame.intersects(a.frame) else { return } // scrolled away
                    // A strip (much wider than tall) scrolls sideways; anything else scrolls vertically.
                    let strip = a.frame.width > a.frame.height * 2.5 && a.frame.height < 220
                    if !inside(n.frame, a.frame, x: !strip, y: strip) {
                        add("bounds", screen, n.name, "cut off by \(a.name) \(fmt(a.frame)): \(fmt(n.frame))")
                    }
                    return
                }
                if a.type == .popover || (!a.id.isEmpty && a.type == .other && !a.id.hasPrefix("canvas")) {
                    // A button's hit target may reach 4 pt past its bar (the tab's 40 x 42 close target).
                    let slack: CGFloat = n.type == .button ? 4 : 0
                    if n.frame.intersects(a.frame), !inside(n.frame, a.frame.insetBy(dx: -slack, dy: -slack)) {
                        add("bounds", screen, n.name, "cut off by \(a.name) \(fmt(a.frame)): \(fmt(n.frame))")
                    }
                    return
                }
            }
        }
    }

    private func fmt(_ r: CGRect) -> String {
        String(format: "(%.0f,%.0f %.0fx%.0f)", r.minX, r.minY, r.width, r.height)
    }

    // MARK: Check: jumps

    func checkJump(_ screen: String, _ before: [String: CGRect], _ after: [String: CGRect], _ phase: String) {
        for (id, a) in before {
            guard let b = after[id] else { continue }
            let d = max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height))
            if d > 1 { add("jump", screen, id, "\(phase): \(fmt(a)) -> \(fmt(b))") }
        }
    }

    // MARK: Open things

    private var dismissRegion: XCUIElement { app.otherElements["PopoverDismissRegion"] }

    /// Collection views on screen with nothing open: a native menu adds one (no identifier).
    private var baselineCollections = 0

    /// A popover, panel, menu or the squeeze palette is showing.
    private var isSomethingOpen: Bool {
        app.popovers.count > 0 || dismissRegion.exists || app.element("squeeze.palette").exists
            || app.collectionViews.count > baselineCollections || app.menus.count > 0
    }

    private func waitOpen(_ timeout: TimeInterval = 3) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if isSomethingOpen { return true }
            settle(0.15)
        }
        return false
    }

    private func waitClosed(_ timeout: TimeInterval = 2) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if !isSomethingOpen { return true }
            settle(0.15)
        }
        return false
    }

    /// The frame of what opened: the popover, the squeeze palette's arc, or the menu.
    private func openFrame() -> CGRect? {
        if app.element("squeeze.palette").exists {
            // The arc palette; its frame is the union of its fixed slots.
            return ["squeeze.undo", "squeeze.redo", "squeeze.quick", "squeeze.sizes", "squeeze.colors"]
                .map { app.element($0).frame }.reduce(CGRect.null) { $0.union($1) }
        }
        if app.popovers.count > 0 { return app.popovers.firstMatch.frame }
        if app.menus.count > 0 { return app.menus.firstMatch.frame }
        let views = app.collectionViews.allElementsBoundByIndex
        if views.count > baselineCollections, let menu = views.last { return menu.frame }
        return nil
    }

    /// Closes whatever is open with a tap in the window's bottom left corner (the surround).
    private func forceClose() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.97)).tap()
        _ = waitClosed()
    }

    private var strokeCount: Int {
        let s = (app.element("debug.status").value as? String) ?? ""
        guard let r = s.range(of: "strokes=") else { return -1 }
        return Int(s[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    /// One opener through the sweep: open, overlap and bounds while open, frames steady, a second tap
    /// closes, open again, a tap outside on the page closes and draws nothing.
    struct Opener {
        let name: String
        /// The element to tap (a trailing `*` picks the selected one of a numbered row).
        let id: String
        var prepare: [String] = []
        var bars: [String] = []
    }

    private func resolve(_ id: String) -> XCUIElement {
        guard id.hasSuffix("*") else { return app.element(id) }
        let prefix = String(id.dropLast())
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == '1'", prefix)).firstMatch
    }

    /// A point on the visible page clear of `open` (normalized to the window), so the closing tap
    /// lands on the page and could ink if it got through.
    private func outsidePoint(avoiding open: CGRect?) -> CGVector {
        let win = window
        let page = app.element("canvas.0").frame.intersection(win.insetBy(dx: 0, dy: 30))
        let area = page.isNull || page.isEmpty ? win : page
        let candidates = [CGPoint(x: area.minX + 40, y: area.maxY - 40), CGPoint(x: area.maxX - 40, y: area.maxY - 40),
                          CGPoint(x: area.midX, y: area.maxY - 40), CGPoint(x: area.minX + 40, y: area.midY)]
        let p = candidates.first { !(open?.insetBy(dx: -12, dy: -12).contains($0) ?? false) } ?? candidates[0]
        return CGVector(dx: p.x / win.width, dy: p.y / win.height)
    }

    func sweep(_ opener: Opener, screen: String, persistent: [String]) {
        for step in opener.prepare {
            if step.hasPrefix("key:") { app.typeKey(String(step.dropFirst(4)), modifierFlags: []) } else {
                let e = resolve(step)
                if e.waitForExistence(timeout: 3) { e.tap() } else { add("toggle", screen, step, "preparing \(opener.name): not found") }
            }
            settle(0.3)
        }
        let button = resolve(opener.id)
        guard button.waitForExistence(timeout: 3) else {
            return add("toggle", screen, opener.name, "button \(opener.id) not found")
        }
        baselineCollections = 0
        baselineCollections = app.collectionViews.count
        let buttonFrame = button.frame
        let before = frames(persistent)
        let strokes = strokeCount
        button.tap()
        guard waitOpen() else { return add("toggle", screen, opener.name, "a tap opened nothing") }
        settle(0.4)
        let open = openFrame()
        let whileOpen = frames(persistent)
        checkJump(screen, before, whileOpen, "\(opener.name) opened")
        checkBounds("\(screen) + \(opener.name)")
        if let open {
            checkOverlap("\(screen) + \(opener.name)", open, covering: ["its button": buttonFrame])
            var bars: [String: CGRect] = [:]
            for (id, r) in frames(opener.bars) { bars[id] = r }
            checkOverlap("\(screen) + \(opener.name)", open, covering: bars)
        }
        // Second tap on the same button.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: buttonFrame.midX, dy: buttonFrame.midY)).tap()
        if !waitClosed() {
            add("toggle", screen, opener.name, "a second tap on \(opener.id) left it open")
            forceClose()
        }
        settle(0.3)
        checkJump(screen, before, frames(persistent), "\(opener.name) closed")
        // Open again, then a tap outside.
        let again = resolve(opener.id)
        guard again.waitForExistence(timeout: 2) else { return }
        again.tap()
        guard waitOpen() else { return add("toggle", screen, opener.name, "a third tap did not reopen it") }
        settle(0.3)
        app.coordinate(withNormalizedOffset: outsidePoint(avoiding: openFrame())).tap()
        if !waitClosed() {
            add("toggle", screen, opener.name, "a tap outside left it open")
            forceClose()
        }
        settle(0.3)
        if strokes >= 0 {
            app.element("debug.refresh").tap()
            settle(0.2)
            // A touch off the squeeze palette is the next stroke;
            // it closes the palette AND draws, so only the other overlays must not ink here.
            let inks = opener.name == "squeeze palette"
            if strokeCount != strokes, !inks { add("toggle", screen, opener.name, "the dismissing tap inked (strokes \(strokes) -> \(strokeCount))") }
        }
    }

    // MARK: Check: overlap

    func checkOverlap(_ screen: String, _ open: CGRect, covering: [String: CGRect]) {
        for (name, r) in covering where r.width > 0 {
            let i = open.intersection(r)
            // The arrow may touch its button; more than a 2 pt sliver covers it.
            if !i.isNull, i.width > 2, i.height > 2 {
                add("overlap", screen, name, "covered by \(fmt(open)): \(fmt(r))")
            }
        }
    }

    // MARK: Tests

    static let editorPersistent = ["editor.close", "tool.writing", "tool.lasso", "editor.more", "editor.undo", "canvas.0"]

    /// Toggle sweep, overlap and jumps for every editor button that opens something.
    func testEditorToggleOverlapJumps() {
        launchEditor()
        let screen = "editor"
        let bars = ["editor.toolOptions"]
        let openers: [Opener] = [
            Opener(name: "pen popover", id: "tool.pen", prepare: ["key:p"], bars: bars),
            Opener(name: "thickness popover", id: "options.width.*", prepare: ["key:p"], bars: bars),
            Opener(name: "colour popover", id: "options.color.*", prepare: ["key:p"], bars: bars),
            Opener(name: "highlighter popover", id: "tool.highlighter", prepare: ["tool.highlighter"], bars: bars),
            Opener(name: "eraser type", id: "options.eraserMode", prepare: ["tool.eraser"], bars: bars),
            Opener(name: "eraser options", id: "options.eraserOptions", prepare: ["tool.eraser"], bars: bars),
            Opener(name: "lasso options", id: "tool.lasso", prepare: ["tool.lasso"]),
            Opener(name: "laser popover", id: "tool.laser", prepare: ["tool.laser"]),
            Opener(name: "accessories", id: "tool.accessories"),
            Opener(name: "elements", id: "tool.element"),
            Opener(name: "images", id: "tool.image"),
            Opener(name: "add page", id: "editor.addPage"),
            Opener(name: "share menu", id: "editor.share"),
            Opener(name: "more panel", id: "editor.more"),
            Opener(name: "squeeze palette", id: "debug.squeeze", prepare: ["key:p"]),
        ]
        for opener in openers {
            sweep(opener, screen: screen, persistent: Self.editorPersistent)
            if isSomethingOpen { forceClose() }
            app.typeKey("p", modifierFlags: [])
            ensureWritingSubBar()
        }
    }

    // MARK: Stable controls

    /// Every identified element inside `barID` (and the bar itself), by identifier.
    private func barFrames(_ barID: String) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        walk { n, ancestors in
            guard !n.id.isEmpty, n.frame.width > 0 else { return }
            if n.id == barID || ancestors.contains(where: { $0.id == barID }) {
                if out[n.id] == nil { out[n.id] = n.frame }
            }
        }
        return out
    }

    /// The window's top chrome (tab row and tool row): identified elements whose centre is above `maxY`.
    private func chromeFrames(maxY: CGFloat) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        walk { n, _ in
            guard !n.id.isEmpty, n.frame.width > 0, n.frame.height > 0, n.frame.midY < maxY,
                  !n.id.hasPrefix("debug."), out[n.id] == nil else { return }
            out[n.id] = n.frame
        }
        return out
    }

    private func tapIfThere(_ id: String, _ screen: String) -> Bool {
        let e = app.element(id)
        guard e.waitForExistence(timeout: 2) else {
            add("stable", screen, id, "not found")
            return false
        }
        e.tap()
        settle(0.5)
        if isSomethingOpen { forceClose() }
        return true
    }

    /// A button never moves because another was tapped: the writing sub-bar keeps one
    /// width and every slot keeps its place across Pen, Pencil, Highlighter, Tape and Draw Shape; the
    /// eraser's sub-bar across its three types; the tool row and tab row when any tool is picked; and
    /// the Text, Shapes and Sticky Note sub-bars when any of their own buttons is tapped. 1 pt slack.
    func testStableControls() { stableControls(dock: "top") }

    /// The same checks with the sub-bars docked at the bottom, left and right.
    func testStableControlsBottom() { stableControls(dock: "bottom") }
    func testStableControlsLeft() { stableControls(dock: "left") }
    func testStableControlsRight() { stableControls(dock: "right") }

    /// The tool capsule ends at its last control, so across tools and eraser types only its
    /// trailing end may follow the content (and Add Slot, after the last colour); its leading end, its
    /// thickness and every other control stay put.
    private func checkBarJump(_ screen: String, _ before: [String: CGRect], _ after: [String: CGRect], _ phase: String) {
        let bar = "editor.toolOptions"
        var rest = before
        rest[bar] = nil
        rest["options.addSlot"] = nil
        checkJump(screen, rest, after, phase)
        guard let a = before[bar], let b = after[bar] else { return }
        let d = a.width > a.height ? max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.height - b.height))
            : max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width))
        if d > 1 { add("jump", screen, bar, "\(phase): leading end or thickness \(fmt(a)) -> \(fmt(b))") }
    }

    /// Every tool's
    /// capsule has no dead gap. Add Slot sits 4 pt after the last colour and the capsule ends 4 pt after its
    /// last control, for each writing tool, each eraser type, docked at the top and at the left.
    func testSubBarHasNoDeadGap() { noDeadGap(dock: "top") }
    func testSubBarHasNoDeadGapLeft() { noDeadGap(dock: "left") }

    private func noDeadGap(dock: String) {
        launchEditor(dock: dock)
        func check(_ screen: String) {
            let f = barFrames("editor.toolOptions")
            guard let bar = f["editor.toolOptions"] else { return add("gap", screen, "editor.toolOptions", "not shown") }
            let horizontal = bar.width > bar.height
            let start: (CGRect) -> CGFloat = { horizontal ? $0.minX : $0.minY }
            let end: (CGRect) -> CGFloat = { horizontal ? $0.maxX : $0.maxY }
            let controls = f.filter { $0.key != "editor.toolOptions" && $0.key.hasPrefix("options.") }
            guard let last = controls.values.map(end).max() else { return add("gap", screen, "editor.toolOptions", "no controls") }
            if end(bar) - last > 6 { add("gap", screen, "editor.toolOptions", "ends \(String(format: "%.1f", end(bar) - last)) pt after its last control") }
            let colours = f.filter { $0.key.hasPrefix("options.color.") }.values.map(end)
            if let add = f["options.addSlot"], let lastColour = colours.max(), start(add) - lastColour > 6 {
                self.add("gap", screen, "options.addSlot", "\(String(format: "%.1f", start(add) - lastColour)) pt after the last colour")
            }
        }
        for sub in ["tool.pen", "tool.pencil", "tool.highlighter", "tool.tape", "tool.drawShape"] {
            guard tapIfThere(sub, "gap \(dock)") else { continue }
            check("gap \(dock) \(sub)")
        }
        if tapIfThere("tool.eraser", "gap \(dock)") {
            for mode in ["stroke", "precision", "standard"] {
                app.element("options.eraserMode").tap()
                let tile = app.element("eraserType.\(mode)")
                guard tile.waitForExistence(timeout: 3) else {
                    add("gap", "gap \(dock) eraser", "eraserType.\(mode)", "not found")
                    continue
                }
                tile.tap()
                settle(0.4)
                if isSomethingOpen { forceClose() }
                check("gap \(dock) eraser \(mode)")
            }
        }
    }

    /// The sub-bar `id` sits at `dock`: under the tool row, above the bottom, or vertical at a side.
    private func checkDock(_ dock: String, _ id: String, _ phase: String) {
        let bar = app.element(id)
        guard bar.exists else { return add("dock", "dock \(dock)", id, "\(phase): not shown") }
        let f = bar.frame, w = app.windows.firstMatch.frame
        let row = app.element("tool.writing").frame.maxY
        let ok = switch dock {
        case "top": f.width > f.height && f.minY > row && f.minY < row + 20
        case "bottom": f.width > f.height && f.maxY > w.maxY - 60
        case "left": f.height > f.width && f.minX < 30
        default: f.height > f.width && f.maxX > w.maxX - 30
        }
        if !ok { add("dock", "dock \(dock)", id, "\(phase): at \(fmt(f))") }
    }

    private func stableControls(dock: String) {
        launchEditor(dock: dock)
        let tag = dock == "top" ? "" : "-\(dock)"
        // Writing sub-bar: Pen first, then each sub-tool and back to Pen, compared with Pen's frames.
        let screen = "stable writing \(dock)"
        _ = tapIfThere("tool.pen", screen)
        let pen = barFrames("editor.toolOptions")
        XCTAssertNotNil(pen["editor.toolOptions"], "no writing sub-bar")
        checkDock(dock, "editor.toolOptions", "pen")
        for sub in ["tool.pencil", "tool.highlighter", "tool.tape", "tool.drawShape", "tool.pen"] {
            guard tapIfThere(sub, screen) else { continue }
            checkBarJump(screen, pen, barFrames("editor.toolOptions"), "after \(sub)")
            shot("stable\(tag)-\(sub)")
        }
        // The tool row and tab row across every tool that selects (not the ones that open a panel).
        let chromeMaxY = dock == "top" ? (pen["editor.toolOptions"]?.minY ?? 120) - 2
            : app.element("tool.writing").frame.maxY + 4
        let chrome = chromeFrames(maxY: chromeMaxY)
        XCTAssertGreaterThan(chrome.count, 8, "the tool row was not found: \(chrome.keys.sorted())")
        for tool in ["tool.eraser", "tool.lasso", "tool.text", "tool.shapes", "tool.stickyNote", "tool.laser", "tool.writing"] {
            guard tapIfThere(tool, "stable toolbar") else { continue }
            checkJump("stable toolbar", chrome, chromeFrames(maxY: chromeMaxY), "after \(tool)")
        }
        // Eraser: its three types.
        if tapIfThere("tool.eraser", "stable eraser") {
            checkDock(dock, "editor.toolOptions", "eraser")
            let eraser = barFrames("editor.toolOptions")
            for mode in ["stroke", "precision", "standard"] {
                app.element("options.eraserMode").tap()
                let tile = app.element("eraserType.\(mode)")
                guard tile.waitForExistence(timeout: 3) else {
                    add("stable", "stable eraser", "eraserType.\(mode)", "not found")
                    continue
                }
                tile.tap()
                settle(0.4)
                if isSomethingOpen { forceClose() }
                checkBarJump("stable eraser", eraser, barFrames("editor.toolOptions"), "after \(mode)")
                shot("stable\(tag)-eraser-\(mode)")
            }
        }
        // Object sub-bars: tap each of their buttons in turn; nothing else in the bar moves.
        for (tool, bar) in [("tool.text", "text.subbar"), ("tool.shapes", "shape.subbar"), ("tool.stickyNote", "sticky.subbar")] {
            app.typeKey("p", modifierFlags: [])
            ensureWritingSubBar()
            guard tapIfThere(tool, "stable \(bar)") else { continue }
            let before = barFrames(bar)
            guard before[bar] != nil else {
                add("stable", "stable \(bar)", bar, "sub-bar not shown")
                continue
            }
            checkDock(dock, bar, tool)
            shot("stable\(tag)-\(bar)")
            for id in before.keys.sorted() where id != bar {
                let e = app.element(id)
                guard e.exists, e.isEnabled, e.elementType == .button else { continue }
                e.tap()
                settle(0.4)
                if isSomethingOpen { forceClose() }
                // A tap that switched tools hides the sub-bar: pick its tool again.
                if !app.element(bar).exists { _ = tapIfThere(tool, "stable \(bar)") }
                checkJump("stable \(bar)", before, barFrames(bar), "after \(id)")
            }
        }
    }

    /// A long press on the sub-bar and a drag moves it to the left, the bottom, the
    /// right and back to the top; the place is kept after a relaunch.
    func testSubBarDragDocks() {
        let root = "layout-dock-\(UUID().uuidString)"
        launchEditor(dock: "top", root: root)
        let window = app.windows.firstMatch.frame
        let page = app.element("editor.pageStack").frame
        let targets: [(String, CGPoint)] = [
            ("left", CGPoint(x: page.minX + 40, y: page.midY)),
            ("bottom", CGPoint(x: page.midX, y: page.maxY - 80)),
            ("right", CGPoint(x: window.maxX - 40, y: page.midY)),
            ("top", CGPoint(x: page.midX, y: page.minY + 80)),
        ]
        for (dock, point) in targets {
            // The gap after the last writing tool (the bar's background, no button).
            let tool = app.element("tool.drawShape").frame
            let vertical = app.element("editor.toolOptions").frame.height > app.element("editor.toolOptions").frame.width
            let grab = vertical ? CGPoint(x: tool.midX, y: tool.maxY + 4) : CGPoint(x: tool.maxX + 4, y: tool.midY)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: grab.x, dy: grab.y))
                .press(forDuration: 0.8, thenDragTo: origin.withOffset(CGVector(dx: point.x, dy: point.y)))
            settle(0.6)
            checkDock(dock, "editor.toolOptions", "dragged to \(dock)")
            shot("dock-\(dock)")
            if dock == "left" {
                // Each sub-bar follows the dock: the eraser and the Text tool's bars.
                if tapIfThere("tool.eraser", "dock left") { checkDock(dock, "editor.toolOptions", "eraser"); shot("dock-left-eraser") }
                if tapIfThere("tool.text", "dock left") { checkDock(dock, "text.subbar", "text"); shot("dock-left-text") }
                app.typeKey("p", modifierFlags: [])
                ensureWritingSubBar()
                settle(0.5)
            }
            if dock == "right" {
                // Kept after a relaunch.
                app.terminate()
                launchEditor(dock: "keep", root: root)
                checkDock("right", "editor.toolOptions", "relaunched")
                shot("dock-right-relaunched")
            }
        }
    }

    /// Bounds on the editor with each tool, and jumps for the sub-bar, find bar and recording.
    func testEditorBoundsAndTransitions() {
        launchEditor()
        checkBounds("editor pen")
        let tools: [(String, [String])] = [
            ("pencil", ["tool.pencil"]), ("highlighter", ["tool.highlighter"]), ("tape", ["tool.tape"]),
            ("draw shape", ["tool.drawShape"]), ("eraser", ["tool.eraser"]), ("lasso", ["tool.lasso"]),
            ("text", ["tool.text"]), ("shapes", ["tool.shapes"]), ("sticky note", ["tool.stickyNote"]),
            ("laser", ["tool.laser"]),
        ]
        for (name, taps) in tools {
            ensureWritingSubBar()
            for t in taps {
                let e = app.element(t)
                if e.waitForExistence(timeout: 2) { e.tap() } else { add("bounds", "editor \(name)", t, "button not found") }
            }
            settle(0.5)
            if isSomethingOpen { forceClose() }
            checkBounds("editor \(name)")
            app.typeKey("p", modifierFlags: [])
        }
        ensureWritingSubBar()
        let persistent = Self.editorPersistent
        // Sub-bar hide and show: a second tap on the selected Writing tool.
        var before = frames(persistent)
        app.element("tool.writing").tap()
        settle(0.5)
        checkJump("editor", before, frames(persistent), "sub-bar hidden")
        app.element("tool.writing").tap()
        settle(0.5)
        checkJump("editor", before, frames(persistent), "sub-bar shown")
        // Find: the search panel, then the find bar under the pages. The undo pill moves right of the
        // search column, so it is not checked here.
        let steady = persistent.filter { $0 != "canvas.0" && $0 != "editor.undo" }
        before = frames(steady)
        app.element("editor.search").tap()
        let field = app.element("search.field")
        if field.waitForExistence(timeout: 3) {
            settle(0.4)
            checkJump("editor", before, frames(steady), "search panel open")
            checkBounds("editor search")
            field.tap()
            field.typeText("cell\n")
            settle(1)
            let result = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'search.result.'")).firstMatch
            if result.waitForExistence(timeout: 3) {
                result.tap()
                settle(0.8)
                if app.element("find.bar").exists {
                    checkBounds("editor find bar")
                    checkJump("editor", before, frames(steady), "find bar shown")
                    let page = frames(["canvas.0"])
                    app.element("find.close").tap()
                    settle(0.5)
                    checkJump("editor", page, frames(["canvas.0"]), "find bar closed")
                }
            }
            if app.element("search.close").exists { app.element("search.close").tap() }
            if app.element("find.close").exists { app.element("find.close").tap() }
            settle(0.4)
        } else {
            add("jump", "editor", "editor.search", "the search panel did not open")
        }
        // Recording start.
        ensureWritingSubBar()
        before = frames(persistent)
        let record = app.element("tool.record")
        if record.waitForExistence(timeout: 2) {
            record.tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK'}")).firstMatch
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            if app.element("audio.pill").waitForExistence(timeout: 4) {
                settle(0.5)
                checkJump("editor", before, frames(persistent), "recording started")
                checkBounds("editor recording")
            } else {
                add("jump", "editor", "tool.record", "recording did not start (no audio.pill)")
            }
            if isSomethingOpen { forceClose() }
        }
    }

    /// Library: bounds on the root, a folder and New Notebook; jumps and toggles for + New and select mode.
    func testLibrary() {
        launch([], ready: "library.new")
        settle(1)
        let screen = "library"
        let persistent = ["title:Documents", "library.filter", "library.new", "library.viewOptions", "sidebar.documents"]
        checkBounds("library root")
        // + New: a second tap closes it, nothing moves.
        var before = frames(persistent)
        app.element("library.new").tap()
        if app.element("library.new.notebook").waitForExistence(timeout: 3) {
            settle(0.4)
            checkJump(screen, before, frames(persistent), "+ New open")
            checkBounds("library + New")
            let new = app.element("library.new")
            if new.isHittable { new.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.9)).tap() }
            settle(0.5)
            if app.element("library.new.notebook").exists {
                add("toggle", screen, "library.new", "a second tap on + New left its menu open")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.9)).tap()
                settle(0.4)
            }
            checkJump(screen, before, frames(persistent), "+ New closed")
        } else {
            add("toggle", screen, "library.new", "+ New opened nothing")
        }
        // Filter and view menus toggle too.
        for id in ["library.filter", "library.viewOptions"] {
            baselineCollections = app.collectionViews.count
            let button = app.element(id)
            let frame = button.frame
            button.tap()
            guard waitOpen(2) else { add("toggle", screen, id, "a tap opened nothing"); continue }
            settle(0.3)
            checkBounds("library \(id) menu")
            if let open = openFrame() { checkOverlap("library \(id) menu", open, covering: ["its button": frame]) }
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            if !waitClosed() {
                add("toggle", screen, id, "a second tap left its menu open")
                forceClose()
            }
            settle(0.3)
        }
        // Select mode.
        before = frames(persistent.filter { $0 != "title:Documents" && $0 != "library.new" })
        app.element("library.viewOptions").tap()
        app.menuItem("library.select", label: "Select").tap()
        if app.element("selection.done").waitForExistence(timeout: 3) {
            settle(0.4)
            checkJump(screen, before, frames(Array(before.keys)), "select mode on")
            checkBounds("library select mode")
            app.element("selection.done").tap()
            settle(0.5)
            checkJump(screen, before, frames(Array(before.keys)), "select mode off")
        }
        // A folder.
        app.element("folder.School").tap()
        if app.navigationBars["School"].waitForExistence(timeout: 5) {
            settle(0.6)
            checkBounds("library folder")
            app.navigationBars["School"].buttons.firstMatch.tap()
            settle(0.6)
        }
        // New Notebook.
        app.element("library.new").tap()
        let item = app.menuItem("library.new.notebook", label: "Notebook")
        item.tap()
        if app.element("newNotebook.create").waitForExistence(timeout: 5) {
            settle(0.6)
            checkBounds("new notebook")
            app.element("newNotebook.cancel").tap()
        }
    }

    /// Settings: the main page and each sub-page.
    func testSettingsBounds() {
        launch(["-NibSceneSteps", "wait:1.5;present:settings"], ready: "settings.documentEditing")
        settle(0.8)
        checkBounds("settings")
        for id in ["settings.documentEditing", "settings.handwriting", "settings.documentPrivacy",
                   "settings.backup", "settings.troubleshooting"] {
            let row = app.element(id)
            guard row.waitForExistence(timeout: 3) else { add("bounds", "settings", id, "row not found"); continue }
            row.tap()
            settle(0.8)
            checkBounds("settings \(id.dropFirst(9))")
            // In the sidebar layout the page has no back button, only Done: the next sidebar row is the way back.
            let back = app.navigationBars.buttons.firstMatch
            if back.exists, back.identifier != "settings.done" { back.tap() }
            settle(0.6)
        }
    }

    /// Board, text document and study set: bounds on each.
    func testOtherDocumentsBounds() {
        launch(["-NibNewWhiteboard", "Layout Board", "-NibTestHooks"], ready: "editor.close")
        settle(1.5)
        checkBounds("board")
        app.terminate()
        launch(["-NibNewTextDoc", "Layout Text"] + TextMode.args, ready: "editor.close")
        settle(1.5)
        checkBounds("text doc")
        app.terminate()
        launch(["-NibStudySet", "Layout Set", "-NibStudySetEmpty"], ready: "editor.close")
        settle(1.5)
        checkBounds("study set")
    }

    // MARK: Portrait

    private var currentPage: Int {
        let s = (app.element("debug.status").value as? String) ?? ""
        guard let r = s.range(of: ";page=") else { return -1 }
        return Int(s[r.upperBound...].prefix { $0.isNumber }) ?? -1
    }

    /// The active tab lies whole between Home and the window's edge (QA2-023).
    private func checkActiveTab(_ screen: String) {
        let f = frames(["editor.close", "editor.tabMenu", "editor.tabClose"])
        guard let home = f["editor.close"], let title = f["editor.tabMenu"] else {
            return add("bounds", screen, "editor.tabMenu", "active tab not found")
        }
        let win = window
        for (id, r) in [("editor.tabMenu", title), ("editor.tabClose", f["editor.tabClose"] ?? title)] {
            if r.minX < home.maxX - 1 || r.maxX > win.maxX + 1 {
                add("bounds", screen, id, "active tab not fully shown: \(fmt(r)), Home ends at \(Int(home.maxX))")
            }
        }
    }

    /// The editor in portrait with five tabs: the tab row, the sub-bar with the page sidebar
    /// open, the page in view across the sidebar, More and the Time Keeper clear
    /// of the sub-bar (QA2-031, QA2-026).
    func testEditorPortrait() {
        XCUIDevice.shared.orientation = .portrait
        launch(["-NibOpenTabs", "Journal,Math,Cornell Notes,Meeting Notes", "-NibOpenNotebook", "Biology",
                "-NibTestHooks", "-NibAnyInput", "-NibSceneSteps", "page:1"], ready: "canvas.0")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1.5)
        app.typeKey("p", modifierFlags: [])
        ensureWritingSubBar()
        settle(0.4)
        let screen = "portrait editor"
        checkActiveTab(screen)
        checkBounds(screen)
        // The page sidebar: the sub-bar stays on screen, the page in view stays.
        let page = currentPage
        app.element("editor.sidebar").tap()
        settle(1)
        checkBounds("\(screen) + sidebar")
        if currentPage != page { add("jump", screen, "page", "sidebar opened: page \(page) -> \(currentPage)") }
        app.element("editor.sidebar").tap()
        settle(1)
        if currentPage != page { add("jump", screen, "page", "sidebar closed: page \(page) -> \(currentPage)") }
        // More hangs from its button (attached, may cover the sub-bar).
        let moreButton = app.element("editor.more").frame
        baselineCollections = app.collectionViews.count
        app.element("editor.more").tap()
        if waitOpen() {
            settle(0.4)
            if let open = openFrame() {
                let gap = open.minY - moreButton.maxY
                if gap < -1 || gap > 12 { add("attach", screen, "more panel", "\(Int(gap)) pt under its button: \(fmt(open))") }
            }
            forceClose()
        } else {
            add("toggle", screen, "editor.more", "a tap opened nothing")
        }
        // Time Keeper: its pill and the sub-bar side by side or one under the other, never overlapping.
        app.element("tool.accessories").tap()
        let item = app.element("accessories.Time Keeper")
        if item.waitForExistence(timeout: 3) {
            item.tap()
            settle(0.8)
            if isSomethingOpen { forceClose() }
            let f = frames(["timeKeeper", "editor.toolOptions"])
            if let pill = f["timeKeeper"], let bar = f["editor.toolOptions"] {
                checkOverlap("\(screen) + time keeper", pill, covering: ["editor.toolOptions": bar])
            } else {
                add("bounds", screen, "timeKeeper", "pill or sub-bar not found")
            }
            checkBounds("\(screen) + time keeper")
        } else {
            add("toggle", screen, "tool.accessories", "no Time Keeper item")
            if isSomethingOpen { forceClose() }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// The board's Time Keeper in portrait (the notebook editor is checked above): the pill sits
    /// under the tool row and beside or under the sub-bar, covering none of them.
    func testBoardPortraitTimeKeeper() {
        XCUIDevice.shared.orientation = .portrait
        launch(["-NibNewWhiteboard", "Layout Board", "-NibBoardSample", "-NibTestHooks", "-NibAccessory", "timer"],
               ready: "editor.close")
        settle(2)
        ensureWritingSubBar()
        settle(1)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "board-portrait-time-keeper"
        shot.lifetime = .keepAlways
        add(shot)
        let screen = "portrait board + time keeper"
        let ids = ["timeKeeper", "editor.toolOptions", "tool.lasso", "tool.accessories", "editor.more", "whiteboard.add"]
        let f = frames(ids)
        if let pill = f["timeKeeper"] {
            var covering = f
            covering["timeKeeper"] = nil
            if covering["editor.toolOptions"] == nil { add("bounds", screen, "editor.toolOptions", "sub-bar not found") }
            checkOverlap(screen, pill, covering: covering)
            if let row = f["tool.accessories"], pill.minY < row.maxY {
                add("overlap", screen, "tool row", "pill \(fmt(pill)) starts above the tool row's bottom \(Int(row.maxY))")
            }
        } else {
            add("bounds", screen, "timeKeeper", "pill not found")
        }
        checkBounds(screen)
        // The Text tool's sub-bar is wider than the pen's: the pill moves under it (it covered the
        // bar's end on the iPad before).
        app.element("tool.text").tap()
        settle(1)
        let t = frames(["timeKeeper", "text.subbar"])
        if let pill = t["timeKeeper"], let bar = t["text.subbar"] {
            checkOverlap("\(screen) + text tool", pill, covering: ["text.subbar": bar])
        } else {
            add("bounds", "\(screen) + text tool", "text.subbar", "pill or text sub-bar not found")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// A notebook with a cover shows it as the first item
    /// of the page scroll, right above page 1 (no band in between), and as the sidebar's first tile,
    /// which scrolls to it. A notebook without a cover starts at page 1.
    /// Now the cover is page 1; the notebook
    /// opens on page 2 with the cover just above,
    /// the page pill and the sidebar count it, Go to Page 1 goes to it, and it has the page menu.
    func testEditorCoverPage() {
        launch(["-NibOpenNotebook", "Meeting Notes", "-NibTestHooks", "-NibAnyInput"], ready: "canvas.1")
        XCTAssertTrue(app.element("debug.status").waitForExistence(timeout: 10))
        settle(1)
        let screen = "editor with a cover page"
        waitFor(status: "pages=3;")
        waitFor(status: "page=1;")
        XCTAssertFalse(app.element("editor.cover").exists, "the display-only cover item is back")
        waitFor(status: "pill=2 of 3;")  // the page pill counts the cover
        // The cover page sits above page 2, one page gap away, as wide as it.
        let cover = app.element("canvas.0"), p = app.element("canvas.1").frame
        XCTAssertTrue(cover.waitForExistence(timeout: 3), "no cover page above page 2")
        let c = cover.frame
        XCTAssertLessThanOrEqual(c.maxY, p.minY + 0.5, "the cover overlaps page 2")
        XCTAssertLessThan(p.minY - c.maxY, 12, "a gap wider than the page gap above page 2")
        XCTAssertEqual(c.width, p.width, accuracy: 1, "the cover is not as wide as page 2")
        XCTAssertGreaterThan(p.minY, window.minY + 60, "page 2 is not under the tool row")
        shot("cover-1-open")
        checkBounds(screen)

        // The sidebar: the cover is tile 1 with a number, bookmark and page menu like every page.
        app.element("editor.sidebar").tap()
        let tile = app.element("sidebar.page.0")
        XCTAssertTrue(tile.waitForExistence(timeout: 3), "no first tile in the sidebar")
        XCTAssertEqual(tile.label, "Page 1")
        XCTAssertEqual(app.element("sidebar.page.1").label, "Page 2")
        XCTAssertTrue(app.element("sidebar.pageMenu.0").exists, "the cover tile has no page menu")
        XCTAssertTrue(app.element("sidebar.bookmark.0").exists, "the cover tile has no bookmark ribbon")
        XCTAssertFalse(app.element("sidebar.cover").exists, "the display-only cover tile is back")
        shot("cover-2-sidebar")
        checkBounds("\(screen) + sidebar")
        tile.tap()
        waitFor(status: "page=0;")
        settle(0.8)
        waitFor(status: "pill=1 of 3;")
        let shown = app.element("canvas.0").frame.intersection(window)
        XCTAssertGreaterThan(shown.height, c.height * 0.6, "tile 1 did not bring the cover into view")
        shot("cover-3-tile-tapped")
        // Its page menu is the full page menu.
        app.element("sidebar.pageMenu.0").tap()
        XCTAssertTrue(app.element("pageMenu.addAfter").waitForExistence(timeout: 3), "no page menu on the cover")
        shot("cover-4-cover-menu")
        // A tap on the surround closes it (the page stack takes no touch while a popover is up).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
        settle(0.6)
        XCTAssertFalse(app.element("pageMenu.addAfter").exists, "the cover's page menu did not close")
        app.element("sidebar.page.1").tap()
        waitFor(status: "page=1;")
        app.element("sidebar.close").tap()
        settle(0.6)

        // Go to Page 1 is the cover; the notebook is on page 2 here.
        app.element("editor.more").tap()
        let goTo = app.element("more.goToPage.field")  // More redesign: the panel's number field
        XCTAssertTrue(goTo.waitForExistence(timeout: 5))
        goTo.tap()
        goTo.typeText("1\n")
        waitFor(status: "page=0;")
        shot("cover-5-go-to-page-1")
        settle(0.4)

        // Ink on the cover: it is a writable page.
        if !app.element("tool.pen").exists { app.element("tool.writing").tap() }
        // The app keeps the last tool across launches, so the pen is chosen, not assumed.
        if !((app.element("debug.status").value as? String) ?? "").contains("tool=pen;") {
            app.element("tool.pen").tap()
        }
        waitFor(status: "tool=pen;")
        let before = strokeCount
        let from = app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: app.element("canvas.0").coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.55)))
        waitFor(status: "strokes=\(before + 1);")
        shot("cover-6-ink-on-cover")

        // Without a cover the first page is page 1 and nothing sits above it.
        app.terminate()
        launch(["-NibOpenNotebook", "Biology", "-NibTestHooks", "-NibAnyInput"], ready: "canvas.0")
        settle(1)
        waitFor(status: "page=0;")
        waitFor(status: "pill=1 of 4;")
        shot("cover-7-no-cover")
    }

    private func waitFor(status fragment: String, timeout: TimeInterval = 10) {
        let element = app.element("debug.status")
        let predicate = NSPredicate(format: "value CONTAINS %@", fragment)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                      timeout: timeout)
        XCTAssertEqual(result, .completed, "expected \(fragment), status is \((element.value as? String) ?? "")")
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        // Also to `$NIB_SHOT_DIR` when set (`TEST_RUNNER_NIB_SHOT_DIR=<folder>`).
        // The screen's image drawn upright (a landscape shot's bitmap is the portrait buffer with an
        // orientation flag, and `app.screenshot()` saved a cut-off landscape frame).
        if let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let screen = XCUIScreen.main.screenshot().image
            let format = UIGraphicsImageRendererFormat()
            format.scale = screen.scale
            let upright = UIGraphicsImageRenderer(size: screen.size, format: format).image { _ in screen.draw(at: .zero) }
            try? upright.pngData()?.write(to: url.appending(path: "\(name).png"))
        }
    }

    // MARK: Report

    private func report() {
        let name = String(name.split(separator: " ").last?.dropLast() ?? "test")
        let known = findings.filter(Self.isKnown)
        let new = findings.filter { !Self.isKnown($0) }
        var text = "\(name): \(findings.count) findings, \(new.count) new, \(known.count) known\n"
        text += new.map { "NEW   \($0)" }.joined(separator: "\n")
        if !new.isEmpty { text += "\n" }
        text += known.map { "KNOWN \($0)" }.joined(separator: "\n")
        let a = XCTAttachment(string: text)
        a.name = "layout-\(name).txt"
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["NIB_LAYOUT_REPORT"] {
            let url = URL(filePath: dir, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? text.write(to: url.appending(path: "layout-\(name).txt"), atomically: true, encoding: .utf8)
        }
        print(text)
        for f in new { XCTFail(f.description) }
    }

    nonisolated private static func isKnown(_ f: Finding) -> Bool {
        knownIssues.contains { k in
            k.hasSuffix("*") ? f.key.hasPrefix(String(k.dropLast())) : f.key == k
        }
    }
}
