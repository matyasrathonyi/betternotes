import AppKit
import CoreGraphics
import Foundation
import Testing
import NibInk
import NibInkFile
import NibStroke

/// Makes the test process safe for PencilKit's data types. Touch `InkHost.ready` before any PencilKit call.
///
/// `swift test` runs tests in `swiftpm-testing-helper`, which has no bundle identifier; `PKDrawing(strokes:)` then
/// traps in PencilKit's CFPreferences code. The main bundle's info dictionary gets one in memory. (No test renders with
/// PencilKit any more: pictures come from `vectorRaster`, Nib's own renderer.)
enum InkHost {
    static let ready: Void = {
        if let info = CFBundleGetInfoDictionary(CFBundleGetMainBundle()), Bundle.main.bundleIdentifier == nil {
            let dict = unsafeBitCast(info, to: NSMutableDictionary.self)
            dict["CFBundleIdentifier"] = "com.matyasrathonyi.nib.tests"
        }
    }()
}

/// Deterministic random numbers (SplitMix64), so fixtures are the same on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let letterPage = CGRect(x: 0, y: 0, width: 612, height: 792)

/// RGBA pixels of `strokes` drawn by Nib's own vector renderer (`EngineInk.drawVector`, the export and thumbnail
/// path) into a bitmap context made here: `rect` in page points at `scale`, top row first, transparent background,
/// premultiplied sRGB. No PencilKit rendering.
func vectorRaster(_ strokes: [EngineStroke], rect: CGRect = letterPage, scale: CGFloat = 2) -> [UInt8] {
    let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    buf.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        EngineInk.drawVector(strokes, in: ctx)
    }
    return buf
}

/// The strokes through Nib's ink file and back (`NibDrawing.fileData`, `init(fileData:)`), as a page stores them.
func throughFile(_ strokes: [EngineStroke]) throws -> [EngineStroke] {
    try NibDrawing(fileData: NibDrawing(strokes: strokes, createdAt: Date(timeIntervalSince1970: 1_793_000_000)).fileData()).strokes
}

struct PixelDiff: CustomStringConvertible {
    var differing = 0
    var inked = 0
    var maxDelta = 0
    var fraction: Double { inked == 0 ? 0 : Double(differing) / Double(inked) }
    var description: String {
        "\(differing) of \(inked) inked px differ (\(String(format: "%.4f", fraction * 100))%), max channel delta \(maxDelta)"
    }
}

func pixelDiff(_ a: [UInt8], _ b: [UInt8]) -> PixelDiff {
    var r = PixelDiff()
    var i = 0
    while i < a.count {
        if a[i + 3] > 0 || b[i + 3] > 0 { r.inked += 1 }
        var d = 0
        for k in 0..<4 { d = max(d, abs(Int(a[i + k]) - Int(b[i + k]))) }
        if d > 0 { r.differing += 1; r.maxDelta = max(r.maxDelta, d) }
        i += 4
    }
    return r
}

nonisolated(unsafe) let fixtureColors: [NSColor] = [
    NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
    NSColor(srgbRed: 0.0, green: 0.48, blue: 1.0, alpha: 1),
    NSColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: 1),
    NSColor(srgbRed: 0.1, green: 0.6, blue: 0.2, alpha: 0.6),
    NSColor(displayP3Red: 0.9, green: 0.75, blue: 0.0, alpha: 1),
]

func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
