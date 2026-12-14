import UIKit
import NibEditing

/// The page column's own scroll animation and Pull to Add Page.
///
/// - Landing: after Add Page or a pull, the column scrolls to the new page on the landing curve
///   (`NibMotion.landing`), driven by a display
///   link so every frame goes through `scrollViewDidScroll` and the pages passed on the way are drawn.
///   UIKit's `setContentOffset(animated:)` has a fixed 0.3 s ease, and a UIView animation of the offset
///   reports only the final offset, so pages between would stay blank.
/// - Pull: no rubber band. While a drag runs, the column gets `pullRoom` of extra bottom inset, so the
///   page follows the fingers 1:1 past the end; the ring fills linearly and arms at 415 pt. Released armed, the page is added and the column lands on it; released
///   early, the column springs back to the end with the ring riding on the page.
@MainActor
final class PageScrollAnimator {
    private weak var scroll: UIScrollView?
    private var link: CADisplayLink?
    private var from: CGPoint = .zero
    private var to: CGPoint = .zero
    private var clock = FrameClock(duration: 0)
    private var completion: (() -> Void)?
    /// Runs once when this run ends, finished or stopped by a touch (the column is at rest or in the user's hands).
    private var ended: (() -> Void)?

    init(scroll: UIScrollView) { self.scroll = scroll }

    #if DEBUG
    /// Test hook (`probe landlog`): each landing frame's time and content offset.
    static var log: [String] = []
    #endif

    var isRunning: Bool { link != nil }

    func run(to target: CGPoint, duration: TimeInterval, completion: (() -> Void)? = nil, ended: (() -> Void)? = nil) {
        guard let scroll else { ended?(); return }
        stop()
        from = scroll.contentOffset
        to = target
        clock = FrameClock(duration: duration)
        self.completion = completion
        self.ended = ended
        guard abs(from.y - to.y) > 0.5 || abs(from.x - to.x) > 0.5, duration > 0 else {
            scroll.contentOffset = target
            return finish()
        }
        let link = EnergyRegistry.displayLink("pageMotion", target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// A touch took over: stays where it is.
    func stop() {
        link?.invalidate()
        link = nil
        completion = nil
        let end = ended
        ended = nil
        end?()
    }

    /// The same progress clock as `FrameAnimator` (each frame's `targetTimestamp`): even steps per
    /// frame whatever the callback's jitter (the landing used to take the callback's time).
    fileprivate func step(_ link: CADisplayLink) {
        guard let scroll else { return stop() }
        let x = FrameAnimator.usesTargetClock
            ? clock.progress(at: link.targetTimestamp, lead: link.duration)
            : clock.progress(at: CACurrentMediaTime(), lead: 0)
        let p = NibMotion.landing.value(at: x)
        scroll.contentOffset = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p)
        #if DEBUG
        if Self.log.count < 300 { Self.log.append(String(format: "%.4f %.1f,%.1f", CACurrentMediaTime(), scroll.contentOffset.x, scroll.contentOffset.y)) }
        #endif
        if x >= 1 { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        let done = completion
        completion = nil
        let end = ended
        ended = nil
        done?()
        end?()
    }

    /// The display link holds its target strongly; this keeps the animator itself weak. With the animator
    /// gone (the editor closed mid-landing) the link stops itself instead of ticking forever.
    private final class Ticker: NSObject {
        weak var owner: PageScrollAnimator?
        init(_ owner: PageScrollAnimator) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                guard let owner else { return link.invalidate() }
                owner.step(link)
            }
        }
    }
}

/// Pull to Add Page indicator (Nib's own look): a ring in the accent violet that fills
/// with the pull, Nib's Add Page glyph inside and a short line under it. At the threshold the ring becomes
/// a filled disc with a white glyph and a small pop, the line changes to the release wording and a light
/// haptic plays (the stack fires it, `PageStackView.updatePullIndicator`).
final class PullToAddIndicator: UIView {
    static let ring: CGFloat = 52
    static let lineWidth: CGFloat = 3
    static let size = CGSize(width: 240, height: 92)
    /// From the last page's bottom edge to the ring's top: small, so the ring is whole after a short pull.
    static let gapBelowPage: CGFloat = 18
    static let pullText = "Keep pulling to add a page"
    static let releaseText = "Let go to add a page"
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let disc = CAShapeLayer()
    private let glyph = UIImageView()
    private let label = UILabel()

    var progress: CGFloat = 0 {
        didSet {
            let p = min(1, max(0, progress))
            guard p != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.strokeEnd = p
            CATransaction.commit()
            accessibilityValue = isArmed ? Self.releaseText : "\(Int((p * 100).rounded())) percent"
        }
    }

