import XCTest

/// Scenes as XCUITests, for when the simulator's device session is in use elsewhere. The scenes come as
/// a JSON list (`[{id, args, presses, wait}]`); pass its path as `TEST_RUNNER_NIB_SCENES_JSON` and a folder as
/// `TEST_RUNNER_NIB_SHOT_DIR` to xcodebuild. Each scene launches with its own arguments,
/// waits the editor settle time plus `+wait`, does the `+press` taps and saves a PNG.
@MainActor
final class ObjectsSceneShots: XCTestCase {
    struct Scene: Decodable {
        var id: String
        var args: [String]
        var presses: [String]
        var wait: Double
    }

    func testShowcaseScenes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["NIB_SCENES_JSON"], let dir = env["NIB_SHOT_DIR"] else {
            throw XCTSkip("NIB_SCENES_JSON and NIB_SHOT_DIR not set")
        }
        let scenes = try JSONDecoder().decode([Scene].self, from: Data(contentsOf: URL(filePath: path)))
        let out = URL(filePath: dir, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .landscapeLeft
        for scene in scenes {
            let app = XCUIApplication()
            app.launchArguments = scene.args
            app.launch()
            let editor = scene.args.contains("-NibOpenNotebook") || scene.args.contains("-NibNewWhiteboard")
            Thread.sleep(forTimeInterval: (editor ? 7 : 3) + scene.wait)
            for target in scene.presses {
                let e: XCUIElement
                if target.hasPrefix("label=") {
                    e = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", String(target.dropFirst(6)))).firstMatch
                } else {
                    e = app.descendants(matching: .any).matching(identifier: target).firstMatch
                }
                if e.waitForExistence(timeout: 5) { e.tap() } else { print("[shots] cannot press \(target) in \(scene.id)") }
                Thread.sleep(forTimeInterval: 1.2)
            }
            let shot = XCUIScreen.main.screenshot()
            try shot.pngRepresentation.write(to: out.appending(path: "\(scene.id).png"))
            app.terminate()
        }
    }
}
