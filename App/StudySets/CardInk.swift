import UIKit
import NibFormat
import NibStore
import NibStroke
import NibInk
import NibInkFile

/// Every read and write of a study card side's handwriting goes through here, so the card ink's file format lives in
/// this one type. A side's ink is Nib's own ink file (FORMAT.md section 15) in card face coordinates
/// (`StudyCard.faceSize`) at `cards/ink/<sha256>.nibink` (FORMAT.md, study sets). The side editor, Create Card and the card pictures hold it as Nib's own model (`NibDrawing`) from load to save, with
/// no PencilKit step. A side that names an old `.pkdrawing` file shows no handwriting; the file stays in the package (no
/// converter).
enum CardInk {
    /// Whether a side's file path is handwriting (the other kind of side file is an image in `assets/`). Old
    /// `.pkdrawing` sides count as handwriting too: they read as nil, never as an image.
    static func isInk(_ path: String) -> Bool { path.hasPrefix(StudySet.inkFolder + "/") }

    /// A side's ink, nil when `data` is not a sound `.nibink` (an old PencilKit file, a damaged file) or holds strokes
    /// with extension blocks the model does not keep (a newer writer's): such a side reads as unread: the side editor says
    /// its handwriting could not be read, takes no ink on it and keeps its file until Clear Side (`CardSideInk`), so
    /// nothing it holds is dropped on save.
    nonisolated static func decode(_ data: Data) -> NibDrawing? {
        guard let r = try? NibDrawing.read(data), r.extensions == 0 else { return nil }
        return r.drawing
    }

    /// The file for a side's ink: its strokes, transforms baked in.
    nonisolated static func encode(_ drawing: NibDrawing) -> Data { drawing.fileData() }

    /// Whether `drawing` has anything a side's file keeps (a stroke with points). A side with nothing storable has no
    /// ink.
    nonisolated static func isStorable(_ drawing: NibDrawing) -> Bool { !drawing.stored.isEmpty }

    /// The package path of a side's encoded ink: content-addressed, the name `StudySetPackage.addInk` gives it.
    static func path(for data: Data) -> String {
        "\(StudySet.inkFolder)/\(SHA.hex(data)).\(NibFormat.cardInkExtension)"
    }

    /// A side's ink from the set's package (nil when it cannot be read).
    static func read(_ path: String, from package: StudySetPackage) async -> NibDrawing? {
        guard let data = try? await package.readFile(path) else { return nil }
        return decode(data)
    }

    /// Stores a side's ink in the set's package (written once per content) and returns its path.
    static func store(_ drawing: NibDrawing, in package: StudySetPackage) async throws -> String {
        try await package.addInk(encode(drawing))
    }

    /// Handwriting at 2x over the whole card face, as Nib Ink draws it (vector, `EngineInk.drawVector`), in the light
    /// appearance (black ink stays black on the white card).
    static func render(_ drawing: NibDrawing) -> UIImage {
        let face = CGRect(x: 0, y: 0, width: StudyCard.faceSize.w, height: StudyCard.faceSize.h)
        guard let ink = image(drawing, rect: face, scale: 2) else { return UIImage() }
        return UIImage(cgImage: ink, scale: 2, orientation: .up)
    }

    /// `render` of encoded ink (nil when it cannot be decoded).
    static func render(data: Data) -> UIImage? { decode(data).map(render) }

    /// `rect` (face points) of `drawing` at `scale` pixels per point: sRGB, transparent where there is no ink.
    nonisolated static func image(_ drawing: NibDrawing, rect: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int((rect.width * scale).rounded()), h = Int((rect.height * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if !drawing.isEmpty {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            EngineInk.drawVector(drawing.strokes, in: ctx)
        }
        return ctx.makeImage()
    }

    /// `drawing` moved onto the card face with a 24 pt margin, centred, and scaled down if it does not fit (Create Card
    /// from notes).
    nonisolated static func fitOnCard(_ drawing: NibDrawing) -> NibDrawing {
        let b = drawing.bounds
        guard !b.isNull, b.width > 0 || b.height > 0 else { return drawing }
        let face = CGSize(width: StudyCard.faceSize.w, height: StudyCard.faceSize.h)
        let s = min(1, (face.width - 48) / max(1, b.width), (face.height - 48) / max(1, b.height))
        let t = CGAffineTransform(translationX: -b.midX, y: -b.midY)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: face.width / 2, y: face.height / 2))
        return drawing.transformed(using: t)
    }
}
