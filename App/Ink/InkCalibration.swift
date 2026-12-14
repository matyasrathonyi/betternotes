#if DEBUG
import UIKit
import NibEditing
import NibInk
import NibStroke
import NibInkFile
import NibFormat
import NibRender

/// Commands for the `debug.cmd` field of the test hooks (`-NibTestHooks`, DEBUG), used by the
/// width calibration UI test (`InkLivePathUITests.testMonolineWidthCalibration`).
///
/// - `width <w>`: the selected width slot of the current tool becomes `w` (the thickness slider's path).
/// - `pkdump`: every stroke of the current page with its stored point sizes (`EditorTestHooks.pointSizeDump`),
///   engine strokes marked; also printed as `[ink-cal]` lines.
/// - `clear`: settles pending engine strokes, then clears the current page (one undo step).
/// - `ballpen`: the Pen tool with the Ball Pen type.
/// - `scale`: screen points per page point of the current page.
/// - `addpage`: a new page after the current one.
/// - `scroll <top|bottom|y>`: the page stack scrolls (animated, like a finger fling) to its top, its
///   bottom, or that content offset (instruments: the finished ink near a page edge).
/// - `order`: the stored stroke order (E engine; a page holds only engine strokes) and whether engine strokes come first.
/// - `popovers`: tool popovers presented and open popovers moved to a rebuilt anchor since launch.
/// - `a11ystep [old]`: the pencil thickness slider's widths after VoiceOver adjusts it up three times and down once.
/// - `tapedelta`: how far the last Nib Ink tape preview was from its strip (page points).
/// - `tapelive`: the last tape's live frames: frames where a corner drawn for good moved, the open tail,
///   build time and touch-to-frame latency.
/// - `shapepreview <sx> <sy>`: the selected shape's view scale and size while previewed at that free resize.
/// - `objframes`: the current page's objects (kind, page frame, window centre) and whether one is selected.
/// - `tapeturn`: the sharpest turn (degrees) along the last engine strip's centre line.
/// - `inkbox`: the box of all the current page's ink (centre lines), page points.
/// - `inkboxes`: the same box for each stroke, in page order, `|` between them.
/// - `elength`: the current page's engine ink length, point count, stroke counts and centre-line box (tests).
/// - `doc?`: where the open notebook sits and what it was made with (onboarding L6): `folder=` its library folder
///   (empty at the top level), `cover=1` when page 1 is a cover, then the first writing page's `paper=<style>,<colour>`
///   and `size=WxH`. No title.
extension EditorViewController {
    /// User plus system CPU time of the process so far (idle cost comparisons: `surf` twice, apart).
    static var processCPUSeconds: Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// The drawable ring's size in MB (NIB_INK builds; 0 without the ring).
    static var ringMB: Double {
        #if NIB_INK
        Double(InkDrawableRing.shared?.bytes() ?? 0) / 1_048_576
        #else
        0
        #endif
    }

