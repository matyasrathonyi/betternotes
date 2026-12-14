import UIKit
import Metal
import QuartzCore
import NibStroke

/// Decision page for the highlighter's compositing route, DEBUG only: `-NibHighlightTest show|auto|selftest|pencil [-NibHighlightMode exact|passes|alpha]`.
///
/// A window over the app: paper (249, 247, 233) with grid lines (218, 218, 216), black and blue text, and
/// highlighter strokes drawn by `InkHighlightPass`. Left half: route (1), a second Metal layer whose
/// `compositingFilter` is multiply. Right half: the same strokes in plain alpha (the rejected route), for
/// the eye. One black label sits above the layers (pen ink over the highlighter), one below.
/// Finger drags on the left half draw live highlighter strokes.
///
/// `auto` also runs 5 s phases at the display rate with a moving stroke (`phases`): pen ink over no and over a
/// static multiply layer, a live highlighter in a small multiply layer, the multiply layer re-presented with
/// and without its filter, the alpha layer. Each records the pass's GPU time and when each drawable
/// was presented (dropped: presentedTime 0; late: more than 1.5 refresh periods after the previous one).
/// The summary is shown at the bottom and written to `<tmp>/highlight-test.txt`.
@MainActor enum InkHighlightTest {
    private static var window: UIWindow?
    private static var observer: NSObjectProtocol?

