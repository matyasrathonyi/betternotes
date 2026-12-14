import UIKit
import Vision
import NibFormat
import NibSearch
import NibStore
import NibEditing
import NibInk
import NibInkFile
import NibStroke

/// On-device handwriting recognition for search. Never on the main thread, never in the drawing path:
/// it runs only for search, on page values (`NibDrawing` is a Sendable value type).
///
/// Vision's `RecognizeTextRequest` (accurate, language correction on) reads the page's handwriting rasterised by Nib
/// (`InkOCRRaster`: plain black lines on white, highlighter strokes left out, eraser masks applied). It gives word boxes,
/// stored with the text, so every match can be highlighted. PencilKit's `PKStrokeRecognizer`, which added the
/// words Vision missed (without geometry), is no longer used.
nonisolated struct HandwritingRecognizer: Sendable {
    /// Everything that changes the output: engines, their versions and languages. Part of the cache key.
    let configuration: String

    /// "vision3x2": Vision on Nib's raster, read at two scales; "nib1": the raster made from Nib's own strokes, without PencilKit's recogniser
    /// (results of the merged Vision and PencilKit pipeline, whose PencilKit lines had no boxes, are not reused).
    init() {
        configuration = "vision3x2/nib1"
    }

    /// Recognises one page's ink. Empty when the page has no ink or nothing was recognised.
    func recognize(_ ink: NibDrawing) async -> RecognizedInk {
        let strokes = InkOCRRaster.readable(ink.strokes)
        guard !strokes.isEmpty else { return .empty(engine: "none") }
        return await Self.vision(strokes)
    }

    /// Background recognition (the library's handwriting index): the same result as
    /// `recognize`, started through the `WorkScheduler` as a `.recognition` item, so it never starts
    /// while the pen is down and spaces out when the device is hot or in Low Power Mode. Nil when the
    /// task was cancelled while waiting for its turn.
    func recognizeInBackground(_ ink: NibDrawing, scheduler: WorkScheduler = .shared) async -> RecognizedInk? {
        // Settings > Index PDF and Handwritten Notes off: nothing is recognised in the background.
        guard EditorPreferences.current.indexHandwriting else { return nil }
        return try? await scheduler.run(.recognition) { await self.recognize(ink) }
    }

    // MARK: Vision

    /// Pixels per page point for the rasterised ink: handwriting a few millimetres high stays well
    /// above Vision's minimum text height, and a full page stays under 4096 px on its long side.
    static func rasterScale(for bounds: CGRect) -> CGFloat {
        let side = max(bounds.width, bounds.height)
        guard side > 0 else { return 1 }
        return min(3, 4096 / side)
    }

    /// Vision on `strokes` (already without the highlighter's, `InkOCRRaster.readable`).
    /// Two reads, merged: at `rasterScale` (small handwriting), and at 1 px per point when that is well above 1, because
    /// Vision misses large writing drawn with thin lines at the fine scale (stage 5d: block capitals 100 pt high read as
    /// nothing at 3 px/pt and as the word at 1 px/pt; PencilKit's recogniser used to find such words). Words only the
    /// second read found are added with their boxes.
    static func vision(_ strokes: [EngineStroke]) async -> RecognizedInk {
        await vision(strokes, oneRead: false)
    }

    /// One read, for text the writer keeps (Convert to Text, Edit Handwriting): the fine read, or the 1 px per point
    /// read when the fine one found nothing. `vision` merges both reads for search, which would put a word that the two
    /// reads spell differently into the text twice (stage 5g UI run: "Nib" as "Mib" and "Wib" on two lines).
    static func visionOneRead(_ strokes: [EngineStroke]) async -> RecognizedInk {
        await vision(strokes, oneRead: true)
    }

    private static func vision(_ strokes: [EngineStroke], oneRead: Bool) async -> RecognizedInk {
        let bounds = InkOCRRaster.bounds(strokes)
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return .empty(engine: "vision3") }
        let rect = bounds.insetBy(dx: -12, dy: -12)
        let scale = rasterScale(for: rect)
        let fine = await visionPass(strokes, rect: rect, scale: scale)
        guard scale > 1.5 else { return fine }
        if oneRead {
            guard fine.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fine }
            return await visionPass(strokes, rect: rect, scale: 1)
        }
        return fine.addingBoxedWords(of: await visionPass(strokes, rect: rect, scale: 1))
    }

    private static func visionPass(_ strokes: [EngineStroke], rect: CGRect, scale: CGFloat) async -> RecognizedInk {
        let engine = "vision3"
        guard let image = InkOCRRaster.image(strokes, in: rect, scale: scale) else { return .empty(engine: engine) }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        guard let observations = try? await request.perform(on: image) else { return .empty(engine: engine) }

        // Normalised (lower-left origin, 0...1 of the image) to page points.
        func pageRect(_ n: NormalizedRect) -> Rect {
            let r = n.cgRect
            return Rect(x: rect.minX + r.minX * rect.width, y: rect.minY + (1 - r.maxY) * rect.height,
                        w: r.width * rect.width, h: r.height * rect.height)
        }
        // Reading order: top to bottom, then left to right.
        let sorted = observations.sorted { a, b in
            let ya = 1 - a.boundingBox.cgRect.midY, yb = 1 - b.boundingBox.cgRect.midY
            if abs(ya - yb) > 0.5 * min(a.boundingBox.cgRect.height, b.boundingBox.cgRect.height) { return ya < yb }
            return a.boundingBox.cgRect.minX < b.boundingBox.cgRect.minX
        }
        var lines: [RecognizedInk.Line] = []
        for observation in sorted {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            var words: [RecognizedInk.Word] = []
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
                guard let box = candidate.boundingBox(for: range)?.boundingBox else { return }
                let start = text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound)
                let length = text.utf16.distance(from: range.lowerBound, to: range.upperBound)
                words.append(RecognizedInk.Word(start: start, length: length, box: pageRect(box)))
            }
            lines.append(RecognizedInk.Line(text: text, box: pageRect(observation.boundingBox), words: words))
        }
        return RecognizedInk(engine: engine, lines: lines)
    }
}

extension RecognizedInk {
    /// This result plus the words of `other` (same page, another read) that it does not have yet, each as its own line
    /// with its box, so it can be found and highlighted; a word both reads have is kept once.
    nonisolated func addingBoxedWords(of other: RecognizedInk) -> RecognizedInk {
        func key(_ s: Substring) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        var known = Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(key))
        var out = lines
        for line in other.lines {
            let utf16 = Array(line.text.utf16)
            for w in line.words where w.start >= 0 && w.start + w.length <= utf16.count {
                let word = String(decoding: utf16[w.start..<(w.start + w.length)], as: UTF16.self)
                let k = key(Substring(word))
                guard !k.isEmpty, !known.contains(k) else { continue }
                known.insert(k)
                out.append(Line(text: word, box: w.box, words: [Word(start: 0, length: w.length, box: w.box)]))
            }
        }
        return RecognizedInk(engine: engine, lines: out)
    }
}
