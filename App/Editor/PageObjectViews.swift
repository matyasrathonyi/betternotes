import UIKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import NibFormat
import NibEditing
import NibRender

/// Text box attributes between the stored model (`TextObject`, page points) and UIKit, at a scale
/// (the page stack's baked zoom), so text is laid out and rasterised at its real on-screen size.
/// Nonisolated: thumbnails and the PDF export draw text off the main thread.
nonisolated enum TextAttributes {
    /// The stored font family (`modern`, `classic`, `technical`), kept on the attributed string so a
    /// round trip does not have to guess it back from a `UIFont`.
    static let familyKey = NSAttributedString.Key("nib.fontFamily")
    /// Run keys v0 does not edit (highlight, link, unknown keys), carried through an edit.
    static let runExtrasKey = NSAttributedString.Key("nib.runExtras")
    /// The stored paragraph attributes of the paragraph a character belongs to.
    static let paragraphKey = NSAttributedString.Key("nib.paragraph")

    /// Boxes a Swift value for an attributed string. Equal payloads compare equal, so UIKit merges
    /// attribute runs the same way the stored runs merge.
    final class Carried<Value: Hashable & Sendable>: NSObject, @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
        override func isEqual(_ object: Any?) -> Bool { (object as? Carried<Value>)?.value == value }
        override var hash: Int { value.hashValue }
    }

    struct RunExtras: Hashable, Sendable {
        var highlight: RGBA?
        var link: TextLink?
        var extra: JSONObject
        var isEmpty: Bool { highlight == nil && link == nil && extra.isEmpty }
    }

    /// The three built-in families (`modern`, `classic`, `technical`), `system`, or the family name of
    /// an installed font (`More Fonts...`); a family this device does not have falls back to Modern.
    static func font(family: String, size: CGFloat, bold: Bool, italic: Bool) -> UIFont {
        var desc = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular).fontDescriptor
        switch family {
        case "classic": desc = desc.withDesign(.serif) ?? desc
        case "technical": desc = desc.withDesign(.monospaced) ?? desc
        case "modern", "system", "": break
        default:
            if UIFont.familyNames.contains(family) {
                let custom = UIFontDescriptor(fontAttributes: [.family: family])
                desc = bold ? (custom.withSymbolicTraits(.traitBold) ?? custom) : custom
            }
        }
        if italic, let d = desc.withSymbolicTraits(desc.symbolicTraits.union(.traitItalic)) { desc = d }
        return UIFont(descriptor: desc, size: size)
    }

    static func paragraph(_ align: TextAlign, lineSpacing: LineSpacing = .auto) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        if case .multiple(let m) = lineSpacing, m > 0 { p.lineHeightMultiple = CGFloat(m) }
        p.alignment = switch align {
        case .center: .center
        case .right: .right
        case .justified: .justified
        default: .left
        }
        return p
    }

    static func attributes(_ s: TextSpan, align: TextAlign, lineSpacing: LineSpacing = .auto,
                           scale: CGFloat) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: font(family: s.font, size: CGFloat(s.size) * scale, bold: s.bold, italic: s.italic),
            .foregroundColor: s.rgba.uiColor,
            .paragraphStyle: paragraph(align, lineSpacing: lineSpacing),
            familyKey: s.font,
        ]
        if s.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if s.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let extras = RunExtras(highlight: s.highlight, link: s.link, extra: s.extra)
        if !extras.isEmpty { a[runExtrasKey] = Carried(extras) }
        if let h = s.highlight { a[.backgroundColor] = h.uiColor }
        return a
    }

    /// Typing attributes for an empty box or the end of the text.
    static func typing(_ style: TextStyle, bold: Bool = false, italic: Bool = false, underline: Bool = false,
                       strike: Bool = false, scale: CGFloat) -> [NSAttributedString.Key: Any] {
        attributes(TextSpan(start: 0, length: 0, bold: bold, italic: italic, underline: underline, strike: strike,
                            size: style.size, rgba: style.rgba, font: style.font),
                   align: style.align, lineSpacing: style.lineSpacing, scale: scale)
    }

    static func attributed(_ t: TextObject, scale: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString(string: t.text, attributes: typing(t.style, scale: scale))
        for s in TextRuns.spans(of: t) {
            let r = NSRange(location: s.start, length: s.length)
            guard NSMaxRange(r) <= out.length else { continue }
            out.setAttributes(attributes(s, align: t.style.align, lineSpacing: t.style.lineSpacing, scale: scale), range: r)
        }
        let units = Array(t.text.utf16)
        for (range, look) in TextParagraphs.looks(t.paragraphs, text: t.text) {
            guard let look, range.upperBound <= out.length else { continue }
            let ns = NSRange(location: range.lowerBound, length: range.count)
            out.addAttribute(paragraphKey, value: Carried(look), range: ns)
            // A list item wraps under its text, not under its marker.
            if let list = look.list, range.count > 0 {
                var end = range.upperBound
                if end > range.lowerBound, [0x0A, 0x0D, 0x2028, 0x2029].contains(units[end - 1]) { end -= 1 }
                let para = String(decoding: units[range.lowerBound..<end], as: UTF16.self)
                let prefix = TextLists.prefixLength(para, list: list)
                guard prefix > 0 else { continue }
                let width = out.attributedSubstring(from: NSRange(location: range.lowerBound, length: prefix)).size().width
                let p = (paragraph(t.style.align, lineSpacing: t.style.lineSpacing).mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                p.headIndent = ceil(width)
                p.tabStops = (1...TextLists.maxIndent).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 24 * scale) }
                p.defaultTabInterval = 24 * scale
                out.addAttribute(.paragraphStyle, value: p, range: ns)
            }
        }
        return out
    }

    /// Links show in blue.
    static let linkColor = UIColor(red: 0.04, green: 0.47, blue: 0.95, alpha: 1)

    /// The link under page point `p` in text box `t`, laid out as `drawText` lays it out.
    static func link(in t: TextObject, at p: CGPoint) -> TextLink? {
        let a = attributed(t, scale: 1)
        let pad = t.style.padding
        let size = CGSize(width: max(1, t.header.frame.w - 2 * pad), height: .greatestFiniteMagnitude)
        let storage = NSTextStorage(attributedString: a)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: size)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let q = CGPoint(x: p.x - t.header.frame.x - pad, y: p.y - t.header.frame.y - pad)
        var fraction: CGFloat = 0
        let glyph = layout.glyphIndex(for: q, in: container, fractionOfDistanceThroughGlyph: &fraction)
        guard layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).insetBy(dx: -4, dy: -4).contains(q) else { return nil }
        let k = layout.characterIndexForGlyph(at: glyph)
        guard k < a.length else { return nil }
        return (a.attribute(runExtrasKey, at: k, effectiveRange: nil) as? Carried<RunExtras>)?.value.link
    }

    /// The stored paragraph runs of an edited string.
    static func paragraphs(of a: NSAttributedString) -> [ParagraphRun] {
        TextParagraphs.runs(text: a.string) { i in
            guard i < a.length else { return nil }
            return (a.attribute(paragraphKey, at: i, effectiveRange: nil) as? Carried<ParagraphRun>)?.value
        }
    }

    /// Spans of an edited string, sizes divided back to page points (rounded to 0.5 pt), colours
    /// snapped to the box colour when they are the same to 8 bits.
    static func spans(of a: NSAttributedString, scale: CGFloat, style: TextStyle) -> [TextSpan] {
        var out: [TextSpan] = []
        a.enumerateAttributes(in: NSRange(location: 0, length: a.length)) { attrs, range, _ in
            let f = attrs[.font] as? UIFont
            let traits = f?.fontDescriptor.symbolicTraits ?? []
            let size = f.map { (Double($0.pointSize / scale) * 2).rounded() / 2 } ?? style.size
            var rgba = (attrs[.foregroundColor] as? UIColor).map { RGBA($0) } ?? style.rgba
            if rgba.hex == style.rgba.hex || close(rgba, style.rgba) { rgba = style.rgba }
            let extras = (attrs[runExtrasKey] as? Carried<RunExtras>)?.value
            out.append(TextSpan(start: range.location, length: range.length,
                                bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic),
                                underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                                strike: (attrs[.strikethroughStyle] as? Int ?? 0) != 0,
                                size: size, rgba: rgba,
                                font: attrs[familyKey] as? String ?? style.font,
                                highlight: extras?.highlight, link: extras?.link, extra: extras?.extra ?? [:]))
        }
        return out
    }

    static func close(_ a: RGBA, _ b: RGBA) -> Bool {
        guard let x = a.components, let y = b.components else { return false }
        let e = 1.5 / 255
        return abs(x.red - y.red) < e && abs(x.green - y.green) < e && abs(x.blue - y.blue) < e
            && abs(x.alpha - y.alpha) < e
    }

    /// Size of laid-out text (no padding), in the string's own units.
    static func size(of a: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        guard a.length > 0 else { return .zero }
        let r = a.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }
}

