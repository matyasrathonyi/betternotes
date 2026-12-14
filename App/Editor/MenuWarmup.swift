import UIKit

/// Popover menus with their content ready in the frame after the tap, so menus feel fast and responsive. What a menu
/// used to make at the tap is made before it:
/// - At idle after the editor appears (once per editor, steps on separate turns of the run loop so no frame waits on
///   more than one): the pen popover's stroke sample for the current pen, the tab menu's Last Edit date (read off the
///   main thread), the Add Page template thumbnails (`TemplateCard` cache), and, once per launch, one throwaway build
///   of the pen popover, the tab menu and the Add Page panel offscreen (classes, fonts, button configurations and
///   table cells load then, not at the first tap).
/// - On the finger's touch down on a tool button that opens a popover: the sample for the pen as it is now (a slot
///   change since the idle step), so it is drawn while the finger is still down.
/// Nothing here runs while a page is drawn on: it is idle or button-press time only.
@MainActor
enum MenuWarmup {
    private static var classesWarm = false
    typealias Step = @MainActor @Sendable (EditorViewController) -> Void
    private static var pending: DispatchWorkItem?

    /// The editor appeared (or its appearance changed): prepare after `delay`, once the open has settled.
    static func schedule(_ editor: EditorViewController, delay: TimeInterval = 1.2) {
        pending?.cancel()
        let item = DispatchWorkItem { [weak editor] in
            MainActor.assumeIsolated {
                guard let editor else { return }
                run(editor)
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// A tool button that opens a popover is pressed: its sample is drawn before the finger lifts.
    static func pressed(_ editor: EditorViewController) {
        ToolPopoverController.warmPreview(for: editor.tools, light: editor.chromeStyle == .light)
    }

    private static func run(_ editor: EditorViewController) {
        guard editor.view.window != nil, editor.presentedViewController == nil else { return }
        var steps: [Step] = [
            { ToolPopoverController.warmPreview(for: $0.tools, light: $0.chromeStyle == .light) },
            { $0.refreshTabMenuDate() },
            { $0.warmAddPageThumbnails() },
            { $0.prepareMorePanel() },
        ]
        if !classesWarm {
            classesWarm = true
            steps += [
                { $0.warmPopoverBuild(ToolPopoverController(kind: .penType, state: $0.tools)) },
                { $0.warmPopoverBuild($0.tabMenuPanel()) },
                { $0.warmAddPagePanel() },
                { $0.warmMorePanel() },
            ]
        }
        step(steps[...], editor)
    }

    /// The More panel closed: its next root page is prepared at idle (half a second later, in the default run loop
    /// mode, never while another menu is up).
    static func prepareMoreSoon(_ editor: EditorViewController) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak editor] in
            MainActor.assumeIsolated {
                guard let editor else { return }
                let prepare: [Step] = [{ $0.prepareMorePanel() }]
                step(prepare[...], editor)
            }
        }
    }

    /// One step per turn of the main run loop, in the default mode (not while a scroll tracks).
    private static func step(_ steps: ArraySlice<Step>, _ editor: EditorViewController) {
        guard let first = steps.first else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak editor] in
            MainActor.assumeIsolated {
                // A menu opened meanwhile has what it needs from its own tap.
                guard let editor, editor.view.window != nil, editor.presentedViewController == nil else { return }
                first(editor)
                step(steps.dropFirst(), editor)
            }
        }
    }
}

extension EditorViewController {
    /// Builds and lays out `page` offscreen in the chrome's appearance, then lets it go (classes, fonts and button
    /// configurations are loaded for the real one).
    func warmPopoverBuild(_ page: PopoverPage) {
        page.overrideUserInterfaceStyle = chromeStyle
        page.view.frame = CGRect(x: 0, y: 0, width: page.pageWidth, height: 600)
        page.view.layoutIfNeeded()
    }

    /// The More panel offscreen: its tile, inline and header cells load before the first tap. With the
    /// prepared root page (`prepareMorePanel`) this throwaway build is not needed.
    func warmMorePanel() {
        guard !isClosing, PanelController.prepareOff else { return }
        let panel = PanelController(page: morePanelPage())
        panel.overrideUserInterfaceStyle = chromeStyle
        panel.view.frame = CGRect(x: 0, y: 0, width: NibPanelMetrics.width, height: 700)
        panel.view.layoutIfNeeded()
    }

    /// The More panel's root page built and laid out for the next "..." tap (`PanelController.prepare`): at idle after
    /// the editor appears, and again after each close (`MenuWarmup.prepareMoreSoon`).
    func prepareMorePanel() {
        guard !isClosing, view.window != nil else { return }
        PanelController.prepare(morePanelPage(), style: chromeStyle, in: view.window)
    }

    /// The Add Page panel offscreen: its table, cells and header (the template cards start their thumbnails).
    func warmAddPagePanel() {
        guard let session, session.isEditable, !isClosing else { return }
        let panel = PanelController(page: addPagePanelPage())
        panel.overrideUserInterfaceStyle = chromeStyle
        panel.view.frame = CGRect(x: 0, y: 0, width: 388, height: 700)
        panel.view.layoutIfNeeded()
    }
}
