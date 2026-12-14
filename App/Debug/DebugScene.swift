import UIKit
import NibEditing
import NibRender
import NibStroke
import NibFormat

/// DEBUG only: `-NibScene <id>` opens Nib straight into a named UI state for UI
/// screenshots. A scene is library flags (sheets, search, section, folder)
/// read once by the library views, plus UIKit steps run after launch (editor scenes, together with
/// `-NibOpenNotebook <title>`). `-NibSceneSteps "<steps>"` adds steps without a named scene, so a new
/// editor scene needs only launch arguments.
///
/// Steps, separated by `;`:
/// `wait:<seconds>`, `libopen:<notebook file name>` (as a tap on its library cover), `tap:<accessibility id>` (a UIControl's primary action; a trailing `*` picks the
/// selected one of `<prefix>0..n`), `segment:<id>=<index>`, `text:<id>=<text>`,
/// `lasso:<x>,<y>,<w>,<h>` (page points of the visible page, rectangle lasso through the real lasso
/// path), `loop:<x>,<y>,<w>,<h>` (a hand-drawn loop around that rectangle), `objtap:<x>,<y>` (a tap on the visible page's object layer), `page:<n>` (0-based),
/// `key:<EditorShortcut.Action>`, `present:<id>` (a sheet without its caller, App/System/DebugPresenter.swift),
/// `objects:<command>` (a selection menu action, `ObjectsController.debugCommand`), `squeeze:<x>,<y>`
/// (the Pencil Pro squeeze palette at that editor point), `squeezehover:<id>` (the Pencil hovers over that
/// palette item), `inkcolor:#RRGGBB` (the current tool's selected colour), `rapid:<ms>=<id>,<id>,...` (taps <ms> apart),
/// `block:<seconds>` (holds the main thread, for the hang detector).
/// In Release every flag is off and no step runs.
@MainActor
enum DebugScene {
    enum Flag: String {
        case newNotebook, newFolder, search, select, settings, favorites, trash, folder, vaults, recents
    }

