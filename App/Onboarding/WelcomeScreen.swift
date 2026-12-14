import NibImportWording
import SwiftUI

/// Page 4, the start page: every path passes this one fork after the intro.
struct WelcomeScreen: View {
    let store: LibraryStore
    let seam: EditorSeam
    @Environment(OnboardingCenter.self) private var onboarding

    var body: some View {
        // Without ink input (`InkInputMode`: iPhone, Mac) there is no first page to write on: the library comes first
        // and New notebook goes.
        let allowsInk = InkInputMode.allowsInk
        OnboardingScreen(.start, buttons: allowsInk ? inkButtons : readingButtons,
                         // The intro pages' drawing slot: the same frame as pages 1 to 3, nothing jumps at the fork.
                         reservesTopTrailing: true, scrollsWholeAtLargeType: true) {
            OnboardingInkVisual(.welcome, accessibilityText: "Three notebooks drawn in ink, one after another, underlined.")
        } text: {
            if allowsInk {
                OnboardingText(title: "Your first page is ready",
                               message: "Start a notebook now. Short tips show up later, right where they help.")
            } else {
                // iPhone: the phone also writes text documents, so the line says so; the Mac keeps its own.
                OnboardingText(title: "Your library is ready",
                               message: PhoneLayout.isOn
                                   ? "Read and search your notes, and write text documents. Handwriting happens on iPad."
                                   : "Read and search your notes here. Writing with Apple Pencil happens on iPad.")
            }
        }
    }

    private var inkButtons: OnboardingButtons {
        OnboardingButtons(
            main: OnboardingAction("New notebook", id: "start.newNotebook") {
                onboarding.newNotebook(store: store, seam: seam)
            },
            // Today's identifiers, so tests that answer the first-run offer keep working.
            second: OnboardingAction(ImportWording.bringNotes, id: "welcome.import") { onboarding.bringNotes() },
            third: OnboardingAction("Go to my library", id: "welcome.notNow") { onboarding.startFresh() },
            note: .quiet("You can bring notes over any time in Settings."))
    }

    private var readingButtons: OnboardingButtons {
        OnboardingButtons(
            main: OnboardingAction("Go to my library", id: "welcome.notNow") { onboarding.startFresh() },
            second: OnboardingAction(ImportWording.bringNotes, id: "welcome.import") { onboarding.bringNotes() },
            note: .quiet("You can bring notes over any time in Settings."))
    }
}
