import NibEditing
import UIKit
import UniformTypeIdentifiers

/// DEBUG only: `-NibProbeDir <dir>` (relative: in the app's temporary folder) lets a script drive and photograph one running copy of the app without the
/// screen: on the Darwin notification `com.matyasrathonyi.nib.probe.<pid>` (`notifyutil -p ...`) the app reads
/// `<dir>/cmd` and runs its lines in order, then writes `<dir>/done`. Several scripts can run their own copies on
/// one Mac's shared screen; this keeps their checks apart (no focus, no clicks).
///
/// Lines: `activate` brings this copy to the front (menus validate against the key window); `size:<w>x<h>[@<x>,<y>]` sets the window size (Mac points) and place; `keyscene` names the scene in front; `tabring` reports the Tab ring's stop and stops (`MacTabRing`); `closeextra` closes every window but the largest (test windows the system restored); `shot:<name>` writes the app's front window, sheets included, to `<dir>/<name>.png`; `menu:<name>`
/// writes the Mac menu bar (titles, keys, enabled after validation) to `<dir>/<name>.txt`; `appaction:<action>` runs a
/// File menu action; `doccmd:<command>` sends a document menu command; `convertfile:md|<src>|<dir>` converts without the panels (relative paths: the app's temporary
/// folder); `keys:<text>` and `press:<mods>+<key>` post key presses through AppKit; `state:<name>` writes a text
/// document's typing state; `layershot:<name>` draws the window from its layers; `openmenu:<id>` and `contextmenu:<id>` open the app's own menu of
/// that control (`PointerMenu`); anything else is a
/// `DebugScene` step (`present:settings`, `tap:<id>`, `key:<action>`, `wait:<s>`...).
@MainActor
enum MacProbe {
    static func installIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibProbeDir"), i + 1 < args.count else { return }
        // A relative path is inside the app's temporary folder (the Mac app is sandboxed, as `-NibStorageRoot`).
        let path = args[i + 1]
        let dir = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true)
            : FileManager.default.temporaryDirectory.appending(path: path, directoryHint: .isDirectory)
        directory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSLog("[NibProbe] ready \(dir.path)")
        let name = "com.matyasrathonyi.nib.probe.\(ProcessInfo.processInfo.processIdentifier)" as CFString
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in await MacProbe.runCommands() }
        }, name, nil, .deliverImmediately)
        #endif
    }

    #if DEBUG
    private static var directory: URL?
    private static var running = false

    private static func runCommands() async {
        guard let directory, !running else { return }
        running = true
        defer { running = false }
        let done = directory.appending(path: "done")
        try? FileManager.default.removeItem(at: done)
        let text = (try? String(contentsOf: directory.appending(path: "cmd"), encoding: .utf8)) ?? ""
        var log: [String] = []
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if line.hasPrefix("shot:") {
                log.append(shot(String(line.dropFirst(5)), in: directory))
            } else if line == "activate" {
                // Menus validate against the key window: bring this copy to the front first.
                if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject {
                    app.perform(NSSelectorFromString("activateIgnoringOtherApps:"), with: NSNumber(value: true))
                }
                try? await Task.sleep(for: .milliseconds(500))
                log.append("activate")
            } else if line == "closeextra" {
                // Test windows left over from earlier runs (restored by the system): keep the largest, close the rest.
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                let keep = scenes.max { ($0.coordinateSpace.bounds.width) < ($1.coordinateSpace.bounds.width) }
                for session in UIApplication.shared.openSessions where session !== keep?.session {
                    UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
                }
                log.append("closeextra kept 1 of \(UIApplication.shared.openSessions.count)")
            } else if line == "windows" {
                log.append(windowList())
            } else if line == "tabring" {
                let key = MacMenu.keyWindowScene()?.keyWindow
                log.append(key.map { MacTabRing.debugState(in: $0) } ?? "tabring: no key window")
            } else if line == "tabmarkers" {
                let key = MacMenu.keyWindowScene()?.keyWindow
                log.append(key.map { MacTabRing.debugMarkers(in: $0) } ?? "tabmarkers: no key window")
            } else if line == "quit" {
                // Command-Q: the app quits as from the menu (state saved, windows kept or closed as the system does).
                if let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject {
                    try? log.joined(separator: "\n").appending("\nquit").write(to: done, atomically: true, encoding: .utf8)
                    app.perform(NSSelectorFromString("terminate:"), with: nil)
                }
            } else if line.hasPrefix("openmenu:") || line.hasPrefix("contextmenu:") {
                // The app's own menu (`PointerMenu`) of the control with this id, as a click (or a right-click at its
                // centre) would open it: checks that do not depend on which copy is in front of the shared screen.
                let context = line.hasPrefix("contextmenu:")
                let id = String(line.drop(while: { $0 != ":" }).dropFirst())
                log.append(PointerMenuMarker.debugOpen(id, context: context))
            } else if line == "closewindow" {
                MacMenu.closeWindow()
                log.append("closewindow")
            } else if line.hasPrefix("openinwindow:") {
                // The library item menu's Open in New Window, for the notebook with that file name.
                let name = String(line.dropFirst(13))
                let key = MacMenu.keyWindowScene()
                if let store = StorageSession.current?.store,
                   let seam = store.liveSeams.first(where: { $0.windowScene === key }) ?? store.liveSeams.first,
                   let item = store.items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == name }) {
                    LibraryWindows.openInNewWindow(item, store: store, from: seam)
                    log.append("openinwindow \(name)")
                } else {
                    log.append("openinwindow: no \(name)")
                }
            } else if line.hasPrefix("dropfiles:") {
                // Files as a drag from Finder brings them (`NSItemProvider` with file URLs), through the drop's own
                // reading, then the import every library drop runs, into the top folder.
                let urls = line.dropFirst(10).split(separator: "|").map { URL(fileURLWithPath: String($0)) }
                let providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
                let read = await LibraryFinder.fileURLs(from: providers)
                if let store = StorageSession.current?.store {
                    let made = await store.importDropped(read, in: "")
                    log.append("dropfiles accepts \(LibraryFinder.accepts(providers)) read \(read.count) made \(made.map(\.lastPathComponent))")
                }
            } else if line.hasPrefix("dropcheck:") {
                // `dropcheck:<file>|<file>...`: whether a drag of these files over the library is taken (no-drop
                // cursor when false), with each file's registered types.
                let urls = line.dropFirst(10).split(separator: "|").map { URL(fileURLWithPath: String($0)) }
                let providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
                let types = providers.map { "\($0.registeredTypeIdentifiers)" }.joined(separator: " ")
                log.append("dropcheck accepts \(LibraryFinder.accepts(providers)) types \(types)")
            } else if line.hasPrefix("droppdf:") {
                // `droppdf:<file>`: a PDF dropped from Finder on the open notebook (`insertDroppedPDFs`).
                var editor: EditorViewController?
                func walk(_ vc: UIViewController?) {
                    guard let vc, editor == nil else { return }
                    if let e = vc as? EditorViewController, e.view.window != nil { editor = e; return }
                    vc.children.forEach(walk)
                    walk(vc.presentedViewController)
                }
                walk(MacMenu.keyWindowScene()?.keyWindow?.rootViewController)
                let url = URL(fileURLWithPath: String(line.dropFirst(8)))
                if let editor, let provider = NSItemProvider(contentsOf: url) {
                    let takes = editor.objects.acceptsPDFDrop?() ?? false
                    if takes { editor.insertDroppedPDFs([provider]) }
                    log.append("droppdf takes \(takes) at page \(editor.stack.currentIndex)")
                } else {
                    log.append("droppdf: no editor or file")
                }
            } else if line == "tooltips" {
                // Visible icon-only UIKit buttons in the key window without a tooltip (SwiftUI buttons are not listed).
                var missing: [String] = []
                func walk(_ v: UIView) {
                    guard !v.isHidden, v.alpha > 0.01 else { return }
                    func hasInteraction(_ x: UIView?, _ depth: Int) -> Bool {
                        guard let x, depth >= 0 else { return false }
                        return x.interactions.contains { $0 is UIToolTipInteraction } || hasInteraction(x.superview, depth - 1)
                    }
                    if let b = v as? UIButton, b.window != nil, b.toolTip == nil, !hasInteraction(b, 3),
                       (b.currentTitle ?? b.configuration?.title ?? "").isEmpty,
                       b.currentImage != nil || b.configuration?.image != nil {
                        missing.append(b.accessibilityIdentifier ?? b.accessibilityLabel ?? String(describing: type(of: b)))
                    }
                    v.subviews.forEach(walk)
                }
                if let window = MacMenu.keyWindowScene()?.keyWindow { walk(window) }
                log.append("tooltips missing \(missing.count): \(missing.joined(separator: ", "))")
            } else if line.hasPrefix("appaction:") {
                // A File menu action as the menu runs it (`appaction:convertMarkdownToWord` opens its panel).
                if let action = AppMenu.Action(rawValue: String(line.dropFirst(10))) {
                    MenuActions.perform(action, target: nil)
                    log.append("appaction \(action.rawValue)")
                } else {
                    log.append("appaction: unknown \(line.dropFirst(10))")
                }
            } else if line.hasPrefix("doccmd:") {
                // A document menu command (`MacMenuBar.Command`) up the responder chain, as its menu item sends it.
                // The open document's editor takes focus first, as a click in its window gives it.
                let name = String(line.dropFirst(7))
                var editor: KindEditorController?
                func walk(_ vc: UIViewController?) {
                    guard let vc, editor == nil else { return }
                    if let e = vc as? KindEditorController { editor = e; return }
                    vc.children.forEach(walk)
                    walk(vc.presentedViewController)
                }
                walk(MacMenu.keyWindowScene()?.keyWindow?.rootViewController)
                let can = MacMenuBar.Command(rawValue: name).map { editor?.canRunMenuCommand($0) ?? false } ?? false
                editor?.becomeFirstResponder()
                let sent = UIApplication.shared.sendAction(NSSelectorFromString("nibMenu_\(name):"), to: nil, from: nil, for: nil)
                log.append("doccmd \(name) editor=\(editor.map { String(describing: type(of: $0)) } ?? "none") canRun=\(can) sent=\(sent)")
            } else if line.hasPrefix("convertfile:") {
                // `convertfile:md|<source>|<folder>` or `word|...`: File > Convert without its panels (TextConverter).
                let parts = line.dropFirst(12).split(separator: "|").map(String.init)
                if parts.count == 3 {
                    let direction: TextConverter.Direction = parts[0] == "md" ? .markdownToWord : .wordToMarkdown
                    func resolve(_ p: String) -> URL {
                        p.hasPrefix("/") ? URL(fileURLWithPath: p) : FileManager.default.temporaryDirectory.appending(path: p)
                    }
                    log.append(await TextConverter.probeConvert(resolve(parts[1]), direction, into: resolve(parts[2])))
                }
            } else if line.hasPrefix("dropfolder:") {
                // Files from Finder dropped on a folder tile: `dropfolder:<folder>|<file>|...`, through the tile's
                // own routing (`LibraryFinder.dropOnFolder`), into that folder.
                let parts = line.dropFirst(11).split(separator: "|").map(String.init)
                guard let folder = parts.first, let store = StorageSession.current?.store else { continue }
                let providers = parts.dropFirst().compactMap { NSItemProvider(contentsOf: URL(fileURLWithPath: $0)) }
                let made: [URL] = await withCheckedContinuation { done in
                    let routed = LibraryFinder.dropOnFolder(providers, move: { _ in done.resume(returning: []) },
                                                            importFiles: { urls in
                        Task { @MainActor in done.resume(returning: await store.importDropped(urls, in: folder)) }
                    })
                    if !routed { done.resume(returning: []) }
                }
                log.append("dropfolder \(folder) made \(made.map { $0.deletingLastPathComponent().lastPathComponent + "/" + $0.lastPathComponent })")
            } else if line.hasPrefix("dropitem:") {
                // A library item dropped on a folder tile: `dropitem:<file name>`, the paths the move would get.
                let name = String(line.dropFirst(9))
                guard let item = StorageSession.current?.store?.items.first(where: {
                    $0.url.deletingPathExtension().lastPathComponent == name
                }) else { log.append("dropitem: no \(name)"); continue }
                let provider = LibraryFinder.dragProvider(for: item)
                let paths: [String] = await withCheckedContinuation { done in
                    let routed = LibraryFinder.dropOnFolder([provider], move: { done.resume(returning: $0) },
                                                            importFiles: { _ in done.resume(returning: ["imported"]) })
                    if !routed { done.resume(returning: ["not routed"]) }
                }
                log.append("dropitem \(name) paths \(paths) expected \(item.entry.relativePath)")
            } else if line.hasPrefix("dragout:") {
                // A library item dragged to Finder: the file Finder would write (the first file type it offers),
                // copied into the probe folder.
                let name = String(line.dropFirst(8))
                guard let item = StorageSession.current?.store?.items.first(where: {
                    $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == name
                }) else { log.append("dragout: no \(name)"); continue }
                let provider = LibraryFinder.dragProvider(for: item)
                let types = provider.registeredTypeIdentifiers
                // Notes and notebooks go as plain data with the extension in the suggested name (`dragProvider`).
                let fileType = provider.registeredTypeIdentifiers(fileOptions: []).first {
                    ["public.data", "org.openxmlformats.wordprocessingml.document"].contains($0)
                } ?? "public.data"
                let suggested = (provider.suggestedName ?? "") as NSString
                let ext = UTType(fileType)?.preferredFilenameExtension
                    ?? (suggested.pathExtension.isEmpty ? "pdf" : suggested.pathExtension)
                let out: String = await withCheckedContinuation { done in
                    _ = provider.loadFileRepresentation(forTypeIdentifier: fileType) { url, error in
                        guard let url else { return done.resume(returning: "error \(String(describing: error))") }
                        let copy = directory.appending(path: "\(name).\(ext)")
                        try? FileManager.default.removeItem(at: copy)
                        try? FileManager.default.copyItem(at: url, to: copy)
                        let size = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int) ?? 0
                        done.resume(returning: "\(copy.lastPathComponent) \(size) bytes, suggested \(provider.suggestedName ?? "-")")
                    }
                }
                log.append("dragout types \(types) -> \(out)")
            } else if line == "newwindow" {
                WindowOpener.newWindow()
                log.append("newwindow")
            } else if line.hasPrefix("frontshot:") {
                log.append(shot(String(line.dropFirst(10)), in: directory, front: true))
            } else if line.hasPrefix("typetext:") {
                log.append(typeText(String(line.dropFirst(9))))
            } else if line.hasPrefix("layershot:") {
                // `layershot:<name>`: the largest window drawn from its layers (`render(in:)`), for sessions where the
                // window server shows nothing to `shot:` (a locked or headless screen).
                log.append(layerShot(String(line.dropFirst(10)), in: directory))
            } else if line.hasPrefix("film:") {
                // `film:<name>` ... `filmstop`: every display frame of the key window to <name>/ (`MacProbeFilm`).
                log.append(MacProbeFilm.begin(String(line.dropFirst(5)), in: directory))
            } else if line == "filmstop" {
                log.append(await MacProbeFilm.end())
            } else if line.hasPrefix("zoomtrace:") {
                // `zoomtrace:<x>,<y>` ... `zoomtracestop`: each display frame's zoom and anchor drift at that window
                // point (`ZoomTrace`), rows to `<dir>/zoomtrace.csv`.
                let v = line.dropFirst(10).split(separator: ",").compactMap { Double($0) }
                let window = MacMenu.keyWindowScene()?.windows.first(where: { $0.isKeyWindow })
                log.append(v.count == 2 ? ZoomTrace.start(at: CGPoint(x: v[0], y: v[1]), in: window) : "zoomtrace: x,y")
            } else if line == "zoomtracestop" {
                log.append(ZoomTrace.stop(writingTo: directory))
            } else if line.hasPrefix("mdcaret:") {
                // `mdcaret:<line>,<column>` (0-based, UTF-16 columns): the open Markdown note's caret there.
                log.append(mdCaret(String(line.dropFirst(8))))
            } else if line.hasPrefix("keys:") {
                // `keys:<text>`: each character as a key press through AppKit (`\n` Return, `\t` Tab, `\b` Delete).
                log.append(await keys(String(line.dropFirst(5))))
            } else if line.hasPrefix("press:") {
                // `press:<mods>+<key>`, mods from cmd, shift, opt, ctrl (`press:cmd+z`, `press:shift+tab`).
                log.append(await press(String(line.dropFirst(6))))
            } else if line == "undoinfo" {
                log.append(undoInfo())
            } else if line == "responder" {
                log.append(responderInfo())
            } else if line == "pagegrid" {
                var editor: EditorViewController?
                func walk(_ vc: UIViewController?) {
                    guard let vc, editor == nil else { return }
                    if let e = vc as? EditorViewController, e.view.window != nil { editor = e; return }
                    vc.children.forEach(walk)
                    walk(vc.presentedViewController)
                }
                walk(MacMenu.keyWindowScene()?.keyWindow?.rootViewController)
                log.append(editor?.pageGridProbeState ?? "pagegrid: no editor")
            } else if line == "newmd" {
                // A new Markdown note in the library's top folder, opened, as + New > Markdown Note does.
                let key = MacMenu.keyWindowScene()
                if let store = StorageSession.current?.store,
                   let seam = store.liveSeams.first(where: { $0.windowScene != nil && $0.windowScene === key }) ?? store.liveSeams.first {
                    await store.createMarkdownNote(in: "", seam: seam)
                    log.append("newmd")
                } else {
                    log.append("newmd: no store")
                }
            } else if line == "newtext" {
                // A new text document in the library's top folder, opened (as + New > Text Document).
                let key = MacMenu.keyWindowScene()
                if let store = StorageSession.current?.store,
                   let seam = store.liveSeams.first(where: { $0.windowScene != nil && $0.windowScene === key }) ?? store.liveSeams.first {
                    await store.createTextDocument(in: "", seam: seam)
                    log.append("newtext")
                } else {
                    log.append("newtext: no store")
                }
            } else if line.hasPrefix("hit:") {
                // `hit:x,y` (key window points): the view a press there lands on and its superviews.
                log.append(hitChain(String(line.dropFirst(4))))
            } else if line == "mdgroups" {
                // The open Markdown note's undo groups (`MDUndoGroup`): edits per group, open or not.
                log.append("mdgroups \(mdGroups())")
            } else if line == "mdlines" {
                // The open Markdown note's lines in Mac points from the text column's top left (`mdLines`).
                log.append(mdLines())
            } else if line == "doctext" {
                // The open text document's body: `[+x]` a suggested insertion, `[-x]` a suggested deletion, `|` the caret,
                // `{type}` before each paragraph that is not a plain one (test documents only).
                log.append("doctext \(docText().debugDescription)")
            } else if line == "undostate" {
                // The front text document's undo stack as Undo sees it (`SpellMarkUndo.debugState`).
                log.append("undostate \(docUndoState())")
            } else if line == "mdtext" {
                // The open Markdown note's text with `|` at the caret (a selection as `[...]`).
                log.append("mdtext \(mdText().debugDescription)")
            } else if line.hasPrefix("state:") {
                // `state:<name>`: the text document's `textdoc.mdstate` label (needs `-NibMarkdownState`) to <name>.txt.
                let out = directory.appending(path: "\(line.dropFirst(6)).txt")
                let label = labelText("textdoc.mdstate")
                try? label.write(to: out, atomically: true, encoding: .utf8)
                log.append("state \(label)")
            } else if line.hasPrefix("frame:") {
                // `frame:<id>`: the view with that accessibility identifier or label, in its window's points (as `geometry`).
                log.append(viewFrame(String(line.dropFirst(6))))
            } else if line == "sidebarcolors" {
                // The Mac library tree's rows as drawn (`LibraryOutlineCell.probeColors`): the selected row's text and fill.
                var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { $0 as UIView }
                var rows: [String] = []
                while let v = views.first {
                    views.removeFirst()
                    if let cell = v as? LibraryOutlineCell, cell.window != nil { rows.append(cell.probeColors) }
                    views += v.subviews
                }
                log.append(rows.isEmpty ? "sidebarcolors none" : rows.joined(separator: "\n"))
            } else if line == "geometry" {
                log.append(MacProbeScroll.geometry())
            } else if line == "watchjumps" {
                log.append(MacProbeScroll.watchJumps())
            } else if line == "scrollstate" {
                log.append(MacProbeScroll.scrollState())
            } else if line == "scrollers" {
                log.append(MacProbeScroll.scrollers())
            } else if line == "keyscene" {
                log.append("keyscene \(MacMenu.keyWindowScene()?.title ?? "-") \(MacMenu.keyWindowScene()?.session.persistentIdentifier ?? "-")")
            } else if line.hasPrefix("size:") {
                log.append(resize(String(line.dropFirst(5))))
                try? await Task.sleep(for: .milliseconds(1500))
            } else if line.hasPrefix("menu:") {
                let out = directory.appending(path: "\(line.dropFirst(5)).txt")
                try? menuDump().write(to: out, atomically: true, encoding: .utf8)
                log.append("menu \(out.lastPathComponent)")
            } else {
                await DebugScene.runStep(line)
                try? await Task.sleep(for: .milliseconds(250))
                log.append("step \(line)")
            }
        }
        try? log.joined(separator: "\n").write(to: done, atomically: true, encoding: .utf8)
        // A script can wait for this instead of watching for the file (`notifyutil -1 <name>.done`).
        let name = "com.matyasrathonyi.nib.probe.\(ProcessInfo.processInfo.processIdentifier).done" as CFString
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true)
    }

    /// Every library or document window: scene title, frame in the system's space, key or not, its tabs.
    private static func windowList() -> String {
        let key = MacMenu.keyWindowScene()
        let seams = StorageSession.current?.store?.liveSeams ?? []
        let rows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map { scene -> String in
            #if targetEnvironment(macCatalyst)
            let f = scene.effectiveGeometry.systemFrame
            let frame = "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
            #else
            let frame = "-"
            #endif
            let seam = seams.first { $0.windowScene === scene }
            let tabs = seam.map { s in s.tabs.tabs.map { $0.id == s.tabs.activeID ? "[\($0.title)]" : $0.title }.joined(separator: ",") } ?? "-"
            return "window \"\(scene.title ?? "")\" \(frame)\(scene === key ? " key" : "")\(scene.isFullScreen ? " fullscreen" : "") editor \(seam?.showsEditor == true) tabs \(tabs)"
        }
        return (["windows \(rows.count) sessions \(UIApplication.shared.openSessions.count)"] + rows).joined(separator: "; ")
    }

    private static func layerShot(_ name: String, in directory: URL) -> String {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden }
        guard let window = windows.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
        else { return "layershot \(name): no window" }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { ctx in
            window.layer.render(in: ctx.cgContext)
        }
        let out = directory.appending(path: "\(name).png")
        try? image.pngData()?.write(to: out)
        return "layershot \(out.lastPathComponent)"
    }

    private static func hitChain(_ spec: String) -> String {
        let n = spec.split(separator: ",").compactMap { Double($0) }
        guard n.count == 2, let window = MacMenu.keyWindowScene()?.keyWindow else { return "hit: bad \(spec)" }
        var v = window.hitTest(CGPoint(x: n[0], y: n[1]), with: nil)
        var chain: [String] = []
        while let view = v, chain.count < 12 {
            chain.append("\(type(of: view))\(view.accessibilityIdentifier.map { "#\($0)" } ?? "")")
            v = view.superview
        }
        return "hit \(spec): " + chain.joined(separator: " < ")
    }

    /// The Markdown note's layout in Mac points (UIKit points times 0.77), from the column's left edge (inset plus line
    /// padding) and the text container's top: per line fragment its box (y, height), its baseline, the x of its first
    /// visible glyph, that glyph's font size and the line's first characters.
    private static func mdLines() -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "mdlines: no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            guard let tv = v as? UITextView, tv.accessibilityIdentifier == "mdnote.text",
                  let lm = tv.textLayoutManager else { views.append(contentsOf: v.subviews); continue }
            func m(_ v: CGFloat) -> String { String(format: "%.1f", v * 0.77) }
            let pad = tv.textContainer.lineFragmentPadding
            var rows = ["mdlines column x \(m(tv.textContainerInset.left + pad)) width \(m(tv.textContainer.size.width - 2 * pad))"]
            lm.enumerateTextLayoutFragments(from: lm.documentRange.location, options: [.ensuresLayout]) { f in
                let frame = f.layoutFragmentFrame
                for line in f.textLineFragments {
                    let s = line.attributedString
                    let r = line.characterRange
                    var first = -1
                    var size: CGFloat = 0
                    var k = r.location
                    while k < r.location + r.length {
                        let font = s.attribute(.font, at: k, effectiveRange: nil) as? UIFont
                        let color = s.attribute(.foregroundColor, at: k, effectiveRange: nil) as? UIColor
                        let ch = (s.string as NSString).character(at: k)
                        if let font, font.pointSize > 1, color != .clear, ch != 9, ch != 32 { first = k; size = font.pointSize; break }
                        k += 1
                    }
                    let b = line.typographicBounds
                    let x = first >= 0 ? b.minX + line.locationForCharacter(at: first).x : -1
                    let text = first >= 0 ? (s.string as NSString).substring(with: NSRange(location: first, length: min(12, r.location + r.length - first))) : ""
                    rows.append("y \(m(frame.minY + b.minY)) h \(m(b.height)) base \(m(frame.minY + b.minY + line.glyphOrigin.y)) x \(m(frame.minX + x - pad)) size \(m(size)) w \(m(b.width)) frag \(m(frame.minY))+\(m(frame.height)) \(text.debugDescription)")
                }
                return true
            }
            return rows.joined(separator: "\n")
        }
        return "mdlines: no note"
    }

    /// The Markdown note's text view (`mdnote.text`) in the key window: its text, `|` at the caret.
    private static func mdText() -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.accessibilityIdentifier == "mdnote.text" {
                let ns = NSMutableString(string: tv.textStorage.string)
                let r = tv.selectedRange
                if r.length == 0 { ns.insert("|", at: r.location) } else {
                    ns.insert("]", at: r.location + r.length); ns.insert("[", at: r.location)
                }
                return ns as String
            }
            views.append(contentsOf: v.subviews)
        }
        return "no note"
    }

    private static func docText() -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.accessibilityIdentifier == "textdoc.text" {
                let s = tv.textStorage
                let ns = s.string as NSString
                let caret = tv.selectedRange
                var out = ""
                var newParagraph = true
                for i in 0 ..< ns.length {
                    if i == caret.location { out += caret.length == 0 ? "|" : "[" }
                    if caret.length > 0, i == NSMaxRange(caret) { out += "]" }
                    let a = s.attributes(at: i, effectiveRange: nil)
                    if newParagraph, let type = a[.nibBlockType] as? String, type != "paragraph" { out += "{\(type)}" }
                    let ch = ns.substring(with: NSRange(location: i, length: 1))
                    newParagraph = ch == "\n"
                    if a[.nibSuggestInsert] != nil { out += "[+\(ch)]" } else if a[.nibSuggestDelete] != nil { out += "[-\(ch)]" } else { out += ch }
                }
                if caret.location >= ns.length { out += caret.length == 0 ? "|" : "]" }
                return out
            }
            views.append(contentsOf: v.subviews)
        }
        return "no document"
    }

    private static func docUndoState() -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.accessibilityIdentifier == "textdoc.text" {
                guard let m = tv.undoManager else { return "no undo manager" }
                return SpellMarkUndo.debugState(m)
            }
            views.append(contentsOf: v.subviews)
        }
        return "no document"
    }

    private static func mdCaret(_ spec: String) -> String {
        let parts = spec.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 2, let scene = MacMenu.keyWindowScene() else { return "mdcaret: bad \(spec)" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.accessibilityIdentifier == "mdnote.text" {
                let ns = tv.textStorage.string as NSString
                var start = 0
                for _ in 0..<parts[0] {
                    let r = ns.lineRange(for: NSRange(location: start, length: 0))
                    start = NSMaxRange(r)
                }
                let p = min(start + parts[1], ns.length)
                tv.selectedRange = NSRange(location: p, length: 0)
                return "mdcaret \(p)"
            }
            views.append(contentsOf: v.subviews)
        }
        return "mdcaret: no note"
    }

    private static func mdGroups() -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.accessibilityIdentifier == "mdnote.text",
               let vc = tv.delegate as? MarkdownNoteViewController {
                return "undo \(vc.undoGroups.map(\.count)) open \(vc.groupOpen) redo \(vc.redoGroups.map(\.count))"
            }
            views.append(contentsOf: v.subviews)
        }
        return "no note"
    }

    /// The key window's first responder, its chain, who takes Undo (`undo:`) and its undo manager's state.
    private static func responderInfo() -> String {
        guard let window = MacMenu.keyWindowScene()?.keyWindow else { return "responder: no key window" }
        var first: UIResponder?
        var views: [UIView] = [window]
        while let v = views.first, first == nil {
            views.removeFirst()
            if v.isFirstResponder { first = v }
            views += v.subviews
        }
        if first == nil {
            var vcs: [UIViewController] = window.rootViewController.map { [$0] } ?? []
            while let vc = vcs.first, first == nil {
                vcs.removeFirst()
                if vc.isFirstResponder { first = vc }
                vcs += vc.children + (vc.presentedViewController.map { [$0] } ?? [])
            }
        }
        guard let first else { return "responder: none" }
        var chain: [String] = []
        var r: UIResponder? = first
        while let x = r, chain.count < 14 { chain.append(String(describing: type(of: x))); r = x.next }
        let undo = NSSelectorFromString("undo:")
        let target = first.target(forAction: undo, withSender: nil).map { String(describing: type(of: $0)) } ?? "none"
        let m = first.undoManager
        return "responder \(chain.joined(separator: " > ")) undoTarget \(target) manager can \(m?.canUndo ?? false) '\(m?.undoActionName ?? "")' level \(m?.groupingLevel ?? -1)"
    }

    /// The first responder text view's undo manager: what Undo and Redo would do.
    private static func undoInfo() -> String {
        var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.isFirstResponder, let m = tv.undoManager {
                return "undo can \(m.canUndo) '\(m.undoActionName)' redo \(m.canRedo) '\(m.redoActionName)' level \(m.groupingLevel) byEvent \(m.groupsByEvent)"
            }
            views += v.subviews
        }
        return "undo: no first responder text view"
    }

    /// `frame <id> x y w h` of the visible view with identifier (or label) `id` in its window's coordinates.
    private static func viewFrame(_ id: String) -> String {
        var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden }.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if v.accessibilityIdentifier == id || v.accessibilityLabel == id, !v.isHidden, v.window != nil {
                let f = v.convert(v.bounds, to: nil)
                return "frame \(id) \(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height))"
            }
            views += v.subviews
        }
        return "frame \(id) none"
    }

    /// The accessibility label of the view with identifier `id` in any window.
    private static func labelText(_ id: String) -> String {
        var views = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if v.accessibilityIdentifier == id { return v.accessibilityLabel ?? "" }
            views += v.subviews
        }
        return "no \(id)"
    }

    /// AppKit key codes for the keys the probe presses.
    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50, "return": 36, "tab": 48, "space": 49,
        "delete": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// One key down and up through `NSApplication.sendEvent`, the path a real key takes (menus, key commands, text
    /// input). `mods`: AppKit modifier flags. Posted from a plain main-queue callback, never from inside a Swift task:
    /// AppKit can run a nested event loop for a key, and the run loop's observers must not find a task running.
    private static func post(_ chars: String, key: String, mods: UInt) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                for type: UInt in [10, 11] { postEvent(type: type, chars: chars, key: key, mods: mods) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { done.resume() }
            }
        }
    }

    /// A key event as the window server would hand it over: a CGEvent (key code, flags, typed characters) made into an
    /// NSEvent and sent through `NSApplication.sendEvent`. Nothing is posted to the system (no permission needed).
    static func postEvent(type: UInt, chars: String, key: String, mods: UInt) {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let eventClass = NSClassFromString("NSEvent"),
              let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let createSym = dlsym(cg, "CGEventCreateKeyboardEvent"), let flagsSym = dlsym(cg, "CGEventSetFlags"),
              let unicodeSym = dlsym(cg, "CGEventKeyboardSetUnicodeString") else { return }
        typealias Create = @convention(c) (OpaquePointer?, UInt16, Bool) -> Unmanaged<AnyObject>?
        typealias SetFlags = @convention(c) (AnyObject, UInt64) -> Void
        typealias SetUnicode = @convention(c) (AnyObject, Int, UnsafePointer<UInt16>) -> Void
        let code = keyCodes[key] ?? keyCodes[chars.lowercased()] ?? 0
        // Created (+1): released when this is done.
        guard let made = unsafeBitCast(createSym, to: Create.self)(nil, code, type == 10) else { return }
        let cgEvent = made.takeRetainedValue()
        unsafeBitCast(flagsSym, to: SetFlags.self)(cgEvent, UInt64(mods))
        let units = Array(chars.utf16)
        units.withUnsafeBufferPointer { unsafeBitCast(unicodeSym, to: SetUnicode.self)(cgEvent, units.count, $0.baseAddress!) }
        let sel = NSSelectorFromString("eventWithCGEvent:")
        guard let event = (eventClass as AnyObject).perform(sel, with: cgEvent)?.takeUnretainedValue() else { return }
        app.perform(NSSelectorFromString("sendEvent:"), with: event)
    }

    private static func keys(_ text: String) async -> String {
        var n = 0
        var it = text.makeIterator()
        while let c = it.next() {
            var ch = String(c), key = ch
            if c == "\\", let e = it.next() {
                switch e {
                case "n": ch = "\r"; key = "return"
                case "t": ch = "\t"; key = "tab"
                case "b": ch = "\u{7f}"; key = "delete"
                default: ch = String(e); key = ch
                }
            } else if c == " " { key = "space" }
            let shift: UInt = ch.count == 1 && ch.uppercased() == ch && ch.lowercased() != ch ? 1 << 17 : 0
            await post(ch, key: key, mods: shift)
            n += 1
            try? await Task.sleep(for: .milliseconds(60))
        }
        return "keys \(n)"
    }

    private static func press(_ spec: String) async -> String {
        var parts = spec.split(separator: "+").map(String.init)
        guard let key = parts.popLast() else { return "press: bad \(spec)" }
        var mods: UInt = 0
        for p in parts {
            switch p {
            case "shift": mods |= 1 << 17
            case "ctrl": mods |= 1 << 18
            case "opt": mods |= 1 << 19
            case "cmd": mods |= 1 << 20
            default: return "press: bad modifier \(p)"
            }
        }
        let chars: String
        switch key {
        case "tab": chars = mods & (1 << 17) != 0 ? "\u{19}" : "\t"
        case "return": chars = "\r"
        case "delete": chars = "\u{7f}"
        case "escape": chars = "\u{1b}"
        case "space": chars = " "
        // AppKit's function-key characters for the arrows.
        case "up": chars = "\u{F700}"
        case "down": chars = "\u{F701}"
        case "left": chars = "\u{F702}"
        case "right": chars = "\u{F703}"
        default: chars = key
        }
        // Arrow keys carry the numeric-pad and function flags, as the keyboard sends them.
        if ["up", "down", "left", "right"].contains(key) { mods |= (1 << 21) | (1 << 23) }
        await post(chars, key: key, mods: mods)
        try? await Task.sleep(for: .milliseconds(150))
        return "press \(spec)"
    }

    /// Types `text` into the key window's first text view (a text document), as the keyboard does.
    private static func typeText(_ text: String) -> String {
        guard let scene = MacMenu.keyWindowScene() else { return "typetext: no window" }
        var views = scene.windows.map { $0 as UIView }
        while let v = views.first {
            views.removeFirst()
            if let tv = v as? UITextView, tv.isEditable, tv.window != nil {
                tv.becomeFirstResponder()
                tv.selectedRange = NSRange(location: (tv.text as NSString).length, length: 0)
                tv.insertText(text)
                return "typetext \(text.count)"
            }
            views += v.subviews
        }
        return "typetext: no text view"
    }

    /// The largest visible window of the foreground scene (the document window, not a menu's); `front`: of the key
    /// window's scene (several windows open).
    private static func shot(_ name: String, in directory: URL, front: Bool = false) -> String {
        let key = front ? MacMenu.keyWindowScene() : nil
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState != .unattached && (key == nil || $0 === key) }.flatMap(\.windows).filter { !$0.isHidden }
        guard let window = windows.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
        else { return "shot \(name): no window" }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        // Every window of the scene over the largest one, in level order: a sheet or alert is a window of its own.
        var ordered = windows.filter { $0.windowScene === window.windowScene }.sorted { $0.windowLevel < $1.windowLevel }
        // Presented sheets: their own window when the system gave them one.
        var presented: [String] = []
        var top = window.rootViewController
        while let next = top?.presentedViewController {
            top = next
            let w = next.view.window
            presented.append("\(type(of: next)) in \(w.map { "\(type(of: $0)) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height))" } ?? "no window") view \(Int(next.view.frame.width))x\(Int(next.view.frame.height))")
            if let w, !ordered.contains(w) { ordered.append(w) }
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            for w in ordered {
                // A sheet's window is an AppKit sheet: it hangs from the top of the window, centred.
                let origin = w === window ? .zero : CGPoint(x: ((window.bounds.width - w.bounds.width) / 2).rounded(), y: 0)
                let rect = CGRect(origin: origin, size: w.bounds.size)
                if w !== window {
                    // The AppKit sheet's own backdrop is not in the UIKit hierarchy: the window background, rounded.
                    UIColor.systemGroupedBackground.resolvedColor(with: w.traitCollection).setFill()
                    UIBezierPath(roundedRect: rect, cornerRadius: 12).fill()
                }
                w.drawHierarchy(in: rect, afterScreenUpdates: true)
            }
        }
        let out = directory.appending(path: "\(name).png")
        try? image.pngData()?.write(to: out)
        let list = windows.map { "\(type(of: $0)) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height)) level \($0.windowLevel.rawValue) key \($0.isKeyWindow)" }
        return "shot \(out.lastPathComponent) \(Int(window.bounds.width))x\(Int(window.bounds.height)); "
            + (list + presented).joined(separator: "; ")
    }

    /// `size:<w>x<h>`: the window's size in Mac points (every copy of the app shares one restored window frame).
    static func resize(_ spec: String) -> String {
        // `<w>x<h>` keeps the window's place; `<w>x<h>@<x>,<y>` also moves it (to keep clear of another
        // session's prompt on the shared screen).
        let halves = spec.split(separator: "@")
        let parts = halves[0].split(separator: "x").compactMap { Double($0) }
        let place = halves.count > 1 ? halves[1].split(separator: ",").compactMap { Double($0) } : []
        // The window in front (several windows), else the first.
        guard parts.count == 2, let scene = MacMenu.keyWindowScene() ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .unattached })
        else { return "size: bad \(spec)" }
        #if targetEnvironment(macCatalyst)
        let old = scene.effectiveGeometry.systemFrame
        let frame = CGRect(x: place.count == 2 ? place[0] : old.minX, y: place.count == 2 ? place[1] : old.minY,
                           width: parts[0], height: parts[1])
        scene.requestGeometryUpdate(.Mac(systemFrame: frame)) { error in NSLog("[NibProbe] size \(error)") }
        return "size \(spec)"
        #else
        return "size: Mac only"
        #endif
    }

    /// The AppKit menu bar, read through the Objective-C runtime (Catalyst has no AppKit headers), after each menu
    /// validated its items as it does when it opens.
    private static func menuDump() -> String {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let main = app.value(forKey: "mainMenu") as? NSObject else { return "no menu bar\n" }
        var lines: [String] = []
        func walk(_ menu: NSObject, depth: Int) {
            // As when it opens: the delegate fills it in (SwiftUI's and UIKit's menus are lazy), then items validate.
            if let delegate = menu.value(forKey: "delegate") as? NSObject {
                for name in ["menuNeedsUpdate:"] where delegate.responds(to: NSSelectorFromString(name)) {
                    delegate.perform(NSSelectorFromString(name), with: menu)
                }
            }
            menu.perform(NSSelectorFromString("update"))
            let items = menu.value(forKey: "itemArray") as? [NSObject] ?? []
            for item in items {
                if (item.value(forKey: "isSeparatorItem") as? Bool) == true {
                    lines.append(String(repeating: "  ", count: depth) + "---")
                    continue
                }
                if (item.value(forKey: "isHidden") as? Bool) == true { continue }
                let title = item.value(forKey: "title") as? String ?? "?"
                let key = item.value(forKey: "keyEquivalent") as? String ?? ""
                let mask = (item.value(forKey: "keyEquivalentModifierMask") as? UInt) ?? 0
                let enabled = (item.value(forKey: "isEnabled") as? Bool) ?? true
                var keyText = ""
                if !key.isEmpty {
                    if mask & (1 << 18) != 0 { keyText += "ctrl-" }
                    if mask & (1 << 19) != 0 { keyText += "opt-" }
                    if mask & (1 << 17) != 0 { keyText += "shift-" }
                    if mask & (1 << 20) != 0 { keyText += "cmd-" }
                    keyText += key.unicodeScalars.map { s in
                        switch s.value {
                        case 9: "tab"
                        case 27: "esc"
                        case 13: "return"
                        case 0xF700: "up"
                        case 0xF701: "down"
                        case 0xF702: "left"
                        case 0xF703: "right"
                        case 0xF729: "home"
                        case 0xF72B: "end"
                        case 0xF72C: "pageup"
                        case 0xF72D: "pagedown"
                        default: String(s)
                        }
                    }.joined()
                }
                let checked = (item.value(forKey: "state") as? Int) == 1
                lines.append(String(repeating: "  ", count: depth) + (enabled ? "" : "(off) ") + (checked ? "[x] " : "") + title
                             + (keyText.isEmpty ? "" : "  [\(keyText)]"))
                if let sub = item.value(forKey: "submenu") as? NSObject { walk(sub, depth: depth + 1) }
            }
        }
        walk(main, depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }
    #endif
}
