import CoreGraphics
import Foundation
import ImageIO
import Testing
import NibFormat
@testable import NibRender

/// The Route cover family and old covers drawing as Route designs.
@Suite struct RouteCoversTests {
    // MARK: Catalogue

    @Test func groupsDesignsAndColourwaysMatchTheMockup() {
        #expect(CoverCatalog.groups.map(\.name) == ["Routes", "Lines", "Crossings"])
        #expect(CoverCatalog.groups.map { $0.designs.map(\.name) } == [
            ["Junction", "Bundle", "Jog", "Transfer"], ["Bow", "Highway", "Spread", "Bend"],
            ["Crossing", "Overpass", "Stagger", "Switch"],
        ])
        #expect(CoverCatalog.designs.count == 12)
        let ids = CoverCatalog.designs.map(\.id)
        #expect(Set(ids).count == 12)
        #expect(CoverCatalog.colors.map(\.name) == ["Metro", "Tangerine", "Harbor", "Jade", "Ruby", "Graphite", "Midnight",
                                                    "Lemon", "Slate", "Coral"])
        let expected: [String: [String]] = [
            "junction": CoverCatalog.colors.map(\.id),
            "bundle": ["harbor", "ruby", "lemon", "jade", "coral", "slate"],
            "jog": ["tangerine", "slate", "midnight", "metro", "jade"],
            "transfer": ["jade", "coral", "harbor", "graphite", "lemon"],
            "bow": ["lemon", "metro", "midnight", "jade", "coral", "slate"],
            "highway": ["slate", "tangerine", "ruby", "graphite", "harbor"],
            "spread": ["coral", "jade", "lemon", "midnight", "metro"],
            "bend": ["ruby", "graphite", "tangerine", "harbor", "slate"],
            "crossing": ["jade", "lemon", "metro", "tangerine", "midnight"],
            "overpass": ["tangerine", "ruby", "harbor", "midnight", "lemon"],
            "stagger": ["metro", "slate", "jade", "graphite", "coral"],
            "switch": ["harbor", "coral", "ruby", "slate", "lemon", "graphite"],
        ]
        for d in CoverCatalog.designs { #expect(d.variants.map(\.id) == expected[d.id], "\(d.name)") }
        #expect(CoverCatalog.designs.map(\.variants.count) == [10, 6, 5, 5, 6, 5, 5, 5, 5, 5, 5, 6])
        // Bundle has no dark colourway (no racing stripes).
        #expect(!CoverCatalog.bundle.variants.contains { $0.isDark })
    }

    /// No group or design name of the old catalogue survives.
    @Test func noOldNames() {
        let old: Set<String> = ["Simple", "Colorful", "Geometric", "Celebration", "Patterns", "Brown", "Black and White",
                                "Journey", "Bright", "Solid", "Plain", "Checkbox", "Dots", "Sticks", "Waves", "Zigzag",
                                "Stats", "Fluid", "Ripple", "Liquid", "Worms", "Brushes", "Circle And Dots", "Flowers",
                                "Seeds", "Soft", "Koi", "Lotus", "Line Waves", "Letters", "Lines", "Line Waves Black",
                                "WWW", "Blossom", "Fruitful", "Luck", "Wealth"]
        // "Lines" is a Route group name but no longer a design name.
        #expect(Set(CoverCatalog.designs.map(\.name)).isDisjoint(with: old))
        #expect(Set(CoverCatalog.groups.map(\.name)).isDisjoint(with: old.subtracting(["Lines"])))
    }

    @Test func darkGroundsDotsAndRims() {
        for v in CoverCatalog.colors {
            let dark = ["graphite", "midnight"].contains(v.id)
            #expect(v.isDark == dark, "\(v.name)")
            #expect(v.dot == (dark ? v.base : v.primary), "\(v.name)")
            // Pale grounds get the light-mode rim, dark grounds the dark-mode rim (for contrast).
            #expect(v.needsLightRim == !dark, "\(v.name)")
            #expect(v.needsDarkRim == dark, "\(v.name)")
        }
    }

    // MARK: Art

    /// Every design draws lines (not just its ground) in every colourway, and draws the same twice.
    @Test func everyColourwayDrawsArtDeterministically() throws {
        for d in CoverCatalog.designs {
            for v in d.variants {
                let a = try #require(CoverRenderer.makeImage(d, variant: v, pixelWidth: 118, pixelHeight: 153))
                let b = try #require(CoverRenderer.makeImage(d, variant: v, pixelWidth: 118, pixelHeight: 153))
                let pa = pixels(a)
                #expect(pa == pixels(b), "\(d.name) \(v.name)")
                let art = artFraction(pa, ground: v.base)
                #expect(art > 0.04, "\(d.name) \(v.name): \(art)")
            }
        }
    }

    /// The twelve compositions differ from each other in the same colours.
    @Test func everyDesignIsUnique() throws {
        let probe = CoverCatalog.metro
        let images = try CoverCatalog.designs.map { try #require(CoverRenderer.makeImage($0, variant: probe, pixelWidth: 60, pixelHeight: 78)) }
        let buffers = images.map(pixels)
        for i in buffers.indices {
            for j in buffers.indices where j > i {
                let differing = stride(from: 0, to: buffers[i].count, by: 4).filter { buffers[i][$0..<$0 + 3] != buffers[j][$0..<$0 + 3] }.count
                #expect(Double(differing) / Double(60 * 78) > 0.05,
                        "\(CoverCatalog.designs[i].name) vs \(CoverCatalog.designs[j].name)")
            }
        }
    }

    /// The favourite star's corner (x over 66, y under 28 on the 100 x 129.4 canvas) shows only ground.
    @Test func starZoneStaysClear() throws {
        let w = 200, h = 259
        let x0 = Int((CoverRenderer.starZone.minX / CoverRenderer.canvas.width * CGFloat(w)).rounded(.up)) + 1
        let y1 = Int(CoverRenderer.starZone.maxY / CoverRenderer.canvas.height * CGFloat(h)) - 1
        for d in CoverCatalog.designs {
            for v in d.variants {
                let image = try #require(CoverRenderer.makeImage(d, variant: v, pixelWidth: w, pixelHeight: h))
                let px = pixels(image), g = rgb(v.base)
                var off = 0
                for y in 0..<y1 { for x in x0..<w { let i = (y * w + x) * 4; if !close(px[i..<i + 3], g) { off += 1 } } }
                #expect(off == 0, "\(d.name) \(v.name): \(off) pixels of art in the star zone")
            }
        }
    }

    // MARK: Old covers

    /// Every design id of the old, deleted cover catalogue.
    static let oldDesignIDs = ["journey", "bright", "simple", "solid", "plain", "stats", "fluid", "ripple", "liquid", "worms",
                               "checkbox", "dots", "sticks", "waves", "zigzag", "blossom", "fruitful", "luck", "wealth",
                               "brushes", "circle-and-dots", "flowers", "geometric", "seeds", "soft", "koi", "lotus",
                               "line-waves", "letters", "lines", "line-waves-black", "www"]

    @Test func everyOldDesignMapsToARouteDesign() {
        #expect(Set(CoverCatalog.legacyDesigns.keys) == Set(Self.oldDesignIDs))
        for id in Self.oldDesignIDs {
            let route = CoverCatalog.legacyDesigns[id]
            #expect(CoverCatalog.design(id: route) != nil, "\(id) -> \(route ?? "nil")")
        }
        // Every old variant colour is known, and every one names an old design.
        #expect(CoverCatalog.legacyBases.count == 126)
        for key in CoverCatalog.legacyBases.keys {
            #expect(Self.oldDesignIDs.contains(String(key.split(separator: "/")[0])), "\(key)")
        }
    }

    /// Every old design and variant, as stored (design id, variant id, base rgba), resolves to its Route
    /// design in one of that design's colourways and draws art over the ground.
    @Test func everyOldCoverDrawsItsRouteDesign() throws {
        for (key, hex) in CoverCatalog.legacyBases.sorted(by: { $0.key < $1.key }) {
            let parts = key.split(separator: "/").map(String.init)
            let stored = Cover.design(parts[0], variant: parts[1], rgba: try #require(RGBA(hex: hex)))
            let (design, variant) = try #require(CoverCatalog.resolve(stored), "\(key)")
            #expect(design.id == CoverCatalog.legacyDesigns[parts[0]], "\(key)")
            #expect(design.variants.contains(variant), "\(key)")
            // The New Notebook defaults store no colour: the old variant's base colour gives the same result.
            let fromIDs = CoverCatalog.resolve(design: parts[0], variant: parts[1], rgba: nil)
            #expect(fromIDs.0 == design && fromIDs.1 == variant, "\(key)")
            let image = try #require(PaperRenderer.makeImage(.cover(stored), pageSize: .letter, pixelWidth: 61))
            #expect(artFraction(pixels(image), ground: variant.base) > 0.04, "\(key)")
        }
    }

    /// The nearest colourway follows the stored colour: dark covers stay dark where the design has a dark
    /// colourway.
    @Test func oldColoursPickTheNearestColourway() {
        // Journey Navy (#1E2240) is now Junction Midnight; Journey Eraser (pale grey) a pale ground.
        #expect(CoverCatalog.resolve(.design("journey", variant: "navy", rgba: RGBA(hex: "#1E2240FF")!))?.1 == CoverCatalog.midnight)
        #expect(CoverCatalog.resolve(.design("journey", variant: "eraser", rgba: RGBA(hex: "#E5E3E0FF")!))?.1.isDark == false)
        // Black and White's Black draws a dark ground in Highway (Graphite).
        #expect(CoverCatalog.resolve(.design("line-waves-black", variant: "black", rgba: RGBA(hex: "#151517FF")!))?.1
                == CoverCatalog.graphite)
        // Deterministic: the same input twice gives the same answer.
        let a = CoverCatalog.resolve(.design("bright", variant: "sky", rgba: RGBA(hex: "#4FD3F2FF")!))
        let b = CoverCatalog.resolve(.design("bright", variant: "sky", rgba: RGBA(hex: "#4FD3F2FF")!))
        #expect(a?.0 == b?.0 && a?.1 == b?.1)
    }

    /// A notebook manifest cover and a cover page written by the old catalogue decode and draw.
    @Test func sampleOldCoverDecodesAndResolves() throws {
        let json = ##"{"kind":"color","rgba":"#1E2240FF","design":"journey","variant":"navy"}"##
        let cover = try JSONDecoder().decode(Cover.self, from: Data(json.utf8))
        #expect(cover.design == "journey" && cover.variant == "navy")
        let (design, variant) = try #require(CoverCatalog.resolve(cover))
        #expect(design == CoverCatalog.junction && variant == CoverCatalog.midnight)
        // Re-encoding keeps the stored ids: files are never rewritten to the new names.
        let again = try JSONDecoder().decode(Cover.self, from: JSONEncoder().encode(cover))
        #expect(again == cover)

        let page = ##"{"kind":"cover","rgba":"#4FD3F2FF","design":"bright","variant":"sky"}"##
        let paper = try JSONDecoder().decode(Paper.self, from: Data(page.utf8))
        let image = try #require(PaperRenderer.makeImage(paper, pageSize: .letter, pixelWidth: 61))
        let (_, pageVariant) = try #require(CoverCatalog.resolve(paper.coverValue))
        #expect(artFraction(pixels(image), ground: pageVariant.base) > 0.04)
    }

    @Test func unknownIDsFallBackToTheDefault() throws {
        let unknown = Cover(kind: .color, design: "future-design", variant: "x")
        let (design, variant) = try #require(CoverCatalog.resolve(unknown))
        #expect(design == CoverCatalog.defaultDesign && variant == CoverCatalog.defaultVariant)
        #expect(CoverCatalog.resolve(design: nil, variant: nil, rgba: nil) == (CoverCatalog.junction, CoverCatalog.metro))
        // No rgba and an unknown id still draws the default design, not a blank page.
        let image = try #require(PaperRenderer.makeImage(.cover(unknown), pageSize: .letter, pixelWidth: 61))
        #expect(artFraction(pixels(image), ground: CoverCatalog.metro.base) > 0.04)
        // A Route design with an unknown colourway takes the one nearest its stored colour, else the first.
        #expect(CoverCatalog.resolve(.design("bow", variant: "nope", rgba: CoverCatalog.midnight.base))?.1 == CoverCatalog.midnight)
        #expect(CoverCatalog.resolve(Cover(kind: .color, design: "bow", variant: "nope"))?.1 == CoverCatalog.bow.variants[0])
    }

    @Test func routeCoverRoundTrips() throws {
        for d in CoverCatalog.designs {
            for v in d.variants {
                let cover = d.cover(v)
                #expect(cover.design == d.id && cover.variant == v.id && cover.rgba == v.base)
                let decoded = try JSONDecoder().decode(Cover.self, from: JSONEncoder().encode(cover))
                #expect(decoded == cover)
                let resolved = try #require(CoverCatalog.resolve(decoded))
                #expect(resolved.0 == d && resolved.1 == v)
                let page = try #require(CoverCatalog.resolve(Paper.cover(decoded).coverValue))
                #expect(page.0 == d && page.1 == v)
            }
        }
    }

    // MARK: Contact sheet

    /// `NIB_CONTACT_SHEET=<folder>` writes every cover in every colourway as one PNG, for looking at the art.
    @Test func contactSheet() throws {
        guard let out = ProcessInfo.processInfo.environment["NIB_CONTACT_SHEET"] else { return }
        let tw = 236, th = 306, pad = 20, cols = 10
        let cells = CoverCatalog.designs.map { d in d.variants.map { (d, $0) } }
        let W = cols * (tw + pad) + pad, H = cells.count * (th + pad) + pad
        let ctx = try #require(CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for (r, row) in cells.enumerated() {
            for (c, cell) in row.enumerated() {
                guard let img = CoverRenderer.makeImage(cell.0, variant: cell.1, pixelWidth: tw, pixelHeight: th) else { continue }
                ctx.draw(img, in: CGRect(x: pad + c * (tw + pad), y: H - (r + 1) * (th + pad), width: tw, height: th))
            }
        }
        let url = URL(fileURLWithPath: out).appending(path: "route-covers.png")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    // MARK: Helpers

    private func rgb(_ c: RGBA) -> [UInt8] {
        let k = c.components!
        return [k.red, k.green, k.blue].map { UInt8(($0 * 255).rounded()) }
    }

    private func close(_ a: ArraySlice<UInt8>, _ b: [UInt8]) -> Bool {
        zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
    }

    /// The share of pixels that are not the ground colour.
    private func artFraction(_ px: [UInt8], ground: RGBA) -> Double {
        let g = rgb(ground)
        let n = px.count / 4
        let off = stride(from: 0, to: px.count, by: 4).filter { !close(px[$0..<$0 + 3], g) }.count
        return Double(off) / Double(n)
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }
}
