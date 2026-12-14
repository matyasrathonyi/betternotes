import UIKit
import UniformTypeIdentifiers

/// Elements: reusable stickers placed as images. Nib is offline only,
/// so its GIFs tab holds the GIFs a person adds from Files, and there is no Marketplace link. Nib ships
/// one pack of original stickers drawn in code ("Basics"), keeps the elements a person makes with the
/// lasso's Create Element ("My Elements"), and lists the last ones used ("Recents"). My Elements are
/// PNG files on this device, outside the notebooks. A Basics sticker goes on the page as
/// a vector PDF asset, drawn at display scale, so it stays sharp at any size and zoom; stickers placed
/// before that stay PNG images and draw as before.
@MainActor
final class ElementLibrary {
    static let shared = ElementLibrary()

    enum Ref: Hashable {
        case basic(String)
        case mine(String)

        var key: String {
            switch self {
            case .basic(let n): "basic:\(n)"
            case .mine(let id): "mine:\(id)"
            }
        }

        init?(key: String) {
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            switch parts[0] {
            case "basic" where BasicStickers.names.contains(parts[1]): self = .basic(parts[1])
            case "mine": self = .mine(parts[1])
            default: return nil
            }
        }
    }

    static let recentsKey = "editorElementRecents"
    static let maxRecents = 24

    private static var testRoot: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NibStorageRoot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// `-NibStorageRoot` runs keep their elements in the test library's temporary folder.
    let folder: URL = {
        if let root = ElementLibrary.testRoot {
            return FileManager.default.temporaryDirectory.appending(path: root).appending(path: "Elements")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Elements", directoryHint: .isDirectory)
    }()

    private let recentsDefaultsKey: String = ElementLibrary.testRoot.map { ElementLibrary.recentsKey + "." + $0 } ?? ElementLibrary.recentsKey

    var recents: [Ref] {
        let keys = UserDefaults.standard.stringArray(forKey: recentsDefaultsKey) ?? []
        return keys.compactMap(Ref.init(key:)).filter { ref in
            if case .mine(let id) = ref { return FileManager.default.fileExists(atPath: url(of: id).path) }
            return true
        }
    }

    func noteUsed(_ ref: Ref) {
        var keys = recents.map(\.key).filter { $0 != ref.key }
        keys.insert(ref.key, at: 0)
        UserDefaults.standard.set(Array(keys.prefix(Self.maxRecents)), forKey: recentsDefaultsKey)
    }

    /// My Elements, newest first.
    var mine: [Ref] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "png" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da > db
            }
            .map { .mine($0.deletingPathExtension().lastPathComponent) }
    }

    func url(of id: String) -> URL { folder.appending(path: id + ".png") }

    // MARK: GIFs (offline: the GIFs a person adds from Files)

    var gifFolder: URL { folder.appending(path: "GIFs", directoryHint: .isDirectory) }

    /// The saved GIFs, newest first.
    var gifs: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: gifFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension.lowercased() == "gif" }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return da > db
        }
    }

    func addGIF(_ data: Data) throws {
        try FileManager.default.createDirectory(at: gifFolder, withIntermediateDirectories: true)
        try data.write(to: gifFolder.appending(path: UUID().uuidString + ".gif"), options: .atomic)
    }

    /// Saves a new element (PNG data at 3x) and puts it first in Recents.
    @discardableResult
    func add(png: Data) throws -> Ref {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        try png.write(to: url(of: id), options: .atomic)
        let ref = Ref.mine(id)
        noteUsed(ref)
        return ref
    }

    func remove(_ ref: Ref) {
        if case .mine(let id) = ref { try? FileManager.default.removeItem(at: url(of: id)) }
        let keys = recents.map(\.key).filter { $0 != ref.key }
        UserDefaults.standard.set(keys, forKey: recentsDefaultsKey)
    }

    /// The element as image data (`ext`: `pdf` for a vector sticker, else `png`) and its size on
    /// the page in points.
    func asset(_ ref: Ref) -> (data: Data, ext: String, size: CGSize)? {
        switch ref {
        case .basic(let name):
            guard let data = BasicStickers.pdf(name, side: BasicStickers.placedSide) else { return nil }
            return (data, "pdf", CGSize(width: BasicStickers.placedSide, height: BasicStickers.placedSide))
        case .mine(let id):
            guard let data = try? Data(contentsOf: url(of: id)), let image = UIImage(data: data, scale: 3) else { return nil }
            return (data, "png", image.size)
        }
    }

    func thumbnail(_ ref: Ref, side: CGFloat) -> UIImage? {
        switch ref {
        case .basic(let name): BasicStickers.image(name, side: side)
        case .mine(let id): UIImage(contentsOfFile: url(of: id).path)
        }
    }
}

/// Nib's own sticker pack, drawn in code (no third-party art): bold flat shapes with a white
/// sticker border and a soft shadow.
enum BasicStickers {
    static let names = ["star", "heart", "check", "cross", "important", "question", "arrow", "sun",
                        "cloud", "bolt", "flag", "bubble", "bulb", "done", "todo", "note",
                        // More packs (the strip shows nine categories).
                        "tapeYellow", "tapePink", "tapeMint", "tapeBlue",
                        "rain", "snow", "rainbow",
                        "pencil", "ruler", "pin", "eraser",
                        "backpack", "book", "cap", "apple",
                        "ball", "trophy", "medal",
                        "jar", "mug", "cookie"]

