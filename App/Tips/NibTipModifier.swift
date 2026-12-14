import SwiftUI
import UIKit

extension View {
    /// Shows `tip` (the same `NibTipView` as UIKit screens) while the binding holds one; the binding goes back to nil
    /// when it is dismissed. Anchored: the tip hangs from this view with its arrow. Not anchored: the same card with
    /// no arrow, hung from the top centre of this view (put it on the content under the bars, never on the bottom).
    func nibTip(_ tip: Binding<NibTip?>, anchored: Bool = true, onEvent: ((NibTipEvent) -> Void)? = nil) -> some View {
        background(NibTipAnchorRepresentable(tip: tip, anchored: anchored, onEvent: onEvent))
    }
}

/// A plain view behind the modified view, the size of it: the anchor (or, not anchored, the top edge the card hangs
/// from). The tip itself goes into the window, over everything, like a popover.
private struct NibTipAnchorRepresentable: UIViewRepresentable {
    @Binding var tip: NibTip?
    var anchored: Bool
    var onEvent: ((NibTipEvent) -> Void)?

    func makeUIView(context: Context) -> NibTipAnchorView {
        let v = NibTipAnchorView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ v: NibTipAnchorView, context: Context) {
        v.anchored = anchored
        v.onEvent = onEvent
        v.cleared = { [binding = $tip] id in
            if binding.wrappedValue?.id == id { binding.wrappedValue = nil }
        }
        v.wanted = tip
    }

    static func dismantleUIView(_ v: NibTipAnchorView, coordinator: ()) {
        v.wanted = nil
    }
}

@MainActor
final class NibTipAnchorView: UIView {
    var anchored = true
    var onEvent: ((NibTipEvent) -> Void)?
    var cleared: ((String) -> Void)?
    var wanted: NibTip? { didSet { if wanted != oldValue { sync() } } }
    private weak var shown: NibTipView?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            shown?.dismiss(.withdrawn)
        } else {
            sync()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shown?.reposition()
    }

    private func sync() {
        guard let wanted else {
            shown?.dismiss(.withdrawn)
            shown = nil
            return
        }
        if let shown, shown.tip == wanted, shown.superview != nil { return }
        guard let window else { return }
        // On the next turn: SwiftUI may still be placing this view.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, self.wanted == wanted else { return }
            if let shown = self.shown, shown.tip == wanted, shown.superview != nil { return }
            self.shown = NibTipView.show(wanted, anchor: self.anchored ? .view(self) : .none, in: window,
                                         barsBottom: { [weak self] in
                                             guard let self, self.window != nil else { return 0 }
                                             return self.convert(self.bounds, to: window).minY
                                         },
                                         onEvent: { [weak self] event in
                                             self?.onEvent?(event)
                                             if case .dismissed(let id, _) = event { self?.cleared?(id) }
                                         })
        }
        _ = window
    }
}