    var isArmed = false {
        didSet {
            guard isArmed != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            disc.isHidden = !isArmed
            CATransaction.commit()
            label.text = isArmed ? Self.releaseText : Self.pullText
            accessibilityValue = isArmed ? Self.releaseText : nil
            updateColors()
            // The visible state change: the disc pops in (and back out when the pull eases off).
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = isArmed ? 0.82 : 1.08
            pop.toValue = 1
            pop.damping = 14
            pop.stiffness = 420
            pop.mass = 1
            pop.duration = min(pop.settlingDuration, 0.35)
            disc.add(pop, forKey: "pop")
            glyph.layer.add(pop, forKey: "pop")
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityIdentifier = "editor.pullToAdd"
        isAccessibilityElement = true
        accessibilityLabel = "Add Page"
        for l in [track, arc] {
            l.fillColor = nil
            l.lineWidth = Self.lineWidth
            l.lineCap = .round
            layer.addSublayer(l)
        }
        arc.strokeEnd = 0
        disc.isHidden = true
        layer.addSublayer(disc)
        glyph.image = NibIcon.image("addPage", pointSize: 20)?.withRenderingMode(.alwaysTemplate)
        glyph.contentMode = .center
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textAlignment = .center
        label.text = Self.pullText
        label.adjustsFontForContentSizeCategory = false
        for v in [glyph, label] { addSubview(v) }
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.updateColors()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateColors() {
        let t = traitCollection
        let accent = NibPalette.accent.resolvedColor(with: t).cgColor
        track.strokeColor = UIColor.tertiaryLabel.resolvedColor(with: t).cgColor
        arc.strokeColor = accent
        disc.fillColor = accent
        glyph.tintColor = isArmed ? .white : .secondaryLabel
        label.textColor = isArmed ? NibPalette.accentText : .secondaryLabel
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let centre = CGPoint(x: bounds.midX, y: Self.ring / 2)
        let r = (Self.ring - Self.lineWidth) / 2
        let path = UIBezierPath(arcCenter: .zero, radius: r, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        let discPath = UIBezierPath(ovalIn: CGRect(x: -Self.ring / 2, y: -Self.ring / 2, width: Self.ring, height: Self.ring))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [track, arc, disc] {
            l.bounds = CGRect(x: -Self.ring / 2, y: -Self.ring / 2, width: Self.ring, height: Self.ring)
            l.position = centre
        }
        track.path = path.cgPath
        arc.path = path.cgPath
        disc.path = discPath.cgPath
        CATransaction.commit()
        glyph.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        glyph.center = centre
        label.frame = CGRect(x: 0, y: Self.ring + 8, width: bounds.width, height: 18)
    }
}

/// Runs `step(progress)` once per display frame for `duration` on `NibMotion.zoomCurve`, then
/// `completion`. Used where every frame must reach the layout callbacks (the snap zoom: the engine's ink
/// is drawn for each frame's camera, not stretched by a Core Animation animation).
@MainActor
final class FrameAnimator {
    private var link: CADisplayLink?
    private var clock = FrameClock(duration: 0)
    private var step: ((Double) -> Void)?
    private var completion: (() -> Void)?

    var isRunning: Bool { link != nil }

    /// Progress clock (`-zoomAnimClock now|target`, default `target`): `target` takes each frame's
    /// progress at the time it will be on screen (`targetTimestamp`), counted from the first frame's, so
    /// every frame moves by the same amount whatever the callback's jitter; `now` is the time of the
    /// callback, the older behaviour.
    static let usesTargetClock: Bool = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-zoomAnimClock"), i + 1 < a.count { return a[i + 1] != "now" }
        return true
    }()

    /// Pacing of the last run (test hook `zanim=`): frames, refreshes missed between frames (a gap over
    /// 1.5 periods), the largest gap, and the step's main-thread cost p50 / max (ms).
    private(set) static var lastSummary = "-"
    private var ticks = 0, missed = 0, maxGap = 0.0, lastStamp = 0.0
    private var costs: [Double] = []

    func run(duration: TimeInterval, curve: NibMotion.UnitCurve = NibMotion.zoomCurve, step: @escaping (Double) -> Void,
             completion: (() -> Void)? = nil) {
        finish()
        clock = FrameClock(duration: duration)
        self.step = { step(curve.value(at: $0)) }
        self.completion = completion
        ticks = 0; missed = 0; maxGap = 0; lastStamp = 0
        costs.removeAll(keepingCapacity: true)
        let link = EnergyRegistry.displayLink("pageMotion", target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let x = Self.usesTargetClock
            ? clock.progress(at: link.targetTimestamp, lead: link.duration)
            : clock.progress(at: CACurrentMediaTime(), lead: 0)
        let period = link.targetTimestamp - link.timestamp
        if lastStamp > 0 {
            let gap = link.timestamp - lastStamp
            maxGap = max(maxGap, gap)
            if period > 0, gap > 1.5 * period { missed += 1 }
        }
        lastStamp = link.timestamp
        ticks += 1
        let t0 = CACurrentMediaTime()
        step?(x)
        costs.append((CACurrentMediaTime() - t0) * 1000)
        if x >= 1 { finish() }
    }

    private func noteSummary() {
        guard ticks > 0 else { return }
        let c = costs.sorted()
        Self.lastSummary = String(format: "%d/%d/%.1f/%.2f/%.2f", ticks, missed, maxGap * 1000, c[c.count / 2], c.last ?? 0)
    }

    /// Stops where it is (a pinch took over); no completion.
    func cancel() {
        noteSummary()
        link?.invalidate()
        link = nil
        step = nil
        completion = nil
    }

    /// Jumps to the end (a new animation, or the owner goes away).
    func finish() {
        guard link != nil else { return }
        noteSummary()
        link?.invalidate()
        link = nil
        step?(1)
        step = nil
        let done = completion
        completion = nil
        done?()
    }

    private final class Ticker: NSObject {
        weak var owner: FrameAnimator?
        init(_ owner: FrameAnimator) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { owner?.tick(link) } }
    }
}
