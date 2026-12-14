import XCTest

/// The study set scenes with the scene capture's default launch arguments and presses, for when both
/// simulators are in use by other device sessions.
/// Screenshots go to `$NIB_SHOT_DIR` (TEST_RUNNER_NIB_SHOT_DIR) as NNN-<scene>.png.
@MainActor
final class StudySetScenesUITests: XCTestCase {
    static let defaults = ["-NibStorageRoot", "showcase", "-NibSeedLibrary", "showcase", "-NibAppearance", "dark",
                           "-libraryViewMode", "grid", "-librarySort", "modified", "-AppleLocale", "en_US",
                           "-AppleLanguages", "(en)", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryS",
                           "-editorPreferences", "<7b7d>", "-NibSidebarWindow", "NO"]

    static let scenes: [(String, [String], [String], Double)] = [
        ("library-new-panel-study-set", [], ["library.new"], 0),
        ("studyset-library-grid", ["-NibSeedStudySet", "Spanish Verbs,Cell Biology"], [], 2.0),
        ("studyset-document-menu", ["-NibSeedStudySet", "Spanish Verbs", "-NibDocumentMenu", "Spanish Verbs"], [], 4.0),
        ("studyset-library-search", ["-NibSeedStudySet", "Spanish Verbs", "-NibSearchText", "hablar"], [], 3.0),
        ("studyset-new-empty", ["-NibStudySet", "Untitled Study Set", "-NibStudySetEmpty"], [], 3.0),
        ("studyset-editor", ["-NibStudySet", "Spanish Verbs"], [], 3.0),
        ("studyset-card-menu", ["-NibStudySet", "Spanish Verbs"], ["studyset.card.0.more"], 3.0),
        ("studyset-more-menu", ["-NibStudySet", "Spanish Verbs"], ["more"], 3.0),
        ("studyset-share-menu", ["-NibStudySet", "Spanish Verbs"], ["share"], 3.0),
        ("studyset-side-editor", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "front"], [], 4.0),
        ("studyset-side-editor-ink", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "backInk"], [], 5.0),
        ("studyset-study-card", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "study"], [], 4.0),
        ("studyset-study-flipped", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "flip"], [], 5.0),
        ("studyset-study-finish", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "finish"], [], 5.0),
        ("studyset-study-caught-up", ["-NibStudySet", "Spanish Verbs", "-NibStudyPanel", "caughtUp"], [], 4.0),
        ("editor-lasso-create-card", ["-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen;tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:0.8"], ["selection.more"], 0),
        ("editor-create-card-sheet", ["-NibSeedStudySet", "Spanish Verbs,Cell Biology", "-NibOpenNotebook", "Biology", "-NibSceneSteps", "tap:tool.writing;key:pen;tap:tool.lasso;wait:0.6;lasso:40,60,520,260;wait:0.8"], ["selection.more", "label=Create Card"], 1.5),
    ]

    override func setUp() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func testScenes() {
        let dir = ProcessInfo.processInfo.environment["NIB_SHOT_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        let only = ProcessInfo.processInfo.environment["NIB_SCENES"].map { Set($0.split(separator: ",").map(String.init)) }
        for (n, (id, args, presses, wait)) in Self.scenes.enumerated() where only?.contains(id) ?? true {
            let app = XCUIApplication()
            app.launchArguments = Self.defaults + ["-NibScene", id] + args
            app.launch()
            let editor = args.contains("-NibOpenNotebook")
            sleep(UInt32((editor ? 7 : 3) + wait))
            for target in presses {
                let el: XCUIElement = target.hasPrefix("label=")
                    ? app.buttons[String(target.dropFirst(6))].firstMatch
                    : app.descendants(matching: .any).matching(identifier: target).firstMatch
                if el.waitForExistence(timeout: 5) { el.tap() } else { XCTFail("\(id): no \(target)") }
                sleep(2)
            }
            let shot = XCUIScreen.main.screenshot()
            let a = XCTAttachment(screenshot: shot)
            a.name = id
            a.lifetime = .keepAlways
            add(a)
            if let dir {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? shot.pngRepresentation.write(to: dir.appending(path: String(format: "%03d-%@.png", n + 1, id)))
            }
            app.terminate()
        }
    }
}