    static func title(_ name: String) -> String {
        switch name {
        case "important": "Important"
        case "question": "Question"
        case "bubble": "Speech Bubble"
        case "bulb": "Idea"
        case "done": "Done"
        case "todo": "To Do"
        case "note": "Note"
        case "tapeYellow": "Yellow Tape"
        case "tapePink": "Pink Tape"
        case "tapeMint": "Mint Tape"
        case "tapeBlue": "Blue Tape"
        case "cap": "Graduation Cap"
        default: name.capitalized
        }
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// A placed sticker's side on the page, in points.
    static let placedSide: CGFloat = 120

    /// A square image `side` points wide at 3x (the Elements grid and strip).
    static func image(_ name: String, side: CGFloat) -> UIImage? {
        guard names.contains(name) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            draw(name, in: ctx.cgContext, side: side, vector: false)
        }
    }

    private static var pdfCache: [String: Data] = [:]

    /// The sticker as a one-page vector PDF `side` points square: paths and text only,
    /// no bitmap, so it is drawn sharp at any size and zoom. Cached, so placing the same sticker again
    /// gives the same bytes (one content-addressed asset per notebook).
    static func pdf(_ name: String, side: CGFloat) -> Data? {
        guard names.contains(name) else { return nil }
        let key = "\(name)@\(side)"
        if let d = pdfCache[key] { return d }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextCreator as String: "Betternotes", kCGPDFContextTitle as String: title(name)]
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: side, height: side), format: format).pdfData { ctx in
            ctx.beginPage()
            draw(name, in: ctx.cgContext, side: side, vector: true)
        }
        pdfCache[key] = data
        return data
    }

    /// Draws the sticker into `c` (UIKit's current context, y down) in a `side` square. `vector`: the
    /// soft shadow is drawn as fine widening translucent outlines (a blur would be a bitmap in a PDF).
    /// The art is drawn at 90% about the centre, so the white edge and its shadow stay inside
    /// the square (the PDF's page clips; zoomed in, a cut shadow showed as flat sides).
    private static func draw(_ name: String, in c: CGContext, side: CGFloat, vector: Bool) {
        c.scaleBy(x: side / 100, y: side / 100)
        c.translateBy(x: 50, y: 50)
        c.scaleBy(x: 0.9, y: 0.9)
        c.translateBy(x: -50, y: -50)
        let (path, fill) = shape(name)
        path.lineWidth = 9
        path.lineJoinStyle = .round
        // White sticker edge with a soft shadow, then the shape, then its marks.
        if vector {
            let shadow = path.copy() as! UIBezierPath
            shadow.apply(CGAffineTransform(translationX: 0, y: 1.5))
            shadow.lineJoinStyle = .round
            UIColor(white: 0, alpha: 0.035).setStroke()
            for width in stride(from: 13.0, through: 9.0, by: -0.5) {
                shadow.lineWidth = width
                shadow.stroke()
            }
        } else {
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor(white: 0, alpha: 0.25).cgColor)
            UIColor.white.setStroke()
            path.stroke()
            c.restoreGState()
        }
        UIColor.white.setStroke()
        path.stroke()
        fill.setFill()
        path.fill()
        marks(name, in: c)
    }

    private static func polygon(_ pts: [CGPoint]) -> UIBezierPath {
        let p = UIBezierPath()
        p.move(to: pts[0])
        pts.dropFirst().forEach { p.addLine(to: $0) }
        p.close()
        return p
    }

    private static func shape(_ name: String) -> (UIBezierPath, UIColor) {
        switch name {
        case "star":
            let pts = (0..<10).map { i -> CGPoint in
                let r: CGFloat = i.isMultiple(of: 2) ? 42 : 18
                let a = CGFloat(i) * .pi / 5 - .pi / 2
                return CGPoint(x: 50 + r * cos(a), y: 53 + r * sin(a))
            }
            return (polygon(pts), color(0xFFC83D))
        case "heart":
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 50, y: 86))
            p.addCurve(to: CGPoint(x: 10, y: 38), controlPoint1: CGPoint(x: 26, y: 70), controlPoint2: CGPoint(x: 10, y: 56))
            p.addCurve(to: CGPoint(x: 50, y: 26), controlPoint1: CGPoint(x: 10, y: 14), controlPoint2: CGPoint(x: 40, y: 10))
            p.addCurve(to: CGPoint(x: 90, y: 38), controlPoint1: CGPoint(x: 60, y: 10), controlPoint2: CGPoint(x: 90, y: 14))
            p.addCurve(to: CGPoint(x: 50, y: 86), controlPoint1: CGPoint(x: 90, y: 56), controlPoint2: CGPoint(x: 74, y: 70))
            p.close()
            return (p, color(0xF2545B))
        case "check":
            return (UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 80, height: 80)), color(0x3CB371))
        case "cross":
            return (UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 80, height: 80)), color(0xE5484D))
        case "important":
            return (polygon([CGPoint(x: 50, y: 10), CGPoint(x: 92, y: 86), CGPoint(x: 8, y: 86)]), color(0xFF9F1C))
        case "question":
            return (UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 80, height: 80)), color(0x5B8DEF))
        case "arrow":
            return (polygon([CGPoint(x: 8, y: 38), CGPoint(x: 54, y: 38), CGPoint(x: 54, y: 16), CGPoint(x: 92, y: 50),
                             CGPoint(x: 54, y: 84), CGPoint(x: 54, y: 62), CGPoint(x: 8, y: 62)]), color(0x2F9BD8))
        case "sun":
            let pts = (0..<24).map { i -> CGPoint in
                let r: CGFloat = i.isMultiple(of: 2) ? 44 : 32
                let a = CGFloat(i) * .pi / 12
                return CGPoint(x: 50 + r * cos(a), y: 50 + r * sin(a))
            }
            return (polygon(pts), color(0xFFB703))
        case "cloud":
            let p = UIBezierPath(roundedRect: CGRect(x: 10, y: 48, width: 80, height: 32), cornerRadius: 16)
            p.append(UIBezierPath(ovalIn: CGRect(x: 20, y: 34, width: 34, height: 34)))
            p.append(UIBezierPath(ovalIn: CGRect(x: 40, y: 22, width: 42, height: 42)))
            return (p, color(0x8ECAE6))
        case "bolt":
            return (polygon([CGPoint(x: 58, y: 6), CGPoint(x: 20, y: 56), CGPoint(x: 46, y: 56), CGPoint(x: 38, y: 94),
                             CGPoint(x: 80, y: 40), CGPoint(x: 54, y: 40)]), color(0xFFD60A))
        case "flag":
            let p = polygon([CGPoint(x: 24, y: 14), CGPoint(x: 84, y: 14), CGPoint(x: 70, y: 34), CGPoint(x: 84, y: 54),
                             CGPoint(x: 30, y: 54), CGPoint(x: 30, y: 92), CGPoint(x: 20, y: 92), CGPoint(x: 20, y: 14)])
            return (p, color(0xE63946))
        case "bubble":
            let p = UIBezierPath(roundedRect: CGRect(x: 8, y: 14, width: 84, height: 58), cornerRadius: 20)
            p.append(polygon([CGPoint(x: 26, y: 66), CGPoint(x: 22, y: 90), CGPoint(x: 46, y: 70)]))
            return (p, color(0xA78BFA))
        case "bulb":
            let p = UIBezierPath(ovalIn: CGRect(x: 22, y: 8, width: 56, height: 56))
            p.append(UIBezierPath(roundedRect: CGRect(x: 36, y: 56, width: 28, height: 30), cornerRadius: 6))
            return (p, color(0xFFE066))
        case "tapeYellow", "tapePink", "tapeMint", "tapeBlue":
            // A washi strip with torn (zigzag) ends.
            var pts: [CGPoint] = []
            for i in 0...6 { pts.append(CGPoint(x: i.isMultiple(of: 2) ? 8 : 13, y: 34 + CGFloat(i) * 32 / 6)) }
            for i in 0...6 { pts.append(CGPoint(x: i.isMultiple(of: 2) ? 92 : 87, y: 66 - CGFloat(i) * 32 / 6)) }
            let fill: UIColor = switch name {
            case "tapeYellow": color(0xF6E27A)
            case "tapePink": color(0xF7A8B8)
            case "tapeMint": color(0x9EDFC8)
            default: color(0x9CC9F5)
            }
            return (polygon(pts), fill)
        case "rain", "snow":
            let p = UIBezierPath(roundedRect: CGRect(x: 10, y: 40, width: 80, height: 30), cornerRadius: 15)
            p.append(UIBezierPath(ovalIn: CGRect(x: 20, y: 26, width: 32, height: 32)))
            p.append(UIBezierPath(ovalIn: CGRect(x: 40, y: 14, width: 40, height: 40)))
            return (p, name == "rain" ? color(0x7FA7C9) : color(0xB8D8F0))
        case "rainbow":
            let p = UIBezierPath()
            p.addArc(withCenter: CGPoint(x: 50, y: 74), radius: 42, startAngle: .pi, endAngle: 0, clockwise: true)
            p.addLine(to: CGPoint(x: 70, y: 74))
            p.addArc(withCenter: CGPoint(x: 50, y: 74), radius: 20, startAngle: 0, endAngle: .pi, clockwise: false)
            p.close()
            return (p, color(0xF25C54))
        case "pencil":
            return (polygon([CGPoint(x: 14, y: 78), CGPoint(x: 22, y: 64), CGPoint(x: 70, y: 16), CGPoint(x: 84, y: 30),
                             CGPoint(x: 36, y: 78), CGPoint(x: 22, y: 86)]), color(0xFFB627))
        case "ruler":
            let p = UIBezierPath(roundedRect: CGRect(x: -36, y: -13, width: 72, height: 26), cornerRadius: 3)
            p.apply(CGAffineTransform(rotationAngle: -.pi / 6).concatenating(CGAffineTransform(translationX: 50, y: 50)))
            return (p, color(0xF4D35E))
        case "pin":
            let p = UIBezierPath(ovalIn: CGRect(x: 26, y: 10, width: 48, height: 48))
            p.append(polygon([CGPoint(x: 46, y: 52), CGPoint(x: 54, y: 52), CGPoint(x: 51, y: 92), CGPoint(x: 49, y: 92)]))
            return (p, color(0xE5484D))
        case "eraser":
            let p = UIBezierPath(roundedRect: CGRect(x: -34, y: -17, width: 68, height: 34), cornerRadius: 7)
            p.apply(CGAffineTransform(rotationAngle: -.pi / 8).concatenating(CGAffineTransform(translationX: 50, y: 52)))
            return (p, color(0xF497B6))
        case "backpack":
            let p = UIBezierPath(roundedRect: CGRect(x: 20, y: 22, width: 60, height: 70), cornerRadius: 18)
            p.append(UIBezierPath(roundedRect: CGRect(x: 38, y: 10, width: 24, height: 18), cornerRadius: 8))
            return (p, color(0x4D96FF))
        case "book":
            return (UIBezierPath(roundedRect: CGRect(x: 18, y: 12, width: 64, height: 78), cornerRadius: 6), color(0x2EC4B6))
        case "cap":
            let p = polygon([CGPoint(x: 50, y: 16), CGPoint(x: 94, y: 38), CGPoint(x: 50, y: 60), CGPoint(x: 6, y: 38)])
            p.append(UIBezierPath(roundedRect: CGRect(x: 28, y: 46, width: 44, height: 30), cornerRadius: 8))
            return (p, color(0x2B2D42))
        case "apple":
            let p = UIBezierPath(ovalIn: CGRect(x: 14, y: 26, width: 72, height: 66))
            p.append(UIBezierPath(ovalIn: CGRect(x: 52, y: 8, width: 22, height: 14)))
            return (p, color(0xE63946))
        case "ball":
            return (UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 80, height: 80)), color(0xF3722C))
        case "trophy":
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 24, y: 12))
            p.addLine(to: CGPoint(x: 76, y: 12))
            p.addCurve(to: CGPoint(x: 56, y: 60), controlPoint1: CGPoint(x: 76, y: 40), controlPoint2: CGPoint(x: 66, y: 54))
            p.addLine(to: CGPoint(x: 56, y: 74))
            p.addLine(to: CGPoint(x: 70, y: 74))
            p.addLine(to: CGPoint(x: 70, y: 88))
            p.addLine(to: CGPoint(x: 30, y: 88))
            p.addLine(to: CGPoint(x: 30, y: 74))
            p.addLine(to: CGPoint(x: 44, y: 74))
            p.addLine(to: CGPoint(x: 44, y: 60))
            p.addCurve(to: CGPoint(x: 24, y: 12), controlPoint1: CGPoint(x: 34, y: 54), controlPoint2: CGPoint(x: 24, y: 40))
            p.close()
            return (p, color(0xFFC83D))
        case "medal":
            let p = polygon([CGPoint(x: 30, y: 6), CGPoint(x: 46, y: 6), CGPoint(x: 56, y: 40), CGPoint(x: 44, y: 44)])
            p.append(polygon([CGPoint(x: 54, y: 6), CGPoint(x: 70, y: 6), CGPoint(x: 56, y: 44), CGPoint(x: 44, y: 40)]))
            p.append(UIBezierPath(ovalIn: CGRect(x: 24, y: 40, width: 52, height: 52)))
            return (p, color(0xF4A261))
        case "jar":
            let p = UIBezierPath(roundedRect: CGRect(x: 20, y: 26, width: 60, height: 66), cornerRadius: 16)
            p.append(UIBezierPath(roundedRect: CGRect(x: 26, y: 10, width: 48, height: 18), cornerRadius: 5))
            return (p, color(0x90BE6D))
        case "mug":
            let p = UIBezierPath(roundedRect: CGRect(x: 14, y: 24, width: 56, height: 64), cornerRadius: 10)
            p.append(UIBezierPath(roundedRect: CGRect(x: 60, y: 38, width: 28, height: 34), cornerRadius: 14))
            return (p, color(0x577590))
        case "cookie":
            return (UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 80, height: 80)), color(0xD4A373))
        default:
            // Label stickers: a rounded tag.
            let fill: UIColor = switch name {
            case "done": color(0x2EC4B6)
            case "todo": color(0xFF6B6B)
            default: color(0x4D96FF)
            }
            return (UIBezierPath(roundedRect: CGRect(x: 4, y: 30, width: 92, height: 40), cornerRadius: 20), fill)
        }
    }

    private static func marks(_ name: String, in c: CGContext) {
        c.setStrokeColor(UIColor.white.cgColor)
        c.setFillColor(UIColor.white.cgColor)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        func text(_ s: String, size: CGFloat, center: CGPoint) {
            let font = UIFont.systemFont(ofSize: size, weight: .heavy)
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: UIColor.white])
            let b = a.size()
            a.draw(at: CGPoint(x: center.x - b.width / 2, y: center.y - b.height / 2))
        }
        switch name {
        case "check":
            c.setLineWidth(10)
            c.move(to: CGPoint(x: 30, y: 52))
            c.addLine(to: CGPoint(x: 45, y: 66))
            c.addLine(to: CGPoint(x: 71, y: 36))
            c.strokePath()
        case "cross":
            c.setLineWidth(10)
            c.move(to: CGPoint(x: 34, y: 34))
            c.addLine(to: CGPoint(x: 66, y: 66))
            c.move(to: CGPoint(x: 66, y: 34))
            c.addLine(to: CGPoint(x: 34, y: 66))
            c.strokePath()
        case "important": text("!", size: 46, center: CGPoint(x: 50, y: 60))
        case "question": text("?", size: 50, center: CGPoint(x: 50, y: 50))
        case "done": text("DONE", size: 20, center: CGPoint(x: 50, y: 50))
        case "todo": text("TO DO", size: 18, center: CGPoint(x: 50, y: 50))
        case "note": text("NOTE", size: 20, center: CGPoint(x: 50, y: 50))
        case "bulb":
            c.setStrokeColor(UIColor(white: 0, alpha: 0.25).cgColor)
            c.setLineWidth(3)
            c.move(to: CGPoint(x: 38, y: 70))
            c.addLine(to: CGPoint(x: 62, y: 70))
            c.move(to: CGPoint(x: 38, y: 78))
            c.addLine(to: CGPoint(x: 62, y: 78))
            c.strokePath()
        case "bubble":
            for x in [32.0, 50, 68] { c.fillEllipse(in: CGRect(x: x - 5, y: 38, width: 10, height: 10)) }
        case "tapeYellow", "tapePink", "tapeMint", "tapeBlue":
            c.setStrokeColor(UIColor(white: 1, alpha: 0.55).cgColor)
            c.setLineWidth(3)
            for x in stride(from: 24.0, through: 78, by: 12) {
                c.move(to: CGPoint(x: x, y: 38))
                c.addLine(to: CGPoint(x: x - 8, y: 62))
            }
            c.strokePath()
        case "rain", "snow":
            c.setStrokeColor((name == "rain" ? UIColor(red: 0.3, green: 0.55, blue: 0.85, alpha: 1) : .white).cgColor)
            c.setLineWidth(5)
            for x in [32.0, 50, 68] {
                if name == "rain" {
                    c.move(to: CGPoint(x: x, y: 78))
                    c.addLine(to: CGPoint(x: x - 4, y: 92))
                } else {
                    c.fillEllipse(in: CGRect(x: x - 4, y: 80, width: 8, height: 8))
                }
            }
            c.strokePath()
        case "rainbow":
            c.setLineWidth(6)
            for (r, hex) in [(34.0, UInt32(0xFFB703)), (27, 0x8AC926), (21, 0x1982C4)] {
                c.setStrokeColor(color(hex).cgColor)
                c.addArc(center: CGPoint(x: 50, y: 74), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
                c.strokePath()
            }
        case "pencil":
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: 14, y: 78)); tip.addLine(to: CGPoint(x: 22, y: 64)); tip.addLine(to: CGPoint(x: 36, y: 78))
            tip.addLine(to: CGPoint(x: 22, y: 86)); tip.close()
            color(0xF6D7A7).setFill(); tip.fill()
            UIColor(white: 0.2, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 14, y: 78, width: 7, height: 7)).fill()
            color(0xF497B6).setFill()
            let end = UIBezierPath()
            end.move(to: CGPoint(x: 62, y: 24)); end.addLine(to: CGPoint(x: 70, y: 16)); end.addLine(to: CGPoint(x: 84, y: 30))
            end.addLine(to: CGPoint(x: 76, y: 38)); end.close(); end.fill()
        case "ruler":
            c.saveGState()
            c.translateBy(x: 50, y: 50)
            c.rotate(by: -.pi / 6)
            c.setStrokeColor(UIColor(white: 0.25, alpha: 1).cgColor)
            c.setLineWidth(2)
            for (k, x) in stride(from: -28.0, through: 28, by: 7).enumerated() {
                c.move(to: CGPoint(x: x, y: -13))
                c.addLine(to: CGPoint(x: x, y: k.isMultiple(of: 2) ? -3 : -7))
            }
            c.strokePath()
            c.restoreGState()
        case "pin":
            c.setFillColor(UIColor(white: 1, alpha: 0.5).cgColor)
            c.fillEllipse(in: CGRect(x: 36, y: 20, width: 14, height: 14))
        case "eraser":
            c.saveGState()
            c.translateBy(x: 50, y: 52)
            c.rotate(by: -.pi / 8)
            color(0x5B8DEF).setFill()
            UIBezierPath(roundedRect: CGRect(x: 2, y: -17, width: 32, height: 34), cornerRadius: 7).fill()
            c.restoreGState()
        case "backpack":
            c.setFillColor(color(0x2F6FD1).cgColor)
            c.fill(CGRect(x: 30, y: 58, width: 40, height: 24))
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(3)
            c.move(to: CGPoint(x: 30, y: 58)); c.addLine(to: CGPoint(x: 70, y: 58))
            c.strokePath()
        case "book":
            c.setFillColor(color(0x1F8A80).cgColor)
            c.fill(CGRect(x: 18, y: 12, width: 12, height: 78))
            c.setFillColor(UIColor.white.cgColor)
            c.fill(CGRect(x: 40, y: 30, width: 32, height: 6))
            c.fill(CGRect(x: 40, y: 42, width: 24, height: 5))
        case "cap":
            c.setStrokeColor(color(0xFFC83D).cgColor)
            c.setLineWidth(3)
            c.move(to: CGPoint(x: 50, y: 38)); c.addLine(to: CGPoint(x: 82, y: 46)); c.addLine(to: CGPoint(x: 82, y: 70))
            c.strokePath()
            c.setFillColor(color(0xFFC83D).cgColor)
            c.fillEllipse(in: CGRect(x: 77, y: 68, width: 10, height: 10))
        case "apple":
            c.setFillColor(color(0x52B788).cgColor)
            c.fillEllipse(in: CGRect(x: 52, y: 8, width: 22, height: 14))
            c.setFillColor(UIColor(white: 1, alpha: 0.45).cgColor)
            c.fillEllipse(in: CGRect(x: 26, y: 40, width: 14, height: 20))
        case "ball":
            c.setStrokeColor(UIColor(white: 0.15, alpha: 0.8).cgColor)
            c.setLineWidth(3)
            c.move(to: CGPoint(x: 10, y: 50)); c.addLine(to: CGPoint(x: 90, y: 50))
            c.move(to: CGPoint(x: 50, y: 10)); c.addLine(to: CGPoint(x: 50, y: 90))
            c.addArc(center: CGPoint(x: 10, y: 50), radius: 34, startAngle: -.pi / 3, endAngle: .pi / 3, clockwise: false)
            c.move(to: CGPoint(x: 90 + 34 * cos(2 * CGFloat.pi / 3), y: 50 + 34 * sin(2 * CGFloat.pi / 3)))
            c.addArc(center: CGPoint(x: 90, y: 50), radius: 34, startAngle: 2 * .pi / 3, endAngle: 4 * .pi / 3, clockwise: false)
            c.strokePath()
        case "trophy": text("1", size: 26, center: CGPoint(x: 50, y: 34))
        case "medal": text("1", size: 26, center: CGPoint(x: 50, y: 66))
        case "jar":
            c.setFillColor(color(0x6A994E).cgColor)
            c.fill(CGRect(x: 26, y: 10, width: 48, height: 18))
            c.setFillColor(UIColor.white.cgColor)
            c.fill(CGRect(x: 30, y: 48, width: 40, height: 22))
            c.setFillColor(color(0xE76F51).cgColor)
            c.fillEllipse(in: CGRect(x: 43, y: 52, width: 14, height: 14))
        case "mug":
            c.setFillColor(color(0x264653).cgColor)
            c.fill(CGRect(x: 66, y: 46, width: 14, height: 18))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.7).cgColor)
            c.setLineWidth(3)
            for x in [32.0, 46] {
                c.move(to: CGPoint(x: x, y: 18)); c.addCurve(to: CGPoint(x: x, y: 4), control1: CGPoint(x: x + 6, y: 13), control2: CGPoint(x: x - 6, y: 9))
            }
            c.strokePath()
        case "cookie":
            c.setFillColor(color(0x5E3023).cgColor)
            for (x, y) in [(34.0, 32.0), (60, 28), (44, 54), (68, 56), (30, 66), (54, 72)] {
                c.fillEllipse(in: CGRect(x: x - 5, y: y - 5, width: 10, height: 9))
            }
        default: break
        }
    }
}