    /// Named scenes: library flags and steps.
    private static let scenes: [String: (flags: [Flag], steps: String)] = [
        "library-grid": ([], ""),
        "library-list": ([], ""),
        "library-select": ([.select], ""),
        "library-folder": ([.folder], ""),
        // A folder opened by a tap from Documents, and the library with its sidebar
        // hidden (Documents and Favorites as top tabs), at the root and inside a folder.
        "library-folder-pushed": ([], ""),
        "library-sidebar-hidden": ([], ""),
        "library-folder-sidebar-hidden": ([.folder], ""),
        "new-notebook-sheet": ([.newNotebook], ""),
        "new-folder-sheet": ([.newFolder], ""),
        "library-search": ([.search], ""),
        "library-search-results": ([.search], ""),
        "studyset-library-search": ([.search], ""), // card text in library search
        "library-favorites": ([.favorites], ""),
        "library-recents": ([.recents], ""),
        "library-trash": ([.trash], ""),
        // The Vaults page (with `-NibOpenVault <folder>`): the vaults-look captures.
        "library-vaults": ([.vaults], ""),
        // The Trash Bin item menu (the capture script presses the item's chevron).
        "library-trash-item-menu": ([.trash], ""),
        // The library's Select a Location sheet, at Documents and opened into School.
        "library-move-sheet": ([], ""),
        "library-move-folder": ([], ""),
        "library-folder-empty": ([.folder], ""),
        "settings": ([.settings], ""),
        "editor-page": ([], "tap:tool.writing;key:pen"),
        "editor-pen-popover": ([], "tap:tool.writing;key:pen;wait:0.6;tap:tool.pen"),
        "editor-thickness-popover": ([], "tap:tool.writing;key:pen;wait:0.6;tap:options.width.*"),
        "editor-color-popover": ([], "tap:tool.writing;key:pen;wait:0.6;tap:options.color.*"),
        "editor-highlighter-options": ([], "tap:tool.writing;key:highlighter;wait:0.6;tap:tool.highlighter"),
        "editor-eraser-options": ([], "tap:tool.eraser;wait:0.6;tap:options.eraserOptions"),
        "editor-lasso-options": ([], "tap:tool.writing;key:pen;tap:tool.lasso;wait:0.6;tap:tool.lasso"),
        "editor-lasso-selection": ([], "tap:tool.writing;key:pen;tap:tool.lasso;wait:0.6;loop:60,150,500,120"),
        // A curved connector from a box's side down to an ellipse (steps in the capture script).
        "editor-connector-curved": ([], ""),
        "editor-text-box": ([], "tap:tool.writing;key:pen;page:1;wait:0.8;tap:tool.text;wait:0.6;objtap:150,170"),
        "editor-image-selected": ([], "tap:tool.writing;key:pen;page:1;wait:0.8;tap:tool.lasso;wait:0.6;objtap:440,340"),
        "editor-sidebar-thumbnails": ([], "tap:tool.writing;key:pen;tap:editor.sidebar"),
        "editor-sidebar-outline": ([], "tap:tool.writing;key:pen;tap:editor.sidebar;wait:0.6;segment:sidebar.tabs=1"),
        "editor-sidebar-bookmarks": ([], "tap:tool.writing;key:pen;tap:editor.sidebar;wait:0.6;segment:sidebar.tabs=2;wait:0.5"), // the third tab
        "editor-search": ([], "tap:tool.writing;key:pen;tap:editor.search"),
        "editor-search-results": ([], "tap:tool.writing;key:pen;tap:editor.search;wait:0.6;text:search.field=cell"),
        "editor-read-only": ([], "tap:tool.writing;key:pen;tap:editor.editingMode"),
        // The notebook in light mode with its sidebar.
        "editor-light": ([], "tap:tool.writing;key:pen;tap:editor.sidebar"),
        "editor-pdf": ([], "tap:tool.writing;key:pen"),
        // The Pencil Pro squeeze palette at a hover point on the page (no Pencil Pro needed).
        "editor-squeeze-palette": ([], "tap:tool.writing;key:pen;wait:0.6;squeeze:560,470"),
        "editor-squeeze-eraser": ([], "tap:tool.eraser;wait:0.6;squeeze:300,250"),
        // Over the open notebook, not the library; the capture script opens Biology and
        // presses More > Change Template.
        "template-sheet": ([], "tap:tool.writing;key:pen;wait:0.6;tap:editor.more;wait:0.8"),
        // New Notebook states reached with real taps (`+press:` in the capture script).
        "new-notebook-cover-tab": ([.newNotebook], ""),
        "new-notebook-cover-color-menu": ([.newNotebook], ""),
        "new-notebook-size-menu": ([.newNotebook], ""),
        "new-notebook-size-custom": ([.newNotebook], ""),
        "new-notebook-language-menu": ([.newNotebook], ""),
        "new-notebook-paper-color-menu": ([.newNotebook], ""),
        "new-notebook-customize-colors": ([.newNotebook], ""),
        "new-notebook-bg-color-picker": ([.newNotebook], ""),
        "new-notebook-bg-color-edit": ([.newNotebook], ""),
        "new-notebook-templates-edit": ([.newNotebook], ""),
        // Board scenes driven by launch arguments only.
        "whiteboard-light-select": ([], ""),
        "whiteboard-light-tip": ([], ""),
        "whiteboard-zoom-window-template": ([], ""),
        "whiteboard-search-outlines": ([], ""),
        "whiteboard-sidebar-menu": ([], ""),
    ]

    static var sceneID: String? { argument("-NibScene") }

    private static var consumed: Set<Flag> = []

    /// True once for a flag of the launch scene (the first view that asks takes it), false after
    /// and always in Release.
    static func take(_ flag: Flag) -> Bool {
        #if DEBUG
        guard let id = sceneID, let scene = scenes[id], scene.flags.contains(flag), !consumed.contains(flag) else { return false }
        consumed.insert(flag)
        return true
        #else
        return false
        #endif
    }

