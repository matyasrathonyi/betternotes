import UIKit
import NibEditing
import NibInk
import NibInkFile

#if DEBUG
/// UI test hooks on a whiteboard (`-NibTestHooks`): the notebook editor's `debug.cmd` field
/// and `debug.answer`, with board commands. Every answer reads the board's model (`doc.committedInk`), so the same
/// commands report on any build of the board.
///
/// - `bstatus`: `strokes` (all), `engine` (Nib Ink strokes, FORMAT.md section 14), `pk` (the rest), `masked` (engine
///   strokes with an eraser mask), `tools` (engine tools, by stroke), `undo`/`redo`, `zoom`, `tool` (the editor's),
///   `canvas` (`none`: no PencilKit canvas since stage 5f), `pkgesture` (0), `nib` (Nib Ink's input takes the pen),
///   `surface` (strokes the Nib Ink surface holds), `cstrokes` (0), `bounds` (the ink's board bounds), `off` (content
///   offset).
/// - `bsave`: saves now; `saved=1` once written (ask again with `bsaved?`).
/// - `bfiles`: the board's ink tile files on disk by extension (`nibink`, `pkdrawing`), conflict copies, and bytes.
/// - `bperf`: the last board open and save times in ms (as `board.open` and `board.save` log them), and the strokes
///   each converted to or from the tagged PencilKit form (`openPk`, `savePk`).
/// - `pkconv0`, `pkconv?`: zeroes and reads the board's PencilKit conversion count (`EngineInk.scopedConversions`, the
///   conversions inside the board's open, save, pen, eraser, undo and redo paths only).
/// - `bhl`: the highlighter layer since the board opened: presents, those at another camera than the last (`offcam`),
///   the first present's page origin, the strokes the last present drew and the board's highlighter strokes.
/// - `bzoom <z> <x> <y>`: shows board point (x, y) at the top left at zoom z (no animation).
/// - `hover <x> <y> <z> [roll]`, `hover end`, `hover state`: Nib's hover shadow on the board, as on a page
///   (`EditorViewController.hoverShadowCommand`); x and y are fractions of the board on screen.
extension WhiteboardViewController {
    func installTestHooks() {
        guard EditorTestHooks.isEnabled, testHooks == nil else { return }
        let hooks = EditorTestHooks(in: view, onInject: {}, onRefresh: { [weak self] in self?.refreshTestStatus() })
        hooks.onCommand = { [weak self] text in self?.boardTestCommand(text) ?? "no board" }
        testHooks = hooks
        refreshTestStatus()
    }

    func refreshTestStatus() {
        guard let hooks = testHooks else { return }
        hooks.update(strokes: doc.committedInk.count, pages: 1, page: 0, canUndo: ownUndo.canUndo,
                     canRedo: ownUndo.canRedo, finger: tools.fingerDraws, tool: "\(tools.tool)", zoom: boardView.zoom,
                     snap: "-", inkRoundTrip: "-")
    }

