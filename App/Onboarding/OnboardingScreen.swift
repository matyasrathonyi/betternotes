import SwiftUI
import UIKit

// The onboarding screen protocol.
//
// Every screen inside the onboarding cover (A Welcome, B Guide, C On their way) is one `OnboardingScreen`:
// a visual, a text block and an `OnboardingButtons` value. `OnboardingScreen` does the layout, so the visual's
// region, the text region and the button block's frame come from one place (`OnboardingLayout`): the button block
// has the same frame on every screen within each layout, whatever the screen puts in it, and the visual keeps its
// view identity (and its playhead) when the layout changes between wide and narrow.
//
// A screen advances the flow only through `OnboardingCenter` (environment), never by presenting or dismissing
// anything itself.

/// One button of the block: its title, accessibility identifier and action.
struct OnboardingAction {
    var title: String
    var id: String
    var isEnabled = true
    var action: () -> Void

    init(_ title: String, id: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.id = id
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// The one line under the buttons: a quiet note ("You can do this later in Settings.") or a problem in the
/// system red (`ImportWording.wrongFile`).
struct OnboardingNote: Equatable {
    var text: String
    var isError = false

    static func quiet(_ text: String) -> OnboardingNote { OnboardingNote(text: text) }
    static func error(_ text: String) -> OnboardingNote { OnboardingNote(text: text, isError: true) }
}

/// What a screen puts in the button block. Every slot keeps its place when empty (the main button first, then
/// the second, the text button, the note), so no button moves between screens or when one slot changes.
struct OnboardingButtons {
    /// `.borderedProminent` in Nib's accent.
    var main: OnboardingAction?
    /// `.bordered`.
    var second: OnboardingAction?
    /// A plain text button.
    var third: OnboardingAction?
    var note: OnboardingNote?

    init(main: OnboardingAction? = nil, second: OnboardingAction? = nil, third: OnboardingAction? = nil,
         note: OnboardingNote? = nil) {
        self.main = main
        self.second = second
        self.third = third
        self.note = note
    }
}

/// The screens the cover shows. The persisted stage (`OnboardingStage`) picks the intro pages, the start page or B;
/// C is shown while an import started from the guide runs, and is not persisted (a relaunch mid-import shows the
/// library and its banner).
enum OnboardingScreenID: String, CaseIterable, Sendable {
    case intro1, intro2, intro3, start, guide, arriving
}

/// The small control in a top corner of a screen, above every region: the intro pages' import capsule
/// capsule (top right) and the guide's back chevron (top left).
enum OnboardingCorner {
    /// Inset from the safe area's top and side edges.
    static let inset: CGFloat = 16
    /// The capsule's and the chevron's height at the default text size (scaled with Dynamic Type by the screen).
    static let height: CGFloat = 34
    /// The largest text size the corner controls follow: past it the capsule would reach into the text column.
    static let largestType: DynamicTypeSize = .accessibility1
    /// Room kept between the capsule's bottom edge and the drawing (narrow) or the title (wide).
    static let clearance: CGFloat = 8

    /// The capsule's and the chevron's height at a text size, capped at `largestType` as the controls are.
    static func height(at typeSize: DynamicTypeSize) -> CGFloat {
        let capped = min(typeSize, largestType)
        return UIFontMetrics(forTextStyle: .footnote)
            .scaledValue(for: height, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(capped)))
    }

    /// The corner controls' top edge in the screen's full-size frame: the gap below the window's safe area top and
    /// below the status bar. The screen's own reader ignores the safe area, so its proxy reports a top inset of 0
    /// (iPad: the capsule sat under the status bar icons); the window and the status bar give the real one.
    /// The safe area the screen lays out in. The screen's reader ignores the safe area (its proxy reports zero); on an
    /// iPhone the window's own insets count (status bar and Dynamic Island in portrait, the island's side and the home
    /// indicator in landscape). An iPad keeps the proxy's, as before.
    @MainActor static func safeArea(_ proxy: GeometryProxy) -> EdgeInsets {
        guard PhoneLayout.isOn else { return proxy.safeAreaInsets }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let w = (scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first)?.safeAreaInsets else {
            return proxy.safeAreaInsets
        }
        let p = proxy.safeAreaInsets
        return EdgeInsets(top: max(p.top, w.top), leading: max(p.leading, w.left), bottom: max(p.bottom, w.bottom),
                          trailing: max(p.trailing, w.right))
    }

    @MainActor static func top(_ safeArea: EdgeInsets) -> CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var bar: CGFloat = 0
        if let manager = scene?.statusBarManager, !manager.isStatusBarHidden { bar = manager.statusBarFrame.maxY }
        return max(safeArea.top, window?.safeAreaInsets.top ?? 0, bar) + inset
    }
}

