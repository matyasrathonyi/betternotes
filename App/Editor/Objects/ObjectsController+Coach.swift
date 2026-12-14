import UIKit
import NibTips

/// The Text tool's tips, `NibTipView`s shown by the tip rules
/// (`AppTips`, `EditorViewController+Tips.swift`):
/// - the text tip, hanging from the Text button while the tool waits for a tap;
/// - "Pin the text tool to add multiple text boxes", under Pin Text Tool, after the text tip went (one tip at a time);
/// - "Highlights that stay with your words", over the floating bar's highlighter while a text box is typed in.
/// Each shows once (the tip ledger). UI tests and showcase scenes get none unless `-NibCoaches on` (DEBUG), which also
/// forgets the ledger at launch (`NibApp.init` and `AppTips.launchOptions`).
extension ObjectsController {
    static let textCoachKey = "editorTextCoachClosed"
    static let pinCoachKey = "editorPinTextCoachShown"
    static let highlightCoachKey = "editorHighlightCoachShown"

    /// The text tip, then the pin coach under the sub-bar's Pin Text Tool. Both go through the tip rules
    /// (`AppTips`, onboarding L3): one tip at a time, so the pin coach waits for the text tip to go and follows it.
    func showTextCoach(_ show: Bool) {
        textToolWaiting = show
        if show {
            AppTips.request(.textTool)
        } else {
            withdrawTip(.textTool)
        }
        showPinCoach()
    }

    /// The pin coach while the unpinned Text tool waits (the presenter finds Pin Text Tool only then).
    private func showPinCoach() {
        if textToolWaiting, !textDefaults.pinned, !textSubBar.isHidden, textSubBar.views["textTool.pin"] != nil {
            AppTips.request(.pinCoach)
        } else {
            withdrawTip(.pinCoach)
        }
    }

    /// The highlight coach over the floating bar's highlighter, while a text box is typed in.
    func updateHighlightCoach() {
        guard let e = editing, !e.object.isSticky, !e.object.isFullPage, e.shapeID == nil, !formatBar.isHidden,
              formatBar.button("text.highlight") != nil else { return dismissCoach(.highlight) }
        if let up = NibTipView.current(in: hostView), up.tip.id == Coach.highlight.id {
            up.reposition()
            return
        }
        hostView.layoutIfNeeded()
        AppTips.requestWhileTyping(.highlightCoach)
    }

    enum Coach: String {
        case pin, highlight

        var id: String { "coach.\(rawValue)" }
        var tipID: TipID { self == .pin ? .pinCoach : .highlightCoach }
    }

    /// What a coach must leave clear, in the host view: the floating text bars and a docked keyboard.
    func coachAvoidRects() -> [CGRect] {
        var rects = [formatBar, styleBar].filter { !$0.isHidden && $0.superview === hostView }.map(\.frame)
        if keyboardOverlap > 0 {
            rects.append(CGRect(x: 0, y: hostView.bounds.maxY - keyboardOverlap, width: hostView.bounds.width,
                                height: keyboardOverlap))
        }
        return rects
    }

    /// The bars moved (scroll, keyboard): a coach that is up follows its control.
    func followCoaches() {
        guard let up = NibTipView.current(in: hostView), up.tip.id == Coach.highlight.id else { return }
        updateHighlightCoach()
    }

    /// The bottom of the toolbar and any sub-bar, in the host view (popovers and coaches stay under it).
    func chromeBottom() -> CGFloat {
        let scroll = stack.objectsScroll
        var top = scroll.convert(CGPoint(x: 0, y: scroll.bounds.minY + scroll.adjustedContentInset.top), to: hostView).y
        for bar in [textSubBar, shapeSubBar, stickySubBar] where !bar.isHidden && bar.superview != nil {
            top = max(top, bar.frame.maxY)
        }
        return top
    }

    func dismissCoach(_ coach: Coach) { withdrawTip(coach.tipID) }

    /// The center's tip `id` goes because its control went.
    private func withdrawTip(_ id: TipID) {
        if AppTips.center.current == id { AppTips.center.dismiss(.anchorGone) }
    }
}