/// The sticker packs of the category strip (Recents, the person's collection, then packs shown by a
/// thumbnail). Nib's packs are its own drawn stickers.
enum StickerPacks {
    static let packs: [(id: String, title: String, names: [String])] = [
        ("marks", "Marks", ["check", "cross", "star", "heart", "important", "question"]),
        ("study", "Study", ["todo", "done", "note", "flag", "bulb", "bubble", "arrow"]),
        // The strip shows nine cells (Recents, the person's elements, then packs:
        // washi tape, weather, stationery, school, sports and kitchen). Nib's packs are its own drawings.
        ("tape", "Washi Tape", ["tapeYellow", "tapePink", "tapeMint", "tapeBlue"]),
        ("weather", "Weather", ["sun", "cloud", "rain", "snow", "rainbow", "bolt"]),
        ("stationery", "Stationery", ["pencil", "ruler", "pin", "eraser"]),
        ("school", "School", ["backpack", "book", "cap", "apple"]),
        ("sports", "Sports", ["ball", "trophy", "medal"]),
        ("kitchen", "Kitchen", ["jar", "mug", "cookie"]),
    ]
}

/// The Elements popover: title and the split-window button, the Stickers | GIFs control, the
/// section, a grid of elements or the empty state, and the category strip at the bottom (Recents,
/// My Elements, then the packs by thumbnail). In points: popover 380 wide, segmented control 332 x 33,
/// strip cells 44 x 34 at a 44 pt pitch, strip band 50 pt.
/// The panel is 592.5 pt tall under the toolbar on every tab and category;
/// the strip is a black band inside the panel (a 1 pt #525252 line on top) with a short footer under
/// it (`footerHeight`); pack thumbnails about 18 pt.
final class ElementsPage: PopoverPage {
    enum Category: Hashable {
        case recents, mine
        case pack(Int)

