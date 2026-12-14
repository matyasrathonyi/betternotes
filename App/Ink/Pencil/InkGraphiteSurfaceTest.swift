import CoreGraphics
import Foundation
import Metal
import NibStroke

/// DEBUG only: graphite inside the ink surface (`InkSurfaceInk`, the app's real pass), part of
/// `-NibHighlightTest pencil` (add `-inkCoreAgeVerify 1`). Graphite only:
/// 0. the pass builds off the main thread: starting it and drawing a graphite page meanwhile stay under 2 ms on
///    the main thread; pencil strokes made meanwhile, finished and live, wait (draw nothing) and draw graphite once
///    it is ready;
/// 1. stroke order: pen over graphite hides it; graphite over the opaque pen greys it as the twin's rule does;
/// 2. a graphite stroke through the surface against the CPU twin (2 levels, 1 pixel in 1000 may exceed);
///    2b. (eraser masks) the same stroke under a mask: no graphite where the mask is 2 pixels away,
///    the unmasked render's pixels 2 pixels inside, the masked twin within 2 levels, and an erase and its undo on one
///    surface (stamps kept, `GraphiteKey`) draw the masked and the plain render;
///    2c. the masked stroke between two unmasked ones draws as alone (its quads' records
///    found at a later span start), a replace with the same masked stroke builds no records again (the cache), and a
///    dense shading drawn as one collapsed quad under a scribbled mask hides and shows as 2b, with its GPU time;
/// 3. a live graphite stroke frame by frame: the lift and the commit change no pixel, a reload draws the same;
/// 4. a dense graphite page with a live stroke: region frames equal full renders (age check);
/// 5. zoom: the mean tone of a shaded patch at 1x to 8x within 1 darkness level (0.5x reported).
/// Awaited after these (`InkHighlightTest`): `pageOpen`, page open stamps off the main thread and changes keep the
/// stamps; `failedBuild`, every pencil stroke listed as graphite draws plain after a failed pass
/// build.
/// A GPU that cannot draw graphite (the simulator's) checks the plain fallback instead (`plainFallback`).
@MainActor enum InkGraphiteSurfaceTest {
    #if DEBUG
    static func run() -> (lines: [String], ok: Bool) {
        guard let r = InkRenderer.shared else { return (["FAIL graphite surface: no Metal"], false) }
        InkGraphitePass.startLoading()
        // The launch build may still run: wait for its verdict.
        let launchDeadline = Date().addingTimeInterval(10)
        while InkGraphitePass.ready == nil, InkGraphitePass.unavailable == nil, Date() < launchDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        var out: [String] = []
        var ok = true
        func check(_ pass: Bool, _ text: String) {
            ok = ok && pass
            out.append("\(pass ? "ok" : "BAD") graphite surface: \(text)")
        }
        if InkSurfaceGraphite.plain {
            plainFallback(r, check)
            return (out, ok)
        }
        // 0. The pass built off the main thread (run first: it starts the build again).
        asyncBuild(r, check)
        guard InkSurfaceGraphite.draws else {
            check(false, "the pass did not build on a GPU that can draw graphite (\(InkGraphitePass.unavailable ?? "not ready"))")
            return (out, ok)
        }
        let w = 800, h = 600, scale = 2.0
        let slot = PencilGrain.lineWidth(slot: 4)
        let red = InkColor(r: 1, g: 0, b: 0), blue = InkColor(r: 0, g: 0, b: 1)
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, force: Double, r: Double) -> [StrokePoint] {
            (0...200).map { i in
                let u = Double(i) / 200
                return StrokePoint(x: x0 + (x1 - x0) * u, y: y0 + (y1 - y0) * u, t: u, r: r, force: force, altitude: force > 0 ? 1 : .pi / 2)
            }
        }
        // 1. Order.
        let pen = EngineStroke(tool: .ballPen, color: red, width: 6, points: line(150, 150, 250, 150, force: 0, r: 3))
        let pencil = EngineStroke(tool: .pencil, color: blue, width: slot, points: line(200, 100, 200, 200, force: 4.17, r: slot / 2))
        let penOver = render(r, [pencil, pen], w, h, scale)
        let pencilOver = render(r, [pen, pencil], w, h, scale)
        let penOnly = render(r, [pen], w, h, scale)
        let cx = Int(200 * scale), cy = Int(150 * scale)
        let block = (-3...3).flatMap { dy in (-3...3).map { dx in (y: cy + dy, x: cx + dx) } }
        let hidden = block.allSatisfy { p in let i = (p.y * w + p.x) * 4; return penOver[i] < 10 && penOver[i + 2] > 240 }
        // The twin's rule over the pen's own pixels (BGRA target: red is byte 2).
        var base = [Double](repeating: 0, count: w * h), baseRGB = [Double](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            base[i] = Double(penOnly[i * 4 + 3]) / 255
            baseRGB[i * 3] = Double(penOnly[i * 4 + 2]) / 255; baseRGB[i * 3 + 1] = Double(penOnly[i * 4 + 1]) / 255
            baseRGB[i * 3 + 2] = Double(penOnly[i * 4]) / 255
        }
        var model0 = InkGraphitePass.ready!.model
        model0.minDepositPixelsPerPoint = 0
        var over = GraphiteRasterizer.Layer(width: w, height: h, base: base, baseRGB: baseRGB)
        over.draw([(GraphiteEntry(stroke: pencil, pageWidth: InkSurfaceInk.pencilPageWidth).stamps, pencil.color)], origin: .zero, scale: scale, model: model0)
        var greyWorst = 0, greyed = false
        for p in block {
            let i = p.y * w + p.x
            let gpu = [Int(pencilOver[i * 4 + 2]), Int(pencilOver[i * 4 + 1]), Int(pencilOver[i * 4]), Int(pencilOver[i * 4 + 3])]
            let twin = [over.rgb[i * 3], over.rgb[i * 3 + 1], over.rgb[i * 3 + 2], over.alpha[i]].map { Int(($0 * 255).rounded()) }
            greyWorst = max(greyWorst, zip(gpu, twin).map { abs($0 - $1) }.max() ?? 0)
            if gpu[0] < 235 { greyed = true }
        }
        let above = (Int(110 * scale)...Int(130 * scale)).contains { y in pencilOver[(y * w + cx) * 4] > 100 }
        check(hidden && greyed && greyWorst <= 2 && above,
              "order: pen over graphite hides it \(hidden), graphite greys the opaque pen \(greyed) as the twin's rule (worst \(greyWorst) levels), graphite shows off the pen \(above)")

