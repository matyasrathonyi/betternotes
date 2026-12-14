import SwiftUI
import NibImportModel
import NibOnboarding

/// Screen C: the import runs, writing is open. Never advances by itself and never blocks.
struct ArrivingScreen: View {
    let store: LibraryStore
    let seam: EditorSeam
    @Environment(OnboardingCenter.self) private var onboarding
    private var importer: LibraryImportCenter { .shared }

    var body: some View {
        let words = self.words
        OnboardingScreen(.arriving, buttons: buttons(ended: words.ended), visualTop: OnboardingLayout.systemBannerRoom) {
            // The head start's books are on the first frame, whatever the import's speed (iPad: at the
            // writer's pace they drew in one at a time from a bare shelf).
            OnboardingInkVisual(.arriving, progress: words.drawnFraction, atOnce: ArrivingWords.headStart,
                                accessibilityText: "A shelf drawn in ink with notebooks landing on it as they come over.")
        } text: {
            // Same frame-placed text region and button block in every state: the words change, nothing moves.
            OnboardingText(title: words.title, message: words.message)
        }
    }

    /// Running: the live count. Ended (finished, cancelled, out of space, failed): what happened (`ArrivingWords`).
    private var words: ArrivingWords {
        if case .finished(let report) = importer.phase { return ArrivingWords(ended: report) }
        return ArrivingWords(progress: importer.progress, allowsInk: InkInputMode.allowsInk)
    }

    private func buttons(ended: Bool) -> OnboardingButtons {
        let library = OnboardingAction("Go to my library", id: "arriving.library") { onboarding.goToLibrary() }
        if ended {
            return OnboardingButtons(
                main: OnboardingAction("See what came over", id: "arriving.summary") { onboarding.seeWhatCameOver() },
                second: library)
        }
        // Without ink input (`InkInputMode`: iPhone, Mac) there is nothing to write with: the library is the way on.
        guard InkInputMode.allowsInk else { return OnboardingButtons(main: library) }
        return OnboardingButtons(
            main: OnboardingAction("Write something now", id: "arriving.write") { onboarding.writeNow(store: store, seam: seam) },
            second: library)
    }
}