        var title: String {
            switch self {
            case .recents: "Recents"
            case .mine: "My Elements"
            case .pack(let i): StickerPacks.packs[i].title
            }
        }

        var id: String {
            switch self {
            case .recents: "recents"
            case .mine: "mine"
            case .pack(let i): StickerPacks.packs[i].id
            }
        }

        static var all: [Category] { [.recents, .mine] + StickerPacks.packs.indices.map { .pack($0) } }
    }

    enum Tab: Int { case stickers, gifs }

    private let library: ElementLibrary
    private let insert: (ElementLibrary.Ref) -> Void
    private let insertGIF: (Data) -> Void
    private var category: Category = .recents
    private var elementTab: Tab = .stickers
    private let strip = UIStackView()
    private let stripBand = UIView()
    private let segments = UISegmentedControl(items: ["Stickers", "GIFs"])
    /// Shown full screen (the split-window button): wider grid, a Close button.
    var fullScreen = false
    override var pageWidth: CGFloat { fullScreen ? (view.window?.bounds.width ?? 1024) : 380 }
    /// 592.5 pt from the arrow's base to the bottom; the bar ends 64 pt into it. Less the empty band
    /// under the strip: 26.5 pt shorter.
    override var fixedContentHeight: CGFloat? { fullScreen ? nil : 528.5 - (38.5 - Self.footerHeight) }
    /// The Stickers | GIFs control starts right under the bar (64 pt into the panel).
    override var stackMargins: NSDirectionalEdgeInsets {
        var m = super.stackMargins
        m.top = 0
        return m
    }
    /// Under the strip: only enough to hold the strip clear of the panel's rounded corners (a
    /// 38.5 pt band was empty and dark).
    static let footerHeight: CGFloat = 12
    private let footer = UIView()