    func debugCommand(_ text: String) -> String {
        let parts = text.split(separator: " ").map(String.init)
        guard let verb = parts.first else { return "empty" }
        switch verb {
        case "doc?":
            guard let session else { return "no session" }
            let path = libraryStore?.relativePath(of: session.openedURL) ?? "-"
            let folder = (path as NSString).deletingLastPathComponent
            let pages = session.pages
            let first = pages.first { $0.paper.kind != .cover }
            let style = first.flatMap { PaperCatalog.style(of: $0.paper)?.id } ?? "-"
            let colour = first.flatMap { p in PaperCatalog.allColors.first { $0.paper == p.paper.rgba }?.id } ?? "-"
            let size = first.map { "\(Int($0.size.w.rounded()))x\(Int($0.size.h.rounded()))" } ?? "-"
            return "folder=\(folder);cover=\(pages.first?.paper.kind == .cover ? 1 : 0);paper=\(style),\(colour);size=\(size)"
        case "mirror":
            // `mirror on|off` (toolbar defaults): an external display as far as the tool row knows.
            PresentationCenter.shared.simulatesPresenting = parts.count > 1 && parts[1] == "on"
            return "mirror=\(PresentationCenter.shared.isPresenting ? "on" : "off")"
        case "lasermotion":
            // Presenting laser motion: the tool row's laser changes, slid or not (`EditorTopBar`).
            return topBar.debugLaserMotionSummary
        case "live":
            // Tab memory leak fix: editors, page stacks, sessions, page slots and ink surfaces still alive.
            return LiveObjects.summary
        case "width":
            guard parts.count > 1, let w = Double(parts[1]) else { return "usage: width <w>" }
            var t = tools
            t.setSelectedWidth(w)
            apply(t)
            return String(format: "width=%.3f tool=%@", tools.activePreset?.width ?? -1, "\(tools.tool)")
        case "objects":
            // `objects <command>`: a selection action that sits in a menu (`ObjectsController.debugCommand`), from a
            // UI test after launch (More > Crop on a held image).
            guard parts.count > 1 else { return "usage: objects <command>" }
            objects.debugCommand(parts[1])
            return "objects=\(parts[1])"
        case "tapeflash":
            // Times a tape strip on its way out of the model (erased, waiting to land) was drawn.
            return "tapeflash=\(TapeController.flashes)"
        case "remote":
            // Plan C1: `remote write|save|state`, a stroke written through a second package handle (another device).
            return remoteDebugCommand(parts)
        case "lastlift":
            // The last lasso lift's engine surface covers the lifted ink.
            guard let l = SelectionOverlayView.lastLift else { return "lastlift=none" }
            let covers = l.drawn.insetBy(dx: -0.5, dy: -0.5).contains(l.ink)
            return String(format: "lastlift=engine;covers=%d;drawn=%.0fx%.0f;ink=%.0fx%.0f", covers ? 1 : 0,
                          l.drawn.width, l.drawn.height, l.ink.width, l.ink.height)
        case "order":
            // The stored stroke order, E engine and P PencilKit, and whether
            // every engine stroke comes before every PencilKit one.
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            let kinds = (s.pages[stack.currentIndex].ink?.strokes ?? []).map { _ in "E" }
            let order = kinds.joined()
            return "order=\(order);ordered=\(order.contains("PE") ? 0 : 1)"
        case "handle":
            // `handle <name>`: a selection handle's window point (top, bottomRight, rotate, ...).
            guard parts.count > 1, let s = session, stack.currentIndex < s.pages.count,
                  let p = stack.objectsSlot(for: s.pages[stack.currentIndex].id)?.overlay.debugHandle(parts[1]) else { return "handle=none" }
            return String(format: "handle=%.1f,%.1f", p.x, p.y)
        case "fillview":
            // The first ink fill as shown (its view, page points) and as stored (its turned box, page points).
            guard let s = session, stack.currentIndex < s.pages.count, let slot = stack.objectsSlot(for: s.pages[stack.currentIndex].id),
                  let f = InkFills.fills(in: s.pages[stack.currentIndex].objects).first else { return "fillview=none" }
            let k = max(slot.objectsScale, 0.01)
            let v = (slot.objectsBelow.debugView(f.header.id) ?? slot.objectsAbove.debugView(f.header.id))?.frame ?? .zero
            // The shape's own outline turned with it (an ellipse's box, not its turned frame's).
            let fr = CGRect(f.header.frame)
            var turn = CGAffineTransform(translationX: fr.midX, y: fr.midY).rotated(by: f.header.rotation).translatedBy(x: -fr.midX, y: -fr.midY)
            let b = ShapeGeometry.path(f, in: fr).copy(using: &turn)?.boundingBoxOfPath ?? fr
            return String(format: "fillview=%.1f,%.1f,%.1f,%.1f;fillbox=%.1f,%.1f,%.1f,%.1f;rot=%.3f", v.minX / k, v.minY / k,
                          v.width / k, v.height / k, b.minX, b.minY, b.width, b.height, f.header.rotation)
        case "fillinfo":
            // Each ink fill's type, whether it has an object stroke and a fill, and how many
            // outline strokes it matches (0: the shape fell apart).
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            let page = s.pages[stack.currentIndex]
            let fills = InkFills.fills(in: page.objects)
            let rule = ObjectsController.fillRuleStrokes(page.ink ?? NibDrawing(), fills: fills)
            return "fillinfo=" + fills.map { f in
                "\(f.shape.rawValue):s\(f.stroke == nil ? 0 : 1):f\(f.fill == nil ? 0 : 1):o\(InkFills.outline(of: f, in: rule).count)"
            }.joined(separator: "|")
        case "zorder":
            // The current page's items bottom to top, the ink as one item.
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            let items = s.pages[stack.currentIndex].objects?.layers.flatMap(\.sortedItems) ?? []
            return "zorder=" + items.map { item -> String in
                switch item {
                case .ink: "ink"
                case .shape: "shape"
                case .text: "text"
                case .image: "image"
                default: "other"
                }
            }.joined(separator: ",")
        case "pkdump":
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count, let d = s.pages[stack.currentIndex].ink else {
                return "no page"
            }
            let lines = EditorTestHooks.pointSizeDump(d).split(separator: "\n").map { "engine " + $0 }
            for l in lines { print("[ink-cal] \(l)") }
            return lines.joined(separator: "\n")
        case "clear":
            flushPendingEngineCommit()
            clearCurrentPage()
            return "cleared"
        case "shade":
            // #60 device proof: a pencil stroke shaded at a tilt no finger can make (WDA has no Pencil).
            guard parts.count > 2, let slot = Double(parts[1]), let alt = Double(parts[2]) else { return "usage: shade <slot> <altitude deg>" }
            return debugPencilShade(slot: slot, altitude: alt * .pi / 180) ? "shaded slot \(slot) altitude \(parts[2])" : "no page"
        case "highlighter", "pencil":
            // The instrumented session with these tools.
            var t = tools
            t.select(verb == "highlighter" ? .highlighter : .pencil)
            apply(t)
            return "tool=\(tools.tool)"
        case "ballpen", "fountainpen", "brushpen":
            var t = tools
            t.select(.pen)
            t.penType = verb == "ballpen" ? .ball : verb == "fountainpen" ? .fountain : .brush
            apply(t)
            return "tool=\(tools.tool) pen=\(tools.penType)"
        case "mark":
            #if NIB_INK
            InkFieldMark.mark()
            #endif
            return "mark\(Self.markSummary)"
        case "surf":
            // The display core's GPU time per frame and frame counts since the last `surf reset`.
            let line = "\(InkSurfaceView.gpuTimes.summary()); frames \(InkSurfaceView.framesPresented) input \(InkSurfaceView.liveFrames) other \(InkSurfaceView.otherFrames) dropped \(InkSurfaceView.droppedFrames); dense \(InkSurfaceInk.denseMode.rawValue) reuse \(InkSurfaceInk.reuseFrames) age \(InkSurfaceInk.ageFrames) misses \(InkSurfaceInk.ageMisses) (\(InkSurfaceInk.AgeVerify.shared.summary)) fallbacks \(InkSurfaceInk.reuseFallbacks) cache frames \(InkSurfaceInk.cacheFrames) builds \(InkSurfaceInk.cacheBuilds) appends \(InkSurfaceInk.cacheAppends); bytes \(InkSurfaceView.totalTextureBytes.bytes); footprint \(String(format: "%.1f", InkRunReport.footprintMB())) MB; metal \(String(format: "%.1f", Double(InkRenderer.shared?.device.currentAllocatedSize ?? 0) / 1_048_576)) MB; drawable \(String(format: "%.1f", Double(InkSurfaceView.drawableBytes) / 1_048_576)) MB budget \(String(format: "%.1f", InkSurfaceView.budgetMB)) MB caches \(String(format: "%.1f", Double(InkSurfaceView.cacheBytes) / 1_048_576)) MB ring \(String(format: "%.1f", Self.ringMB)) MB; flush \(InkSurfaceCommit.flushTiming.summary) zoom \(InkSurfaceCommit.zoomFlushTiming.summary) layout \(InkSurfaceCommit.layoutTiming.summary); drawables \(InkSurfaceView.drawableSizes); resizes \(InkSurfaceView.drawableResizes); covered \(InkSurfaceView.coveredSteps) coverage \(InkSurfaceView.coverageFrames); cpu \(String(format: "%.3f", Self.processCPUSeconds)) s; hover wakes \(InkFramePacer.wakes) updates \(InkFramePacer.wakeUpdates)\(Self.markSummary)"
            print("[ink-surf] \(line)")
            #if NIB_INK
            InkFieldRecorder.event("r3.surf", ["summary": line])
            #endif
            if parts.count > 1, parts[1] == "reset" { _ = InkSurfaceView.gpuTimes.take(); InkSurfaceCommit.resetTimings() }
            if parts.count > 2, parts[1] == "drawables", let n = Int(parts[2]), (2...3).contains(n) { InkSurfaceView.setDrawableCount(n) }
            return line
        case "scroll":
            let sv = stack.scroll
            let top = -sv.adjustedContentInset.top
            let bottom = max(top, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
            let arg = parts.count > 1 ? parts[1] : "top"
            var y = arg == "top" ? top : arg == "bottom" ? bottom : min(max(Double(arg) ?? 0, top), bottom)
            // `scroll frac <f>`: that fraction of the way from the top to the bottom (for tests).
            if arg == "frac", parts.count > 2, let f = Double(parts[2]) { y = top + (bottom - top) * min(max(f, 0), 1) }
            // `scroll place <page> <f>`: that page's top at fraction f of the screen; `scroll by <dy>`: whole points.
            // Both without animation.
            if arg == "place", parts.count > 3, let i = Int(parts[2]), let f = Double(parts[3]) {
                return String(format: "scroll=%.1f", stack.debugPlace(page: i, at: f))
            }
            if arg == "by", parts.count > 2, let dy = Double(parts[2]) { return String(format: "scroll=%.1f", stack.debugScroll(by: dy)) }
            stack.animateScroll(toY: y)
            return String(format: "scroll=%.1f", y)
        case "scale":
            return String(format: "scale=%.4f", stack.bakedScale)
        case "probe":
            // `probe growfail [old]` arms no-drawable frames from the next zoom's growth to
            // 0.4 s after its bake, `probe growfail?` reads the worst register error; `probe twice [old]` renders
            // twice in one turn around a 150 ms stall, `probe twice?` reads it; `probe bakes [old]` resets the bake
            // counters (old: bakes ignore fingers still down), `probe bakes?` reads them.
            let what = parts.count > 1 ? parts[1] : ""
            let old = parts.count > 2 && parts[2] == "old"
            switch what {
            case "growfail":
                // `hlold`: only the highlighter layer keeps the old hold (not re-placed).
                let hlOld = parts.count > 2 && parts[2] == "hlold"
                InkSurfaceProbe.armGrowFail(old: old)
                if hlOld { InkSurfaceProbe.holdSkipsHighlight = true }
                return "armed " + InkSurfaceProbe.growFailSummary
            case "growfail?": return InkSurfaceProbe.growFailSummary
            case "twice": InkSurfaceProbe.twiceSummary = "pending"; InkSurfaceView.probeTwice(old: old); return "twice pending"
            case "twice?": return InkSurfaceProbe.twiceSummary
            // Lift frame: a frame asked for right after a present must present in UIKit's next update.
            case "lift": InkSurfaceView.probeLift(old: old); return "lift pending"
            case "lift?": return InkSurfaceProbe.twiceSummary
            case "bakes": PageStackView.resetBakeProbe(old: old); return PageStackView.bakeProbeSummary
            case "bakes?": return PageStackView.bakeProbeSummary + "down=\(stack.touchesDown);seen=\(stack.touchesSeen);" + stack.debugBakeState
            case "pieces?": return InkSurfaceView.probePieces
            case "shrink": return InkSurfaceView.probeShrink()
            case "twicehl": InkSurfaceProbe.twiceSummary = "pending"; InkSurfaceView.probeTwiceHighlight(old: old); return "twicehl pending"
            case "hlfail": InkSurfaceProbe.twiceSummary = "pending"; return InkSurfaceView.probeHighlightFail(old: old)
            case "firstfail": InkSurfaceProbe.twiceSummary = "pending"; return InkSurfaceView.probeFirstShowFail(old: old)
            case "peak":
                InkSurfaceProbe.peakPixels = 0; InkSurfaceProbe.peakZoomPixels = 0; InkSurfaceProbe.peakZoomSurfacePixels = 0; InkSurfaceProbe.zoomStartSurfacePixels = 0; InkSurfaceProbe.budgetIgnoresHighlight = old
                return InkSurfaceView.probePeakSummary
            case "peak?": return InkSurfaceView.probePeakSummary
            case "result?": return InkSurfaceProbe.twiceSummary
            case "zoomlog": PageStackView.zoomLog = []; PageStackView.zoomCentreOld = old; return "zoomlog reset"
            case "zoomlog?": return PageStackView.zoomLog.joined(separator: " | ")
            case "landlog": PageScrollAnimator.log = []; return "landlog reset"
            case "landlog?": return PageScrollAnimator.log.joined(separator: " | ")
            case "paper": PaperView.freshOnly = old; return "paper old=\(old ? 1 : 0)"
            // `probe gap?`: the `paperGap` watch (events, counters); `probe gap force [off]`: it counts only the tiles.
            case "gap?": return PaperGapWatch.debugSummary
            case "gap":
                PaperView.gapForce = !(parts.count > 2 && parts[2] == "off")
                return "gap force=\(PaperView.gapForce ? 1 : 0)"
            // `probe pdflive old`: PDF paper stays the stretched tiles for the whole pinch (the older behaviour).
            case "pdflive":
                PDFLiveDetail.isOff = old
                return "pdflive old=\(PDFLiveDetail.isOff ? 1 : 0)"
            // `probe tabhead old`: a tab's notebook opens at the tap's lift (the older behaviour), not its touch-down.
            case "tabhead":
                TabSwitchMotion.headStartOff = old
                return "tabhead old=\(TabSwitchMotion.headStartOff ? 1 : 0)"
            // `probe tabhead?`: notebooks opened at a tab's touch-down, closed again without a switch, taken by a switch.
            case "tabhead?":
                return "starts=\(TabSwitchMotion.headStarts);drops=\(TabSwitchMotion.headStartDrops);taken=\(TabSwitchMotion.headStartsTaken);off=\(TabSwitchMotion.headStartOff ? 1 : 0)"
            // `probe paper? <page>`: that page's slot (a neighbour), not the current page's.
            case "paper?": return parts.count > 2 ? stack.debugPaper(page: Int(parts[2]) ?? -1) : stack.debugPaper
            case "cover": PaperView.coverWindowOnly = old; return "cover old=\(old ? 1 : 0)"
            case "slow":
                PaperTiledLayer.slowTiles = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
                return "slow=\(PaperTiledLayer.slowTiles)"
            case "retile":
                if parts.count > 2, let i = Int(parts[2]) { stack.debugRetile(page: i); return stack.debugPaper(page: i) }
                stack.debugRetile(); return stack.debugPaper
            case "floor": InkSurfaceProbe.resetFloor(old: old); return InkSurfaceProbe.floorSummary
            case "floor?": return InkSurfaceProbe.floorSummary
            case "stuck": InkSurfaceProbe.armDrop(old: old); return "stuck armed old=\(old ? 1 : 0)"
            case "stuck?": return InkSurfaceProbe.stuckSummary + "total=\(InkSurfaceView.presentRetries);"
            default: return "probe: growfail|twice|bakes [old], or ? to read"
            }
        case "paperwork":
            // PDF paper: `paperwork reset` clears the counters, `paperwork` reads them (PaperWork).
            if parts.count > 1, parts[1] == "reset" { PaperWork.reset(); return "paperwork reset" }
            if parts.count > 1, parts[1] == "grid", let w = stack.window { PaperWork.probeGrid(in: w); return "grid armed" }
            if parts.count > 1, parts[1] == "grid?" { return "grid=" + PaperWork.gridResult.withLock { $0.sorted().joined(separator: ",") } }
            return PaperWork.summary + "cache=\(PaperPicture.debugCacheSummary);page=\(stack.currentIndex);" + String(format: "at=%.3f;", CACurrentMediaTime())
        case "scrollwork":
            // Scroll energy: `scrollwork reset` clears the counters, `scrollwork` reads them (ScrollWork).
            if parts.count > 1, parts[1] == "reset" { ScrollWork.reset(); return "scrollwork reset" }
            return ScrollWork.summary
        case "injectall":
            // `injectall <n>`: `n` handwriting-like strokes on every page (as `debug.inject` does for the current one).
            guard let session, parts.count > 1, let n = Int(parts[1]), n > 0 else { return "usage: injectall <n>" }
            let ids = session.pages.map(\.id)
            for id in ids { injectEngineStrokes(n, page: id) }
            return "injected \(n) on \(ids.count) pages"
        case "addpage":
            // A second page after the current one (two pages on screen for the memory total).
            addPage(.after, style: nil)
            return "pages=\(session?.pages.count ?? 0)"
        case "hover":
            return hoverShadowCommand(Array(parts.dropFirst()))
        case "a11ystep":
            // #31 review: VoiceOver's adjust on the pencil's thickness slider, set up as Stroke Settings sets it up,
            // from 0.3 mm: up three times, then down once. `old`: UISlider's own adjust.
            #if DEBUG
            let slider = WedgeSlider()
            let range = ToolPopoverController.sliderRange(for: { var t = tools; t.tool = .pencil; return t }())
            slider.minimumValue = Float(range.lowerBound)
            slider.maximumValue = Float(range.upperBound)
            ToolPopoverController.setStops(slider, for: .pencil)
            slider.stepsStops = parts.count < 2 || parts[1] != "old"
            slider.value = Float(ToolState.pencilSizes[0])
            var width = Double(slider.value)
            slider.addAction(UIAction { [weak slider] _ in
                guard let slider else { return }
                slider.snapToStop()
                width = Double(slider.value)
            }, for: .valueChanged)
            var seen: [String] = []
            for up in [true, true, true, false] {
                if up { slider.accessibilityIncrement() } else { slider.accessibilityDecrement() }
                seen.append(String(format: "%g", width))
            }
            return "a11ystep=" + seen.joined(separator: ",")
            #else
            return "debug only"
            #endif
        case "openprobe":
            // More redesign: `openprobe more`, the `first/settled` ms of each More open (`MoreOpenProbe`).
            #if DEBUG
            return (OpenFrameProbe.results[parts.count > 1 ? String(parts[1]) : "open"] ?? []).joined(separator: ",")
            #else
            return "debug only"
            #endif
        case "sidebarflip":
            // The pages sidebar toggled, and toggled back `<ms>` in (`SidebarFlipProbe`).
            return SidebarFlipProbe.start(self, secondTapAfter: parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
        case "sidebarwatch":
            return SidebarFlipProbe.start(self, secondTapAfter: 0, toggles: false)
        case "sidebarflip?":
            return SidebarFlipProbe.result
        case "panelslide?":
            // The last page pushed or popped inside a panel on Nib's slide (`PanelSlide`).
            return PanelSlide.last
        case "panelcard?":
            // The card on screen during the last push and pop (`PanelNavigationController.traceCard`).
            #if DEBUG
            return ["push", "pop"].map { "\($0) \(PanelNavigationController.cardTraces[$0] ?? "-")" }.joined(separator: ";")
            #else
            return "debug only"
            #endif
        case "motionhandle", "motionhandle?":
            // `MotionHandle`'s rules on a scratch view (`MotionHandleProbe`).
            #if DEBUG
            return verb == "motionhandle" ? MotionHandleProbe.start(in: view.window) : MotionHandleProbe.result
            #else
            return "debug only"
            #endif
        case "popmotion":
            // The last popover open and close (`PopoverMotion.Probe`).
            #if DEBUG
            return PopoverMotion.Probe.summary
            #else
            return "debug only"
            #endif
        case "popovers":
            // Tool popovers presented and anchor swaps since launch (pen type popover test).
            #if DEBUG
            return "presents=\(Self.popoverPresents);swaps=\(Self.popoverAnchorSwaps);\(PopoverProbe.summary)"
            #else
            return "debug only"
            #endif
        case "selimage":
            // The lasso selection image (screenshot, copy as image, Create Card) against a
            // plain-line render of the same strokes (each drawn as a ball pen, `EngineInk.drawVector`, same rect and
            // scale): a fountain or brush stroke in the selection image must differ from its plain line (it used to be
            // PencilKit's monoline render). Ink pixels (alpha over 64) of each, and the pixels where only one
            // has ink; both PNGs go to the temporary folder.
            #if DEBUG
            guard let sel = objects.selection, let s = session, let i = s.index(of: sel.pageID) else { return "selimage=none" }
            let page = s.pages[i]
            guard let nib = objects.selectionImage(sel, page: page, scale: 2, opaque: false)?.cgImage else { return "selimage=fail" }
            let rect = sel.bounds.insetBy(dx: -4, dy: -4)
            let strokes = page.ink.map { d in d.subset(IndexSet(sel.strokes.filter { d.strokes.indices.contains($0) })) } ?? NibDrawing()
            let plain = strokes.strokes.map { st -> EngineStroke in
                var m = st
                m.tool = .ballPen
                return m
            }
            let format = UIGraphicsImageRendererFormat.preferred()
            format.scale = 2
            format.opaque = false
            let mono = UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
                ctx.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
                EngineInk.drawVector(plain, in: ctx.cgContext)
            }.cgImage
            func alphas(_ img: CGImage?) -> [UInt8] {
                guard let img else { return [] }
                var px = [UInt8](repeating: 0, count: nib.width * nib.height * 4)
                let ctx = CGContext(data: &px, width: nib.width, height: nib.height, bitsPerComponent: 8, bytesPerRow: nib.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                ctx?.draw(img, in: CGRect(x: 0, y: 0, width: nib.width, height: nib.height))
                return stride(from: 3, to: px.count, by: 4).map { px[$0] }
            }
            let a = alphas(nib), b = alphas(mono)
            let inkA = a.filter { $0 > 64 }.count, inkB = b.filter { $0 > 64 }.count
            let diff = zip(a, b).filter { ($0 > 64) != ($1 > 64) }.count
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            try? UIImage(cgImage: nib).pngData()?.write(to: dir.appendingPathComponent("selimage-nib.png"))
            if let mono { try? UIImage(cgImage: mono).pngData()?.write(to: dir.appendingPathComponent("selimage-mono.png")) }
            return "selimage=\(nib.width)x\(nib.height);strokes=\(strokes.count);nib=\(inkA);mono=\(inkB);diff=\(diff)"
            #else
            return "debug only"
            #endif
        case "canvastool":
            return debugCanvasTool()
        case "canvashost":
            return debugCanvasHost()
        case "eraserring":
            // The eraser circle: how often it showed, the last one's screen diameter, and whether it
            // shows now (it must not after the lift).
            let c = EraserCircle.shared
            return String(format: "shows=%d;d=%.1f;showing=%d", c.showCount, Double(c.lastShown?.diameter ?? 0),
                          c.isShowing ? 1 : 0)
        case "tapedelta":
            // The last engine tape's preview against its strip (page points), -1 before any.
            return String(format: "tapeDelta=%.3f", TapeController.lastPreviewDelta)
        case "tapelive":
            // The last tape's live strip frames (moved corners, open tail, build and latency).
            return TapeController.live.summary
        case "tapeedge":
            // How far the last live tape frame's drawn edge reached past the strip.
            return TapeController.liveEdgeSummary
        case "tapeturn":
            // The sharpest turn (degrees) along the last engine strip's centre line.
            return String(format: "tapeTurn=%.1f", TapeController.lastStripTurn)
        case "shapepreview":
            // The selected shape previewed at a free resize of `sx` by `sy` (as during a
            // corner drag): its view's own scale (1 when it is drawn again at the size) and its size before
            // and during.
            let v = parts.dropFirst().compactMap { Double($0) }
            guard v.count == 2, let sel = objects.selection, let id = sel.objectIDs.first,
                  let slot = stack.objectsSlot(for: sel.pageID),
                  let view = slot.objectsBelow.debugView(id) ?? slot.objectsAbove.debugView(id) else { return "no shape selection" }
            let c = CGPoint(x: sel.bounds.midX, y: sel.bounds.midY)
            let t = CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: v[0], y: v[1]).translatedBy(x: -c.x, y: -c.y)
            objects.preview(.identity)
            let before = view.bounds.size
            objects.preview(t)
            let tr = view.transform, during = view.bounds.size
            objects.preview(.identity)
            return String(format: "a=%.3f;d=%.3f;w0=%.1f;h0=%.1f;w=%.1f;h=%.1f", tr.a, tr.d, before.width, before.height,
                          during.width, during.height)
        case "objframes":
            // Finger drag tests: the current page's objects, page frame and window
            // centre, plus whether a selection is up.
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            let page = s.pages[stack.currentIndex]
            let overlay = stack.objectsSlot(for: page.id)?.overlay
            let list = (page.objects.map { PageObjectEditing.lassoObjects($0, includeLocked: true) } ?? []).map { o -> String in
                let c = overlay.map { $0.convert($0.view(CGPoint(x: o.frame.midX, y: o.frame.midY)), to: nil) } ?? .zero
                return String(format: "%@:%.1f,%.1f,%.1f,%.1f@%.1f,%.1f", "\(o.kind)", o.frame.minX, o.frame.minY,
                              o.frame.width, o.frame.height, c.x, c.y)
            }
            return "objs=\(list.joined(separator: "|"));sel=\(objects.hasSelection ? 1 : 0)"
        case "edash":
            return engineDashCommand()
        case "pkconv?", "pkconv0":
            // How many strokes were converted to or from the tagged PencilKit form
            // (`EngineInk.conversions`) since the last `pkconv0`. The notebook page's pen, eraser, undo, save and load
            // paths make none.
            flushPendingEngineCommit()
            let n = EngineInk.conversions.load(ordering: .relaxed)
            if verb == "pkconv0" { EngineInk.conversions.store(0, ordering: .relaxed) }
            return "pkconv=\(n)"
        case "zoompane?":
            // The notebook Zoom Window pane's ink layers and the page slot's.
            flushPendingEngineCommit()
            return accessories.zoom.debugState
        case "pencillook":
            // Pencil graphite (graphite only): what pencil strokes draw now (graphite, plain, waiting) and the pass state.
            return InkSurfaceGraphite.lookReport
        case "exportcmp":
            // Pencil graphite r3 (b) review: the current page's ink through the export and through the screen's ink
            // surface at `scale` px/pt (default 2), compared pixel by pixel (InkGraphiteExportCheck).
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count, let d = s.pages[stack.currentIndex].ink else { return "no page" }
            let page = s.pages[stack.currentIndex].size
            let scale = parts.count > 1 ? Double(parts[1]) ?? 2 : 2
            return InkGraphiteExportCheck.run(d, rect: CGRect(x: 0, y: 0, width: page.w, height: page.h), scale: scale)
        case "ocr", "ocr?":
            // The current page's handwriting as search reads it (Vision on Nib's raster); `ocr` starts the
            // read, `ocr?` answers with the text (test pages only; never the user's notes in a log).
            if verb == "ocr?" { return "ocr=" + Self.lastOCR }
            guard let s = session, stack.currentIndex < s.pages.count, let d = s.pages[stack.currentIndex].ink else { return "no page" }
            Self.lastOCR = "pending"
            // The raster Vision reads, next to the exports (test hooks' export folder), for a look.
            if let dir = EditorTestHooks.exportDirectory {
                let strokes = InkOCRRaster.readable(d.strokes)
                let rect = InkOCRRaster.bounds(strokes).insetBy(dx: -12, dy: -12)
                if let img = InkOCRRaster.image(strokes, in: rect, scale: HandwritingRecognizer.rasterScale(for: rect)) {
                    try? UIImage(cgImage: img).pngData()?.write(to: dir.appending(path: "ocr-raster.png"))
                }
            }
            Task.detached { let r = await HandwritingRecognizer().recognize(d); await MainActor.run { Self.lastOCR = r.text.replacingOccurrences(of: "\n", with: " / ") } }
            return "ocr=started"
        case "elength":
            // Eraser tests: the current page's engine ink as centre-line length (page points),
            // stored point count and stroke counts, after any pending lift or erase landed.
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            // The page's model: engine strokes only (`pkstrokes` stays for the tests that read it, always 0).
            let engine = s.pages[stack.currentIndex].ink?.strokes ?? []
            // `evis`: the centre line the masks leave visible (each piece counted by its midpoint); `emasked`: engine
            // strokes with a mask. Since #79 Precision leaves a masked stroke instead of pieces, so `elen` stays.
            var length = 0.0, visible = 0.0, points = 0, masked = 0
            var box = CGRect.null
            for e in engine {
                let p = e.pagePoints
                points += p.count
                if e.pageMask != nil { masked += 1 }
                for (a, b) in zip(p, p.dropFirst()) {
                    let d = hypot(b.x - a.x, b.y - a.y)
                    length += d
                    if e.pageMask?.contains(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)) ?? true { visible += d }
                }
                for q in p { box = box.union(CGRect(x: q.x, y: q.y, width: 0, height: 0)) }
            }
            if box.isNull { box = .zero }
            return String(format: "elen=%.1f;epts=%d;estrokes=%d;pkstrokes=%d;ebox=%.1f,%.1f,%.1f,%.1f;evis=%.1f;emasked=%d",
                          length, points, engine.count, 0, box.minX, box.minY, box.width,
                          box.height, visible, masked)
        case "inkbox", "inkboxes":
            // Filled shapes: where the page's ink is, after any pending lift landed; `inkboxes` per stroke
            // (a duplicated shape's outline).
            flushPendingEngineCommit()
            guard let s = session, stack.currentIndex < s.pages.count else { return "no page" }
            func box(_ e: EngineStroke) -> CGRect {
                e.pagePoints.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
            }
            func text(_ b: CGRect) -> String {
                let b = b.isNull ? .zero : b
                return String(format: "%.1f,%.1f,%.1f,%.1f", b.minX, b.minY, b.width, b.height)
            }
            let boxes = (s.pages[stack.currentIndex].ink?.strokes ?? []).map(box)
            if verb == "inkboxes" { return "inkboxes=" + boxes.map(text).joined(separator: "|") }
            return "inkbox=" + text(boxes.reduce(CGRect.null) { $0.union($1) })
        default:
            return "unknown: \(verb)"
        }
    }

    /// The last `ocr` result.
    static var lastOCR = "-"

    /// Mark Ink Problem taps this launch.
    static var markSummary: String {
        #if NIB_INK
        "; marks \(InkFieldMark.count)"
        #else
        ""
        #endif
    }
}
#endif