    static func installIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibHighlightTest") else { return }
        let auto = i + 1 < args.count && args[i + 1] == "auto"
        if i + 1 < args.count && (args[i + 1] == "selftest" || args[i + 1] == "pencil") {
            let pencil = args[i + 1] == "pencil"
            Task { @MainActor in
                // Graphite only: the pencil checks are graphite's; the old pencil look's went with it.
                var lines = pencil ? InkGraphiteTest.selfTest() : selfTest()
                if pencil, let last = lines.popLast() {
                    // Page open stamps off the main
                    // actor; awaited here.
                    let open = await InkGraphiteSurfaceTest.pageOpen()
                    // A failed pass build, last (it builds the pass again).
                    let failed = await InkGraphiteSurfaceTest.failedBuild()
                    lines += [open, failed]
                    let bad = open.hasPrefix("BAD") || failed.hasPrefix("BAD")
                    lines.append(bad && last.hasPrefix("PASS") ? "FAIL graphite checks (see BAD lines)" : last)
                }
                let text = lines.joined(separator: "\n") + "\n"
                try? text.write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(pencil ? "pencil-selftest.txt" : "highlight-selftest.txt"),
                                atomically: true, encoding: .utf8)
                for l in lines { print("NibHighlightSelfTest \(l)") }
                exit(lines.last?.hasPrefix("PASS") == true ? 0 : 1)
            }
            return
        }
        observer = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                guard window == nil, let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
                let w = UIWindow(windowScene: scene)
                w.windowLevel = .alert + 1
                w.rootViewController = InkHighlightTestController(auto: auto)
                w.isHidden = false
                window = w
            }
        }
        #endif
    }

    #if DEBUG
    /// Every mode the GPU has against the CPU twin (`HighlightRasterizer.factorImage`), same strokes, same
    /// pixels: yellow and pink strokes crossing each other and themselves, at 2 pixels per point.
    /// PASS when no channel differs by more than 1 level anywhere.
    static func selfTest() -> [String] {
        guard let pass = InkHighlightPass.shared, let r = InkRenderer.shared else { return ["FAIL no Metal"] }
        let w = 600, h = 400, scale = 2.0
        let pink = InkColor(r: 1, g: 0.45, b: 0.7, a: 0.5)
        func pts(_ f: (Double) -> CGPoint, n: Int) -> [StrokePoint] {
            (0...n).map { i in let p = f(Double(i) / Double(n)); return StrokePoint(x: p.x, y: p.y, t: Double(i) / 240, r: 12) }
        }
        let strokes = [
            EngineStroke(tool: .ballPen, color: HighlighterInk.yellow, width: 24, points: pts({ CGPoint(x: 20 + 250 * $0, y: 50.3) }, n: 30)),
            EngineStroke(tool: .ballPen, color: pink, width: 24, points: pts({ CGPoint(x: 150.7, y: 15 + 160 * $0) }, n: 30)),
            EngineStroke(tool: .ballPen, color: HighlighterInk.yellow, width: 24,
                         points: pts({ CGPoint(x: 60 + 6 * cos($0 * 2.5 * .pi), y: 140 + 6 * sin($0 * 2.5 * .pi)) }, n: 50)),
            EngineStroke(tool: .ballPen, color: pink, width: 24,
                         points: pts({ t in t < 0.5 ? CGPoint(x: 120 + 300 * t * 2, y: 150) : CGPoint(x: 420 - 280 * (t - 0.5) * 2, y: 156 + 30 * (t - 0.5)) }, n: 60)),
            EngineStroke(tool: .ballPen, color: HighlighterInk.yellow, width: 24,
                         points: pts({ t in CGPoint(x: 200 + 80 * t, y: 30 + 80 * t + 20 * sin(t * 9)) }, n: 40)),
        ]
        let twin = HighlightRasterizer.factorImage(strokes, width: w, height: h, origin: .zero, scale: scale)
        let u = InkGPUUniforms(origin: SIMD2(0, 0), pixelsPerPoint: SIMD2(Float(scale), Float(scale)),
                               viewSize: SIMD2(Float(w), Float(h)), pixel: Float(1 / scale))
        var out: [String] = []
        var ok = true
        let modes: [InkHighlightPass.Mode] = pass.hasExact ? [.exact, .passes] : [.passes]
        if !pass.hasExact { out.append("one-pass pipeline unavailable: \(pass.exactError ?? "")") }
        for mode in modes {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkHighlightPass.colorFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let tex = r.device.makeTexture(descriptor: d), let buf = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
                  let cb = r.queue.makeCommandBuffer() else { return ["FAIL textures"] }
            pass.encode(strokes.map { InkHighlightPass.Stroke(segments: $0.segments, color: $0.color) }, mode: mode, uniforms: u, target: tex, in: cb)
            let blit = cb.makeBlitCommandEncoder()!
            blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
                      destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
            blit.endEncoding()
            let t0 = CACurrentMediaTime()
            cb.commit()
            cb.waitUntilCompleted()
            let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            _ = t0
            let px = buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4)
            var worst = 0, over1 = 0, touched = 0
            for i in 0..<(w * h) {
                // bgra in the texture, rgba in the twin.
                let g = [Int(px[i * 4 + 2]), Int(px[i * 4 + 1]), Int(px[i * 4])]
                let c = [Int(twin.rgba[i * 4]), Int(twin.rgba[i * 4 + 1]), Int(twin.rgba[i * 4 + 2])]
                if c != [255, 255, 255] { touched += 1 }
                let dmax = zip(g, c).map { abs($0 - $1) }.max()!
                worst = max(worst, dmax)
                if dmax > 1 { over1 += 1 }
            }
            let pass1 = over1 == 0
            ok = ok && pass1
            out.append(String(format: "%@ %@: %d ink pixels, worst %d levels, %d pixels over 1, GPU %.3f ms",
                              pass1 ? "ok" : "BAD", mode.rawValue, touched, worst, over1, gpu))
        }
        // Lifecycle through InkHighlightSurface: a highlighter stroke over itself drawn live, lifted, then
        // appended by the editor. The lift frame and the append frame must be the last live frame's bytes,
        // and the live frames must equal the twin of what they draw (within 1 level).
        let surface = InkHighlightSurface()
        surface.setFinished([strokes[0]].map { var e = $0; e.tool = .highlighter; return e })
        let style = StrokeStyle(tool: .highlighter, color: InkColor(r: 0xF6 / 255.0, g: 0xE3 / 255.0, b: 0x4F / 255.0),
                                width: 18, stabilization: 0)
        let syn = SyntheticInk.stroke(name: "hl", duration: 1.2, seed: 5) { u in
            (150 + 60 * cos(2.4 * .pi * u) + 200 * u, 120 + 50 * sin(2.4 * .pi * u))
        }
        func frame() -> [UInt8]? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: InkHighlightPass.colorFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let tex = r.device.makeTexture(descriptor: d), let buf = r.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
                  let cb = r.queue.makeCommandBuffer() else { return nil }
            surface.encode(uniforms: u, viewport: nil, target: tex, in: cb)
            let blit = cb.makeBlitCommandEncoder()!
            blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buf, destinationOffset: 0,
                      destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            return Array(UnsafeBufferPointer(start: buf.contents().bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
        }
        func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
            var n = 0
            for i in stride(from: 0, to: min(a.count, b.count), by: 4) where a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] { n += 1 }
            return n
        }
        var builder = StrokeBuilder(style: style)
        var k = 0, liveFrames = 0, liveBad = 0
        var last: [UInt8] = []
        while k < syn.samples.count {
            let j = min(syn.samples.count, k + 3)
            builder.add(Array(syn.samples[k..<j]))
            k = j
            surface.strokeChanged(builder)
            guard let f = frame() else { return out + ["FAIL frame"] }
            liveFrames += 1
            if liveFrames % 10 == 0 {
                // The twin of exactly what this frame drew.
                let twinStrokes = surface.frameStrokes()
                let tw = HighlightRasterizer.factorImage(segments: twinStrokes.map { ($0.segments, $0.color) }, width: w, height: h, origin: .zero, scale: scale)
                var bad = 0
                for i in 0..<(w * h) {
                    let g = [Int(f[i * 4 + 2]), Int(f[i * 4 + 1]), Int(f[i * 4])]
                    let c = [Int(tw.rgba[i * 4]), Int(tw.rgba[i * 4 + 1]), Int(tw.rgba[i * 4 + 2])]
                    if zip(g, c).contains(where: { abs($0 - $1) > 1 }) { bad += 1 }
                }
                if bad > 0 { liveBad += 1 }
            }
            last = f
        }
        guard let finishedStroke = builder.finish() else { return out + ["FAIL builder.finish"] }
        let beforeLift = last
        surface.strokeEnded(finishedStroke)
        guard let afterLift = frame() else { return out + ["FAIL frame"] }
        let adopted = surface.append(finishedStroke)
        guard let afterAppend = frame() else { return out + ["FAIL frame"] }
        let lift = differing(beforeLift, afterLift), append = differing(afterLift, afterAppend)
        let lifeOK = lift == 0 && append == 0 && adopted && liveBad == 0
        ok = ok && lifeOK
        out.append("\(lifeOK ? "ok" : "BAD") lifecycle (\(pass.defaultMode.rawValue)): \(liveFrames) live frames, \(liveBad) checked frames off the twin; lift changed \(lift) pixels, append changed \(append), adopted \(adopted)")
        out.append(ok ? "PASS highlighter GPU equals the CPU twin within 1 level" : "FAIL highlighter GPU differs from the CPU twin")
        return out
    }
    #endif
}

