import XCTest

/// System glass bar, violet accent: the restyle may change colours, the bar surface and the
/// tab look, but no control may move or resize. This test reads the frame of every identified element in the
/// tab row and tool row (centre above the bottom of the tool row), with five tabs open (Math, Literature, History, Journal, then Biology active) and the pen selected,
/// in dark and in light, and compares each with the frames recorded before the restyle.
/// Same x, y, width and height within 0.5 pt; an element that appears or disappears also fails.
///
/// Record new expectations (only when a control moves on purpose): run with
/// `TEST_RUNNER_NIB_GEOMETRY_OUT=<folder>`; the test writes `geometry-<appearance>.txt` there in the format of
/// `expected` below and still compares.
@MainActor
final class ChromeGeometryUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testBarAndTabFramesUnchangedDark() { check("dark") }
    func testBarAndTabFramesUnchangedLight() { check("light") }

    private func check(_ appearance: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-NibStorageRoot", "geometry-\(UUID().uuidString)", "-NibSeedLibrary", "showcase",
                               "-NibAppearance", appearance, "-libraryViewMode", "grid", "-librarySort", "modified",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-editorPreferences", "<7b7d>", "-NibCoaches", "off",
                               "-NibOpenTabs", "Math,Literature,History,Journal",
                               "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen"]
        app.launch()
        XCTAssertTrue(app.buttons["tool.writing"].waitForExistence(timeout: 30), "editor did not open")
        Thread.sleep(forTimeInterval: 2.5)
        let measured = chromeFrames(app)
        let text = measured.keys.sorted().map { "\($0) \(Self.fmt(measured[$0]!))" }.joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "geometry-\(appearance).txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["NIB_GEOMETRY_OUT"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? (text + "\n").write(toFile: "\(dir)/geometry-\(appearance).txt", atomically: true, encoding: .utf8)
        }
        let expected = Self.parse(Self.expected)
        guard !expected.isEmpty else { return XCTFail("no expected frames recorded yet") }
        for (id, want) in expected.sorted(by: { $0.key < $1.key }) {
            guard let got = measured[id] else { XCTFail("\(appearance): \(id) is gone (was \(Self.fmt(want)))"); continue }
            let d = max(abs(got.minX - want.minX), abs(got.minY - want.minY),
                        abs(got.width - want.width), abs(got.height - want.height))
            XCTAssertLessThanOrEqual(d, 0.5, "\(appearance): \(id) moved or resized \(Self.fmt(want)) -> \(Self.fmt(got))")
        }
        for id in measured.keys.sorted() where expected[id] == nil {
            XCTFail("\(appearance): \(id) is new in the bar \(Self.fmt(measured[id]!))")
        }
    }

    /// Identified elements whose centre lies above the tool row's bottom edge (status bar excluded).
    private func chromeFrames(_ app: XCUIApplication) -> [String: CGRect] {
        guard let root = try? app.snapshot() else { XCTFail("no snapshot"); return [:] }
        let bottom = app.buttons["tool.writing"].frame.maxY + 6
        var out: [String: CGRect] = [:]
        func go(_ s: XCUIElementSnapshot) {
            let id = s.identifier
            if !id.isEmpty, !id.hasPrefix("debug."), s.frame.width > 0, s.frame.height > 0,
               s.frame.midY < bottom, s.frame.midY > 20, out[id] == nil {
                out[id] = s.frame
            }
            s.children.forEach(go)
        }
        go(root)
        return out
    }

    static func fmt(_ r: CGRect) -> String {
        String(format: "%.1f %.1f %.1f %.1f", r.minX, r.minY, r.width, r.height)
    }

    static func parse(_ text: String) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count == 5, let x = Double(parts[1]), let y = Double(parts[2]), let w = Double(parts[3]),
                  let h = Double(parts[4]) else { continue }
            out[String(parts[0])] = CGRect(x: x, y: y, width: w, height: h)
        }
        return out
    }

    /// Recorded before the restyle, "Nib iPad Pro 11" simulator, landscape, dark. Light mode
    /// had the same layout, so both appearances compare against it.
    static let expected = """
    editor.addPage 1082.0 74.0 36.0 36.0
    editor.close 0.0 34.0 60.0 36.0
    editor.editingMode 92.0 74.0 36.0 36.0
    editor.more 1170.0 74.0 36.0 36.0
    editor.search 48.0 74.0 36.0 36.0
    editor.share 1126.0 74.0 36.0 36.0
    editor.sidebar 4.0 74.0 36.0 36.0
    editor.tab.0 68.0 34.0 226.0 36.0
    editor.tab.1 294.0 34.0 226.0 36.0
    editor.tab.2 520.0 34.0 226.0 36.0
    editor.tab.3 746.0 34.0 226.0 36.0
    editor.tab.4 972.0 34.0 230.0 36.0
    editor.tabClose 1162.0 31.0 40.0 42.0
    editor.tabClose.0 254.0 31.0 40.0 42.0
    editor.tabClose.1 480.0 31.0 40.0 42.0
    editor.tabClose.2 706.0 31.0 40.0 42.0
    editor.tabClose.3 932.0 31.0 40.0 42.0
    editor.tabMenu 984.0 34.0 66.5 36.0
    editor.tabTitle.0 80.0 34.0 170.0 36.0
    editor.tabTitle.1 306.0 34.0 170.0 36.0
    editor.tabTitle.2 532.0 34.0 170.0 36.0
    editor.tabTitle.3 758.0 34.0 170.0 36.0
    tool.accessories 834.0 74.0 53.0 36.0
    tool.element 522.0 70.0 46.0 44.0
    tool.eraser 422.0 70.0 46.0 44.0
    tool.image 572.0 70.0 46.0 44.0
    tool.laser 722.0 70.0 46.0 44.0
    tool.lasso 317.0 70.0 47.0 44.0
    tool.record 784.0 74.0 37.0 36.0
    tool.shapes 622.0 70.0 46.0 44.0
    tool.stickyNote 672.0 70.0 46.0 44.0
    tool.text 472.0 70.0 46.0 44.0
    tool.writing 372.0 70.0 46.0 44.0
    """
}
