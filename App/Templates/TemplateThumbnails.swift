import SwiftUI
import UIKit
import NibFormat
import NibRender
import NibPerf

/// Template, cover and imported-file thumbnails, rendered off the main thread and kept in a cache
/// capped by bytes. Cleared on memory warning (with the decoded image paper cache).
@MainActor
final class TemplateThumbnailCache {
    static let shared = TemplateThumbnailCache()

    /// Byte cap. A 118x153 pt tile at 2x is about 72 KB, so this holds a few hundred tiles.
    static let costLimit = 12 * 1024 * 1024

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private(set) var renders = 0

    private init() {
        cache.totalCostLimit = Self.costLimit
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TemplateThumbnailCache.shared.removeAll() }
        }
    }

    func cached(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    /// A tile rendered ahead of its view (`LibraryLaunchCovers`, the launch's first screenful).
    func insert(_ image: UIImage, for key: String) {
        guard let cg = image.cgImage else { return }
        cache.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
    }

    func removeAll() {
        cache.removeAllObjects()
        ImageAssetCache.shared.removeAll()
    }

    /// The image for `key`, rendering it with `render` on a background task the first time.
    /// Concurrent requests for one key share one render.
    func image(_ key: String, scale: CGFloat, render: @escaping @Sendable () -> CGImage?) async -> UIImage? {
        if let hit = cached(key) { return hit }
        if let running = inFlight[key] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let cg = Perf.measure("template.thumbnail", { render() }) else { return nil }
            return UIImage(cgImage: cg, scale: scale, orientation: .up)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image, let cg = image.cgImage {
            renders += 1
            cache.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }
}

/// A cached, off-main-thread rendered image filling its frame, with a flat placeholder until it is ready.
struct RenderedThumbnail: View {
    let key: String
    let placeholder: Color
    let render: @Sendable (_ pixelSize: CGSize) -> CGImage?

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            let shown = image ?? TemplateThumbnailCache.shared.cached(fullKey(geo.size))
            ZStack {
                if let shown {
                    Image(uiImage: shown).resizable().interpolation(.medium)
                } else {
                    placeholder
                }
            }
            .onAppear {
                // A designed library cover in the launch's first screenful (noted at appearance: a task can start late).
                guard key.hasPrefix("cover|"), geo.size.width > 0, geo.size.height > 0 else { return }
                let pixels = CGSize(width: (geo.size.width * displayScale).rounded(), height: (geo.size.height * displayScale).rounded())
                LibraryLaunchCovers.noteTile(baseKey: key, fullKey: fullKey(geo.size), pixels: pixels, scale: displayScale)
            }
            .task(id: fullKey(geo.size)) {
                let size = geo.size
                guard size.width > 0, size.height > 0 else { return }
                let pixels = CGSize(width: (size.width * displayScale).rounded(), height: (size.height * displayScale).rounded())
                let render = self.render
                image = await TemplateThumbnailCache.shared.image(fullKey(size), scale: displayScale) {
                    render(pixels)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func fullKey(_ size: CGSize) -> String {
        "\(key)|\(Int(size.width))x\(Int(size.height))@\(Int(displayScale))"
    }
}

/// A paper template thumbnail in a colour, drawn for `pageSize` and fitted into the frame.
struct PaperThumbnail: View {
    let paper: Paper
    let pageSize: Size

    var body: some View {
        let paper = self.paper, pageSize = self.pageSize
        RenderedThumbnail(key: "paper|\(Self.key(paper))|\(pageSize.w)x\(pageSize.h)",
                          placeholder: Color(rgba: paper.rgba ?? .white)) { px in
            PaperRenderer.makeImage(paper, pageSize: pageSize, pixelWidth: Int(px.width),
                                    minimumLineWidth: max(0.5, px.width / 236))
        }
        .aspectRatio(CGFloat(pageSize.w / pageSize.h), contentMode: .fit)
    }

    static func key(_ p: Paper) -> String {
        [p.kind.rawValue, p.template?.rawValue ?? "", p.spacing.map { "\($0)" } ?? "", p.rgba?.hex ?? "",
         p.lineRGBA?.hex ?? "", p.margin.map { "\($0)" } ?? "", p.accentRGBA?.hex ?? ""].joined(separator: ",")
    }
}

/// A cover design in one variant, filling its frame.
struct CoverDesignThumbnail: View {
    let design: CoverCatalog.Design
    let variant: CoverCatalog.Variant

    var body: some View {
        let design = self.design, variant = self.variant
        RenderedThumbnail(key: "cover|\(design.id)|\(variant.id)", placeholder: Color(rgba: variant.base)) { px in
            CoverRenderer.makeImage(design, variant: variant, pixelWidth: Int(px.width), pixelHeight: Int(px.height))
        }
    }
}

/// A 1 pt inner rim on cover art whose
/// edge would be under 3:1 against the surface. Light mode: black at 0.44 on pale grounds. Dark mode: white
/// at 0.36 on dark grounds (Graphite, Midnight). Nothing for the other grounds.
struct CoverRim<S: InsettableShape>: View {
    let variant: CoverCatalog.Variant
    let shape: S
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        if dark ? variant.needsDarkRim : variant.needsLightRim {
            shape.strokeBorder(dark ? Color.white.opacity(0.36) : Color.black.opacity(0.44), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// An imported image or PDF's first page, aspect filled.
struct ImportedTemplateThumbnail: View {
    let template: ImportedTemplate

    var body: some View {
        let template = self.template
        RenderedThumbnail(key: "import|\(template.id.uuidString)", placeholder: Color(.secondarySystemFill)) { px in
            let maxPixel = Int(max(px.width, px.height))
            switch template.kind {
            case .image:
                return ImageAssetCache.image(data: template.data, maxPixel: maxPixel)
            case .pdf:
                guard let provider = CGDataProvider(data: template.data as CFData),
                      let doc = CGPDFDocument(provider), let page = doc.page(at: 1) else { return nil }
                return Self.render(page, box: page.getBoxRect(.cropBox), pixelWidth: Int(px.width))
            }
        }
    }

    private nonisolated static func render(_ page: CGPDFPage, box: CGRect, pixelWidth: Int) -> CGImage? {
        guard box.width > 0, pixelWidth > 0 else { return nil }
        let scale = CGFloat(pixelWidth) / box.width
        let h = max(1, Int((box.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixelWidth, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}