    init(library: ElementLibrary = .shared, insert: @escaping (ElementLibrary.Ref) -> Void,
         insertGIF: @escaping (Data) -> Void = { _ in }) {
        self.library = library
        self.insert = insert
        self.insertGIF = insertGIF
        super.init(nibName: nil, bundle: nil)
        title = "Elements"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The round split-window button at the top right; Close when full screen.
        let symbol = fullScreen ? "xmark" : "arrow.up.left.and.arrow.down.right"
        let corner = UIBarButtonItem(image: NibIcon.image(symbol), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            fullScreen ? dismiss(animated: true) : openFullScreen()
        })
        corner.accessibilityIdentifier = fullScreen ? "elements.close" : "elements.split"
        corner.accessibilityLabel = fullScreen ? "Close" : "Open Split Window"
        navigationItem.rightBarButtonItem = corner
        segments.selectedSegmentIndex = elementTab.rawValue
        segments.accessibilityIdentifier = "elements.tabs"
        segments.addAction(UIAction { [weak self] _ in
            guard let self, let t = Tab(rawValue: segments.selectedSegmentIndex) else { return }
            elementTab = t
            stripBand.isHidden = t == .gifs
            rebuild()
        }, for: .valueChanged)

        // The strip is a 50 pt black band in dark mode, a 1 pt grey line on top, the footer under it.
        stripBand.backgroundColor = EditorPalette.dynamic(.black, light: UIColor(white: 0.93, alpha: 1))
        stripBand.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stripBand)
        let line = UIView()
        line.backgroundColor = EditorPalette.dynamic(UIColor(white: 0.32, alpha: 1), light: UIColor(white: 0.8, alpha: 1))
        line.translatesAutoresizingMaskIntoConstraints = false
        stripBand.addSubview(line)
        footer.backgroundColor = EditorPalette.dynamic(UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1),
                                                       light: UIColor(white: 0.97, alpha: 1))
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        let stripScroll = UIScrollView()
        stripScroll.showsHorizontalScrollIndicator = false
        stripScroll.translatesAutoresizingMaskIntoConstraints = false
        stripBand.addSubview(stripScroll)
        strip.axis = .horizontal
        strip.spacing = 0
        strip.alignment = .center
        strip.translatesAutoresizingMaskIntoConstraints = false
        stripScroll.addSubview(strip)
        // The last cell was cut flat by the band's end; a short fade says the strip scrolls.
        let fade = EdgeFadeView(color: EditorPalette.dynamic(.black, light: UIColor(white: 0.93, alpha: 1)))
        fade.translatesAutoresizingMaskIntoConstraints = false
        stripBand.addSubview(fade)
        NSLayoutConstraint.activate([
            stripBand.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stripBand.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            footer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Self.footerHeight),
            stripBand.bottomAnchor.constraint(equalTo: footer.topAnchor),
            stripBand.heightAnchor.constraint(equalToConstant: 50),
            line.leadingAnchor.constraint(equalTo: stripBand.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: stripBand.trailingAnchor),
            line.topAnchor.constraint(equalTo: stripBand.topAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            stripScroll.leadingAnchor.constraint(equalTo: stripBand.leadingAnchor, constant: 8),
            stripScroll.trailingAnchor.constraint(equalTo: stripBand.trailingAnchor, constant: -8),
            fade.trailingAnchor.constraint(equalTo: stripBand.trailingAnchor),
            fade.topAnchor.constraint(equalTo: stripBand.topAnchor, constant: 1),
            fade.bottomAnchor.constraint(equalTo: stripBand.bottomAnchor),
            fade.widthAnchor.constraint(equalToConstant: 36),
            stripScroll.topAnchor.constraint(equalTo: stripBand.topAnchor),
            stripScroll.bottomAnchor.constraint(equalTo: stripBand.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: stripScroll.contentLayoutGuide.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: stripScroll.contentLayoutGuide.trailingAnchor),
            strip.centerYAnchor.constraint(equalTo: stripScroll.frameLayoutGuide.centerYAnchor),
            strip.heightAnchor.constraint(equalToConstant: 34),
        ])
        scroll.contentInset.bottom = 50 + Self.footerHeight
        stripBand.isHidden = elementTab == .gifs
        footer.isHidden = fullScreen
        buildStrip()
    }

    /// The same page as its own full-screen window.
    private func openFullScreen() {
        let page = ElementsPage(library: library, insert: insert, insertGIF: insertGIF)
        page.fullScreen = true
        page.category = category
        page.elementTab = elementTab
        let nav = UINavigationController(rootViewController: page)
        nav.modalPresentationStyle = .fullScreen
        nav.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
        let presenter = presentingViewController
        dismiss(animated: false) { presenter?.present(nav, animated: true) }
    }

    private func buildStrip() {
        strip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for c in Category.all {
            var config = UIButton.Configuration.filled()
            switch c {
            case .recents:
                config.image = NibIcon.image("clock", configuration: UIImage.SymbolConfiguration(pointSize: 15))
            case .mine:
                config.image = NibIcon.image("person.crop.square", configuration: UIImage.SymbolConfiguration(pointSize: 15))
            case .pack(let i):
                // A pack shows as its first sticker (a strip of pack thumbnails).
                // The pack thumbnails are small (about 15 to 20 pt) in the 44 pt cells.
                config.image = BasicStickers.image(StickerPacks.packs[i].names[0], side: 19)?.withRenderingMode(.alwaysOriginal)
            }
            // The selected cell is a 38 x 28 pt capsule, #3896DF, in a 44 pt cell.
            config.background.cornerRadius = 14
            config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 3, leading: 3, bottom: 3, trailing: 3)
            // My Elements sits on a dark grey capsule when another category is selected.
            config.baseBackgroundColor = c == category ? UIColor(red: 56 / 255, green: 150 / 255, blue: 223 / 255, alpha: 1)
                : c == .mine ? UIColor(white: 0.16, alpha: 1) : .clear
            config.baseForegroundColor = c == category ? .white : .label
            config.contentInsets = .zero
            let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                category = c
                buildStrip()
                rebuild()
            })
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 44), b.heightAnchor.constraint(equalToConstant: 34)])
            b.accessibilityIdentifier = "elements.category.\(c.id)"
            b.accessibilityLabel = c.title
            if c == category { b.accessibilityTraits.insert(.selected) }
            strip.addArrangedSubview(b)
        }
    }

    private var refs: [ElementLibrary.Ref] {
        switch category {
        case .recents: library.recents
        case .mine: library.mine
        case .pack(let i): StickerPacks.packs[i].names.map { .basic($0) }
        }
    }

    override func build() {
        stack.addArrangedSubview(segments)
        segments.heightAnchor.constraint(equalToConstant: 33).isActive = true
        if elementTab == .gifs { return buildGIFs() }
        stack.addArrangedSubview(section(category.title))
        let refs = refs
        stack.addArrangedSubview(refs.isEmpty ? empty() : grid(refs))
    }

    /// GIFs: Nib is offline, so no GIF search; the GIFs a person adds from Files, and Add GIF.
    private func buildGIFs() {
        let gifs = library.gifs
        var config = UIButton.Configuration.filled()
        config.title = "Add GIF from Files"
        config.image = NibIcon.image("folder")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        let add = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.pickGIF() })
        add.accessibilityIdentifier = "elements.addGIF"
        if gifs.isEmpty {
            let v = emptyState(symbol: "photo.stack", title: "No GIFs",
                               body: "Betternotes works offline, so it has no GIF search. Add GIFs from Files and they stay here.")
            stack.addArrangedSubview(v)
            stack.addArrangedSubview(add)
            return
        }
        stack.addArrangedSubview(add)
        let columns = 3
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 8
        for start in stride(from: 0, to: gifs.count, by: columns) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 8
            for k in 0..<columns {
                guard start + k < gifs.count else { row.addArrangedSubview(UIView()); continue }
                let url = gifs[start + k]
                var c = UIButton.Configuration.plain()
                c.image = UIImage(contentsOfFile: url.path).map { Self.fit($0, side: 110) }
                c.contentInsets = .zero
                let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                    guard let data = try? Data(contentsOf: url) else { return }
                    self?.dismiss(animated: true)
                    self?.insertGIF(data)
                })
                b.accessibilityIdentifier = "elements.gif.\(start + k)"
                b.heightAnchor.constraint(equalToConstant: 110).isActive = true
                row.addArrangedSubview(b)
            }
            rows.addArrangedSubview(row)
        }
        stack.addArrangedSubview(rows)
    }

    private func pickGIF() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.gif], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }

    private func emptyState(symbol: String, title titleText: String, body bodyText: String) -> UIView {
        let icon = UIImageView(image: NibIcon.image(symbol, configuration: UIImage.SymbolConfiguration(pointSize: 34)))
        icon.tintColor = .label
        icon.contentMode = .center
        let title = UILabel()
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textAlignment = .center
        title.text = titleText
        let body = UILabel()
        body.font = .systemFont(ofSize: 16)
        body.textColor = .secondaryLabel
        body.numberOfLines = 0
        body.textAlignment = .center
        body.text = bodyText
        let v = UIStackView(arrangedSubviews: [icon, title, body])
        v.axis = .vertical
        v.spacing = 10
        v.isLayoutMarginsRelativeArrangement = true
        // The icon's centre 279 pt into the panel (the page's top inset is 0).
        v.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 109, leading: 30, bottom: 30, trailing: 30)
        v.accessibilityIdentifier = "elements.empty"
        return v
    }

    private func empty() -> UIView {
        category == .mine
            ? emptyState(symbol: "star.bubble", title: "No Elements Yet",
                         body: "Select something with the lasso, then choose Create Element in its More menu.")
            : emptyState(symbol: "star.bubble", title: "No Recent Elements",
                         body: "After you insert or create an element, it appears here.")
    }

    private func grid(_ refs: [ElementLibrary.Ref]) -> UIView {
        let columns = fullScreen ? 9 : 4
        let side: CGFloat = 76
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 12
        for start in stride(from: 0, to: refs.count, by: columns) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 12
            for k in 0..<columns {
                guard start + k < refs.count else {
                    row.addArrangedSubview(UIView())
                    continue
                }
                let ref = refs[start + k]
                var config = UIButton.Configuration.plain()
                config.image = library.thumbnail(ref, side: side).map { Self.fit($0, side: side) }
                config.contentInsets = .zero
                let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                    // The popover goes away, then the element lands on the page.
                    self?.dismiss(animated: true)
                    self?.insert(ref)
                })
                b.imageView?.contentMode = .scaleAspectFit
                b.heightAnchor.constraint(equalToConstant: side).isActive = true
                switch ref {
                case .basic(let name):
                    b.accessibilityLabel = BasicStickers.title(name)
                    b.accessibilityIdentifier = "elements.basic.\(name)"
                case .mine:
                    b.accessibilityLabel = "Element"
                    b.accessibilityIdentifier = "elements.item.\(start + k)"
                    b.tag = start + k
                    b.addInteraction(UIContextMenuInteraction(delegate: self))
                }
                row.addArrangedSubview(b)
            }
            rows.addArrangedSubview(row)
        }
        return rows
    }
}