        // 2. Twin.
        let curve = (0...500).map { i -> StrokePoint in
            let u = Double(i) / 500
            return StrokePoint(x: 60 + 280 * u, y: 150 + 40 * sin(7 * u), t: u, r: slot / 2, force: 0.2 + 3.8 * u,
                               altitude: 1.3 - 0.9 * u, azimuth: 0.6)
        }
        let single = EngineStroke(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: slot, points: curve)
        let got = render(r, [single], w, h, scale)
        var model = InkGraphitePass.ready!.model
        model.minDepositPixelsPerPoint = 0
        var layer = GraphiteRasterizer.Layer(width: w, height: h)
        layer.draw([(GraphiteEntry(stroke: single, pageWidth: InkSurfaceInk.pencilPageWidth).stamps, single.color)], origin: .zero,
                   scale: scale, model: model)
        var worst = 0, over2 = 0, inked = 0, maxA = 0
        for i in 0..<(w * h) {
            let g = Int(got[i * 4 + 3]), c = Int((layer.alpha[i] * 255).rounded())
            if g > 0 || c > 0 { inked += 1 }
            worst = max(worst, abs(g - c))
            if abs(g - c) > 2 { over2 += 1 }
            maxA = max(maxA, g)
        }
        check(inked > 1000 && over2 * 1000 <= inked && maxA <= 225,
              "twin: \(inked) ink pixels, worst \(worst) levels, \(over2) over 2, max alpha \(maxA)")