    func boardTestCommand(_ text: String) -> String {
        let words = text.split(separator: " ").map(String.init)
        guard let head = words.first else { return "empty" }
        switch head {
        case "bstatus": return boardTestStatus
        case "bsave":
            testSaved = false
            Task { [weak self] in
                try? await self?.saveNow()
                self?.testSaved = true
            }
            return "saving"
        case "bsaved?": return "saved=\(testSaved ? 1 : 0)"
        case "bperf":
            return String(format: "openMs=%.1f;saveMs=%.1f", testOpenMs, testSaveMs) + ";openPk=\(testOpenPk);savePk=\(testSavePk)"
        case "pkconv0":
            // Zeroes the board's PencilKit conversion count (`EngineInk.scopedConversions`:
            // only conversions on the board's open, save, pen, eraser, undo and redo paths count).
            EngineInk.scopedConversions.store(0, ordering: .relaxed)
            return "pkconv=0"
        case "bhl":
            // Board reopen check: the highlighter layer's presents since the board opened, the
            // ones at a camera other than the last (`offcam`: a picture drawn before the board's viewport was set), the
            // strokes the last present drew (`drawn`) and the highlighter strokes on the board (`board`).
            let s = boardView.ink.surface, o = s.debugHighlightOrigins
            let off = o.filter { p in o.last.map { abs($0.x - p.x) > 0.5 || abs($0.y - p.y) > 0.5 } ?? false }.count
            let board = doc.committedInk.strokes.filter { $0.tool == .highlighter }.count
            let first = o.first.map { String(format: "%.0f,%.0f", $0.x, $0.y) } ?? "none"
            return "presents=\(o.count);offcam=\(off);first=\(first);drawn=\(s.debugHighlightDrawn);board=\(board)"
        case "pkconv?": return "pkconv=\(EngineInk.scopedConversions.load(ordering: .relaxed))"
        case "bfiles":
            // The board's ink tile files on disk, by kind (`nibink`, `pkdrawing`, `other`),
            // conflict copies among them (`conflicts`), and their bytes.
            guard let id = current?.id else { return "no board" }
            let dir = url.appending(path: "boards/\(id)/ink", directoryHint: .isDirectory)
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
            var nib = 0, pk = 0, other = 0, conflicts = 0, bytes = 0
            for n in names {
                switch (n as NSString).pathExtension {
                case "nibink": nib += 1
                case "pkdrawing": pk += 1
                default: other += 1
                }
                if n.contains(".conflict-") { conflicts += 1 }
                bytes += ((try? FileManager.default.attributesOfItem(atPath: dir.appending(path: n).path)[.size]) as? Int) ?? 0
            }
            return "nibink=\(nib);pkdrawing=\(pk);other=\(other);conflicts=\(conflicts);bytes=\(bytes)"
        case "bzoom":
            let v = words.dropFirst().compactMap { Double($0) }
            guard v.count == 3 else { return "usage: bzoom <z> <x> <y>" }
            boardView.show(origin: CGPoint(x: v[1], y: v[2]), zoom: CGFloat(v[0]))
            return boardTestStatus
        case "bzoomstep":
            // The zoom capsule's step (+ or -), animated: `bzoomstep 1.25`.
            guard let f = words.dropFirst().first.flatMap(Double.init) else { return "usage: bzoomstep <factor>" }
            boardView.zoom(to: boardView.restingZoom * CGFloat(f))
            return boardTestStatus
        case "bzoomlog":
            BoardCanvasView.zoomLog = []
            return "bzoomlog reset"
        case "bzoomlog?":
            return "zanim=\(FrameAnimator.lastSummary) | " + BoardCanvasView.zoomLog.joined(separator: " | ")
        case "hover": return boardHoverCommand(Array(words.dropFirst()))
        case "zoompane?":
            // The board Zoom Window pane's ink layers.
            return boardAccessories.isZoomWindowOpen ? boardAccessories.zoom.debugState : "open=0"
        case "bmeter":
            // `bmeter start|stop`: display frame gaps (ms) between the two (frame time on large boards).
            if words.count > 1, words[1] == "start" {
                EraseFrameMeter.shared.gaps.removeAll()
                EraseFrameMeter.shared.start()
                return "meter=on"
            }
            EraseFrameMeter.shared.stop()
            let g = EraseFrameMeter.shared.gaps.sorted(), want = EraseFrameMeter.shared.expected
            guard !g.isEmpty else { return "frames=0" }
            return String(format: "frames=%d;frame=%.2f;median=%.2f;p95=%.2f;max=%.2f;late=%d", g.count, want, g[g.count / 2],
                          g[min(g.count - 1, Int(Double(g.count) * 0.95))], g.last!, g.filter { $0 > want * 1.5 }.count)
        case "btool":
            // `btool ball|fountain|brush|pencil|highlighter|shape|tape|lasso|precision|standard|stroke`: picks the tool as
            // the tool row and the options capsule do (`apply`).
            guard words.count == 2 else { return "usage: btool <tool>" }
            var t = tools
            switch words[1] {
            case "ball", "fountain", "brush":
                t.select(.pen)
                t.penType = words[1] == "ball" ? .ball : words[1] == "fountain" ? .fountain : .brush
            case "pencil": t.select(.pencil)
            case "highlighter": t.select(.highlighter)
            case "shape": t.select(.drawShape)
            case "tape": t.select(.tape)
            case "lasso": t.select(.lasso)
            case "precision", "standard", "stroke":
                t.select(.eraser)
                t.eraserMode = words[1] == "precision" ? .precision : words[1] == "standard" ? .standard : .stroke
            default: return "unknown tool \(words[1])"
            }
            apply(t)
            return boardTestStatus
        case "blasso":
            // `blasso <x> <y> <w> <h>` (board points): a rectangular lasso through the overlay's own pan, as the scene
            // step `lasso:` does on a page.
            let v = words.dropFirst().compactMap { Double($0) }.map { CGFloat($0) }
            guard v.count == 4, let delegate = boardView.selectionOverlay.delegate else { return "usage: blasso <x> <y> <w> <h>" }
            let e = boardView.extent
            let r = CGRect(x: v[0] + e, y: v[1] + e, width: v[2], height: v[3])
            let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                     CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY)]
            var points: [CGPoint] = []
            for i in 0..<4 { for k in 0..<10 { let t = CGFloat(k) / 10; points.append(CGPoint(x: c[i].x + (c[i + 1].x - c[i].x) * t, y: c[i].y + (c[i + 1].y - c[i].y) * t)) } }
            points.append(c[4])
            let overlay = boardView.selectionOverlay
            delegate.overlay(overlay, pan: .began, at: points[0])
            for p in points.dropFirst() { delegate.overlay(overlay, pan: .changed, at: p) }
            delegate.overlay(overlay, pan: .ended, at: points.last!)
            // The selection is computed off the main thread: ask `bsel?`.
            return "lassoed"
        case "bfinger":
            // `bfinger 0|1`: Pencil Only off or on as the tool popover's switch does (0: one finger scrolls).
            guard words.count == 2 else { return "usage: bfinger 0|1" }
            var t = tools
            t.fingerDraws = words[1] == "1"
            apply(t)
            return boardTestStatus
        case "bsel?": return "selected=\(objects.hasSelection ? 1 : 0)"
        case "bclip?": return TextClipCheck.report()  // template text cut-off (TextClipCheck.swift)
        case "bfocus":
            // `bfocus <z> <word>`: shows the first text box containing <word> at zoom z, its top-left 40 pt in from the
            // board's top-left (template text cut-off stills).
            guard words.count >= 3, let z = Double(words[1]) else { return "usage: bfocus <z> <word>" }
            let word = words[2...].joined(separator: " ")
            for case .text(let t) in boardView.items where t.text.contains(word) {
                let f = t.header.frame
                boardView.show(origin: CGPoint(x: f.x - 40 / z, y: f.y - 40 / z), zoom: CGFloat(z))
                return boardTestStatus
            }
            return "no text \(word)"
        case "bitems?":
            // Board Add: the board's objects, what is presented over it, the last popover open and close, and
            // the last panel row's tap-to-action time.
            var chain: [String] = []
            var top: UIViewController? = presentedViewController
            while let c = top { chain.append(String(describing: type(of: c))); top = c.presentedViewController }
            return "items=\(boardView.items.count);presented=\(chain.isEmpty ? "-" : chain.joined(separator: ">"))"
                + String(format: ";act=%.0f;", PanelController.probeActMs) + PopoverMotion.Probe.summary
        case "blast?":
            // The newest stroke's centre line: its first and last point in board points (`a=x,y;b=x,y`).
            guard let last = doc.committedInk.strokes.last else { return "none" }
            let pts = last.pagePoints.map { CGPoint(x: $0.x, y: $0.y) }
            guard let p0 = pts.first, let p1 = pts.last else { return "none" }
            let e = boardView.extent
            return String(format: "a=%.2f,%.2f;b=%.2f,%.2f", p0.x - e, p0.y - e, p1.x - e, p1.y - e)
        default: return "unknown \(head)"
        }
    }

    var boardTestStatus: String {
        // Since stage 5f a board holds only Nib's model: every stroke is an engine stroke (`pk` is 0), and no PencilKit
        // canvas, tool or drawing gesture exists (`canvas=none`, `pkgesture=0`, `cstrokes=0`).
        let d = doc.committedInk
        let engine = d.strokes
        let tools = engine.map { "\($0.tool)" }
        let canvas = "none"
        let b = d.bounds.isNull ? CGRect.null : d.bounds.offsetBy(dx: -boardView.extent, dy: -boardView.extent)
        return "strokes=\(d.count);engine=\(engine.count);pk=0"
            + ";masked=\(engine.filter { $0.mask != nil }.count);tools=\(tools.joined(separator: ","))"
            + ";undo=\(ownUndo.canUndo ? 1 : 0);redo=\(ownUndo.canRedo ? 1 : 0)"
            + String(format: ";zoom=%.6f", boardView.zoom) + ";tool=\(self.tools.tool);finger=\(self.tools.fingerDraws ? 1 : 0)"
            + ";canvas=\(canvas);pkgesture=0"
            + ";nib=\(boardTestEngineInput ? 1 : 0);surface=\(boardTestSurfaceCount);cstrokes=0"
            + ";bounds=\(b.isNull ? "null" : "\(Int(b.minX)),\(Int(b.minY)),\(Int(b.width)),\(Int(b.height))")"
            + String(format: ";off=%.3f,%.3f;ext=%.0f", boardView.canvas.contentOffset.x, boardView.canvas.contentOffset.y, boardView.extent)
    }
}
#endif