extension ElementsPage: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            try? library.addGIF(data)
        }
        rebuild()
    }
}

extension ElementsPage {
    /// `image` scaled to fit a `side` square (My Elements are stored at their full size).
    static func fit(_ image: UIImage, side: CGFloat) -> UIImage {
        let k = min(side / max(image.size.width, 1), side / max(image.size.height, 1), 1)
        let size = CGSize(width: image.size.width * k, height: image.size.height * k)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .withRenderingMode(.alwaysOriginal)
    }
}

extension ElementsPage: UIContextMenuInteractionDelegate {
    /// A long press on one of My Elements: Delete.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let tag = interaction.view?.tag, refs.indices.contains(tag) else { return nil }
        let ref = refs[tag]
        return UIContextMenuConfiguration.nib(from: interaction.view, at: location, identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Delete", image: NibIcon.image("trash"), attributes: .destructive) { [weak self] _ in
                    self?.library.remove(ref)
                    self?.rebuild()
                },
            ])
        }
    }
}

/// A clear-to-`color` horizontal fade (the trailing end of a scrolling strip).
final class EdgeFadeView: UIView {
    private let color: UIColor
    private let gradient = CAGradientLayer()

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(gradient)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: EdgeFadeView, _: UITraitCollection) in v.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let c = color.resolvedColor(with: traitCollection)
        gradient.colors = [c.withAlphaComponent(0).cgColor, c.cgColor]
        gradient.frame = bounds
    }
}
