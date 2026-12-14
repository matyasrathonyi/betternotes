import SwiftUI
import UIKit
import NibFormat
import NibRender

/// Built-in folder colors (cover colours are the Route colourways in `CoverCatalog`).
enum LibraryPalette {
    struct Swatch: Identifiable, Hashable {
        let id: String
        let name: String
        let rgba: RGBA
    }

    /// Folder palette, dark row then light row, nine each (Nib's own values).
    static let folderDark: [Swatch] = [
        Swatch(id: "red-dark", name: "Dark Red", rgba: RGBA(hex: "#9E2A2BFF")!),
        Swatch(id: "brown", name: "Brown", rgba: RGBA(hex: "#A1471FFF")!),
        Swatch(id: "amber", name: "Amber", rgba: RGBA(hex: "#8C6100FF")!),
        Swatch(id: "green-dark", name: "Dark Green", rgba: RGBA(hex: "#13702AFF")!),
        Swatch(id: "blue-dark", name: "Dark Blue", rgba: RGBA(hex: "#3157B8FF")!),
        Swatch(id: "purple", name: "Purple", rgba: RGBA(hex: "#6C3FB2FF")!),
        Swatch(id: "magenta", name: "Magenta", rgba: RGBA(hex: "#913372FF")!),
        Swatch(id: "gray-dark", name: "Dark Gray", rgba: RGBA(hex: "#5F5F61FF")!),
        Swatch(id: "black", name: "Black", rgba: RGBA(hex: "#262224FF")!),
    ]
    static let folderLight: [Swatch] = [
        Swatch(id: "red", name: "Red", rgba: RGBA(hex: "#FF5F5FFF")!),
        Swatch(id: "orange", name: "Orange", rgba: RGBA(hex: "#FF9F45FF")!),
        Swatch(id: "yellow", name: "Yellow", rgba: RGBA(hex: "#FFCD22FF")!),
        Swatch(id: "green", name: "Green", rgba: RGBA(hex: "#5AD35DFF")!),
        Swatch(id: "blue", name: "Light Blue", rgba: RGBA(hex: "#7DBDF8FF")!),
        Swatch(id: "lavender", name: "Lavender", rgba: RGBA(hex: "#CFA4F7FF")!),
        Swatch(id: "pink", name: "Pink", rgba: RGBA(hex: "#FF8CC6FF")!),
        Swatch(id: "gray", name: "Light Gray", rgba: RGBA(hex: "#BEB9B2FF")!),
        Swatch(id: "white", name: "White", rgba: RGBA(hex: "#FFFFFFFF")!),
    ]
    static let folders: [Swatch] = folderDark + folderLight

    /// Light blue, the default folder colour; folders made before a colour was chosen show it too.
    static let defaultFolder = folderLight[4].rgba
}

extension Color {
    init(rgba: RGBA) {
        let c = rgba.components ?? (0, 0, 0, 1)
        self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }
}

extension RGBA {
    /// The sRGB value of a SwiftUI colour (custom colour picker), opaque.
    init?(color: Color) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        func byte(_ v: CGFloat) -> String { String(format: "%02X", Int((min(max(v, 0), 1) * 255).rounded())) }
        self.init(hex: "#\(byte(r))\(byte(g))\(byte(b))FF")
    }

    /// Relative luminance in 0...1, for picking readable text on a color.
    var luminance: Double {
        guard let c = components else { return 0 }
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue)
    }
}

