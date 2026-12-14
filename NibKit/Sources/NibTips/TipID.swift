import Foundation

/// Every tip Nib shows. The raw value is the stored name in the
/// ledger, the `-NibTip <id>` launch argument and the `tip` field of the field events, so it never changes.
public enum TipID: String, CaseIterable, Codable, Sendable {
    // The twelve tips. Tip 1 has two variants, one per Pencil: each is its own tip, since the second teaches
    // something new to a person who changes Pencils.
    /// 1, Apple Pencil Pro: squeeze for the tool palette.
    case pencilSqueeze
    /// 1, Apple Pencil 2: double tap to switch to the eraser and back.
    case pencilDoubleTap
    /// 2: hold at the end of a stroke for a clean shape.
    case shapeHold
    /// 3: move writing with the lasso instead of rewriting it.
    case lasso
    /// 4: make a study card from a lasso selection.
    case studyCard
    /// 5: write small with the zoom window.
    case zoomWindow
    /// 6: open notebooks stay as tabs.
    case tabs
    /// 7: pull past the last page to add one.
    case pullToAdd
    /// 8: search reads handwriting.
    case searchInk
    /// 9: record while you write.
    case record
    /// 10: tap tape with a finger to show or hide what is under it.
    case tape
    /// 11: convert handwriting to typed text.
    case convertText
    /// 12: presenting on an external screen, point with the laser.
    case presentLaser

    // Earlier tips that moved into the same system.
    /// The Text tool's hint (HintToast `.text` and the text coach).
    case textTool
    /// The Draw Shape tool's hint (HintToast `.drawShape`).
    case drawShape
    /// The text box Pin coach (ObjectsController+Coach).
    case pinCoach
    /// The text box Highlight coach (ObjectsController+Coach).
    case highlightCoach
    /// The whiteboard's templates tip (BoardChrome `TemplatesTipView`).
    case boardTemplates

    /// A person who came through the notebook import skips the tip (it works the same there:
    /// lasso, shapes, zoom window, tabs, pull to add a page, tape). Shapes covers both shape tips.
    public var sameInImportSource: Bool {
        switch self {
        case .lasso, .shapeHold, .drawShape, .zoomWindow, .tabs, .pullToAdd, .tape: true
        default: false
        }
    }

    /// The only tip that may show while a notebook is presented on an external screen.
    public var showsWhilePresenting: Bool { self == .presentLaser }

    /// The row in the plan's table (1 to 12), nil for the moved tips.
    public var planNumber: Int? {
        switch self {
        case .pencilSqueeze, .pencilDoubleTap: 1
        case .shapeHold: 2
        case .lasso: 3
        case .studyCard: 4
        case .zoomWindow: 5
        case .tabs: 6
        case .pullToAdd: 7
        case .searchInk: 8
        case .record: 9
        case .tape: 10
        case .convertText: 11
        case .presentLaser: 12
        case .textTool, .drawShape, .pinCoach, .highlightCoach, .boardTemplates: nil
        }
    }
}

/// The onboarding path a person took (stored by the onboarding flow under `key`).
public enum OnboardingPath: String, Sendable {
    /// Went through the three intro pages.
    case intro
    /// Came through the notebook import (the top-right capsule or Bring my notes). The raw value is stored.
    case imported = "goodnotes"

    /// The key the onboarding flow stores the path under.
    public static let key = "nib.onboarding.path"

    /// The stored path in `defaults`, nil when none was stored (counts as `intro`: every tip).
    public static func stored(in defaults: UserDefaults) -> OnboardingPath? {
        defaults.string(forKey: key).flatMap(OnboardingPath.init(rawValue:))
    }
}

/// Why a shown tip went away. The raw value is the `reason` field of the `tip.dismissed` field event.
public enum TipDismissReason: String, Codable, Sendable {
    /// "Got it".
    case gotIt
    /// A tap outside the tip (the tap still reaches what is under it).
    case tapOutside
    /// The person used the control the tip explains.
    case usedControl
    /// The pen touched the page (counts as seen).
    case penDown
    /// The tip's control or screen went away (editor closed, toolbar changed).
    case anchorGone
    /// A forced tip (`-NibTip`) took its place.
    case replaced
}