/// A text object when not editing: draws its attributed string, scaled, in `draw(_:)`.
final class TextObjectView: UIView {
    private(set) var object: TextObject
    private var scale: CGFloat = 1

    init(_ object: TextObject) {
        self.object = object
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        // Paper is light: keep text colours as stored in dark mode.
        overrideUserInterfaceStyle = .light
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ object: TextObject, scale: CGFloat) {
        guard object != self.object || scale != self.scale else { return }
        self.object = object
        self.scale = scale
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        Self.draw(object, in: ctx, origin: .zero, scale: scale)
    }

    /// Draws `t` with its frame's top-left at `origin` (in the context's units, page points times
    /// `scale`). Shared by the view, thumbnails and the PDF export.
    nonisolated static func draw(_ t: TextObject, in ctx: CGContext, origin: CGPoint, scale: CGFloat) {
        PageObjectsRenderer.drawText(t, in: ctx, origin: origin, scale: scale)
    }
}

/// Draws page objects outside of views (page thumbnails, the PDF export), off the main thread.
nonisolated enum PageObjectsRenderer {
    /// Draws `t` with its frame's top-left at `origin` (in the context's units, page points times `scale`).
    /// The text is laid out in page points and the context is scaled, so line breaks are the same at
    /// every zoom and match `TextAttributes.pageSize` (font metrics and tracking are not linear in
    /// the point size, so laying out at `size * scale` wrapped differently per zoom).
    static func drawText(_ t: TextObject, in ctx: CGContext, origin: CGPoint, scale: CGFloat) {
        if t.sticky?.collapsed == true {
            // A collapsed note draws as its icon.
            let side = StickyNote.iconSide * scale
            StickyIcon.draw(t.style.background ?? StickyNotes.defaultColor, in: ctx, rect: CGRect(x: origin.x, y: origin.y, width: side, height: side))
            return
        }
        let s = t.style
        let box = CGRect(x: 0, y: 0, width: t.header.frame.w, height: t.header.frame.h)
        UIGraphicsPushContext(ctx)
        ctx.saveGState()
        defer {
            ctx.restoreGState()
            UIGraphicsPopContext()
        }
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: scale, y: scale)
        drawBox(s, in: ctx, box: box)
        let text = TextAttributes.attributed(t, scale: 1)
        text.draw(with: textRect(box, padding: s.padding), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    /// Where a box's text is drawn: in from its edges by the padding, except at the bottom, where it runs to the box's
    /// edge. `NSAttributedString.draw(with:)` clips the glyphs at the rect's bottom, so a box only a little taller than
    /// its text (a template label is 1.6 times its size high, with 6 pt padding) lost the tails of its last line's
    /// descenders (a "y" was cut off). The text still starts the padding in from the top, and
    /// what overflows a fixed-height box is still cut at the box's own edge.
    static func textRect(_ box: CGRect, padding p: CGFloat) -> CGRect {
        #if DEBUG
        if oldTextRect { return box.insetBy(dx: p, dy: p) }
        #endif
        return CGRect(x: box.minX + p, y: box.minY + p, width: max(0, box.width - 2 * p), height: max(0, box.height - p))
    }

    #if DEBUG
    /// `-NibTextRectOld`: the old rect (padding in from the bottom too), for the before half of the clip check.
    static let oldTextRect = ProcessInfo.processInfo.arguments.contains("-NibTextRectOld")
    #endif

    /// Text inside a shape: laid out in page points in the frame, centred vertically.
    static func drawLabel(_ shape: ShapeObject, in ctx: CGContext, rect: CGRect, scale: CGFloat) {
        guard let label = shape.label, !label.text.isEmpty, scale > 0 else { return }
        let t = TextObject(header: shape.header, text: label.text, style: label.style, runs: label.runs, paragraphs: label.paragraphs)
        let a = TextAttributes.attributed(t, scale: 1)
        let pad = label.style.padding
        let w = max(1, shape.header.frame.w - 2 * pad)
        let h = TextAttributes.size(of: a, maxWidth: w).height
        UIGraphicsPushContext(ctx)
        ctx.saveGState()
        defer {
            ctx.restoreGState()
            UIGraphicsPopContext()
        }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: scale, y: scale)
        let top = max(pad, (shape.header.frame.h - h) / 2)
        a.draw(with: CGRect(x: pad, y: top, width: w, height: max(h, shape.header.frame.h - top)),
               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    /// Items for an export: sticky notes are left out unless `includeStickyNotes`.
    static func exportable(_ items: [(item: PageItem, aboveInk: Bool)], includeStickyNotes: Bool) -> [(item: PageItem, aboveInk: Bool)] {
        includeStickyNotes ? items : items.filter { if case .text(let t) = $0.item { !t.isSticky } else { true } }
    }

    /// The box look (Text Box Style): fill, rounded corners, hairline border, soft shadow.
    static func drawBox(_ s: TextStyle, in ctx: CGContext, box: CGRect) {
        guard s.background != nil || s.border != nil else { return }
        let path = CGPath(roundedRect: box, cornerWidth: min(s.cornerRadius, box.width / 2, box.height / 2),
                          cornerHeight: min(s.cornerRadius, box.width / 2, box.height / 2), transform: nil)
        if let bg = s.background {
            ctx.saveGState()
            if s.shadow { ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor(white: 0, alpha: 0.25).cgColor) }
            ctx.setFillColor(bg.uiColor.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }
        if let b = s.border, b.width > 0 {
            ctx.setStrokeColor(b.rgba.uiColor.cgColor)
            ctx.setLineWidth(b.width)
            ctx.addPath(CGPath(roundedRect: box.insetBy(dx: b.width / 2, dy: b.width / 2),
                               cornerWidth: max(0, min(s.cornerRadius, box.width / 2, box.height / 2) - b.width / 2),
                               cornerHeight: max(0, min(s.cornerRadius, box.width / 2, box.height / 2) - b.width / 2),
                               transform: nil))
            ctx.strokePath()
        }
    }

    /// Draws `items` back to front into `ctx` (a UIKit-flipped context), whose units are page points
    /// times `scale` with page point `offset` at the origin. Images are decoded at the size they are
    /// drawn; a missing asset is skipped.
    static func draw(_ items: [PageItem], in ctx: CGContext, scale: CGFloat, offset: CGPoint = .zero,
                     assetRoot: URL?) {
        for item in items {
            guard let h = PageObjectEditing.header(of: item) else { continue }
            let f = h.frame
            let r = CGRect(x: (f.x - offset.x) * scale, y: (f.y - offset.y) * scale, width: f.w * scale,
                           height: f.h * scale)
            ctx.saveGState()
            if h.rotation != 0 {
                ctx.translateBy(x: r.midX, y: r.midY)
                ctx.rotate(by: h.rotation)
                ctx.translateBy(x: -r.midX, y: -r.midY)
            }
            if h.opacity < 1 { ctx.setAlpha(max(0, h.opacity)) }
            switch item {
            case .text(let t):
                drawText(t, in: ctx, origin: r.origin, scale: scale)
            case .shape(let shape):
                ShapeGeometry.draw(shape, in: ctx, rect: r, scale: scale)
                drawLabel(shape, in: ctx, rect: r, scale: scale)
            case .image(let im):
                if let root = assetRoot, VectorImage.isVector(ext: (im.asset as NSString).pathExtension) {
                    // A vector sticker draws as paths (sharp in thumbnails and PDF export).
                    VectorImage.draw(root.appending(path: im.asset), page: im.pdfPage, in: ctx, rect: r,
                                     crop: im.crop.map { CGRect($0) })
                } else if let root = assetRoot,
                   // An animated GIF draws its first frame here (thumbnails, PDF export).
                   var cg = ImageCache.decode(root.appending(path: im.asset),
                                              maxPixels: max(16, Int(max(r.width, r.height).rounded(.up)))) {
                    if let c = im.crop {
                        let w = CGFloat(cg.width), hh = CGFloat(cg.height)
                        cg = cg.cropping(to: CGRect(x: c.x * w, y: c.y * hh, width: c.w * w, height: c.h * hh)) ?? cg
                    }
                    UIGraphicsPushContext(ctx)
                    UIImage(cgImage: cg).draw(in: r)
                    UIGraphicsPopContext()
                }
            default:
                break
            }
            ctx.restoreGState()
        }
    }
}

/// An image object: a layer whose contents is the decoded, downsampled asset.
final class ImageObjectView: UIView {
    private(set) var object: ImageObject
    private var assetRoot: URL?
    private var bucket = 0
    private var loadTask: Task<Void, Never>?

    init(_ object: ImageObject) {
        self.object = object
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        backgroundColor = UIColor(white: 0.9, alpha: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ object: ImageObject, scale: CGFloat, assetRoot: URL?) {
        let assetChanged = object.asset != self.object.asset || object.page != self.object.page || assetRoot != self.assetRoot
        if assetChanged { GIFPlayback.detach(self) }
        self.object = object
        self.assetRoot = assetRoot
        if let crop = object.crop {
            layer.contentsRect = CGRect(x: crop.x, y: crop.y, width: crop.w, height: crop.h)
        } else {
            layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let screen = window?.screen.scale ?? 2
        let needed = Int(max(object.header.frame.w, object.header.frame.h) * scale * screen)
        let next = ImageCache.bucket(for: needed)
        if assetChanged { bucket = 0 }
        // Decode again only when a bigger image is needed (a zoom in), never for a zoom out.
        guard next > bucket, let root = assetRoot else { return }
        bucket = next
        let url = root.appending(path: object.asset)
        let page = object.pdfPage
        if VectorImage.isVector(ext: url.pathExtension) == false, url.pathExtension.lowercased() == "gif" {
            GIFPlayback.attach(self, url: url)
        }
        if let cached = ImageCache.shared.image(url, bucket: next, page: page) {
            show(cached)
            return
        }
        // A vector sticker renders in a few milliseconds; drawn now it shows in the same frame
        // as its placement instead of as a grey square until a background decode lands.
        if VectorImage.isVector(ext: url.pathExtension), let image = ImageCache.shared.loadNow(url, bucket: next, page: page) {
            loadTask?.cancel()
            show(image)
            return
        }
        loadTask?.cancel()
        ImageLoads.started()
        loadTask = Task { [weak self] in
            let image = await ImageCache.shared.load(url, bucket: next, page: page)
            defer { ImageLoads.finished() }
            guard let self, !Task.isCancelled, let image else { return }
            self.show(image)
        }
    }

    private func show(_ image: CGImage) {
        // A playing GIF owns the contents; its frames replace this still.
        guard !GIFPlayback.isPlaying(self) else { return }
        layer.contents = image
        backgroundColor = .clear
    }

    /// One frame of a playing GIF.
    func showFrame(_ image: CGImage) {
        layer.contents = image
        backgroundColor = .clear
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Off screen (page scrolled away, view removed): the animation stops and frees its frame.
        GIFPlayback.visibilityChanged(self)
    }
}

/// Animated GIF image objects in the editor (phase 4b). ImageIO's `CGAnimateImageAtURLWithBlock` decodes one frame
/// at a time on its own timing, so memory stays at about one frame per playing image. Which GIFs play follows
/// `GIFPlaybackPlan`: on screen only (pages kept beside the visible one stay still), at most `maxPlaying`, none with
/// Reduce Motion; checked on attach, on window changes and twice a second while any GIF is shown. GIFs over
/// `maxPixels` per frame stay still. Thumbnails and PDF export always draw the first frame.
@MainActor
enum GIFPlayback {
    static let maxPlaying = 6
    static let maxPixels = 4_000_000

    private final class Player {
        weak var view: ImageObjectView?
        var stop = false
        init(view: ImageObjectView) { self.view = view }
    }

    private struct Wanted {
        var id: ObjectIdentifier
        weak var view: ImageObjectView?
        var url: URL
    }

    private static var players: [ObjectIdentifier: Player] = [:]
    private static var wanted: [Wanted] = []
    private static var timer: Timer?
    private static var observing = false

    static func isPlaying(_ v: ImageObjectView) -> Bool { players[ObjectIdentifier(v)] != nil }

    #if DEBUG
    /// Test hooks: GIFs wanted and playing.
    static var debugCounts: (wanted: Int, playing: Int) { (wanted.count, players.count) }
    #endif

    /// `v` shows an animated GIF at `url`: it plays while on screen.
    static func attach(_ v: ImageObjectView, url: URL) {
        let id = ObjectIdentifier(v)
        if let i = wanted.firstIndex(where: { $0.id == id }) {
            guard wanted[i].url != url else { return }
            halt(id)
            wanted.remove(at: i)
        }
        wanted.append(Wanted(id: id, view: v, url: url))
        observe()
        update()
    }

    /// `v` no longer shows a GIF (another asset, or the view was removed).
    static func detach(_ v: ImageObjectView) {
        let id = ObjectIdentifier(v)
        halt(id)
        wanted.removeAll { $0.id == id }
        update()
    }

    static func visibilityChanged(_ v: ImageObjectView) {
        guard wanted.contains(where: { $0.id == ObjectIdentifier(v) }) else { return }
        update()
    }

    /// On screen: in a window, not hidden or transparent up the tree, and its frame meets the window's bounds.
    static func isOnScreen(_ v: UIView) -> Bool {
        guard let window = v.window else { return false }
        var u: UIView? = v
        while let x = u {
            if x.isHidden || x.alpha < 0.01 { return false }
            u = x.superview
        }
        return window.bounds.intersects(v.convert(v.bounds, to: window))
    }

    /// Applies `GIFPlaybackPlan` to the GIFs shown now.
    static func update() {
        let candidates = wanted.map { w in
            GIFPlaybackPlan.Candidate(id: w.id, alive: w.view != nil, visible: w.view.map(isOnScreen) ?? false)
        }
        let change = GIFPlaybackPlan.next(wanted: candidates, playing: Set(players.keys), cap: maxPlaying,
                                          reduceMotion: UIAccessibility.isReduceMotionEnabled)
        for id in change.stop { halt(id) }
        for id in change.forget { halt(id) }
        wanted.removeAll { w in change.forget.contains(w.id) }
        for id in change.start {
            guard let w = wanted.first(where: { $0.id == id }), let v = w.view else { continue }
            start(v, url: w.url)
        }
        if wanted.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            // Scrolling moves views without telling them: a light check twice a second starts and stops GIFs.
            let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { update() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private static func halt(_ id: ObjectIdentifier) {
        players[id]?.stop = true
        players[id] = nil
    }

    private static func start(_ v: ImageObjectView, url: URL) {
        let id = ObjectIdentifier(v)
        guard players[id] == nil, let src = LockedAssets.imageSource(at: url), CGImageSourceGetCount(src) > 1,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w * h <= maxPixels else { return }
        let player = Player(view: v)
        players[id] = player
        let frame: CGImageSourceAnimationBlock = { [weak player] _, image, stop in
            // ImageIO calls back on the main queue.
            MainActor.assumeIsolated {
                guard let player, !player.stop, let view = player.view else { stop.pointee = true; return }
                view.showFrame(image)
            }
        }
        // A locked notebook's file is read through its unlocked session (as every other asset).
        let status: OSStatus
        if PackageFiles.isLocked(url) {
            guard let data = try? PackageFiles.read(url) else { halt(id); return }
            status = CGAnimateImageDataWithBlock(data as CFData, nil, frame)
        } else {
            status = CGAnimateImageAtURLWithBlock(url as CFURL, nil, frame)
        }
        if status != noErr { halt(id) }
    }

    private static func observe() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        }
    }
}

/// Decoded tape pattern images by file (small tiles), for the strip views, thumbnails and export.
nonisolated enum TapePatternCache {
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 32
        return c
    }()

    static func image(_ url: URL) -> CGImage? {
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = ImageCache.decode(url, maxPixels: 1024) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Image objects waiting for a background decode. An open, new notebook or tab switch that starts any also waits
/// for its `images` mark (the last of them shown), so its field `perf` event ends at the final picture.
@MainActor
enum ImageLoads {
    private static var pending = 0

    static func started() {
        pending += 1
        if let action = FieldPerf.action, ["open", "create", "tabSwitch"].contains(action) {
            FieldPerf.expect(["images"])
            FieldPerf.add("imageLoads")
        }
    }

    static func finished() {
        pending = max(0, pending - 1)
        if pending == 0 { FieldPerf.mark("images") }
    }
}

/// Decoded images by asset URL and pixel bucket (256 px steps), decoded off the main thread with
/// `CGImageSourceCreateThumbnailAtIndex` (EXIF orientation applied).
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    /// NSCache is thread safe; background decodes (`preloadStored`) put their results in directly.
    nonisolated(unsafe) private let cache = NSCache<NSString, CGImage>()
    /// `preloadStored`: the end of this main-loop turn's wait for stored copies.
    private var turnDeadline: CFTimeInterval?
    /// Longest one main-loop turn waits for stored copies (an open builds its first pages in one turn).
    static let firstFrameBudget: CFTimeInterval = 0.04

    init() { cache.countLimit = 80 }

    static func bucket(for pixels: Int) -> Int { max(256, ((pixels + 255) / 256) * 256) }

    nonisolated private static func key(_ url: URL, _ bucket: Int, _ page: Int) -> NSString { "\(url.path)#\(bucket)#\(page)" as NSString }

    func image(_ url: URL, bucket: Int, page: Int = 1) -> CGImage? { cache.object(forKey: Self.key(url, bucket, page)) }

    nonisolated private func anyThreadImage(_ url: URL, bucket: Int, page: Int) -> CGImage? {
        cache.object(forKey: Self.key(url, bucket, page))
    }

    nonisolated private func anyThreadPut(_ image: CGImage, _ url: URL, bucket: Int, page: Int) {
        cache.setObject(image, forKey: Self.key(url, bucket, page))
    }

    /// Decodes on the calling thread (small vector assets only).
    func loadNow(_ url: URL, bucket: Int, page: Int = 1) -> CGImage? {
        let image = Self.decode(url, maxPixels: bucket, page: page)
        if let image { cache.setObject(image, forKey: Self.key(url, bucket, page)) }
        return image
    }

    /// The editor's path: the stored downsampled copy (`ImageBitmapStore`) when there is one, otherwise the asset
    /// decoded, and that result stored for the next open.
    func load(_ url: URL, bucket: Int, page: Int = 1) async -> CGImage? {
        let image = await Task.detached(priority: .userInitiated) { [self] () -> CGImage? in
            // A stored copy decoded by `preloadStored` after its wait ended.
            if let hit = anyThreadImage(url, bucket: bucket, page: page) { return hit }
            if let stored = ImageBitmapStore.read(url, bucket: bucket, page: page) { return stored }
            guard let image = Self.decode(url, maxPixels: bucket, page: page) else { return nil }
            ImageBitmapStore.write(image, for: url, bucket: bucket, page: page)
            return image
        }.value
        if let image { cache.setObject(image, forKey: Self.key(url, bucket, page)) }
        return image
    }

    /// A page's new image views (an open, a page scrolled in): their stored copies decoded in parallel, and this
    /// main-loop turn waits for them up to `firstFrameBudget` in all, so the views show them in their first frame
    /// instead of a grey box. Copies not done by then land in the memory cache, where the views' own loads find them.
    /// Images without a stored copy load as before.
    func preloadStored(_ wanted: [(url: URL, bucket: Int, page: Int)]) {
        let todo = wanted.filter { image($0.url, bucket: $0.bucket, page: $0.page) == nil
            && ImageBitmapStore.has($0.url, bucket: $0.bucket, page: $0.page) }
        guard !todo.isEmpty else { return }
        let start = CACurrentMediaTime()
        if turnDeadline == nil {
            turnDeadline = start + Self.firstFrameBudget
            DispatchQueue.main.async { self.turnDeadline = nil }
        }
        let group = DispatchGroup()
        for item in todo {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async { [self] in
                if let image = ImageBitmapStore.read(item.url, bucket: item.bucket, page: item.page) {
                    anyThreadPut(image, item.url, bucket: item.bucket, page: item.page)
                }
                group.leave()
            }
        }
        let remaining = max(0, (turnDeadline ?? start) - start)
        let inTime = group.wait(timeout: .now() + remaining) == .success
        FieldPerf.add("imagesStored", Double(todo.count))
        FieldPerf.add("imagesStoredWaitMs", (CACurrentMediaTime() - start) * 1000)
        if !inTime { FieldPerf.add("imagesStoredLate") }
    }

    /// `page` (1-based) is the page of a PDF asset (format version 3); bitmaps decode their first frame.
    nonisolated static func decode(_ url: URL, maxPixels: Int, page: Int = 1) -> CGImage? {
        // A vector asset is drawn at the size asked for, so it is sharp at every zoom bucket.
        if VectorImage.isVector(ext: url.pathExtension) { return VectorImage.render(url, page: page, maxPixels: maxPixels) }
        guard let src = LockedAssets.imageSource(at: url) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Downsampled copies of image objects as the editor shows them, in `Caches/Nib/ImageBitmaps` (before
/// them, an image-heavy page showed grey boxes for about 250 ms while every asset decoded from its original,
/// a 12 MP photo or a large screenshot, on each open). One lossless PNG per asset, size bucket and PDF page, named
/// after the content-addressed asset file (`assets/<sha256>.<ext>`), so it can never belong to other bytes. Only
/// opaque bitmaps (a PNG round trip of them is exact), never vector assets, GIFs or assets of locked notebooks.
/// Capped at 200 MB (oldest files go first, down to 150 MB, checked once per launch after the first write); safe to
/// delete at any time. Stored notebooks and assets are never touched.
nonisolated enum ImageBitmapStore {
    static let limitBytes = 200 * 1024 * 1024
    static let trimBytes = 150 * 1024 * 1024
    private static let trimmed = Mutex(false)

    static let directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "Nib/ImageBitmaps", directoryHint: .isDirectory)

    static func file(_ asset: URL, bucket: Int, page: Int) -> URL? {
        let ext = asset.pathExtension.lowercased()
        let name = asset.deletingPathExtension().lastPathComponent
        guard ext != "gif", !VectorImage.isVector(ext: ext), name.count == 64,
              name.allSatisfy(\.isHexDigit), !PackageFiles.isLocked(asset) else { return nil }
        return directory.appending(path: "\(name).\(ext)-\(bucket)-\(page).png")
    }

    static func has(_ asset: URL, bucket: Int, page: Int) -> Bool {
        guard let url = file(asset, bucket: bucket, page: page) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func read(_ asset: URL, bucket: Int, page: Int) -> CGImage? {
        guard let url = file(asset, bucket: bucket, page: page),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Stores `image` off the calling thread (utility priority). Images with alpha are not stored.
    static func write(_ image: CGImage, for asset: URL, bucket: Int, page: Int) {
        guard [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
              let url = file(asset, bucket: bucket, page: page) else { return }
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let temp = directory.appending(path: ".\(UUID().uuidString).png")
            guard let dest = CGImageDestinationCreateWithURL(temp as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { return }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { try? fm.removeItem(at: temp); return }
            _ = try? fm.replaceItemAt(url, withItemAt: temp)
            try? fm.removeItem(at: temp)
            trimOnce()
        }
    }

    /// Once per launch: oldest files out until the store is under `trimBytes` when it grew past `limitBytes`.
    private static func trimOnce() {
        guard trimmed.withLock({ t in defer { t = true }; return !t }) else { return }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        let entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limitBytes else { return }
        for (url, size, _) in entries.sorted(by: { $0.2 < $1.2 }) where total > trimBytes {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}

/// The objects of one page on one side of the ink. Frame equals the slot's bounds; each object
/// view's frame is its page frame times the stack scale, so a bake re-renders text sharp.
final class ObjectsLayerView: UIView {
    private var views: [String: UIView] = [:]
    /// Objects being edited or dragged are shown elsewhere.
    var hiddenIDs = Set<String>() {
        didSet {
            for (id, v) in views {
                v.isHidden = hiddenIDs.contains(id)
                (v as? ShapeObjectView)?.hidesLabel = hiddenIDs.contains("label:" + id)
            }
        }
    }

    /// Tape strips revealed by a tap (30%) or being erased (0), set by `TapeController`.
    var alphaOverrides: [String: CGFloat] = [:] {
        didSet {
            guard alphaOverrides != oldValue else { return }
            for (id, v) in views {
                v.alpha = alphaOverrides[id] ?? baseAlpha[id] ?? v.alpha
                (v as? TapeObjectView)?.revealed = (alphaOverrides[id] ?? 1) < 1
            }
        }
    }
    private var baseAlpha: [String: CGFloat] = [:]
    /// The overlay that shows this layer's comment marks: the slot's own when not set (the board sets
    /// its overlay, which lives in the canvas).
    weak var markOverlay: SelectionOverlayView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func view(for id: String) -> UIView? { views[id] }

    /// The tape strips shown, back to front.
    var tapeIDs: [String] { subviews.compactMap { ($0 as? TapeObjectView)?.object.header.id } }

    /// `items` back to front.
    func update(_ items: [PageItem], scale: CGFloat, assetRoot: URL?) {
        preloadStoredImages(items, scale: scale, assetRoot: assetRoot)
        var keep = Set<String>()
        for item in items {
            guard let h = PageObjectEditing.header(of: item) else { continue }
            keep.insert(h.id)
            let f = PageObjectEditing.hitFrame(of: item)
            let frame = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
            let v: UIView
            switch item {
            case .text(let t):
                let tv = (views[h.id] as? TextObjectView) ?? TextObjectView(t)
                v = tv
                place(v, frame: frame, rotation: h.rotation, opacity: h.opacity)
                tv.update(t, scale: scale)
            case .shape(let shape):
                let sv = (views[h.id] as? ShapeObjectView) ?? ShapeObjectView(shape)
                v = sv
                place(v, frame: frame, rotation: h.rotation, opacity: h.opacity)
                sv.update(shape, scale: scale)
            case .image(let i):
                let iv = (views[h.id] as? ImageObjectView) ?? ImageObjectView(i)
                v = iv
                place(v, frame: frame, rotation: h.rotation, opacity: h.opacity)
                iv.layer.setAffineTransform(iv.layer.affineTransform().scaledBy(x: i.flipX ? -1 : 1, y: i.flipY ? -1 : 1))
                iv.update(i, scale: scale, assetRoot: assetRoot)
            case .tape(let tape):
                let tv = (views[h.id] as? TapeObjectView) ?? TapeObjectView(tape)
                v = tv
                place(v, frame: frame, rotation: h.rotation, opacity: h.opacity)
                tv.update(tape, scale: scale, assetRoot: assetRoot)
            case .link(let link):
                let lv = (views[h.id] as? LinkObjectView) ?? LinkObjectView(link)
                v = lv
                place(v, frame: frame, rotation: 0, opacity: 1)
                lv.update(link, scale: scale)
            case .ink, .unknown:
                continue
            }
            baseAlpha[h.id] = v.alpha
            if let a = alphaOverrides[h.id] { v.alpha = a }
            if views[h.id] !== v {
                views[h.id]?.removeFromSuperview()
                views[h.id] = v
            }
            v.isHidden = hiddenIDs.contains(h.id)
            addSubview(v) // moves it to the front, so subview order follows `items`
        }
        for (id, v) in views where !keep.contains(id) {
            if let iv = v as? ImageObjectView { GIFPlayback.detach(iv) }
            v.removeFromSuperview()
            views[id] = nil
            baseAlpha[id] = nil
        }
        // Tape covers what is on its side of the ink, whatever was added after it.
        for v in subviews where v is TapeObjectView { bringSubviewToFront(v) }
        let overlay = markOverlay ?? superview?.subviews.lazy.compactMap { $0 as? SelectionOverlayView }.first
        overlay?.setCommentMarks(CommentMarks.marks(items), from: self)
    }

    /// New image views (an open, a page scrolled in) find their stored copies decoded (`ImageCache.preloadStored`).
    /// The bucket is the one the new view asks for (`ImageObjectView.update`: no window yet, so a 2x screen).
    private func preloadStoredImages(_ items: [PageItem], scale: CGFloat, assetRoot: URL?) {
        guard let root = assetRoot else { return }
        var wanted: [(url: URL, bucket: Int, page: Int)] = []
        for item in items {
            guard case .image(let i) = item, views[i.header.id] == nil else { continue }
            let needed = Int(max(i.header.frame.w, i.header.frame.h) * scale * 2)
            wanted.append((root.appending(path: i.asset), ImageCache.bucket(for: needed), i.pdfPage))
        }
        if !wanted.isEmpty { ImageCache.shared.preloadStored(wanted) }
    }

    private func place(_ v: UIView, frame: CGRect, rotation: Double, opacity: Double) {
        v.transform = .identity
        v.frame = frame
        if rotation != 0 { v.transform = CGAffineTransform(rotationAngle: rotation) }
        v.alpha = opacity
    }

    /// While a selection is dragged: show the objects under page transform `t` without relayout.
    func preview(_ ids: Set<String>, transform t: CGAffineTransform, scale: CGFloat, items: [PageItem]) {
        for item in items where ids.contains(item.id) {
            guard let h = PageObjectEditing.header(of: item), let v = views[h.id] else { continue }
            let f = CGRect(h.frame)
            let (angle, sx, sy) = SelectionTransform.decompose(t)
            let c = CGPoint(x: f.midX, y: f.midY).applying(t)
            if let shape = v as? ShapeObjectView {
                // A shape resized freely was its picture stretched, so a dotted outline
                // showed blurred ovals spaced differently along the sides. It is drawn again at the new size.
                // The size and turn are the ones the commit gives it (`SelectionTransform.apply`): a shape turned a
                // quarter turn (a tall snapped ellipse is stored wide and turned) scaled its own width by the
                // page's x scale, so a bottom-edge drag left the fill tall while its outline shrank.
                let g = PageObjectEditing.header(of: SelectionTransform.apply(t, to: item)) ?? h
                shape.transform = .identity
                shape.bounds = CGRect(x: 0, y: 0, width: CGRect(g.frame).width * scale, height: CGRect(g.frame).height * scale)
                shape.transform = CGAffineTransform(rotationAngle: g.rotation)
            } else {
                v.transform = CGAffineTransform(rotationAngle: h.rotation + angle).scaledBy(x: abs(sx), y: abs(sy))
            }
            v.center = CGPoint(x: c.x * scale, y: c.y * scale)
        }
    }

    #if DEBUG
    /// The view showing object `id` (test hooks).
    func debugView(_ id: String) -> UIView? { views[id] }
    #endif
}

/// A shape object: its outline drawn in `draw(_:)` at the stack's scale (vector, sharp at every zoom).
final class ShapeObjectView: UIView {
    private(set) var object: ShapeObject
    private var scale: CGFloat = 1

    init(_ object: ShapeObject) {
        self.object = object
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        overrideUserInterfaceStyle = .light
        // The outline is centred on the frame's edge: let half of it draw outside the bounds.
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The shape's text is being edited (the text view shows it meanwhile).
    var hidesLabel = false { didSet { if hidesLabel != oldValue { layer.setNeedsDisplay() } } }

    func update(_ object: ShapeObject, scale: CGFloat) {
        guard object != self.object || scale != self.scale else { return }
        self.object = object
        self.scale = scale
        layer.setNeedsDisplay()
    }

    /// Shapes that cost more than this to draw (`ShapeGeometry.drawCost`: path pieces, a shadow) are drawn off the
    /// main thread (a page of 244 smooth shapes held the main thread 21 s on open). Plain shapes
    /// still draw at once, so they never show up a moment late.
    static let offMainCost = 48
    /// Two at a time: a heavy page fills in over a few seconds and the main thread stays free.
    private static let renderQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "nib.shape-render"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    /// The latest drawing asked for; an older one finishing late is thrown away.
    private var renderToken = 0

    override func display(_ layer: CALayer) {
        // Drawn into a layer slightly larger than the frame so the outline is not cut off.
        // Room for the outline, curves that bulge past the frame and the shadow (`ShapeGeometry.drawingPad`).
        let pad = ShapeGeometry.drawingPad(object, size: bounds.size, scale: scale)
        let size = CGSize(width: bounds.width + 2 * pad, height: bounds.height + 2 * pad)
        renderToken &+= 1
        guard size.width > 0, size.height > 0 else { layer.contents = nil; return }
        // Bounded whatever the zoom (one shape's bitmap swung 460 MB to 1.1 GB).
        let bitmapScale = ShapeGeometry.bitmapScale(for: size, screen: window?.screen.scale ?? 2)
        let object = object, scale = scale, hidesLabel = hidesLabel, frame = bounds.size
        guard ShapeGeometry.drawCost(object) > Self.offMainCost else {
            show(Self.render(object, size: size, pad: pad, frame: frame, scale: scale, bitmapScale: bitmapScale,
                             hidesLabel: hidesLabel), scale: bitmapScale)
            return
        }
        let token = renderToken
        Self.renderQueue.addOperation {
            let image = Self.render(object, size: size, pad: pad, frame: frame, scale: scale, bitmapScale: bitmapScale,
                                    hidesLabel: hidesLabel)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.renderToken == token else { return }
                self.show(image, scale: bitmapScale)
            }
        }
    }

    private func show(_ image: CGImage?, scale: CGFloat) {
        layer.contents = image
        layer.contentsGravity = .center
        layer.contentsScale = scale
        layer.masksToBounds = false
    }

    /// The shape's bitmap: `size` points (the frame plus `pad` all round) at `bitmapScale` pixels a point.
    /// Thread-safe (Core Graphics and the label's text drawing only).
    nonisolated static func render(_ object: ShapeObject, size: CGSize, pad: CGFloat, frame: CGSize, scale: CGFloat,
                                   bitmapScale: CGFloat, hidesLabel: Bool) -> CGImage? {
        #if DEBUG
        let t0 = CFAbsoluteTimeGetCurrent()
        defer {
            if DrawTimingLog.enabled {
                NSLog("[RECHECK] shape draw %.3f s scale %.2f bounds %.0fx%.0f %@", CFAbsoluteTimeGetCurrent() - t0, scale,
                      frame.width, frame.height, Thread.isMainThread ? "main" : "background")
            }
        }
        #endif
        let format = UIGraphicsImageRendererFormat()
        format.scale = bitmapScale
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let r = CGRect(x: pad, y: pad, width: frame.width, height: frame.height)
            ShapeGeometry.draw(object, in: ctx.cgContext, rect: r, scale: scale)
            if !hidesLabel { PageObjectsRenderer.drawLabel(object, in: ctx.cgContext, rect: r, scale: scale) }
        }.cgImage
    }
}

#if DEBUG
/// DEBUG `-NibLogDrawTimes`: logs each shape bitmap's draw time and every main thread stall over 0.1 s (a
/// background thread pings the main queue every 20 ms), tagged `[RECHECK]` for scripts that read the log.
nonisolated enum DrawTimingLog {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-NibLogDrawTimes")

    static func startStallWatch() {
        guard enabled else { return }
        Thread.detachNewThread {
            while true {
                let sent = CFAbsoluteTimeGetCurrent()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let stall = CFAbsoluteTimeGetCurrent() - sent
                if stall > 0.1 { NSLog("[RECHECK] main stall %.3f s", stall) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }
}
#endif

/// A tape strip: its centre line outlined square-ended at the strip's width, the corners
/// rounded and a short drop shadow under it (an opaque #FE6067 strip 21 pt
/// tall, 1.5 pt corners, a 1 pt shadow line). Drawn in the objects layer so a lasso drag moves it
/// like any object.
final class TapeObjectView: UIView {
    private(set) var object: TapeObject
    private var scale: CGFloat = 0
    private var assetRoot: URL?
    private let strip = CAShapeLayer()
    /// Format version 3: the pattern tiles, drawn over the strip's colour (clipped to the strip).
    private let patternLayer = CALayer()
    /// The shadow under a covering strip.
    static let shadowOpacity: Float = 0.35
    /// Shown at 30% by `TapeController`, without the shadow.
    var revealed = false { didSet { strip.shadowOpacity = revealed ? 0 : Self.shadowOpacity } }

    init(_ object: TapeObject) {
        self.object = object
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        strip.lineCap = .round
        strip.lineJoin = .round
        strip.shadowColor = UIColor.black.cgColor
        strip.shadowRadius = 0.6
        strip.shadowOffset = CGSize(width: 0, height: 1)
        strip.shadowOpacity = Self.shadowOpacity
        layer.addSublayer(strip)
        patternLayer.contentsGravity = .resize
        layer.addSublayer(patternLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ object: TapeObject, scale: CGFloat, assetRoot: URL? = nil) {
        guard object != self.object || scale != self.scale || assetRoot != self.assetRoot else { return }
        self.object = object
        self.scale = scale
        self.assetRoot = assetRoot
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.frame = bounds
        let points = object.points.filter { $0.count >= 2 }.map { CGPoint(x: $0[0] * bounds.width, y: $0[1] * bounds.height) }
        Self.style(strip, along: points, width: object.width * max(scale, 0.01), color: object.rgba.uiColor.cgColor)
        patternLayer.frame = bounds
        if let p = object.pattern, let root = assetRoot, let image = TapePatternCache.image(root.appending(path: p.asset)),
           bounds.width > 0, bounds.height > 0 {
            let format = UIGraphicsImageRendererFormat()
            format.scale = window?.screen.scale ?? 2
            // A strip at a high zoom is drawn at most 4096 px on its long side.
            format.scale = min(format.scale, 4096 / max(bounds.width, bounds.height))
            let width = object.width * max(scale, 0.01)
            patternLayer.contents = UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
                TapePatternDrawing.draw(points: points, width: width, color: object.rgba.uiColor.cgColor, pattern: image,
                                        tile: p, in: ctx.cgContext)
            }.cgImage
        } else {
            patternLayer.contents = nil
        }
        CATransaction.commit()
    }

    /// The strip's look on `layer` along `points` (layer coordinates): its outline (square ends) inset by
    /// the corner radius, filled and stroked at twice the radius with round joins, so the ends are square
    /// with 1.5 pt corners on a 21 pt strip. The live preview while tape is drawn uses
    /// the same, so it looks like the finished strip.
    static func style(_ layer: CAShapeLayer, along points: [CGPoint], width: CGFloat, color: CGColor) {
        let body = TapeLook.body(along: points, width: width)
        layer.path = body
        // The shadow from the strip's own outline, not from the layer's pixels (an offscreen pass
        // over the whole page-sized layer every frame while tape is drawn).
        layer.shadowPath = points.count >= 2
            ? TapeLook.centreLine(points).copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            : nil
        layer.fillColor = color
        layer.strokeColor = color
        layer.lineWidth = 2 * TapeLook.cornerRadius(width: width)
        // Round joins on the edge. The live strip's
        // layer kept the default miter join, which drew every needle-sharp outline corner of a tight turn out
        // into a spike (`TapeLook`). DEBUG `-NibTapeMiterEdge`: the old edge, for the failing UI test run.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibTapeMiterEdge") { return }
        #endif
        layer.lineJoin = TapeLook.layerJoin
        layer.lineCap = TapeLook.layerCap
    }
}

/// Image objects whose asset is a one-page PDF (Nib's Basics stickers). They hold paths,
/// not pixels: the on-screen layer gets a bitmap rendered at the size it is shown (`ImageCache`
/// buckets, so a zoom renders it again larger), and thumbnails and PDF export draw the page itself.
nonisolated enum VectorImage {
    static func isVector(ext: String) -> Bool { ext.lowercased() == "pdf" }

    /// The first page's size in points.
    static func size(of data: Data) -> CGSize? {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        return box.width > 0 && box.height > 0 ? box.size : nil
    }

    /// Page `index` (1-based; format version 3 `image.page`), page 1 when the PDF has fewer pages.
    static func page(_ url: URL, _ index: Int = 1) -> CGPDFPage? {
        guard let doc = LockedAssets.pdfDocument(at: url) else { return nil }
        return doc.page(at: min(max(index, 1), max(doc.numberOfPages, 1)))
    }

    /// The page as a bitmap whose longer side is `maxPixels`.
    static func render(_ url: URL, page index: Int = 1, maxPixels: Int) -> CGImage? {
        guard let page = page(url, index) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let k = CGFloat(maxPixels) / max(box.width, box.height)
        let w = max(1, Int((box.width * k).rounded())), h = max(1, Int((box.height * k).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / box.width, y: CGFloat(h) / box.height)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// Draws the page into `rect` of a UIKit-flipped context, cropped to `crop` (normalised, y down).
    static func draw(_ url: URL, page index: Int = 1, in ctx: CGContext, rect: CGRect, crop: CGRect?) {
        guard let page = page(url, index) else { return }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return }
        var full = rect
        if let c = crop, c.width > 0, c.height > 0 {
            full = CGRect(x: rect.minX - c.minX * rect.width / c.width, y: rect.minY - c.minY * rect.height / c.height,
                          width: rect.width / c.width, height: rect.height / c.height)
        }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: full.minX, y: full.maxY)
        ctx.scaleBy(x: full.width / box.width, y: -full.height / box.height)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}