/// Draws a page's paper with the shared `PaperRenderer`, so previews match the editor.
struct PaperPreview: View {
    let paper: Paper
    let pageSize: Size
    /// The notebook package folder, for PDF paper.
    var assetRoot: URL?

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                PaperRenderer.draw(paper, pageSize: pageSize, in: cg,
                                   rect: CGRect(origin: .zero, size: size), minimumLineWidth: 0.5,
                                   assetRoot: assetRoot)
            }
        }
        .aspectRatio(CGFloat(pageSize.w / pageSize.h), contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// A solid color notebook cover with a band near the spine edge and the title on a label.
struct CoverArt: View {
    let rgba: RGBA
    let title: String
    var showsTitle = true

    /// Width kept free at the right of the cover label for the favourite star (its glyph is about
    /// 17 pt wide, centred 22 pt from the cover's right edge).
    static let starReserve: CGFloat = 38

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let dark = rgba.luminance < 0.35
            ZStack(alignment: .topLeading) {
                Color(rgba: rgba)
                // Elastic band near the right edge.
                Rectangle()
                    .fill(Color.black.opacity(dark ? 0.35 : 0.18))
                    .frame(width: max(3, w * 0.045))
                    .offset(x: w * 0.86)
                if showsTitle, !title.isEmpty {
                    // The library's favourite star sits in the cover's top-right 44 pt corner: the
                    // label stops short of it (it used to run under the star on long titles).
                    let reserved: CGFloat = w >= 100 ? Self.starReserve : 0
                    Text(title)
                        .font(.system(size: max(8, w * 0.1), weight: .semibold))
                        .foregroundStyle(dark ? Color.white.opacity(0.92) : Color.black.opacity(0.75))
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .frame(width: max(w * 0.4, min(w * 0.68, w * 0.9 - reserved)), alignment: .leading)
                        .offset(x: w * 0.1, y: geo.size.height * 0.12)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A notebook as a book, for the Trash Bin and the Move and folder sheets: designed covers (the
/// catalogue, rendered off the main thread and cached) or `LibraryCover` (colour covers, and the
/// first page's thumbnail decoded off the main thread into its capped cache). Fits its frame at the
/// first page's aspect.
struct NotebookCover: View {
    let title: String
    let info: NotebookInfo?
    let url: URL
    var showsTitle = true

    /// Book shape: square-ish spine on the left, rounder page edge on the right.
    static func shape(_ width: CGFloat) -> UnevenRoundedRectangle {
        let r = max(2, width * 0.05)
        return UnevenRoundedRectangle(topLeadingRadius: r * 0.4, bottomLeadingRadius: r * 0.4,
                                      bottomTrailingRadius: r, topTrailingRadius: r)
    }

    var aspect: CGFloat {
        guard let s = info?.firstPageSize, s.w > 0, s.h > 0 else { return 612.0 / 792.0 }
        return CGFloat(s.w / s.h)
    }

    var body: some View {
        GeometryReader { geo in
            let size = LibraryCover.size(for: info, fitting: geo.size)
            if let (design, variant) = CoverCatalog.resolve(info?.cover) {
                // Designed covers carry no title.
                let shape = Self.shape(size.width)
                CoverDesignThumbnail(design: design, variant: variant)
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .overlay(CoverRim(variant: variant, shape: shape))
                    .background(shape.fill(Color.black.opacity(0.16)).offset(y: 2))
            } else {
                LibraryCover(title: title, info: info, url: url, size: size, showsTitle: showsTitle)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
    }
}

/// A folder icon (Nib's own drawing): a darker back whose tab rises at the top left
/// and slopes down into the body, a lighter front panel shaded a little lighter at the top with a thin
/// highlight on its upper edge, and the folder's icon on the front: an SF Symbol or an emoji.
struct FolderGlyph: View {
    let rgba: RGBA?
    var icon: String? = nil

    var body: some View {
        let base = rgba ?? LibraryPalette.defaultFolder
        let color = Color(rgba: base)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let r = max(3, w * 0.085)
            ZStack(alignment: .topLeading) {
                FolderBackShape(radius: r)
                    .fill(color)
                    .overlay(FolderBackShape(radius: r).fill(Color.black.opacity(0.12)))
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .fill(LinearGradient(colors: [color.mix(with: .white, by: 0.12), color],
                                         startPoint: .top, endPoint: .init(x: 0.5, y: 0.45)))
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: r, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), .clear],
                                                         startPoint: .top, endPoint: .init(x: 0.5, y: 0.12)),
                                          lineWidth: max(0.5, w * 0.006))
                    }
                    .frame(width: w, height: h * 0.82)
                    .overlay { iconView(size: min(w, h) * 0.3) }
                    .offset(y: h * 0.18)
            }
        }
        .aspectRatio(145.0 / 124.0, contentMode: .fit)
        .shadow(color: .black.opacity(0.12), radius: 3, x: 0, y: 1)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func iconView(size: CGFloat) -> some View {
        if let icon, icon != FolderIcon.none {
            if FolderIcon.isSymbol(icon) {
                Image(systemName: icon)
                    .font(.system(size: size, weight: .regular))
                    .foregroundStyle(Color.black.opacity(0.42))
            } else {
                Text(icon).font(.system(size: size * 1.1))
            }
        }
    }
}

/// The folder's back: a body from 9% down with a tab across the left 40% that slopes into it.
private nonisolated struct FolderBackShape: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, r = radius
        let tabTop = rect.minY, bodyTop = rect.minY + h * 0.08
        let tabEnd = rect.minX + w * 0.36, slopeEnd = rect.minX + w * 0.44
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: tabTop + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: tabTop), control: CGPoint(x: rect.minX, y: tabTop))
        p.addLine(to: CGPoint(x: tabEnd - r * 0.5, y: tabTop))
        // The tab's edge eases down into the body.
        p.addCurve(to: CGPoint(x: slopeEnd, y: bodyTop),
                   control1: CGPoint(x: tabEnd + r * 0.3, y: tabTop),
                   control2: CGPoint(x: tabEnd + r * 0.2, y: bodyTop))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: bodyTop))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: bodyTop + r), control: CGPoint(x: rect.maxX, y: bodyTop))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Library dates: "Today at 12:25 AM", "Oct 27, 2026 at 2:29 AM".
enum LibraryDate {
    static func string(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today at \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday at \(time)" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
