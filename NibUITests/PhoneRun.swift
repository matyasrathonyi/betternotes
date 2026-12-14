import XCTest

/// The phone UI tests on a real iPhone simulator.
/// On an iPad simulator nothing changes. On an iPhone the iPad stand-ins go: `-NibNarrowWindow` (the window is the
/// phone's own) and `-NibSimulatedKeyboard` (the system keyboard shows, at its real height). The device is held
/// portrait, or landscape with `TEST_RUNNER_NIB_PHONE_ORIENTATION=landscape`, and screenshots go unchanged (landscape
/// ones turned upright) to `build/phone-shots/iphone-<portrait|landscape>/` in the checkout.
@MainActor
enum PhoneRun {
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    static var isLandscape: Bool {
        ProcessInfo.processInfo.environment["NIB_PHONE_ORIENTATION"] == "landscape"
    }

    /// The orientation a phone test holds the device in: the iPad runs keep landscape left.
    static var orientation: UIDeviceOrientation {
        guard isPhone else { return .landscapeLeft }
        return isLandscape ? .landscapeLeft : .portrait
    }

    /// The launch arguments without the iPad stand-ins on an iPhone, plus `TEST_RUNNER_NIB_EXTRA_ARGS` (space
    /// separated, appended last: `-NibPhoneNotebookReader NO` runs a phone test on the way back).
    static func arguments(_ args: [String]) -> [String] {
        let extra = (ProcessInfo.processInfo.environment["NIB_EXTRA_ARGS"] ?? "").split(separator: " ").map(String.init)
        guard isPhone else { return args + extra }
        var out: [String] = []
        var i = 0
        while i < args.count {
            if ["-NibNarrowWindow", "-NibSimulatedKeyboard"].contains(args[i]) { i += 2; continue }
            out.append(args[i])
            i += 1
        }
        return out + extra
    }

    /// Opens the New sheet from the library's New button. On the phone layout New is the companion's round button
    /// (a tap makes a Markdown Note, touch and hold opens the sheet; on by default); a touch and
    /// hold also opens the old phone's New button, which acts on release. `phoneLayout: false` (an iPad run without
    /// `-NibPhoneLayout`) taps the iPad's New menu.
    static func openNew(_ new: XCUIElement, phoneLayout: Bool = true) {
        if phoneLayout { new.press(forDuration: 0.8) } else { new.tap() }
    }

    /// A library item that may be below the fold: the companion library (the phone's default) lists
    /// folders first, and in landscape only two rows show, so a notebook further down is not loaded until the list
    /// scrolls. Drags the list up (at most eight times) until `element` is loaded.
    @discardableResult
    static func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        // The library's first rows: give the list time to load before dragging it.
        if element.waitForExistence(timeout: 5) { return true }
        for _ in 0..<8 {
            let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: isLandscape ? 0.55 : 0.6))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: isLandscape ? -90 : -200)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            // Loaded is enough: a tap scrolls a loaded row into view itself.
            if element.exists { return true }
        }
        return element.exists
    }

    /// Writes the screenshot on an iPhone and returns true; returns false on an iPad (the caller saves as before).
    static func save(_ shot: XCUIScreenshot, name: String) -> Bool {
        guard isPhone else { return false }
        let dir = NibRepo.root.appending(path: "build/phone-shots/iphone-\(isLandscape ? "landscape" : "portrait")",
                                         directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = (isLandscape ? upright(shot.image) : nil) ?? shot.pngRepresentation
        try? data.write(to: dir.appending(path: "\(name).png"))
        return true
    }

    /// A landscape shot is stored portrait with the interface turned clockwise; turn it back.
    private static func upright(_ image: UIImage) -> Data? {
        guard let cg = image.cgImage, cg.width < cg.height else { return nil }
        let size = CGSize(width: cg.height, height: cg.width)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            let c = ctx.cgContext
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: 1, y: -1)
            c.translateBy(x: size.width, y: 0)
            c.rotate(by: .pi / 2)
            c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
    }
}
