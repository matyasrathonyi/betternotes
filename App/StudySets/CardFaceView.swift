import SwiftUI
import UIKit
import NibFormat

/// One card side as the set editor, the study screen and the cover draw it: a white 3:2 card (like
/// paper, in both appearances) with the image aspect-fit, the typed text centred, the handwriting over
/// the whole face. Sizes scale with the card's width (the face is 480 x 320 points).
struct CardFaceView: View {
    let side: CardSide
    let model: StudySetModel
    var placeholder: String? = nil
    var cornerRadius: CGFloat = 12

    static let aspect: CGFloat = CGFloat(StudyCard.faceSize.w / StudyCard.faceSize.h)

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / CGFloat(StudyCard.faceSize.w)
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius * max(0.6, min(1.6, s)), style: .continuous)
                    .fill(StudyPalette.face)
                if let image = side.image, let picture = model.picture(image) {
                    Image(uiImage: picture).resizable().scaledToFit().padding(16 * s)
                }
                if let text = side.plainText {
                    // With handwriting on the side the text keeps a band at the top,
                    // as the card editor places it, so the two never overlap.
                    Text(text)
                        .font(.system(size: 26 * s, weight: .regular))
                        .foregroundStyle(Color.black)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.35)
                        .padding(.horizontal, 24 * s)
                        .padding(.vertical, 16 * s)
                        .frame(maxHeight: .infinity, alignment: side.ink == nil ? .center : .top)
                }
                if let ink = side.ink, let picture = model.picture(ink) {
                    Image(uiImage: picture).resizable().frame(width: geo.size.width, height: geo.size.height)
                }
                if side.isEmpty, let placeholder {
                    Text(placeholder)
                        .font(.system(size: max(11, 20 * s)))
                        .foregroundStyle(Color(white: 0.6))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius * max(0.6, min(1.6, s)), style: .continuous))
        }
        .aspectRatio(Self.aspect, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.describe(side))
    }

    static func describe(_ side: CardSide) -> String {
        var parts: [String] = []
        if let t = side.plainText { parts.append(t) }
        if side.ink != nil { parts.append("Handwriting") }
        if side.image != nil { parts.append("Image") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: ", ")
    }
}

/// Nib's own colours for study sets: the editor's surround
/// and card greys, plus two answer colours.
enum StudyPalette {
    static let surround = Color(uiColor: EditorPalette.surround)
    static let card = Color(uiColor: EditorPalette.card)
    /// The card face: white paper in light; toned down in dark (pure white
    /// slabs glared on the #1A1D1E surround). Ink and text stay readable on it.
    static let face = Color(uiColor: EditorPalette.dynamic(UIColor(white: 0.88, alpha: 1), light: .white))
    static let knewIt = Color(red: 0.20, green: 0.66, blue: 0.40)
    static let stillLearning = Color(red: 0.93, green: 0.55, blue: 0.20)
    static let new = Color(white: 0.55)
}
