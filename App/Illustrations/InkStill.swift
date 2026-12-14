import SwiftUI
import UIKit
import NibInk
import NibInkFile
import NibStroke

/// A Line and wash drawing (`<asset>.nibink` in the app bundle) as a still picture: every
/// illustration outside onboarding.
///
/// The cheapest correct way: one bitmap per drawing, pixel size and appearance, drawn once off the main thread through
/// the same renderer as the onboarding animation and the authoring tool's previews (`LineWashRender`), kept in a shared
/// cache, and shown as the contents of one layer. No Metal view, no display link, nothing per frame; a second view of
/// the same drawing at the same size takes the cached bitmap at once.
///
/// - The drawing is aspect-fitted and centred in the bounds, `inset` points inside every edge.
/// - Light and dark: the bitmap follows the view's appearance (and redraws when it changes).
/// - VoiceOver: one image element with `accessibilityLabel`; an empty label hides it (a decorative picture).
@MainActor
final class InkStillView: UIView {
    var asset: String { didSet { if asset != oldValue { setNeedsRender() } } }
    var inset: CGFloat { didSet { if inset != oldValue { setNeedsLayout() } } }
    private let picture = CALayer()
    private var shownKey: InkStillCache.Key?
    private var work: Task<Void, Never>?

    init(asset: String, inset: CGFloat = 0, accessibilityLabel: String) {
        self.asset = asset
        self.inset = inset
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = nil
        isUserInteractionEnabled = false
        picture.actions = InkSurfaceView.noActions
        picture.contentsGravity = .resize
        layer.addSublayer(picture)
        self.accessibilityLabel = accessibilityLabel
        isAccessibilityElement = !accessibilityLabel.isEmpty
        accessibilityTraits = .image
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: InkStillView, _) in v.setNeedsRender() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func setNeedsRender() {
        shownKey = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let drawing = InkStillCache.drawing(asset) else {
            picture.contents = nil
            return
        }
        let room = bounds.insetBy(dx: inset, dy: inset)
        guard room.width > 0, room.height > 0, drawing.size.width > 0, drawing.size.height > 0 else {
            picture.contents = nil
            return
        }
        let k = min(room.width / drawing.size.width, room.height / drawing.size.height)
        let fitted = CGSize(width: drawing.size.width * k, height: drawing.size.height * k)
        let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        let origin = CGPoint(x: ((room.midX - fitted.width / 2) * scale).rounded() / scale,
                             y: ((room.midY - fitted.height / 2) * scale).rounded() / scale)
        picture.frame = CGRect(origin: origin, size: fitted)
        let key = InkStillCache.Key(asset: asset, width: Int((fitted.width * scale).rounded()),
                                    height: Int((fitted.height * scale).rounded()),
                                    dark: traitCollection.userInterfaceStyle == .dark)
        guard key != shownKey else { return }
        shownKey = key
        if let image = InkStillCache.image(key) {
            picture.contents = image
            return
        }
        work?.cancel()
        work = Task { [weak self] in
            let image = await InkStillCache.render(key, drawing: drawing)
            guard let self, !Task.isCancelled, self.shownKey == key else { return }
            self.picture.contents = image
        }
    }
}

/// The drawings and bitmaps shared by every `InkStillView`.
@MainActor
enum InkStillCache {
    struct Key: Hashable, Sendable {
        let asset: String
        let width: Int
        let height: Int
        let dark: Bool
    }

    /// A decoded drawing in Line and wash order with its two palettes.
    struct Drawing: Sendable {
        let strokes: [EngineStroke]
        let size: CGSize
        let light: [InkColor]
        let dark: [InkColor]
        let slots: [Int]
    }

    private static var drawings: [String: Drawing] = [:]
    private static let images: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        // About 24 MB of bitmaps (a full-width drawing on a 2x iPad is about 4 MB).
        c.totalCostLimit = 24 << 20
        return c
    }()
    private static var running: [Key: Task<CGImage?, Never>] = [:]
    /// DEBUG: the last bitmap's size and render time (the debug scene shows it).
    static var lastRender = ""

    /// The drawing (decoded once; a few KB).
    static func drawing(_ asset: String) -> Drawing? {
        if let d = drawings[asset] { return d }
        guard let data = InkAnimationView.data(for: asset), let t = try? InkTimeline(nibInk: data) else { return nil }
        let strokes = t.entries.map(\.stroke)
        let p = LineWashStyle.palette(for: LineWashStyle.distinctColors(strokes))
        let d = Drawing(strokes: strokes, size: t.size, light: p.light, dark: p.dark, slots: t.entries.map(\.colorSlot))
        drawings[asset] = d
        return d
    }

    static func image(_ key: Key) -> CGImage? { images.object(forKey: name(key)) }

    /// Draws the bitmap off the main thread (once per key; views asking meanwhile wait for the same work).
    static func render(_ key: Key, drawing d: Drawing) async -> CGImage? {
        if let image = image(key) { return image }
        if let task = running[key] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            #if DEBUG
            let t0 = CFAbsoluteTimeGetCurrent()
            #endif
            let inks = key.dark ? d.dark : d.light
            var strokes = d.strokes
            for i in strokes.indices where d.slots[i] < inks.count { strokes[i].color = inks[d.slots[i]] }
            let scale = CGFloat(key.width) / max(d.size.width, 1)
            let image = LineWashRender.image(of: strokes, rect: CGRect(origin: .zero, size: d.size), scale: scale)
            #if DEBUG
            let line = String(format: "still %dx%d px rendered in %.1f ms", key.width, key.height,
                              (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            print("NIBINKSTILL \(key.asset) \(key.dark ? "dark" : "light") \(line)")
            await MainActor.run { InkStillCache.lastRender = line }
            #endif
            return image
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { images.setObject(image, forKey: name(key), cost: image.bytesPerRow * image.height) }
        return image
    }

    private static func name(_ k: Key) -> NSString { "\(k.asset)|\(k.width)x\(k.height)|\(k.dark ? "d" : "l")" as NSString }
}

/// `InkStillView` for SwiftUI. Size it from layout (`.frame`); it has no size of its own.
struct InkStill: UIViewRepresentable {
    var asset: String
    var inset: CGFloat = 0
    var accessibilityLabel: String

    init(_ asset: String, inset: CGFloat = 0, accessibilityLabel: String) {
        self.asset = asset
        self.inset = inset
        self.accessibilityLabel = accessibilityLabel
    }

    func makeUIView(context: Context) -> InkStillView {
        let v = InkStillView(asset: asset, inset: inset, accessibilityLabel: accessibilityLabel)
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateUIView(_ v: InkStillView, context: Context) {
        v.asset = asset
        v.inset = inset
        v.accessibilityLabel = accessibilityLabel
        v.isAccessibilityElement = !accessibilityLabel.isEmpty
    }
}

extension OnboardingPalette {
    /// The Line and wash colours (`LineWashStyle`) for a drawing, slot by slot, light and dark: what every Line and
    /// wash drawing passes to `InkAnimation`. The standard palette would recolour its washes as pens.
    @MainActor static func lineWash(_ asset: String) -> OnboardingPalette {
        guard let d = InkStillCache.drawing(asset) else { return .standard }
        return OnboardingPalette(light: d.light, dark: d.dark)
    }
}