/// One onboarding screen: the visual, the text and the buttons, laid out by `OnboardingLayout`.
struct OnboardingScreen<Visual: View, Content: View>: View {
    let id: OnboardingScreenID
    let buttons: OnboardingButtons
    let visual: Visual
    let content: Content
    /// Narrow layout: the text room the screen wants above the buttons (`OnboardingLayout.textRoom`), already scaled.
    let textRoom: CGFloat
    /// Narrow layout: room kept clear above the visual, inside its region (C: `OnboardingLayout.systemBannerRoom`).
    let visualTop: CGFloat
    /// Top left (B's back chevron) and top right (the intro pages' capsule): placed by the screen, over every region.
    let topLeading: AnyView?
    let topTrailing: AnyView?
    /// Keeps the capsule's room above the drawing with no capsule shown (the start page), so the drawing's slot is
    /// the same frame on pages 1 to 4.
    let reservesTopTrailing: Bool
    /// At accessibility text sizes outside the wide layout: the whole column (drawing, text, buttons) is one scroll, so
    /// no line is cut inside a text box (the intro pages and the start page).
    let scrollsWholeAtLargeType: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var blockHeight = OnboardingLayout.buttonBlockHeight

    init(_ id: OnboardingScreenID, buttons: OnboardingButtons, textRoom: CGFloat = OnboardingLayout.minTextRoom,
         visualTop: CGFloat = 0, topLeading: AnyView? = nil, topTrailing: AnyView? = nil, reservesTopTrailing: Bool = false,
         scrollsWholeAtLargeType: Bool = false, @ViewBuilder visual: () -> Visual, @ViewBuilder text: () -> Content) {
        self.id = id
        self.buttons = buttons
        self.textRoom = textRoom
        self.visualTop = visualTop
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.reservesTopTrailing = reservesTopTrailing
        self.scrollsWholeAtLargeType = scrollsWholeAtLargeType
        self.visual = visual()
        self.content = text()
    }

    /// Narrow layout: the capsule sits over the visual's top edge, so the drawing starts below it. (B places its card
    /// itself, low in the region, clear of the back chevron.)
    private func cornerRoom(_ safeArea: EdgeInsets) -> CGFloat {
        let bottom = cornerBottom(safeArea)
        guard bottom > 0 else { return 0 }
        return max(0, bottom + OnboardingCorner.clearance - safeArea.top - OnboardingLayout.visualInset)
    }

