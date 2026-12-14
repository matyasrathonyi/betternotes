// Makes the two bench PDFs (no private content, deterministic):
//   makepdf text OUT.pdf [PAGES]    A4 pages of generated prose (Times 11 pt, two columns), default 300 pages
//   makepdf images OUT.pdf [PAGES]  A4 pages, each one full-page generated photo-like image (JPEG, 1654 x 2339 px, 200 dpi,
//                                   seeded noise over gradients and shapes) plus a caption, default 40 pages
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

var rng: UInt64 = 0x9E3779B97F4A7C15
func rand() -> UInt64 { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng }
func randf() -> Double { Double(rand() % 1_000_000) / 1_000_000 }

let words = """
the of and to in a is that for it as was with be by on not he this are or his from at which but have an they you
were her she there one all we their been has when who will more no if out so said what up its about into than them
can only other new some could time these two may then do first any my now such like our over man me even most made
after also did many before must through back years where much your way well down should because each just those
people how too little state good very make world still own see men work long get here between both life being under
river mountain garden harbour engine valley letter window market station library village bridge winter summer
""".split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)

func sentence() -> String {
    let n = 6 + Int(rand() % 14)
    var s = (0..<n).map { _ in words[Int(rand() % UInt64(words.count))] }.joined(separator: " ")
    s = s.prefix(1).uppercased() + s.dropFirst()
    return s + (rand() % 5 == 0 ? "? " : ". ")
}

let a4 = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: makepdf text|images OUT.pdf [PAGES]"); exit(2) }
let pages = args.count > 3 ? Int(args[3])! : (args[1] == "text" ? 300 : 40)
var box = a4
guard let ctx = CGContext(URL(fileURLWithPath: args[2]) as CFURL, mediaBox: &box,
                          [kCGPDFContextTitle as String: "Nib bench \(args[1])"] as CFDictionary) else { exit(1) }

func drawText(_ text: String, in rect: CGRect, size: CGFloat) {
    let font = CTFontCreateWithName("Times-Roman" as CFString, size, nil)
    let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let fs = CTFramesetterCreateWithAttributedString(attr)
    let path = CGPath(rect: rect, transform: nil)
    CTFrameDraw(CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), path, nil), ctx)
}

if args[1] == "text" {
    for p in 1...pages {
        ctx.beginPDFPage(nil)
        drawText("Nib bench text, page \(p)", in: CGRect(x: 50, y: 790, width: 495, height: 20), size: 9)
        for col in 0..<2 {
            var t = ""
            for para in 0..<5 { t += (0..<(4 + Int(rand() % 4))).map { _ in sentence() }.joined() + (para < 4 ? "\n\n" : "") }
            drawText(t, in: CGRect(x: 50 + CGFloat(col) * 255, y: 50, width: 240, height: 730), size: 11)
        }
        ctx.endPDFPage()
    }
} else {
    let w = 1654, h = 2339
    for p in 1...pages {
        let cs = CGColorSpaceCreateDeviceRGB()
        let img = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let c1 = CGColor(red: randf(), green: randf(), blue: randf(), alpha: 1)
        let c2 = CGColor(red: randf(), green: randf(), blue: randf(), alpha: 1)
        let grad = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1])!
        img.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
        for _ in 0..<400 {
            img.setFillColor(CGColor(red: randf(), green: randf(), blue: randf(), alpha: 0.25 + 0.5 * randf()))
            let r = CGFloat(20 + rand() % 400)
            img.fillEllipse(in: CGRect(x: CGFloat(rand() % UInt64(w)), y: CGFloat(rand() % UInt64(h)), width: r, height: r * CGFloat(0.5 + randf())))
        }
        // Fine noise so JPEG cannot compress the page to nothing (photo-like detail).
        let data = img.data!.assumingMemoryBound(to: UInt8.self)
        let bpr = img.bytesPerRow
        for y in 0..<h { for x in 0..<w { let o = y * bpr + x * 4; let n = Int(rand() % 21) - 10
            for k in 0..<3 { data[o + k] = UInt8(max(0, min(255, Int(data[o + k]) + n))) } } }
        let cg = img.makeImage()!
        let jpeg = NSMutableData()
        let dst = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dst)
        let jimg = CGImage(jpegDataProviderSource: CGDataProvider(data: jpeg)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        ctx.beginPDFPage(nil)
        ctx.draw(jimg, in: CGRect(x: 30, y: 60, width: 535.28, height: 757))
        drawText("Nib bench images, page \(p)", in: CGRect(x: 30, y: 20, width: 535, height: 30), size: 12)
        ctx.endPDFPage()
    }
}
ctx.closePDF()
