import SwiftUI
import NibEditing

/// The hover rule set (`HoverShape`, `PointerChrome`) for SwiftUI controls: a tint in the control's own shape behind
/// its label, faded on the rule set's timing. Pointer-first devices only (the Mac); elsewhere it adds nothing.
struct PointerHoverFill<S: Shape>: ViewModifier {
    let shape: S
    /// The highlight's size, centred on the label (an icon in a larger hit box); nil: the label's own size.
    var size: CGSize?
    /// Soft: large areas (rows, plates); else small controls.
    var soft = false
    /// How far the tint reaches past the label at the sides and the top and bottom (a text button), without moving it.
    var outset: CGSize = .zero
    @State private var on = false

    func body(content: Content) -> some View {
        if InputStyleMode.isPointerFirst {
            content
                .background {
                    shape.fill(Color(uiColor: soft ? PointerChrome.hoverFillSoft : PointerChrome.hoverFill))
                        .frame(width: size?.width, height: size?.height)
                        .padding(.horizontal, -outset.width)
                        .padding(.vertical, -outset.height)
                        .opacity(on ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .onHover { inside in
                    withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { on = inside }
                }
        } else {
            content
        }
    }
}

extension View {
    /// A hover tint in `shape` behind this view (the Mac), `size` centred on it or its own size.
    func pointerHoverFill<S: Shape>(_ shape: S, size: CGSize? = nil, soft: Bool = false, outset: CGSize = .zero) -> some View {
        modifier(PointerHoverFill(shape: shape, size: size, soft: soft, outset: outset))
    }

    /// A filled button's fill (`shape` in `color`) behind this view, deepened while the pointer is over it (the Mac):
    /// one highlight per control, no tint hidden behind an opaque fill.
    func pointerDeepenedFill<S: Shape>(_ shape: S, color: UIColor) -> some View {
        modifier(PointerDeepenedFill(shape: shape, color: color))
    }

    /// Hover for a control drawn over cover art or a page picture: a dark translucent `shape` with a light rim, so it
    /// reads on a white page and a dark cover alike.
    func pointerHoverOnArt<S: InsettableShape>(_ shape: S, size: CGSize) -> some View {
        modifier(PointerHoverOnArt(shape: shape, size: size))
    }

    /// A rounded square of `side` (the rule set's icon size) behind an icon in a larger hit box.
    func pointerHoverIcon(side: CGFloat = HoverShape.Size.icon) -> some View {
        pointerHoverFill(RoundedRectangle(cornerRadius: HoverShape.Size.iconCorner, style: .continuous),
                         size: CGSize(width: side, height: side))
    }
}

struct PointerHoverOnArt<S: InsettableShape>: ViewModifier {
    let shape: S
    let size: CGSize
    @State private var on = false

    func body(content: Content) -> some View {
        if InputStyleMode.isPointerFirst {
            content
                .background {
                    shape.fill(Color.black.opacity(0.22))
                        .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                        .frame(width: size.width, height: size.height)
                        .opacity(on ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .onHover { inside in
                    withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { on = inside }
                }
        } else {
            content
        }
    }
}

struct PointerDeepenedFill<S: Shape>: ViewModifier {
    let shape: S
    let color: UIColor
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .background(shape.fill(Color(uiColor: on ? PointerChrome.deepened(color) : color)))
            .onHover { inside in
                guard InputStyleMode.isPointerFirst else { return }
                withAnimation(.easeOut(duration: inside ? HoverShape.fadeIn : HoverShape.fadeOut)) { on = inside }
            }
    }
}

extension Color {
    /// `color` as a hovered fill (`PointerChrome.deepened`): a filled button deepens its own fill on hover.
    static func pointerDeepened(_ color: UIColor) -> Color { Color(uiColor: PointerChrome.deepened(color)) }
}