#if DEBUG
@MainActor final class InkHighlightTestController: UIViewController {
    private let auto: Bool
    private let multiply = CAMetalLayer()
    private let plain = CAMetalLayer()
    /// Cost phases: a translucent full-screen layer drawing pen ink above everything, and a small multiply
    /// layer for the stroke under the pen (route (1) with the live highlighter apart from the finished ones).
    private let pen = CAMetalLayer()
    private let liveLayer = CAMetalLayer()
    private let liveFrame = CGRect(x: 40, y: 600, width: 400, height: 120)
    private let info = UILabel()
    private var strokes: [InkHighlightPass.Stroke] = []
    private var live: [CGPoint] = []
    private var moving: InkHighlightPass.Stroke?
    private let pass = InkHighlightPass.shared
    private let mode: InkHighlightPass.Mode = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-NibHighlightMode"), i + 1 < a.count, let m = InkHighlightPass.Mode(rawValue: a[i + 1]) { return m }
        return InkHighlightPass.shared?.defaultMode ?? .passes
    }()
    /// Highlighter radius in points (a 30 pt wide stroke on screen).
    private let radius = 15.0
    private let yellow = HighlighterInk.yellow

    init(auto: Bool) {
        self.auto = auto
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 249 / 255, green: 247 / 255, blue: 233 / 255, alpha: 1)
        info.numberOfLines = 0
        info.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        info.textColor = UIColor(white: 0.1, alpha: 1)
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
    }

    private var built = false
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !built, view.bounds.width > 0 else { return }
        built = true
        build()
        render()
        info.text = header()
        if auto { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.runPhases() } }
    }

    private var half: CGFloat { (view.bounds.width / 2).rounded(.down) }
    /// `-NibHighlightFull YES`: the multiply layer covers the whole screen (cost runs at full size); the
    /// alpha layer is not shown.
    private let full = UserDefaults.standard.bool(forKey: "NibHighlightFull")

    private func build() {
        let b = view.bounds
        // Grid lines one point wide on whole pixels.
        let grid = CAShapeLayer()
        let path = UIBezierPath()
        for y in stride(from: 40.0, to: b.height, by: 40) { path.move(to: CGPoint(x: 0, y: y + 0.5)); path.addLine(to: CGPoint(x: b.width, y: y + 0.5)) }
        for x in stride(from: 40.0, to: b.width, by: 40) { path.move(to: CGPoint(x: x + 0.5, y: 0)); path.addLine(to: CGPoint(x: x + 0.5, y: b.height)) }
        grid.path = path.cgPath
        grid.strokeColor = UIColor(red: 218 / 255, green: 218 / 255, blue: 216 / 255, alpha: 1).cgColor
        grid.lineWidth = 1
        view.layer.addSublayer(grid)
        for side in 0..<2 {
            let x0 = CGFloat(side) * half
            addText("Highlighted text under the stroke", x: x0 + 60, y: 108, color: .black, size: 26)
            addText("Blue text", x: x0 + 60, y: 268, color: UIColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1), size: 26)
        }
        let scale = view.window?.screen.scale ?? view.traitCollection.displayScale
        for (layer, side) in [(multiply, 0), (plain, 1)] {
            layer.device = pass?.device
            layer.pixelFormat = InkHighlightPass.colorFormat
            layer.framebufferOnly = true
            layer.contentsScale = scale
            let w = full && side == 0 ? b.width : half
            layer.frame = CGRect(x: CGFloat(side) * half, y: 0, width: w, height: b.height)
            layer.drawableSize = CGSize(width: w * scale, height: b.height * scale)
            layer.isHidden = full && side == 1
            view.layer.addSublayer(layer)
        }
        multiply.isOpaque = mode != .alpha
        multiply.compositingFilter = "multiplyBlendMode"
        plain.isOpaque = false
        for (layer, frame, opaque) in [(liveLayer, liveFrame, true), (pen, b, false)] {
            layer.device = pass?.device
            layer.pixelFormat = InkHighlightPass.colorFormat
            layer.framebufferOnly = true
            layer.contentsScale = scale
            layer.frame = frame
            layer.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)
            layer.isOpaque = opaque
            layer.isHidden = true
            view.layer.addSublayer(layer)
        }
        liveLayer.compositingFilter = "multiplyBlendMode"
        // Pen ink over the highlighter (above the layers).
        for side in 0..<2 {
            addText("Ink above", x: CGFloat(side) * half + 330, y: 268, color: UIColor(red: 0x1E / 255, green: 0x1B / 255, blue: 0x1B / 255, alpha: 1), size: 26)
        }
        info.frame = CGRect(x: 16, y: b.height - 190, width: b.width - 32, height: 180)
        view.addSubview(info)
        info.text = header()

        func line(_ a: CGPoint, _ c: CGPoint, n: Int = 40) -> [CGPoint] {
            (0...n).map { i in let t = CGFloat(i) / CGFloat(n); return CGPoint(x: a.x + (c.x - a.x) * t, y: a.y + (c.y - a.y) * t) }
        }
        // Over the text and the grid; a vertical one crossing it; a small circle (covers itself); back and forth.
        strokes = [
            stroke(line(CGPoint(x: 50, y: 124), CGPoint(x: 520, y: 124))),
            stroke(line(CGPoint(x: 460, y: 60), CGPoint(x: 460, y: 220))),
            stroke((0...60).map { i in let t = Double(i) / 60 * 2 * .pi; return CGPoint(x: 120 + 6 * cos(t), y: 400 + 6 * sin(t)) }),
            stroke(line(CGPoint(x: 220, y: 400), CGPoint(x: 520, y: 400), n: 30) + line(CGPoint(x: 520, y: 402), CGPoint(x: 220, y: 404), n: 30)),
            stroke(line(CGPoint(x: 50, y: 284), CGPoint(x: 300, y: 284))),
        ]
    }

    private func header() -> String {
        guard let pass else { return "no Metal" }
        return "\(full ? "full screen" : "half screen") mode \(mode.rawValue); exact pipeline \(pass.hasExact ? "yes" : "no: \(pass.exactError ?? "")"); memoryless \(pass.memoryless)"
    }

    private func addText(_ s: String, x: CGFloat, y: CGFloat, color: UIColor, size: CGFloat) {
        let l = UILabel()
        l.text = s
        l.textColor = color
        l.font = .systemFont(ofSize: size, weight: .regular)
        l.sizeToFit()
        l.frame.origin = CGPoint(x: x, y: y)
        view.addSubview(l)
    }

    private func stroke(_ pts: [CGPoint]) -> InkHighlightPass.Stroke {
        let s = EngineStroke(tool: .ballPen, color: yellow, width: 2 * radius,
                             points: pts.enumerated().map { StrokePoint(x: $1.x, y: $1.y, t: Double($0) / 240, r: radius) })
        return InkHighlightPass.Stroke(segments: s.segments, color: yellow)
    }

    // MARK: Drawing

    private var gpuMs: [Double] = []
    private var presents: [CFTimeInterval] = []
    /// Presented time minus the time the frame was committed, ms.
    private var latency: [Double] = []
    private var dropped = 0
    private var recording = false

    /// Both layers: the left one in the page's mode, the right one in plain alpha (same strokes, shifted).
    private func render(left: Bool = true, right: Bool = true) {
        var all = strokes
        if !live.isEmpty { all.append(stroke(live)) }
        if let moving { all.append(moving) }
        if left { present(multiply, all, mode: mode, origin: .zero, record: recording) }
        if right { present(plain, all, mode: .alpha, origin: .zero, record: recording) }
    }

    private func present(_ layer: CAMetalLayer, _ all: [InkHighlightPass.Stroke], mode m: InkHighlightPass.Mode,
                         origin: CGPoint, record: Bool) {
        guard let pass, let r = InkRenderer.shared else { return }
        do {
            guard let d = layer.nextDrawable(), let cb = r.queue.makeCommandBuffer() else { return }
            let s = Float(layer.contentsScale)
            let u = InkGPUUniforms(origin: SIMD2(Float(origin.x), Float(origin.y)), pixelsPerPoint: SIMD2(s, s),
                                   viewSize: SIMD2(Float(layer.drawableSize.width), Float(layer.drawableSize.height)), pixel: 1 / s)
            pass.encode(all, mode: m, uniforms: u, target: d.texture, in: cb)
            if record {
                cb.addCompletedHandler { [weak self] cb in
                    let ms = (cb.gpuEndTime - cb.gpuStartTime) * 1000
                    DispatchQueue.main.async { self?.gpuMs.append(ms) }
                }
                #if !targetEnvironment(simulator)
                let committed = CACurrentMediaTime()
                d.addPresentedHandler { [weak self] d in
                    let t = d.presentedTime
                    DispatchQueue.main.async {
                        if t == 0 { self?.dropped += 1 } else { self?.presents.append(t); self?.latency.append((t - committed) * 1000) }
                    }
                }
                #endif
            }
            cb.present(d)
            cb.commit()
        }
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: view)
        guard p.x < half else { return }
        switch g.state {
        case .began: live = [p]
        case .changed: live.append(p)
        case .ended, .cancelled:
            live.append(p)
            strokes.append(stroke(live))
            live = []
        default: break
        }
        render(right: false)
    }

    // MARK: Cost phases

    private var link: CADisplayLink?
    private var phaseStart: CFTimeInterval = 0
    private var phase = 0
    private var results: [String] = []
    /// What each phase shows and re-presents every display update.
    private struct Phase {
        var name: String
        var showMultiply = true
        var filter = true
        var animate: Animated
        enum Animated { case multiply, plain, pen, live }
    }
    private lazy var phases: [Phase] = {
        var p = [Phase(name: "pen alone, no multiply layer", showMultiply: false, animate: .pen),
                 Phase(name: "pen over a static multiply layer", animate: .pen),
                 Phase(name: "live highlighter in a 400 x 120 multiply layer over a static one", animate: .live),
                 Phase(name: "multiply layer re-presented", animate: .multiply),
                 Phase(name: "same layer, no filter", filter: false, animate: .multiply)]
        if !full { p.append(Phase(name: "plain alpha layer", animate: .plain)) }
        return p
    }()

    private func runPhases() {
        phase = 0
        startPhase()
    }

    private func startPhase() {
        gpuMs = []; presents = []; latency = []; dropped = 0
        let ph = phases[phase]
        multiply.compositingFilter = ph.filter ? "multiplyBlendMode" : nil
        multiply.isHidden = !ph.showMultiply
        pen.isHidden = ph.animate != .pen
        liveLayer.isHidden = ph.animate != .live
        moving = nil
        render(left: true, right: !full)
        recording = true
        phaseStart = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(tick))
        let maxRate = Float(view.window?.screen.maximumFramesPerSecond ?? 60)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: maxRate, maximum: maxRate, preferred: maxRate)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let t = CACurrentMediaTime() - phaseStart
        let x = 60 + (t.truncatingRemainder(dividingBy: 2) / 2) * 440
        moving = stroke([CGPoint(x: 60, y: 520), CGPoint(x: (60 + x) / 2, y: 540 + 20 * sin(t * 7)), CGPoint(x: x, y: 520)])
        switch phases[phase].animate {
        case .multiply: render(left: true, right: false)
        case .plain: render(left: false, right: true)
        case .pen:
            let black = InkColor(r: 0.118, g: 0.106, b: 0.106, a: 1)
            let s = EngineStroke(tool: .ballPen, color: black, width: 3, points: [CGPoint(x: 60, y: 760), CGPoint(x: (60 + x) / 2, y: 780 + 20 * sin(t * 7)), CGPoint(x: x, y: 760)]
                .enumerated().map { StrokePoint(x: $1.x, y: $1.y, t: Double($0), r: 1.5) })
            present(pen, [InkHighlightPass.Stroke(segments: s.segments, color: black)], mode: .alpha, origin: .zero, record: true)
        case .live:
            let o = liveFrame.origin
            let m = stroke([CGPoint(x: o.x + 20, y: o.y + 60), CGPoint(x: o.x + 20 + (x - 60) * 0.4, y: o.y + 60 + 20 * sin(t * 7)),
                            CGPoint(x: o.x + 20 + (x - 60) * 0.8, y: o.y + 60)])
            present(liveLayer, [m], mode: mode, origin: o, record: true)
        }
        if t >= 5 {
            l.invalidate()
            link = nil
            recording = false
            let period = 1 / Double(view.window?.screen.maximumFramesPerSecond ?? 60)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                let p = presents.sorted()
                var late = 0
                for i in 1..<max(p.count, 1) where p[i] - p[i - 1] > 1.5 * period { late += 1 }
                let g = gpuMs.sorted()
                func q(_ v: [Double], _ f: Double) -> Double { v.isEmpty ? .nan : v[min(v.count - 1, Int(Double(v.count) * f))] }
                let lat = latency.sorted()
                results.append(String(format: "%@: frames %d presented %d dropped %d late %d; GPU ms p50 %.3f p95 %.3f max %.3f; commit to present ms p50 %.2f p95 %.2f",
                                      phases[phase].name, gpuMs.count, p.count, dropped, late, q(g, 0.5), q(g, 0.95), g.last ?? .nan,
                                      q(lat, 0.5), q(lat, 0.95)))
                phase += 1
                if phase < phases.count {
                    startPhase()
                } else {
                    moving = nil
                    multiply.compositingFilter = "multiplyBlendMode"
                    multiply.isHidden = false
                    pen.isHidden = true
                    liveLayer.isHidden = true
                    render(left: true, right: !full)
                    finish()
                }
            }
        }
    }

    private func finish() {
        let text = ([header()] + results).joined(separator: "\n")
        info.text = text
        for l in text.split(separator: "\n") { print("NibHighlightTest \(l)") }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("highlight-test.txt")
        try? (text + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