    /// The capsule's bottom edge in the full-size frame (0 with no capsule and no room kept for it).
    private func cornerBottom(_ safeArea: EdgeInsets) -> CGFloat {
        guard topTrailing != nil || reservesTopTrailing else { return 0 }
        return OnboardingCorner.top(safeArea) + OnboardingCorner.height(at: typeSize)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = OnboardingLayout(size: proxy.size, safeArea: OnboardingCorner.safeArea(proxy), buttonBlockHeight: blockHeight,
                                          textRoom: textRoom, cornerBottom: cornerBottom(OnboardingCorner.safeArea(proxy)))
            if scrollsWholeAtLargeType && typeSize.isAccessibilitySize && !layout.isWide {
                wholeScroll(proxy)
            } else {
                regions(proxy, layout)
            }
        }
        .ignoresSafeArea()
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.screen.\(id.rawValue)")
    }

    /// One scroll for the whole column: the capsule's row, a small drawing, the text, the buttons. The drawing is a
    /// quarter of the height at most, so the title and the first lines of the message show without scrolling.
    private func wholeScroll(_ proxy: GeometryProxy) -> some View {
        let safe = OnboardingCorner.safeArea(proxy)
        let usableHeight = max(0, proxy.size.height - safe.top - safe.bottom)
        let width = max(0, min(proxy.size.width - safe.leading - safe.trailing - 2 * OnboardingLayout.margin,
                               OnboardingLayout.columnWidth))
        return ScrollView {
            VStack(spacing: 24) {
                Group {
                    if let topTrailing {
                        topTrailing
                    } else if reservesTopTrailing {
                        // The start page: the capsule's row, empty, so the drawing sits where it does on pages 1 to 3.
                        ImportCapsule {}.hidden().accessibilityHidden(true)
                    }
                }
                .dynamicTypeSize(...OnboardingCorner.largestType)
                .frame(maxWidth: .infinity, alignment: .trailing)
                visual
                    .frame(height: min((usableHeight * 0.22).rounded(), 240))
                content
                OnboardingButtonBlock(buttons: buttons)
            }
            .frame(width: width)
            .frame(maxWidth: .infinity)
            .padding(.top, OnboardingCorner.top(safe))
            .padding(.bottom, safe.bottom + OnboardingLayout.bottomGap)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: proxy.size.width, height: proxy.size.height)
    }

    private func regions(_ proxy: GeometryProxy, _ layout: OnboardingLayout) -> some View {
            // One ZStack with fixed children: the visual keeps its identity (and its playhead) when the layout
            // changes, and every region is placed by frame, never by the size of its neighbours.
            ZStack(alignment: .topLeading) {
                visual
                    .padding(.top, layout.isWide ? 0 : max(visualTop, cornerRoom(OnboardingCorner.safeArea(proxy))))
                    .frame(width: layout.visual.width, height: layout.visual.height)
                    .clipped()
                    .offset(x: layout.visual.minX, y: layout.visual.minY)
                ScrollView {
                    VStack(spacing: 24) {
                        content
                            .frame(maxWidth: .infinity, alignment: layout.isWide ? .leading : .center)
                        if layout.buttonsScroll { OnboardingButtonBlock(buttons: buttons) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // Text taller than its room scrolls; the indicator flashes on appear so a cut line reads as more.
                .scrollIndicatorsFlash(onAppear: true)
                .frame(width: layout.text.width, height: layout.text.height, alignment: .top)
                .offset(x: layout.text.minX, y: layout.text.minY)
                if !layout.buttonsScroll {
                    OnboardingButtonBlock(buttons: buttons)
                        .frame(width: layout.buttons.width, height: layout.buttons.height, alignment: .top)
                        .offset(x: layout.buttons.minX, y: layout.buttons.minY)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                if let topLeading {
                    topLeading
                        .dynamicTypeSize(...OnboardingCorner.largestType)
                        .padding(.leading, OnboardingCorner.safeArea(proxy).leading + OnboardingCorner.inset)
                        .padding(.top, OnboardingCorner.top(OnboardingCorner.safeArea(proxy)))
                }
            }
            .overlay(alignment: .topTrailing) {
                if let topTrailing {
                    topTrailing
                        .dynamicTypeSize(...OnboardingCorner.largestType)
                        // Never past the leading edge in a narrow window: the capsule's text shrinks instead.
                        .frame(maxWidth: max(0, proxy.size.width - OnboardingCorner.safeArea(proxy).leading - OnboardingCorner.safeArea(proxy).trailing
                                             - 2 * OnboardingCorner.inset), alignment: .trailing)
                        .padding(.trailing, OnboardingCorner.safeArea(proxy).trailing + OnboardingCorner.inset)
                        .padding(.top, OnboardingCorner.top(OnboardingCorner.safeArea(proxy)))
                }
            }
    }
}

/// The regions of an onboarding screen in its container (the cover, full size, safe area given separately).
/// Wide (landscape or a large window): visual on the leading 55 percent, text and buttons trailing. Narrow
/// (portrait, Split View, a small window): visual on top at up to 45 percent of the height, text and buttons
/// below. The button block sits at the bottom of the text column in both, at a fixed height (after the text,
/// scrolling with it, when pinned buttons would leave the text too little room).
struct OnboardingLayout {
    /// Main and second button (50 pt each with a 12 pt gap), the text button (44 pt after 8), the note (two
    /// lines, 40 pt after 8). Scaled with Dynamic Type by the screen.
    static let buttonBlockHeight: CGFloat = 50 + 12 + 50 + 8 + 44 + 8 + 40
    /// The visual stays at least this far from every edge of the safe area (plan: at least 16 pt).
    static let visualInset: CGFloat = 24
    /// Text and buttons: side margin, widest column, gap to the bottom edge.
    static let margin: CGFloat = 40
    static let columnWidth: CGFloat = 440
    static let bottomGap: CGFloat = 32
    /// Narrow layout: the least text room the visual leaves above the buttons. A screen with more text (B's steps and
    /// notes) asks for more through `textRoom`, down to a visual of `minVisualHeight`.
    static let minTextRoom: CGFloat = 240
    static let minVisualHeight: CGFloat = 260
    /// Below this the text cannot be read between the visual and the pinned buttons (the largest text sizes in a short
    /// window): the buttons then scroll with the text, after it.
    static let minPinnedText: CGFloat = 160
    /// The system's banner for a running import (the continued background task, `ImportWording.backgroundTaskTitle`) sits
    /// over the top of the screen. Screen C keeps this much clear above its drawing in the narrow layout, where the
    /// drawing starts at the top (iPad portrait: it covered the top of the first book).
    static let systemBannerRoom: CGFloat = 56

    let size: CGSize
    let safeArea: EdgeInsets
    let buttonBlockHeight: CGFloat
    /// The text room this screen wants above the buttons in the narrow layout.
    var textRoom: CGFloat = minTextRoom
    /// Wide layout: the top right capsule's bottom edge; the text column starts below it (0: no capsule).
    var cornerBottom: CGFloat = 0

    /// Wide layout: the text column's top, below the capsule at large text sizes.
    private var wideTextTop: CGFloat {
        max(usable.minY + 96, cornerBottom > 0 ? cornerBottom + OnboardingCorner.clearance : 0)
    }

    /// Landscape and wide enough for two columns (an iPad in landscape, a large window).
    var isWide: Bool { size.width > size.height && size.width >= 700 }

    private var usable: CGRect {
        CGRect(x: safeArea.leading, y: safeArea.top,
               width: max(0, size.width - safeArea.leading - safeArea.trailing),
               height: max(0, size.height - safeArea.top - safeArea.bottom))
    }

    /// The column that holds the text and the buttons.
    private var column: CGRect {
        if isWide {
            let split = usable.minX + (usable.width * 0.55).rounded()
            return CGRect(x: split, y: usable.minY, width: usable.maxX - split, height: usable.height)
        }
        return usable
    }

    private var contentWidth: CGFloat {
        max(0, min(column.width - 2 * Self.margin, Self.columnWidth)).rounded()
    }

    private var contentX: CGFloat { (column.minX + (column.width - contentWidth) / 2).rounded() }

    /// Where the button block sits when pinned. With `buttonsScroll` the screen puts it after the text instead.
    var buttons: CGRect {
        CGRect(x: contentX, y: (usable.maxY - Self.bottomGap - buttonBlockHeight).rounded(),
               width: contentWidth, height: buttonBlockHeight)
    }

    /// True when pinned buttons would leave the text less than `minPinnedText`: they scroll with it, after it. Judged
    /// with the least text room, so every screen of one size and text size decides alike (the block stays put).
    var buttonsScroll: Bool {
        let top = isWide ? wideTextTop : pinnedVisual(textRoom: Self.minTextRoom).maxY + 24
        return buttons.minY - 24 - top < Self.minPinnedText
    }

    var visual: CGRect {
        if buttonsScroll && !isWide {
            let inset = Self.visualInset
            let height = (usable.height * 0.35).rounded()
            return CGRect(x: usable.minX + inset, y: usable.minY + inset,
                          width: max(0, usable.width - 2 * inset), height: max(0, height - inset))
        }
        return pinnedVisual(textRoom: textRoom)
    }

    private func pinnedVisual(textRoom: CGFloat) -> CGRect {
        let inset = Self.visualInset
        if isWide {
            return CGRect(x: usable.minX + inset, y: usable.minY + inset,
                          width: max(0, column.minX - usable.minX - 2 * inset),
                          height: max(0, usable.height - 2 * inset))
        }
        // Up to 45 percent of the height, never into the text's minimum room above the buttons; smaller still when the
        // screen asks for more text room, down to `minVisualHeight`.
        let room = buttons.minY - usable.minY - inset
        let natural = min((usable.height * 0.45).rounded(), room - Self.minTextRoom)
        let height = min(natural, max(room - textRoom, min(natural, Self.minVisualHeight)))
        return CGRect(x: usable.minX + inset, y: usable.minY + inset,
                      width: max(0, usable.width - 2 * inset), height: max(0, height - inset))
    }

    var text: CGRect {
        let top = isWide ? wideTextTop : visual.maxY + 24
        let bottom = buttonsScroll ? usable.maxY - Self.bottomGap : buttons.minY - 24
        return CGRect(x: contentX, y: top, width: contentWidth, height: max(0, bottom - top))
    }
}

/// The button block: main, second, text button and note, each in its own fixed slot.
struct OnboardingButtonBlock: View {
    let buttons: OnboardingButtons

    var body: some View {
        VStack(spacing: 0) {
            slot(buttons.main, height: 50) { action in
                Button(action: action.action) { label(action.title) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(uiColor: NibPalette.accent))
                    // The Mac: Return presses it (the cover holds the keyboard, `OnboardingCover`).
                    .macKeyboardShortcut(.defaultAction)
            }
            Spacer().frame(height: 12)
            slot(buttons.second, height: 50) { action in
                Button(action: action.action) { label(action.title) }
                    .buttonStyle(.bordered)
            }
            Spacer().frame(height: 8)
            slot(buttons.third, height: 44) { action in
                Button(action.title, action: action.action)
                    .buttonStyle(.borderless)
                    .font(.body)
            }
            Spacer().frame(height: 8)
            Text(buttons.note?.text ?? " ")
                .font(.footnote)
                .foregroundStyle(buttons.note?.isError == true ? Color(uiColor: .systemRed) : .secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .top)
                .opacity(buttons.note == nil ? 0 : 1)
                .accessibilityHidden(buttons.note == nil)
                .accessibilityIdentifier("onboarding.note")
        }
        .controlSize(.large)
        // The second and text buttons in Nib's accent like the main one, wherever the block is (D's sheet too).
        .tint(Color.nibAccent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.buttons")
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func slot<B: View>(_ action: OnboardingAction?, height: CGFloat,
                                            @ViewBuilder button: (OnboardingAction) -> B) -> some View {
        ZStack {
            if let action {
                button(action)
                    .disabled(!action.isEnabled)
                    .accessibilityIdentifier(action.id)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height)
    }
}

/// The title and body every screen starts its text block with. Screens add their own rows below (B's steps).
struct OnboardingText<Extra: View>: View {
    let title: String
    let message: String
    let extra: Extra

    init(title: String, message: String, @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.title = title
        self.message = message
        self.extra = extra()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.title")
            Text(message)
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("onboarding.message")
            extra
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The drawings Nib Ink writes on the onboarding screens and the library.
enum OnboardingDrawing: String, CaseIterable, Sendable {
    /// Intro page 1: an open notebook, a pencil writing, an accent underline.
    case introWrite
    /// Intro page 2: a PDF with a highlighted line, a board with two notes, study cards with a tick.
    case introKinds
    /// Intro page 3: a folder of notebooks, a magnifier over a marked line.
    case introFind
    /// The start page: three notebooks drawn one after another, then an underline.
    case welcome
    /// B after Picture in Picture starts: an arrow looping out of a small window and back.
    case guideAway
    /// C: a shelf, notebooks landing on it with the import's progress.
    case arriving
    /// D: a tally of the count, closed with a tick.
    case summary
    /// F: one loose line across a blank page, dotted.
    case emptyLibrary
    /// The library banner while an import runs: a small scribble, drawn again and again.
    case importBanner
}

extension OnboardingDrawing {
    /// The `.nibink` asset each drawing plays (App/Onboarding/Visuals). The one place the
    /// names live. nil: not drawn, a quiet card stands in.
    var asset: String? {
        switch self {
        case .introWrite: "intro-write"
        case .introKinds: "intro-kinds"
        case .introFind: "intro-find"
        case .welcome: "onboarding-welcome"
        case .guideAway: "onboarding-guide-away"
        case .arriving: "onboarding-arriving"
        case .summary: "onboarding-tally"
        case .emptyLibrary: "onboarding-empty-library"
        case .importBanner: "onboarding-banner-scribble"
        }
    }
}

/// The host of a screen's big ink visual: `InkAnimation` playing the drawing's asset, sized by the screen's
/// layout. `progress` drives drawings that follow real progress (C); nil plays once and holds.
struct OnboardingInkVisual: View {
    let drawing: OnboardingDrawing
    /// 0...1 for drawings that follow real progress (C), nil for the others.
    var progress: Double?
    /// With `progress`: the share whose groups show at once on appearing (`InkPlayback.atOnce`).
    var atOnce: Double?
    /// One sentence for VoiceOver: what the finished drawing shows.
    let accessibilityText: String

    init(_ drawing: OnboardingDrawing, progress: Double? = nil, atOnce: Double? = nil, accessibilityText: String) {
        self.drawing = drawing
        self.progress = progress
        self.atOnce = atOnce
        self.accessibilityText = accessibilityText
    }

    var body: some View {
        if let asset = drawing.asset {
            InkAnimation(asset, palette: .lineWash(asset), progress: progress, atOnce: atOnce,
                         accessibilityLabel: accessibilityText)
                .accessibilityIdentifier("onboarding.visual.\(drawing.rawValue)")
        } else {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
                .overlay {
                    Text("Ink visual: \(drawing.rawValue)").font(.headline).foregroundStyle(.tertiary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
                .accessibilityIdentifier("onboarding.visual.\(drawing.rawValue)")
        }
    }
}