        // 2b. Eraser masks: the curve minus a disc and a band (what precision erasing leaves), through the surface.
        let maskPath = CGPath(rect: CGRect(x: 0, y: 0, width: 400, height: 300), transform: nil)
            .subtracting(CGPath(ellipseIn: CGRect(x: 150, y: 130, width: 50, height: 50), transform: nil))
            .subtracting(CGPath(rect: CGRect(x: 262, y: 90, width: 9, height: 130), transform: nil))
        var masked = single
        masked.mask = InkMaskPath(maskPath)
        let region = InkMask(path: maskPath)
        let gotMasked = render(r, [masked], w, h, scale)
        var maskedLayer = GraphiteRasterizer.Layer(width: w, height: h)
        maskedLayer.draw([(GraphiteEntry(stroke: masked, pageWidth: InkSurfaceInk.pencilPageWidth).stamps, masked.color)], origin: .zero,
                         scale: scale, model: model, masks: [masked.pageMask])
        var hiddenInk = 0, hiddenAll = 0, insideDiff = 0, insideAll = 0, mWorst = 0, mOver2 = 0, mInked = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let d = region.signedDistance(to: CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale)) * scale
                if d > 2, got[i * 4 + 3] > 0 { hiddenAll += 1; if gotMasked[i * 4 + 3] > 0 { hiddenInk += 1 } }
                if d < -2, got[i * 4 + 3] > 0 {
                    insideAll += 1
                    if (0..<4).contains(where: { gotMasked[i * 4 + $0] != got[i * 4 + $0] }) { insideDiff += 1 }
                }
                let g = Int(gotMasked[i * 4 + 3]), c = Int((maskedLayer.alpha[i] * 255).rounded())
                if g > 0 || c > 0 { mInked += 1 }
                mWorst = max(mWorst, abs(g - c))
                if abs(g - c) > 2 { mOver2 += 1 }
            }
        }
        let erase = InkSurfaceInk(), target = texture(r.device, w, h)!
        erase.setFinished([single])
        _ = encode(r, erase, [], target, w, h, scale)
        erase.setFinished([masked])
        let erased = differing(encode(r, erase, [], target, w, h, scale), gotMasked)
        erase.setFinished([single])
        let undone = differing(encode(r, erase, [], target, w, h, scale), got)
        // 2c. Ordering, the record cache, and a collapsed quad.
        let plainA = EngineStroke(tool: .pencil, color: blue, width: slot, points: line(40, 30, 360, 40, force: 2, r: slot / 2))
        let plainB = EngineStroke(tool: .pencil, color: blue, width: slot, points: line(40, 270, 360, 260, force: 2, r: slot / 2))
        let plains = render(r, [plainA, plainB], w, h, scale)
        let ordered = InkSurfaceInk(), orderTarget = texture(r.device, w, h)!
        ordered.setFinished([plainA, masked, plainB])
        let between = encode(r, ordered, [], orderTarget, w, h, scale)
        var orderOff = 0
        for y in 0..<h {
            let band = Double(y) / scale > 90 && Double(y) / scale < 215
            for x in 0..<w {
                let i = (y * w + x) * 4, want = band ? gotMasked : plains
                if (0..<4).contains(where: { between[i + $0] != want[i + $0] }) { orderOff += 1 }
            }
        }
        let builds0 = InkSurfaceInk.maskRecordBuilds
        ordered.setFinished([plainA, masked, plainB])
        let again = differing(encode(r, ordered, [], orderTarget, w, h, scale), between)
        let rebuilt = InkSurfaceInk.maskRecordBuilds - builds0
        check(orderOff == 0 && again == 0 && rebuilt == 0,
              "masks between unmasked strokes: \(orderOff) pixels off; the same page again: \(again) pixels off, \(rebuilt) records built (cached)")
        var scribble = (0..<90).map { k -> CGPoint in
            CGPoint(x: 60 + Double(k) * 3.3, y: k % 2 == 0 ? 60 : 230)
        }
        scribble.append(CGPoint(x: 360, y: 150))
        let shadingMask = CGPath(rect: CGRect(x: 0, y: 0, width: 400, height: 300), transform: nil)
            .subtracting(StrokeErasing.sweep(StrokeErasing.Eraser(points: scribble, radius: 3)))
        let shadingPath = InkMaskPath(shadingMask)
        let shades = denseShading(slot)
        let maskedShades = shades.map { s -> EngineStroke in var m = s; m.mask = shadingPath; return m }
        let (shadePlain, plainMs) = timedRender(r, shades, w, h, scale)
        let (shadeMasked, maskedMs) = timedRender(r, maskedShades, w, h, scale)
        var sHidden = 0, sHiddenAll = 0, sInsideDiff = 0, sInsideAll = 0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard shadePlain[i * 4 + 3] > 0 else { continue }
                let d = shadingPath.region.signedDistance(to: CGPoint(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale)) * scale
                if d > 2 { sHiddenAll += 1; if shadeMasked[i * 4 + 3] > 0 { sHidden += 1 } }
                if d < -2 {
                    sInsideAll += 1
                    if (0..<4).contains(where: { shadeMasked[i * 4 + $0] != shadePlain[i * 4 + $0] }) { sInsideDiff += 1 }
                }
            }
        }
        check(sHiddenAll > 1000 && sInsideAll > 1000 && sHidden == 0 && sInsideDiff == 0,
              "masked dense shading (\(shadingPath.region.edges.count) mask edges): \(sHidden) of \(sHiddenAll) hidden pixels inked, "
                  + "\(sInsideDiff) of \(sInsideAll) inside differ; GPU \(String(format: "%.2f", maskedMs)) ms masked, "
                  + "\(String(format: "%.2f", plainMs)) ms plain (median of 5, information)")
        check(hiddenAll > 200 && insideAll > 1000 && hiddenInk == 0 && insideDiff == 0 && mOver2 * 1000 <= mInked && erased == 0 && undone == 0,
              "masks: \(hiddenInk) of \(hiddenAll) hidden pixels inked, \(insideDiff) of \(insideAll) inside differ from unmasked, "
                  + "masked twin worst \(mWorst) levels (\(mOver2) of \(mInked) over 2), erase \(erased) and undo \(undone) pixels off")
        // 2d. Precision scrub cost on this device (information; measured 2 to 8 ms a move on a
        // loaded Mac): 3 gestures of 600 moves at radius 8 back and forth over a 4,000-point pencil zigzag, each move
        // one session erase in `.exact` mode (the mask subtraction, `StrokeErasing.mask`).
        let zig = (0..<4000).map { i -> StrokePoint in
            let u = Double(i) / 4000
            return StrokePoint(x: 40 + 320 * u, y: 150 + 100 * sin(u * 80), t: u * 16, r: slot / 2, force: 2, altitude: 1)
        }
        var scrub = StrokeErasing.Session([EngineStroke(tool: .pencil, color: blue, width: slot, points: zig)])
        func at(_ g: Int, _ k: Int) -> CGPoint {
            let u = Double(k) / 600
            return CGPoint(x: 40 + 320 * (g % 2 == 0 ? u : 1 - u), y: 150 + 60 * sin(u * 37 + Double(g)))
        }
        var moveMs: [Double] = []
        for g in 0..<3 {
            for k in 1...600 {
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = scrub.erase(StrokeErasing.Eraser(points: [at(g, k - 1), at(g, k)], radius: 8), mode: .exact)
                moveMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
        }
        let sortedMs = moveMs.sorted()
        check(true, String(format: "Precision scrub: %ld moves at r 8 over a 4,000-point pencil zigzag, mean %.2f ms, p95 %.2f ms, max %.2f ms; "
                               + "%ld stroke(s), mask %ld edges (information)",
                           moveMs.count, moveMs.reduce(0, +) / Double(moveMs.count), sortedMs[sortedMs.count * 95 / 100],
                           sortedMs.last ?? 0, scrub.strokes.count, scrub.strokes.first?.mask?.region.edges.count ?? 0))

        // 3. Live, lift, commit, reload.
        let ink = InkSurfaceInk()
        ink.setFinished([pen])
        var builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: blue, width: slot))
        var live = InkSurfaceInk.LiveStroke(style: builder.style)
        let samples = (0..<300).map { i -> InkSample in
            let u = Double(i) / 299
            return InkSample(x: 80 + 250 * u, y: 120 + 60 * sin(6 * u), t: Double(i) / 240, force: 0.4 + 3 * u, altitude: 1.2 - 0.8 * u, azimuth: 0.5)
        }
        let targets = (0..<3).map { _ in texture(r.device, w, h)! }
        var frame = 0
        func draw(_ s: InkSurfaceInk, _ l: [InkSurfaceInk.LiveStroke]) -> [UInt8] {
            let t = targets[frame % 3]
            frame += 1
            return encode(r, s, l, t, w, h, scale)
        }
        var liveMs: [Double] = []
        var i = 0
        while i < samples.count {
            let j = min(samples.count, i + 4)
            builder.add(Array(samples[i..<j]))
            builder.setPredicted(j < samples.count ? Array(samples[j..<min(samples.count, j + 2)]) : [])
            let t0 = DispatchTime.now().uptimeNanoseconds
            live.update(from: builder)
            liveMs.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            _ = draw(ink, [live])
            i = j
        }
        builder.setPredicted([])
        live.update(from: builder)
        live.finishTail()
        let lastLive = draw(ink, [live])
        let stroke = builder.finish()!
        ink.addEnded(live: live, stroke: stroke)
        let afterLift = draw(ink, [])
        let liftDiff = differing(lastLive, afterLift)
        check(live.graphite != nil && liftDiff == 0, "lift: \(liftDiff) pixels changed (\(live.graphite?.stamps.count ?? 0) settled stamps, \(frame - 2) live frames)")
        // Ink floors, so a blank graphite stroke (blank equals blank) cannot pass the commit and reload.
        let penPixels = inkPixels(render(r, [pen], w, h, scale))
        let liftInk = inkPixels(afterLift) - penPixels
        _ = ink.adopt(stroke)
        let commitDiff = differing(afterLift, draw(ink, []))
        check(commitDiff == 0 && liftInk > 2000, "commit after the lift: \(commitDiff) pixels changed, \(liftInk) graphite pixels past the pen's")
        let reloaded = render(r, [pen, stroke], w, h, scale)
        let reloadDiff = differing(afterLift, reloaded)
        let reloadInk = inkPixels(reloaded) - penPixels
        check(reloadDiff == 0 && reloadInk > 2000, "reload from the stroke's points: \(reloadDiff) pixels differ, \(reloadInk) graphite pixels past the pen's")
        liveMs.sort()
        out.append(String(format: "graphite surface: live stamping per frame (LiveStroke.update) p50 %.4f ms p95 %.4f ms max %.4f ms",
                          liveMs[liveMs.count / 2], liveMs[liveMs.count * 95 / 100], liveMs.last ?? 0))

        // 4. Dense page with a live stroke (age frames checked against full renders with -inkCoreAgeVerify 1):
        //    nine shading strokes (three layers of three rows), so the page is dense at the default threshold
        //    (`InkSurfaceInk.cacheThreshold`, 8192: a graphite stamp weighs a quarter) and region frames carry the deposit.
        let shading = denseShading(slot)
        // A reopened page of graphite only (the device showed blank paper).
        let reopened = render(r, shading, w, h, scale)
        let reopenedInk = inkPixels(reopened)
        check(reopenedInk > 20000, "reopened graphite-only page: \(reopenedInk) ink pixels")
        let dense = InkSurfaceInk()
        dense.setFinished(shading + [pen])
        let before = (InkSurfaceInk.ageFrames, InkSurfaceInk.AgeVerify.shared.counts, InkSurfaceInk.reuseFrames)
        builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: red, width: slot))
        live = InkSurfaceInk.LiveStroke(style: builder.style)
        i = 0
        while i < samples.count {
            let j = min(samples.count, i + 3)
            builder.add(Array(samples[i..<j]))
            live.update(from: builder)
            _ = draw(dense, [live])
            i = j
        }
        live.finishTail()
        _ = draw(dense, [live])
        dense.addEnded(live: live, stroke: builder.finish()!)
        for _ in 0..<4 { _ = draw(dense, []) }
        // Region frames are the age mode's (the default) or the reuse mode's, each counted by its own
        // counter; texture and vector draw no region frames, so there the check reports the mode instead of failing.
        let mode = InkSurfaceInk.denseMode
        let regionFrames = mode == .reuse ? InkSurfaceInk.reuseFrames - before.2 : InkSurfaceInk.ageFrames - before.0
        let verify = InkSurfaceInk.AgeVerify.shared.counts
        let checked = verify.checked - before.1.checked, bad = verify.bad - before.1.bad
        let stamps = dense.entries.reduce(0) { $0 + $1.graphite.stamps.count }
        switch mode {
        case .age where InkSurfaceInk.AgeVerify.every == 1:
            check(regionFrames > 40 && checked == regionFrames && bad == 0,
                  "dense page (\(stamps) graphite stamps): \(regionFrames) region frames, \(checked) checked against a full render, \(bad) differ")
        case .age:
            check(regionFrames > 40, "dense page (\(stamps) graphite stamps): \(regionFrames) region frames (run with -inkCoreAgeVerify 1 to check "
                  + "them against full renders)")
        case .reuse:
            check(regionFrames > 40, "dense page (\(stamps) graphite stamps): \(regionFrames) region frames from the previous frame (-inkCoreDense reuse)")
        case .texture, .vector:
            out.append("graphite surface: dense page (\(stamps) graphite stamps): -inkCoreDense \(mode.rawValue) draws no region frames "
                       + "(the check runs in age and reuse)")
        }

        // 5. Zoom tone: a shaded patch (30 deg passes) at 0.5x to 8x, the same page area. Gated on one pass (under
        // 2 darkness levels, with ink); two and three passes are reported. Layered passes drift with zoom by the
        // composite (each stroke's mean coverage in a pixel is laid as if independent of the earlier ones, while at 8x
        // they share the paper's peaks): 1x is darker, 4.6 levels at two passes and 8.9 at three on the CPU twin; a
        // correlation-aware composite would remove it.
        func patch(_ passes: Int) -> [EngineStroke] {
            (0..<passes).map { pass in
                var pts: [StrokePoint] = []
                var t = 0.0
                for leg in 0..<26 {
                    for k in 0..<40 {
                        let u = Double(k) / 39
                        let y = (leg + pass) % 2 == 0 ? 26 * u : 26 * (1 - u)
                        pts.append(StrokePoint(x: 10 + Double(leg) * 1.6 + 0.8 * pow(u, 6), y: 10 + y, t: t, r: slot / 2,
                                               force: 0.9, altitude: 30 * .pi / 180, azimuth: 15 * .pi / 180))
                        t += 1.0 / 240
                    }
                }
                return EngineStroke(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: PencilGrain.lineWidth(slot: 2.4), points: pts)
            }
        }
        for passes in [1, 2, 3] {
            var tones: [(Double, Double)] = []
            for ppp in [1.0, 2, 4, 8, 16] {
                let n = Int(56 * ppp)
                let a = render(r, patch(passes), n, n, ppp)
                var s = 0.0, c = 0
                for y in Int(16 * ppp)..<Int(32 * ppp) { for x in Int(16 * ppp)..<Int(44 * ppp) { s += Double(a[(y * n + x) * 4 + 3]) / 255; c += 1 } }
                tones.append((ppp / 2, s / Double(c)))
            }
            let main = tones.filter { $0.0 >= 1 }.map(\.1)
            let spread = ((main.max() ?? 0) - (main.min() ?? 0)) * 227.3
            let half = abs(tones[0].1 - tones[1].1) * 227.3
            let text = String(format: "zoom tone, %d pass%@, 1x to 8x: %@, spread %.2f darkness levels; 0.5x differs from 1x by %.2f (no 2x deposit below 1x)",
                              passes, passes == 1 ? "" : "es", tones.map { String(format: "%.4f", $0.1) }.joined(separator: " "), spread, half)
            if passes == 1 {
                // A floor, so a blank render (every tone 0) cannot pass.
                check(spread < 2 && (main.min() ?? 0) > 0.05, text)
            } else {
                out.append("graphite surface: " + text + " (information: the composite's drift, follow-up)")
            }
        }
        return (out, ok)
    }

    /// The pass build fails (DEBUG `resetLoadingForTest(fail:)`) while pencil strokes are listed as
    /// graphite on surface views: a page set before, a page opened while it builds (stamps off the main thread), and a
    /// stroke under the pen. Each must then draw as plain pen pieces with ink instead of staying invisible
    /// (`InkSurfaceView.graphiteReady`, which the build calls on the main actor, lists them again). Async: the wait
    /// yields the main actor, so that call can run (a run loop spin inside the self-test's main-actor task does not
    /// run it). The pass is built again after.
    static func failedBuild() async -> String {
        guard let r = InkRenderer.shared else { return "BAD graphite surface: failed pass build: no Metal" }
        guard !InkSurfaceGraphite.plain else {
            return "graphite surface: failed pass build not checked: pencil draws plain here (\(InkSurfaceGraphite.lookReport))"
        }
        let slot = PencilGrain.lineWidth(slot: 4)
        let black = InkColor(r: 0, g: 0, b: 0)
        let pen = EngineStroke(tool: .ballPen, color: InkColor(r: 1, g: 0, b: 0), width: 4, points: (0...100).map { i in
            StrokePoint(x: 20 + 3 * Double(i), y: 260, t: Double(i) / 100, r: 2, force: 0, altitude: .pi / 2)
        })
        let pencils = (0..<5).map { k in
            EngineStroke(tool: .pencil, color: black, width: slot, points: (0...300).map { i in
                let u = Double(i) / 300
                return StrokePoint(x: 20 + 300 * u, y: 30 + Double(k) * 30 + 6 * sin(7 * u), t: u, r: slot / 2, force: 1,
                                   altitude: 1.1, azimuth: 0.6)
            })
        }
        let page = InkSurfaceView()
        page.setStrokes(pencils + [pen])
        let before = page.ink.entries.filter { !$0.graphite.isEmpty }.count
        var builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: black, width: slot))
        var live = InkSurfaceInk.LiveStroke(style: builder.style)
        builder.add((0..<120).map { i in
            let u = Double(i) / 119
            return InkSample(x: 30 + 250 * u, y: 200 + 10 * sin(5 * u), t: Double(i) / 240, force: 1, altitude: 1.1, azimuth: 0.6)
        })
        live.update(from: builder)
        let liveBefore = live.graphite != nil
        InkGraphitePass.resetLoadingForTest(hold: true, fail: true)
        InkGraphitePass.startLoading()
        let opened = InkSurfaceView()
        opened.setStrokes(pencils + [pen], pageOpen: true)
        InkGraphitePass.releaseLoadingForTest()
        func plainListed(_ v: InkSurfaceView) -> Bool {
            v.ink.pencilPending == 0 && v.ink.entries.allSatisfy { $0.graphite.isEmpty && !$0.range.isEmpty }
        }
        let deadline = Date().addingTimeInterval(10)
        while !(InkGraphitePass.unavailable != nil && plainListed(page) && plainListed(opened)), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        live.finishTail()
        page.ink.addEnded(live: live, stroke: builder.finish()!)
        let lifted = page.ink.entries.last.map { $0.graphite.isEmpty && !$0.range.isEmpty } ?? false
        let after = InkSurfaceInk.LiveStroke(style: builder.style).graphite == nil
        let report = InkSurfaceGraphite.lookReport
        let w = 700, h = 300
        let penInk = inkPixels(render(r, [pen], w, h, 2))
        let pageInk = inkPixels(encode(r, page.ink, [], texture(r.device, w, h)!, w, h, 2)) - penInk
        let openedInk = inkPixels(encode(r, opened.ink, [], texture(r.device, w, h)!, w, h, 2)) - penInk
        let fine = before == pencils.count && liveBefore && plainListed(page) && plainListed(opened) && lifted && after
            && pageInk > 3000 && openedInk > 3000 && report.hasPrefix("drawn=plain;")
        // Build the pass again (a failed build stays failed in the app; the self-test's later checks draw graphite).
        InkGraphitePass.resetLoadingForTest()
        InkGraphitePass.startLoading()
        let back = Date().addingTimeInterval(10)
        while InkGraphitePass.ready == nil, InkGraphitePass.unavailable == nil, Date() < back {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return (fine && InkGraphitePass.ready != nil ? "ok" : "BAD") + " graphite surface: "
              + "failed pass build: \(before) of \(pencils.count) pencil strokes listed as graphite before; after the failure a page set before "
              + "\(plainListed(page) ? "as pen pieces" : "NOT as pen pieces") (\(pageInk) pencil ink px), a page opened while it built "
              + "\(plainListed(opened) ? "as pen pieces" : "NOT as pen pieces") (\(openedInk) pencil ink px), a stroke under the pen "
              + "(\(liveBefore ? "graphite" : "not graphite") before) lifted \(lifted ? "as pen pieces" : "NOT as pen pieces"), a new one "
              + "\(after ? "plain" : "NOT plain"); pencillook \"\(report)\"; pass built again \(InkGraphitePass.ready != nil)"
    }

    /// The page-open stamping check, on graphite. Opening a page with 70
    /// shaded pencil strokes: the surface view's page load stamps them off the main thread (the main thread only
    /// lists them), and a change on the page keeps the stamps of the strokes it did not touch. The off-main stamps
    /// must equal the main-thread ones. Main-thread times: with off-main stamping and the cache, and without (all on
    /// main). Awaited by the pencil self-test (`InkHighlightTest`).
    static func pageOpen() async -> String {
        guard !InkSurfaceGraphite.plain else {
            return "graphite surface: page open not checked: pencil draws plain here (\(InkSurfaceGraphite.lookReport))"
        }
        let strokes: [EngineStroke] = (0..<70).map { s in
            let y0 = 100 + Double(s) * 8
            let pts = (0...700).map { i -> StrokePoint in
                let u = Double(i) / 700
                return StrokePoint(x: 90 + 420 * (0.5 - 0.5 * cos(2 * .pi * 3 * u)), y: y0 + 6 * u, t: u * 3, r: 1.7, force: 1.2,
                                   altitude: 30 * .pi / 180, azimuth: 0.6)
            }
            return EngineStroke(tool: .pencil, color: .inkBlack, width: 3.43, points: pts)
        }
        func ms(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        }
        func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
        let sync = InkSurfaceInk(), off = InkSurfaceInk()
        let tSync = ms { sync.setFinished(strokes) }
        let tMain = ms { off.setFinished(strokes, pencilOffMain: true) }
        let t0 = now()
        // The stamps land in a main-actor job: yield until they have.
        while off.pencilPending > 0, now() - t0 < 10_000 { try? await Task.sleep(for: .milliseconds(1)) }
        let tReady = now() - t0 + tMain
        let equal = off.pencilStampDigest == sync.pencilStampDigest && off.pencilPending == 0
        let openCount = sync.pencilStampDigest.count
        // An erase-like change: one stroke gone, one moved; the other 68 keep their stamps.
        var changed = strokes
        changed.remove(at: 10)
        changed[20].transform = CGAffineTransform(translationX: 5, y: 0)
        let tChange = ms { sync.setFinished(changed) }
        let fresh = InkSurfaceInk()
        let tFull = ms { fresh.setFinished(changed) }
        let kept = sync.pencilStampDigest == fresh.pencilStampDigest
        func digest(_ s: [EngineStroke]) -> InkSurfaceInk.Digest { let c = InkSurfaceInk(); c.setFinished(s); return c.pencilStampDigest }
        // Edits through the surface view (a lasso move of every pencil stroke, an undo of erasing them all, the
        // lasso's lift surface) draw every stamp right after the call; only a page open waits for the off-main stamps.
        let view = InkSurfaceView()
        view.setStrokes(strokes, pageOpen: true)
        let t1 = now()
        while view.ink.pencilPending > 0, now() - t1 < 10_000 { try? await Task.sleep(for: .milliseconds(1)) }
        let moved = strokes.map { s -> EngineStroke in var s = s; s.transform = CGAffineTransform(translationX: 30, y: 12); return s }
        let movedDigest = digest(moved)
        view.setStrokes(moved)
        let afterMove = view.ink.pencilStampDigest
        view.setStrokes([])
        view.setStrokes(moved)
        let afterUndo = view.ink.pencilStampDigest
        let lift = InkSurfaceView()
        lift.setStrokes(moved)
        let afterLift = lift.ink.pencilStampDigest
        let edits = afterMove == movedDigest && afterUndo == movedDigest && afterLift == movedDigest
            && view.ink.pencilPending == 0 && lift.ink.pencilPending == 0
        // A lasso drag as ObjectsController.lift does it (the page drops the selection, the overlay's lift surface
        // lists it), then a cancel, a drop of the selection 40 pt over, and an erase and its undo. Strokes stamped:
        // lift 0, cancel 0, drop 10 (the moved ones), erase and undo 0.
        let sel = Array(moved[20..<30]), rest = Array(moved[..<20] + moved[30...])
        let dropped = rest + sel.map { s -> EngineStroke in var s = s; s.transform = s.transform.translatedBy(x: 40, y: 0); return s }
        func stamped(_ body: () -> Void) -> Int { let n = InkSurfaceInk.pencilStampings; body(); return InkSurfaceInk.pencilStampings - n }
        let drag = InkSurfaceView()
        let nLift = stamped { view.setStrokes(rest); drag.setStrokes(sel) }
        let liftEqual = drag.ink.pencilStampDigest == digest(sel)
        let nCancel = stamped { view.setStrokes(moved) }
        let cancelEqual = view.ink.pencilStampDigest == movedDigest
        view.setStrokes(rest); drag.setStrokes(sel)
        let nDrop = stamped { view.setStrokes(dropped) }
        let dropEqual = view.ink.pencilStampDigest == digest(dropped)
        view.setStrokes(moved)
        var nErase = 0, nUndo = 0
        let tErase = ms { nErase = stamped { view.setStrokes(rest) } }
        let tUndo = ms { nUndo = stamped { view.setStrokes(moved) } }
        let reuse = nLift == 0 && nCancel == 0 && nDrop == sel.count && nErase == 0 && nUndo == 0
            && liftEqual && cancelEqual && dropEqual && view.ink.pencilStampDigest == movedDigest
        // Strokes drawn this session. On a page of 10, 6 strokes end under the pen (the live
        // stroke, the lift, the editor's commit: `adopt`) and 1 is appended without a live stroke (`appendFinished`).
        // Then an undo of the appended one, its redo, an erase of a drawn one and its undo stamp nothing, and the
        // stamps equal fresh ones.
        let session = InkSurfaceInk()
        let base = Array(strokes[..<10])
        session.setFinished(base)
        var drawn: [EngineStroke] = []
        for k in 0..<6 {
            var b = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: .inkBlack, width: 3.43))
            var l = InkSurfaceInk.LiveStroke(style: b.style)
            for i in stride(from: 0, to: 240, by: 4) {
                b.add((i..<i + 4).map { n -> InkSample in
                    let u = Double(n) / 239
                    return InkSample(x: 90 + 400 * u, y: 200 + Double(k) * 30 + 8 * sin(9 * u), t: Double(n) / 240, force: 1.2,
                                     altitude: 30 * .pi / 180, azimuth: 0.6)
                })
                l.update(from: b)
            }
            l.finishTail()
            guard let st = b.finish() else { continue }
            session.addEnded(live: l, stroke: st)
            _ = session.adopt(st)
            drawn.append(st)
        }
        let appended = strokes[12]
        session.appendFinished(appended)
        let page = base + drawn + [appended]
        var eraseOne = page
        if drawn.count == 6 { eraseOne.remove(at: base.count + 2) }
        let nSession = stamped {
            session.setFinished(Array(page.dropLast()))
            session.setFinished(page)
            session.setFinished(eraseOne)
            session.setFinished(page)
        }
        let sessionEqual = session.pencilStampDigest == digest(page)
        let liveFine = drawn.count == 6 && eraseOne.count == page.count - 1 && nSession == 0 && sessionEqual
        let ok = equal && kept && edits && reuse && liveFine && tMain < 0.5 * tSync && openCount > 0
        return String(format: "%@ graphite surface: page open (70 shaded strokes, %d stamps): main thread %.2f ms with off-main stamping (all on main, #41 before this fix: %.2f ms), drawn after %.1f ms, equal %@; a change re-stamps 1 of 69 strokes: %.2f ms (all: %.2f ms), equal %@; edits draw at once (stamps right after the call, of %d): lasso move %d, undo of an erase %d, lift surface %d, equal %@; lasso drag of %d strokes stamps: lift %d, cancel %d, drop %d, erase %d (%.2f ms on main) and undo %d (%.2f ms), equal %@; %d strokes ended live and 1 appended, then undo, redo, erase and undo stamp %d, equal %@",
                      ok ? "ok" : "BAD", openCount, tMain, tSync, tReady, equal ? "yes" : "NO", tChange, tFull, kept ? "yes" : "NO",
                      movedDigest.count, afterMove.count, afterUndo.count, afterLift.count, edits ? "yes" : "NO",
                      sel.count, nLift, nCancel, nDrop, nErase, tErase, nUndo, tUndo,
                      liftEqual && cancelEqual && dropEqual ? "yes" : "NO", drawn.count, nSession, sessionEqual ? "yes" : "NO")
    }

    /// Graphite only: on a GPU that cannot draw graphite (`InkSurfaceGraphite.plain`, the simulator's) a pencil stroke
    /// draws as plain pen pieces in its colour and width, finished and live (export draws graphite everywhere through the
    /// CPU twin: GraphiteExportTests in NibKit).
    private static func plainFallback(_ r: InkRenderer, _ check: (Bool, String) -> Void) {
        let slot = PencilGrain.lineWidth(slot: 4)
        let pencil = EngineStroke(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: slot, points: (0...300).map { i in
            let u = Double(i) / 300
            return StrokePoint(x: 20 + 200 * u, y: 40 + 20 * sin(6 * u), t: u, r: slot / 2, force: 1, altitude: 1.1, azimuth: 0.6)
        })
        let w = 600, h = 300
        let page = InkSurfaceInk()
        page.setFinished([pencil])
        let listed = page.entries.count == 1 && page.entries[0].graphite.isEmpty && !page.entries[0].range.isEmpty
        let finished = inkPixels(encode(r, page, [], texture(r.device, w, h)!, w, h, 2))
        var builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: slot))
        var live = InkSurfaceInk.LiveStroke(style: builder.style)
        builder.add((0..<120).map { i in
            let u = Double(i) / 119
            return InkSample(x: 30 + 250 * u, y: 120 + 10 * sin(5 * u), t: Double(i) / 240, force: 1, altitude: 1.1, azimuth: 0.6)
        })
        live.update(from: builder)
        let empty = InkSurfaceInk()
        let liveInk = inkPixels(encode(r, empty, [live], texture(r.device, w, h)!, w, h, 2))
        live.finishTail()
        empty.addEnded(live: live, stroke: builder.finish()!)
        let ended = empty.entries.count == 1 && empty.entries[0].graphite.isEmpty && !empty.entries[0].range.isEmpty
        let report = InkSurfaceGraphite.lookReport
        check(listed && finished > 300 && live.graphite == nil && liveInk > 300 && ended && report.hasPrefix("drawn=plain;"),
              "plain fallback (\(InkGraphitePass.unsupported(r.device) ?? "?")): a finished pencil stroke \(listed ? "as pen pieces" : "NOT as pen pieces"), "
              + "\(finished) ink px; a live one \(live.graphite == nil ? "as pen pieces" : "NOT plain"), \(liveInk) ink px, lifted \(ended ? "as pen pieces" : "NOT as pen pieces"); "
              + "pencillook \"\(report)\"")
    }

    /// 0. Restarts the build (DEBUG), held until the page is drawn, then on the main thread: starting it, and a page
    /// of graphite strokes set and drawn while it builds, each timed. Graphite only: the page and a stroke under the
    /// pen meanwhile are listed as graphite and draw nothing until the pass is ready, then graphite (the first frame
    /// after it redraws everything, `InkSurfaceInk.noteGraphiteReady`); `pencillook` says "waiting" meanwhile.
    private static func asyncBuild(_ r: InkRenderer, _ check: (Bool, String) -> Void) {
        let slot = PencilGrain.lineWidth(slot: 4)
        let strokes = (0..<20).map { k in
            EngineStroke(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: slot, points: (0...300).map { i in
                let u = Double(i) / 300
                return StrokePoint(x: 20 + 300 * u, y: 20 + Double(k) * 12 + 4 * sin(9 * u), t: u, r: slot / 2, force: 1, altitude: 1.1, azimuth: 0.6)
            })
        }
        InkGraphitePass.resetLoadingForTest(hold: true)
        let t0 = DispatchTime.now().uptimeNanoseconds
        InkGraphitePass.startLoading()
        let startMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let waited = InkSurfaceGraphite.waits
        let page = InkSurfaceInk()
        let w = 700, h = 300
        let t1 = DispatchTime.now().uptimeNanoseconds
        page.setFinished(strokes)
        let target = texture(r.device, w, h)!
        let building = encode(r, page, [], target, w, h, 2)
        let pageMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
        let listedGraphite = page.entries.allSatisfy { !$0.graphite.isEmpty }
        let inkWhileBuilding = inkPixels(building)
        let reportWhileBuilding = InkSurfaceGraphite.lookReport
        // A stroke under the pen while the pass builds.
        var builder = StrokeBuilder(style: StrokeStyle(tool: .pencil, color: InkColor(r: 0, g: 0, b: 0), width: slot))
        var live = InkSurfaceInk.LiveStroke(style: builder.style)
        builder.add((0..<120).map { i in
            let u = Double(i) / 119
            return InkSample(x: 30 + 250 * u, y: 270 + 10 * sin(5 * u), t: Double(i) / 240, force: 1, altitude: 1.1, azimuth: 0.6)
        })
        live.update(from: builder)
        let liveInkWhileBuilding = inkPixels(encode(r, page, [live], target, w, h, 2))
        let liveGraphite = live.graphite != nil
        // A dense page drawn while the pass builds, on three targets as the layer's drawables: once the pass is ready its
        // frames must equal a full render, not the blank frames kept from before (age, reuse and texture modes).
        let shading = denseShading(slot)
        let densePage = InkSurfaceInk()
        densePage.setFinished(shading)
        let dw = 800, dh = 600
        let pool = (0..<3).map { _ in texture(r.device, dw, dh)! }
        var denseInkWhileBuilding = 0
        for k in 0..<4 { denseInkWhileBuilding += inkPixels(encode(r, densePage, [], pool[k % 3], dw, dh, 2)) }
        InkGraphitePass.releaseLoadingForTest()
        let deadline = Date().addingTimeInterval(10)
        while InkGraphitePass.ready == nil, InkGraphitePass.unavailable == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        live.finishTail()
        page.addEnded(live: live, stroke: builder.finish()!)
        let ready = inkPixels(encode(r, page, [], target, w, h, 2))
        var denseDiffer = 0
        for k in 4..<7 { denseDiffer = max(denseDiffer, differing(encode(r, densePage, [], pool[k % 3], dw, dh, 2), render(r, shading, dw, dh, 2))) }
        let denseFine = denseInkWhileBuilding == 0 && denseDiffer == 0
        let after = page.entries.filter { !$0.graphite.isEmpty }.count
        let reportFine = reportWhileBuilding.hasPrefix("drawn=waiting;") && InkSurfaceGraphite.lookReport.hasPrefix("drawn=graphite;")
        check(startMs < 2 && waited && listedGraphite && inkWhileBuilding == 0 && liveGraphite && liveInkWhileBuilding == 0
              && after == strokes.count + 1 && ready > 1000 && reportFine && denseFine,
              String(format: "async build: start %.3f ms on the main thread, pass ready %.0f ms after release; a 20-stroke page set and drawn meanwhile %.1f ms (%@, %d ink px), a stroke under the pen meanwhile (%@, %d ink px); %d of %d entries graphite once ready, %d ink px; a dense page (-inkCoreDense %@) %d ink px meanwhile, its next 3 frames once ready differ from a full render in at most %d px; pencillook meanwhile \"%@\", once ready \"%@\"",
                     startMs, (InkGraphitePass.readySeconds ?? -1) * 1000, pageMs,
                     listedGraphite ? "listed as graphite" : "NOT all graphite", inkWhileBuilding,
                     liveGraphite ? "graphite" : "not graphite", liveInkWhileBuilding, after, strokes.count + 1, ready,
                     InkSurfaceInk.denseMode.rawValue, denseInkWhileBuilding, denseDiffer,
                     reportWhileBuilding, InkSurfaceGraphite.lookReport))
    }

    /// Nine shading strokes (three layers of three rows): dense at the default threshold (`InkSurfaceInk.cacheThreshold`,
    /// 8192: a graphite stamp weighs a quarter), so frames after the first are region frames.
    private static func denseShading(_ slot: Double) -> [EngineStroke] {
        (0..<9).map { k in
            let phase = Double(k / 3) * 0.7
            let pts = (0...1500).map { n -> StrokePoint in
                let u = Double(n) / 1500
                return StrokePoint(x: 40 + 320 * (0.5 - 0.5 * cos(2 * .pi * 12 * u + phase)), y: 40 + Double(k % 3) * 70 + 60 * u, t: u,
                                   r: slot / 2, force: 2, altitude: 0.55, azimuth: 0.3)
            }
            return EngineStroke(tool: .pencil, color: InkColor(r: 0.2, g: 0.2, b: 0.2), width: slot, points: pts)
        }
    }

    /// `render` five times on one surface: the pixels and the median GPU time of a full frame (ms).
    private static func timedRender(_ r: InkRenderer, _ strokes: [EngineStroke], _ w: Int, _ h: Int, _ scale: Double) -> ([UInt8], Double) {
        let ink = InkSurfaceInk()
        ink.setFinished(strokes)
        let t = texture(r.device, w, h)!
        var pixels: [UInt8] = []
        var times: [Double] = []
        for _ in 0..<5 {
            let cb = r.queue.makeCommandBuffer()!
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = t
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            let u = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(scale), Float(scale)),
                                   viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / scale))
            ink.encode(live: [], liveID: 0, uniforms: u, pass: pass, renderer: r, in: cb)
            cb.commit()
            cb.waitUntilCompleted()
            times.append((cb.gpuEndTime - cb.gpuStartTime) * 1000)
        }
        pixels = encode(r, ink, [], t, w, h, scale)
        return (pixels, times.sorted()[times.count / 2])
    }

    private static func texture(_ device: MTLDevice, _ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkRenderer.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private static func render(_ r: InkRenderer, _ strokes: [EngineStroke], _ w: Int, _ h: Int, _ scale: Double) -> [UInt8] {
        let ink = InkSurfaceInk()
        ink.setFinished(strokes)
        return encode(r, ink, [], texture(r.device, w, h)!, w, h, scale)
    }

    private static func encode(_ r: InkRenderer, _ ink: InkSurfaceInk, _ live: [InkSurfaceInk.LiveStroke], _ t: MTLTexture,
                               _ w: Int, _ h: Int, _ scale: Double) -> [UInt8] {
        let cb = r.queue.makeCommandBuffer()!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let u = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(scale), Float(scale)),
                               viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / scale))
        ink.encode(live: live, liveID: live.first?.serial ?? 0, uniforms: u, pass: pass, renderer: r, in: cb)
        let buf = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared)!
        let b = cb.makeBlitCommandEncoder()!
        b.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
               sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
               destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
    }

    /// Pixels with any alpha (BGRA8).
    private static func inkPixels(_ a: [UInt8]) -> Int { stride(from: 3, to: a.count, by: 4).reduce(0) { $0 + (a[$1] > 0 ? 1 : 0) } }

    private static func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var n = 0
        var i = 0
        while i < a.count {
            if a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] || a[i + 3] != b[i + 3] { n += 1 }
            i += 4
        }
        return n
    }
    #endif
}
