import CoreGraphics
import Foundation

/// What a tip says: a one-line hint (`title` nil), a coach
/// (title and text) or an illustrated tip (and a drawing, a `.nibink` asset name).
public struct TipContent: Equatable, Sendable {
    public var title: String?
    public var text: String
    public var drawing: String?

    public init(title: String? = nil, text: String, drawing: String? = nil) {
        self.title = title
        self.text = text
        self.drawing = drawing
    }
}

extension TipID {
    /// The words and drawing of the tip, from the plan's table (moved tips keep today's words).
    public var content: TipContent {
        switch self {
        case .pencilSqueeze:
            TipContent(title: "Squeeze for your tools",
                       text: "Squeeze Apple Pencil Pro to pick a pen, a colour or the eraser right where you write.",
                       drawing: "tip-squeeze")
        case .pencilDoubleTap:
            TipContent(title: "Double tap your Pencil",
                       text: "Double tap your Pencil to switch to the eraser and back.", drawing: "tip-squeeze")
        case .shapeHold:
            TipContent(title: "Hold for a clean shape",
                       text: "At the end of a line, circle or box, keep the pen still for a moment.",
                       drawing: "tip-shape-hold")
        case .lasso:
            TipContent(title: "Move it, do not rewrite it",
                       text: "Circle writing with the lasso to move, resize or recolour it.", drawing: "tip-lasso-move")
        case .studyCard:
            TipContent(title: "Make a study card",
                       text: "Turn this selection into a flash card to review later.", drawing: "tip-study-card")
        case .zoomWindow:
            TipContent(title: "Write small with the zoom window",
                       text: "Write big in the window; it lands small on the page.", drawing: "tip-zoom-window")
        case .tabs:
            TipContent(title: "Your notebooks stay open as tabs",
                       text: "Tap one to switch back.", drawing: "tip-tabs")
        case .pullToAdd:
            TipContent(text: "Pull past the last page to add a new one.")
        case .searchInk:
            TipContent(title: "Search reads handwriting",
                       text: "Find any word you wrote, in this notebook or across all of them.",
                       drawing: "tip-search-ink")
        case .record:
            TipContent(title: "Record while you write",
                       text: "Later, tap a word to hear that moment.", drawing: "tip-record-replay")
        case .tape:
            TipContent(text: "Tap tape with your finger to show or hide what is under it.")
        case .convertText:
            TipContent(text: "Turn handwriting into typed text from the selection menu.")
        case .presentLaser:
            TipContent(title: "Presenting?", text: "Only the page shows on the big screen. Point with the laser.")
        case .textTool:
            TipContent(text: "Tap to add a textbox. Or, long press and tap Start Typing to add text to the entire page.")
        case .drawShape:
            TipContent(text: "Draw a line, circle, rectangle or triangle to make a clean shape.")
        case .pinCoach:
            TipContent(text: "Pin the text tool to add multiple text boxes")
        case .highlightCoach:
            TipContent(title: "Highlights that stay with your words",
                       text: "Highlight key text and your highlight stays put, even as you edit, resize, or move the text box.")
        case .boardTemplates:
            TipContent(title: "Start with Templates", text: "Get started with ready-made templates",
                       drawing: "study-board-tip")
        }
    }
}

/// The ink facts the editor hands the tip rules, worked out from page geometry. App-free so it is tested here; the
/// editor calls it only for a finished stroke or an erase that landed, never while the pen moves.
public enum TipInk {
    /// The facts of a stroke that ended: `bounds` in page points on a page `pageHeight` tall.
    public static func strokeFacts(bounds: CGRect, pageHeight: CGFloat, pageIndex: Int, pageCount: Int,
                                   zoom: Double) -> StrokeFacts {
        let bottom = pageHeight > 0 && bounds.maxY.isFinite ? Double(bounds.maxY / pageHeight) : 0
        return StrokeFacts(bounds: bounds, pageIndex: pageIndex, isLastPage: pageIndex == pageCount - 1,
                           bottomFraction: min(1, max(0, bottom)), zoom: zoom)
    }

    /// One stroke as the eraser diff sees it: its page bounds and point count (a stroke the pixel eraser cut or
    /// masked changes one of them).
    public struct StrokeKey: Hashable, Sendable {
        public var minX: Double, minY: Double, maxX: Double, maxY: Double
        public var points: Int
        public var masked: Bool

        public init(bounds: CGRect, points: Int, masked: Bool) {
            minX = Double(bounds.minX)
            minY = Double(bounds.minY)
            maxX = Double(bounds.maxX)
            maxY = Double(bounds.maxY)
            self.points = points
            self.masked = masked
        }

        public var bounds: CGRect { CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }
    }

    /// The strokes an erase took: those of `before` not in `after` (as a multiset), with the union of their
    /// bounds; nil when it took none.
    public static func erased(before: [StrokeKey], after: [StrokeKey]) -> (count: Int, bounds: CGRect)? {
        guard !before.isEmpty else { return nil }
        var left: [StrokeKey: Int] = [:]
        for k in after { left[k, default: 0] += 1 }
        var count = 0
        var union = CGRect.null
        for k in before {
            if let n = left[k], n > 0 {
                left[k] = n - 1
            } else {
                count += 1
                union = union.union(k.bounds)
            }
        }
        return count > 0 ? (count, union) : nil
    }
}

/// The tips one kind of ink fact can still trigger. The editor skips its work when none of them is wanted.
extension TipID {
    /// Tips a finished stroke counts for (tips 3, 5, 7, 9).
    public static let strokeTips: [TipID] = [.lasso, .zoomWindow, .pullToAdd, .record]
    /// Tips an erase counts for (tip 3).
    public static let eraseTips: [TipID] = [.lasso]
}