    /// `-NibSearchText <text>`: the library search field starts with this text.
    static func takeSearchText() -> String {
        #if DEBUG
        guard !consumed.contains(.search), let text = argument("-NibSearchText") else { return "" }
        return text
        #else
        return ""
        #endif
    }

    /// `-NibDocumentMenu <title>`: the document menu of that item opens at launch (once).
    static func takeDocumentMenu(_ title: String) -> Bool {
        #if DEBUG
        guard !consumedDocumentMenu, argument("-NibDocumentMenu") == title else { return false }
        consumedDocumentMenu = true
        return true
        #else
        return false
        #endif
    }
    private static var consumedDocumentMenu = false
    /// A launch asked for a document menu (checked before any per-cell work).
    static let wantsDocumentMenu: Bool = {
        #if DEBUG
        argument("-NibDocumentMenu") != nil
        #else
        false
        #endif
    }()

    /// The sidebar section to start in.
    static var initialSection: SidebarSection {
        if take(.trash) { return .trash }
        if take(.favorites) { return .favorites }
        if take(.recents) { return .recents }
        if take(.vaults) { return .vaults }
        return .documents
    }

    /// `-NibSidebarHidden YES`: the library's sidebar starts hidden (its rows as top tabs). Any other
    /// DEBUG launch starts with it shown, whatever the system restored; nil in Release (the system's
    /// own restore stands).
    static var sidebarStartsHidden: Bool? {
        #if DEBUG
        argument("-NibSidebarHidden") == "YES"
        #else
        nil
        #endif
    }

    /// `-NibFolder <name>` with the `folder` flag: the library starts inside that folder.
    static var initialPath: [String] {
        guard take(.folder) else { return [] }
        return [argument("-NibFolder") ?? "School"]
    }

