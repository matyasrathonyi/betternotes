import NibImportWording
import SwiftUI
import NibEditing

/// Intro pages 1 to 3: one idea and one big drawing each, Continue and
/// Skip intro in the button block (the same frame as every onboarding screen), and the quiet import capsule
/// capsule top right that goes straight to the guide. A horizontal swipe does what Continue does (and goes back a
/// page the other way).
struct IntroScreen: View {
    let page: IntroPage
    @Environment(OnboardingCenter.self) private var onboarding

    var body: some View {
        OnboardingScreen(page.screen, buttons: OnboardingButtons(
            main: OnboardingAction("Continue", id: "intro.continue") { onboarding.continueIntro() },
            third: OnboardingAction("Skip intro", id: "intro.skip") { onboarding.skipIntro() }),
                         topTrailing: AnyView(ImportCapsule { onboarding.bringNotes() }),
                         scrollsWholeAtLargeType: true) {
            OnboardingInkVisual(page.drawing, accessibilityText: page.drawingText)
        } text: {
            IntroText(page: page)
        }
        .contentShape(Rectangle())
        // Simultaneous, so the text column still scrolls; only a clearly sideways drag turns the page.
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded(swiped))
    }

    private func swiped(_ drag: DragGesture.Value) {
        let dx = drag.predictedEndTranslation.width, dy = drag.translation.height
        guard abs(dx) > 80, abs(dx) > abs(dy) * 1.5 else { return }
        // Leading-to-trailing in right-to-left layouts reads the other way.
        let forward = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? dx > 0 : dx < 0
        if forward { onboarding.continueIntro() } else { onboarding.backIntro() }
    }
}

/// The three intro pages: wording verbatim from the plan's table.
enum IntroPage: Int, CaseIterable, Sendable {
    case write, kinds, find

    var index: Int { rawValue }

    var screen: OnboardingScreenID {
        switch self {
        case .write: .intro1
        case .kinds: .intro2
        case .find: .intro3
        }
    }

    var drawing: OnboardingDrawing {
        switch self {
        case .write: .introWrite
        case .kinds: .introKinds
        case .find: .introFind
        }
    }

    var title: String {
        switch self {
        case .write: "Write like on paper"
        case .kinds: "Notes, PDFs, boards and cards"
        case .find: "Find anything you wrote"
        }
    }

    /// The message under the title; `allowsInk` false (iPhone, Mac: `InkInputMode`) words page 2 for reading.
    func message(allowsInk: Bool) -> String {
        switch self {
        case .write: "Notebooks with ink that keeps up with your Apple Pencil. Write, sketch and mark up, page after page."
        // Without ink input (iPhone, Mac) the page shows what is there to read, not what to draw.
        case .kinds: allowsInk
            ? "Mark up a PDF, plan on an endless board, and turn your notes into study cards."
            : "Read your notebooks and PDFs, look over your boards, and go through your study cards."
        case .find: "Search reads your handwriting. Folders, favorites and tabs keep the rest close."
        }
    }

    /// The pages this device shows, in order (`OnboardingStage.introPages`: no Write like on paper without ink input).
    @MainActor static var shown: [IntroPage] {
        InkInputMode.policy.introPages(allCases, writing: .write)
    }

    var drawingText: String {
        switch self {
        case .write: "An open notebook drawn in ink, a pencil writing on it, a line underlined."
        case .kinds: "A PDF with a highlighted line, a board with two notes, and study cards with a tick."
        case .find: "A folder of notebooks, and a magnifier over a marked line of handwriting."
        }
    }
}

/// The intro page's title, message and dots. The title and the message each take the height of the tallest of the
/// three pages (the others laid out hidden behind), so the message, the dots and everything under them sit in the same
/// place on every page, at any width and text size (`OnboardingText`'s fonts and identifiers).
struct IntroText: View {
    let page: IntroPage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            slot({ $0.title }) { text in
                Text(text)
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("onboarding.title")
            }
            slot({ $0.message(allowsInk: InkInputMode.allowsInk) }) { text in
                Text(text)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding.message")
            }
            IntroPageDots(current: IntroPage.shown.firstIndex(of: page) ?? page.index, count: IntroPage.shown.count)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func slot<V: View>(_ words: @escaping (IntroPage) -> String, @ViewBuilder _ view: @escaping (String) -> V) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(IntroPage.shown, id: \.self) { other in
                if other != page {
                    view(words(other)).hidden().accessibilityHidden(true)
                }
            }
            view(words(page))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Where the reader is among the intro pages: the current page a short purple bar, the others small dots.
struct IntroPageDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Color.nibAccent : Color(uiColor: .tertiaryLabel))
                    .frame(width: i == current ? 20 : 6, height: 6)
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(current + 1) of \(count)")
        .accessibilityIdentifier("intro.dots")
    }
}

/// The quiet capsule top right on the intro pages: straight to the backup guide.
struct ImportCapsule: View {
    let action: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var height = OnboardingCorner.height

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(ImportWording.comingFrom)
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("intro.import")
    }
}

/// B's back chevron, top left: the page the guide was opened from.
struct OnboardingBackButton: View {
    let action: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var size = OnboardingCorner.height + 10

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.nibAccent)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
        .accessibilityIdentifier("guide.back")
    }
}