    private static func argument(_ name: String) -> String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
        #else
        return nil
        #endif
    }

    // MARK: Steps

    private static var ran = false

    /// Runs the scene's steps once per launch (RootView's launch task calls it).
    static func runSteps() async {
        #if DEBUG
        guard !ran else { return }
        ran = true
        var steps: [String] = []
        if let id = sceneID {
            if let scene = scenes[id] { steps += split(scene.steps) } else { NSLog("[NibScene] unknown scene \(id)") }
        }
        if let extra = argument("-NibSceneSteps") { steps += split(extra) }
        // Editor scenes: wait for the editor's first page canvas.
        if ProcessInfo.processInfo.arguments.contains("-NibOpenNotebook") {
            for _ in 0..<150 where view(id: "canvas.0") == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await waitForSwitchToSettle()
            try? await Task.sleep(for: .milliseconds(steps.isEmpty ? 400 : 800))
        }
        for step in steps {
            await run(step)
            try? await Task.sleep(for: .milliseconds(250))
        }
        if !steps.isEmpty { NSLog("[NibScene] steps done") }
        // The last step's animation and the library's thumbnails land, then the capture script may shoot.
        try? await Task.sleep(for: .milliseconds(500))
        await waitForSwitchToSettle()
        signalReady()
        #endif
    }

    /// The capture script (`-NibReadyFile <path>`) waits for this file instead of a fixed settle time: written
    /// once the scene's library or editor is up and its steps are done. Takes a screenshot run from about an
    /// hour to well under half of that.
    private static func signalReady() {
        guard let path = argument("-NibReadyFile") else { return }
        FileManager.default.createFile(atPath: path, contents: Data((sceneID ?? "-").utf8))
    }

    private static func split(_ s: String) -> [String] {
        s.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// One step from outside a scene (`MacProbe`).
    static func runStep(_ step: String) async { await run(step) }

    private static func run(_ step: String) async {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return NSLog("[NibScene] bad step \(step)") }
        let (verb, arg) = (parts[0], parts[1])
        switch verb {
        case "present":
            if !DebugPresenter.present(arg) { NSLog("[NibScene] nothing to present \(arg)") }
        case "libopen":
            // `libopen:<file name>`: what a tap on that item's cover in the library does (open path R2): a notebook, or
            // any other kind by its file name without extension (a Document, a Markdown note; store screenshots).
            // The key window's (several Mac windows), else the first.
            let key = MacMenu.keyWindowScene()
            guard let store = StorageSession.current?.store,
                  let seam = store.liveSeams.first(where: { $0.windowScene != nil && $0.windowScene === key }) ?? store.liveSeams.first,
                  let item = store.items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == arg })
                    ?? store.items.first(where: { !$0.isFolder && $0.url.deletingPathExtension().lastPathComponent == arg })
            else { return NSLog("[NibScene] no notebook \(arg)") }
            store.open(item, in: seam)
        case "newnotebook":
            // `newnotebook:sheet` shows the New Notebook sheet (+ New > Notebook); `newnotebook:done` taps its Done.
            NotificationCenter.default.post(name: arg == "done" ? NewNotebookSheet.debugDone : NewNotebookSheet.debugShow,
                                            object: nil)
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int((Double(arg) ?? 0.5) * 1000)))
        case "block":
            // `block:<seconds>`: holds the main thread (the hang detector's check, App/System/FieldHang.swift).
            usleep(useconds_t((Double(arg) ?? 0.5) * 1_000_000))
        case "tap":
            var target: UIView?
            for _ in 0..<30 {
                if arg.hasSuffix("*") {
                    let prefix = String(arg.dropLast())
                    target = allViews().first { ($0.accessibilityIdentifier ?? "").hasPrefix(prefix) && $0.accessibilityValue == "1" }
                } else {
                    target = view(id: arg)
                }
                if target != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let control = target as? UIControl else { return NSLog("[NibScene] no control \(arg)") }
            ToolOptionsBar.whileSelectingOnly { control.sendActions(for: .primaryActionTriggered) } // scripted taps on the selected tool select, not hide its sub-bar
        case "touch":
            // `touch:<id>`: a tap as a finger makes it, touch down then up inside (controls that act on the lift and
            // time from the press, such as the Add Page panel's template cards). `touch:<prefix>#<n>`: the n-th
            // (from 0) control whose id starts with the prefix (`addPage.card.#1`: the first recent template).
            var found: UIView?
            if let hash = arg.lastIndex(of: "#"), let n = Int(arg[arg.index(after: hash)...]) {
                let prefix = String(arg[..<hash])
                let all = allViews().filter { ($0.accessibilityIdentifier ?? "").hasPrefix(prefix) && $0 is UIControl }
                found = all.indices.contains(n) ? all[n] : nil
            } else {
                found = view(id: arg)
            }
            guard let control = found as? UIControl else { return NSLog("[NibScene] no control \(arg)") }
            NSLog("[NibScene] touch \(control.accessibilityIdentifier ?? "-")")
            control.sendActions(for: .touchDown)
            control.sendActions(for: .touchUpInside)
        case "rapid":
            // `rapid:<ms>=<id>,<id>,...`: taps those controls <ms> apart, without the 250 ms between steps (toolbar
            // motion: quick taps interrupt the toolbar's animations). Each id is looked up when its turn comes.
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let ms = Int(kv[0]) else { return NSLog("[NibScene] bad rapid \(arg)") }
            for (i, id) in kv[1].split(separator: ",").map(String.init).enumerated() {
                if i > 0 { try? await Task.sleep(for: .milliseconds(ms)) }
                guard let control = view(id: id) as? UIControl else { NSLog("[NibScene] no control \(id)"); continue }
                ToolOptionsBar.whileSelectingOnly { control.sendActions(for: .primaryActionTriggered) }
            }
        case "segment":
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let seg = view(id: kv[0]) as? UISegmentedControl, let i = Int(kv[1]) else {
                return NSLog("[NibScene] no segment \(arg)")
            }
            seg.selectedSegmentIndex = i
            seg.sendActions(for: .valueChanged)
        case "text":
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, let field = view(id: kv[0]) as? UITextField else { return NSLog("[NibScene] no field \(arg)") }
            field.text = kv[1]
            field.sendActions(for: .editingChanged)
            _ = field.delegate?.textFieldShouldReturn?(field)
        case "type":
            // `type:<fieldID>=<text>`: focuses the field (its keyboard comes up) and types the text, as a user does.
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            // A text view (a Markdown note): `\n` in the text is a Return.
            if kv.count == 2, let textView = view(id: kv[0]) as? UITextView {
                textView.becomeFirstResponder()
                textView.insertText(kv[1].replacingOccurrences(of: "\\n", with: "\n"))
                return
            }
            // A SwiftUI TextField's identifier is not on its UITextField: then the first text field on screen.
            let field = view(id: kv.first ?? "") as? UITextField
                ?? allViews().lazy.compactMap { $0 as? UITextField }.first { $0.window != nil && !$0.isHidden }
            guard kv.count == 2, let field else { return NSLog("[NibScene] no field \(arg)") }
            field.becomeFirstResponder()
            field.insertText(kv[1])
        case "lasso":
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let overlay = visibleOverlay(), let delegate = overlay.delegate else {
                return NSLog("[NibScene] no overlay for lasso")
            }
            let r = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                           CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY)]
            var points: [CGPoint] = []
            for i in 0..<4 {
                for k in 0..<10 {
                    let t = CGFloat(k) / 10
                    points.append(CGPoint(x: corners[i].x + (corners[i + 1].x - corners[i].x) * t,
                                          y: corners[i].y + (corners[i + 1].y - corners[i].y) * t))
                }
            }
            points.append(corners[4])
            delegate.overlay(overlay, pan: .began, at: points[0])
            for p in points.dropFirst() { delegate.overlay(overlay, pan: .changed, at: p) }
            delegate.overlay(overlay, pan: .ended, at: points.last!)
        case "loop":
            // A freehand loop,
            // so the dashed outline follows the hand, not a rectangle. Slightly irregular, its end
            // running a little past its start.
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let overlay = visibleOverlay(), let delegate = overlay.delegate else {
                return NSLog("[NibScene] no overlay for loop")
            }
            let c = CGPoint(x: v[0] + v[2] / 2, y: v[1] + v[3] / 2)
            let rx = v[2] / 2 * 1.08, ry = v[3] / 2 * 1.3
            var points: [CGPoint] = []
            let n = 72
            for k in 0...(n + 4) {
                let t = CGFloat(k) / CGFloat(n) * 2 * .pi - .pi * 0.6
                let wobble = 1 + 0.05 * sin(3 * t) + 0.03 * cos(5 * t + 1)
                points.append(CGPoint(x: c.x + rx * cos(t) * wobble, y: c.y + ry * sin(t) * wobble))
            }
            delegate.overlay(overlay, pan: .began, at: points[0])
            for p in points.dropFirst() { delegate.overlay(overlay, pan: .changed, at: p) }
            delegate.overlay(overlay, pan: .ended, at: points.last!)
        case "drag":
            // `drag:x1,y1,x2,y2`: a straight one-finger drag on the visible page's overlay (page points),
            // for the Shapes tool and moving a selection.
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let overlay = visibleOverlay(), let delegate = overlay.delegate else {
                return NSLog("[NibScene] no overlay for drag")
            }
            delegate.overlay(overlay, pan: .began, at: CGPoint(x: v[0], y: v[1]))
            for k in 1...12 {
                let t = CGFloat(k) / 12
                delegate.overlay(overlay, pan: .changed, at: CGPoint(x: v[0] + (v[2] - v[0]) * t, y: v[1] + (v[3] - v[1]) * t))
            }
            delegate.overlay(overlay, pan: .ended, at: CGPoint(x: v[2], y: v[3]))
        case "dragheld":
            // `dragheld:x1,y1,x2,y2`: `drag` without the finger lifting, so a moved selection stays
            // lifted (its lifted ink layers on screen) for a shot.
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let overlay = visibleOverlay(), let delegate = overlay.delegate else {
                return NSLog("[NibScene] no overlay for dragheld")
            }
            delegate.overlay(overlay, pan: .began, at: CGPoint(x: v[0], y: v[1]))
            for k in 1...12 {
                let t = CGFloat(k) / 12
                delegate.overlay(overlay, pan: .changed, at: CGPoint(x: v[0] + (v[2] - v[0]) * t, y: v[1] + (v[3] - v[1]) * t))
            }
        case "inkline":
            // `inkline:x1,y1,x2,y2`: a straight Nib Ink stroke with the current tool (page points).
            #if DEBUG
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let e = editor(), e.debugInkLine(CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3])) else {
                return NSLog("[NibScene] no Nib Ink line \(arg)")
            }
            #endif
        case "paper":
            // `paper:<colour id>`: the first page's paper in that catalog colour, same template.
            guard let editor = editor(), let session = editor.session, let page = session.pages.first,
                  let c = PaperCatalog.colors.first(where: { $0.id == arg }) else { return NSLog("[NibScene] no paper \(arg)") }
            let style = EditorViewController.style(of: page.paper)
            session.setPaper(PaperCatalog.paper(style ?? PaperCatalog.blank, color: c), forPage: 0)
        case "layerdump":
            // `layerdump`: every ancestor of the visible page's highlighter layer with what can make
            // Core Animation composite it as its own group (the multiply's backdrop).
            #if DEBUG
            guard let overlay = visibleOverlay(), let slot = overlay.superview as? PageSlotView else {
                return NSLog("[NibScene] no slot for layerdump")
            }
            var l: CALayer? = slot.surface.highlightLayer
            var depth = 0
            while let x = l {
                let bg = x.backgroundColor.map { String(describing: $0.components ?? []) } ?? "nil"
                NSLog("[NibScene] layer \(depth) \(type(of: x)) delegate=\(x.delegate.map { String(describing: type(of: $0)) } ?? "-") opacity=\(x.opacity) hidden=\(x.isHidden) opaque=\(x.isOpaque) masks=\(x.masksToBounds) mask=\(x.mask != nil) raster=\(x.shouldRasterize) groupOpacity=\(x.allowsGroupOpacity) filter=\(String(describing: x.compositingFilter)) filters=\(x.filters?.count ?? 0) bgFilters=\(x.backgroundFilters?.count ?? 0) shadow=\(x.shadowOpacity) shadowPath=\(x.shadowPath != nil) corner=\(x.cornerRadius) bg=\(bg) frame=\(x.frame) sublayerTransform=\(CATransform3DIsIdentity(x.sublayerTransform)) transform=\(CATransform3DIsIdentity(x.transform)) zPos=\(x.zPosition)")
                l = x.superlayer
                depth += 1
            }
            #endif
        case "objtap":
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 2, let overlay = visibleOverlay(), let delegate = overlay.delegate else {
                return NSLog("[NibScene] no overlay for objtap")
            }
            delegate.overlay(overlay, tapAt: CGPoint(x: v[0], y: v[1]))
        case "inkdump":
            // `inkdump`: logs the visible page's canvas state (ink display checks).
            guard let overlay = visibleOverlay(), let slot = overlay.superview as? PageSlotView else {
                return NSLog("[NibScene] no slot for inkdump")
            }
            let c = slot.canvas
            NSLog("[NibScene] inkdump strokes=\(slot.model.count) hidden=\(c.isHidden) alpha=\(c.alpha) frame=\(c.frame) slot=\(slot.bounds) inner=\(c.subviews.map { "\(type(of: $0)) h=\($0.isHidden) a=\($0.alpha) f=\($0.frame) sub=\($0.subviews.map { "\(type(of: $0)) h=\($0.isHidden) a=\($0.alpha)" })" })")
        case "page":
            guard let n = Int(arg), let editor = editor() else { return NSLog("[NibScene] no editor for page") }
            editor.sidebarSelect(page: n)
        case "objects":
            // `objects:<command>`: a selection action that sits in a menu (ObjectsController.debugCommand).
            guard let editor = editor() else { return NSLog("[NibScene] no editor for objects") }
            #if DEBUG
            editor.objects.debugCommand(arg)
            #else
            _ = editor
            #endif
        case "squeeze":
            // `squeeze:<x>,<y>`: the Apple Pencil Pro squeeze palette at that point of the editor
            // view, without a Pencil Pro.
            let v = arg.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 2, let editor = editor() else { return NSLog("[NibScene] bad squeeze \(arg)") }
            editor.showSqueezePalette(at: CGPoint(x: v[0], y: v[1]))
        case "squeezehover":
            // `squeezehover:<id>` (squeeze rework): the Pencil hovers over that palette item (`none` lifts it).
            #if DEBUG
            guard let palette = editor()?.squeezePalette else { return NSLog("[NibScene] no squeeze palette") }
            palette.debugHover(arg)
            #endif
        case "inkcolor":
            // `inkcolor:#RRGGBB`: the current tool's selected colour slot takes that colour (not saved as a preset edit).
            guard let editor = editor(), let c = RGBA(hex: arg) else { return NSLog("[NibScene] bad inkcolor \(arg)") }
            var t = editor.tools
            t.setSelectedColor(c)
            editor.apply(t)
        case "key":
            guard let action = EditorShortcut.Action(rawValue: arg), let editor = editor() else {
                return NSLog("[NibScene] bad key \(arg)")
            }
            editor.perform(action)
        default:
            NSLog("[NibScene] unknown step \(step)")
        }
    }

    // MARK: View lookup

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    /// Every view on screen, without the old page a tab switch holds over the new one (EditorTabsController): its
    /// canvases and buttons belong to the editor that was left.
    private static func allViews() -> [UIView] {
        var out: [UIView] = []
        func walk(_ v: UIView) {
            guard v.tag != TabSwitchMotion.heldTag else { return }
            out.append(v)
            v.subviews.forEach(walk)
        }
        windows.forEach(walk)
        return out
    }

    /// A tab switch still holds or fades out the old page.
    private static var switchHolds: Bool {
        var found = false
        func walk(_ v: UIView) {
            if found { return }
            if v.tag == TabSwitchMotion.heldTag { found = true; return }
            v.subviews.forEach(walk)
        }
        windows.forEach(walk)
        return found
    }

    /// Waits (up to 3 s) until no tab switch holds the old page over the new one.
    private static func waitForSwitchToSettle() async {
        for _ in 0..<60 where switchHolds { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private static func view(id: String) -> UIView? {
        allViews().first { $0.accessibilityIdentifier == id && $0.window != nil && !$0.isHidden }
    }

    /// The selection overlay of the page that fills most of the screen.
    private static func visibleOverlay() -> SelectionOverlayView? {
        let overlays = allViews().compactMap { $0 as? SelectionOverlayView }.filter { $0.pageID != nil && $0.window != nil }
        return overlays.max { area($0) < area($1) }
    }

    private static func area(_ v: UIView) -> CGFloat {
        guard let w = v.window else { return 0 }
        let r = v.convert(v.bounds, to: w).intersection(w.bounds)
        return r.isNull ? 0 : r.width * r.height
    }

    private static func editor() -> EditorViewController? {
        func find(_ vc: UIViewController?) -> EditorViewController? {
            guard let vc else { return nil }
            if let e = vc as? EditorViewController { return e }
            for child in vc.children { if let e = find(child) { return e } }
            return find(vc.presentedViewController)
        }
        for w in windows { if let e = find(w.rootViewController) { return e } }
        return nil
    }
}
