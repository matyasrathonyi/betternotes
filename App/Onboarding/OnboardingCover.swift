import SwiftUI
import NibImportModel

extension View {
    /// RootView's one onboarding hook: the full-screen cover with the intro pages, the start page, B and C, and the link from the
    /// notebook import's run to the flow. The summary (screen D) is `importSummarySheet` on RootView.
    func onboarding(store: LibraryStore, seam: EditorSeam) -> some View {
        modifier(OnboardingHook(store: store, seam: seam))
    }
}

private struct OnboardingHook: ViewModifier {
    let store: LibraryStore
    let seam: EditorSeam
    @Bindable private var onboarding = OnboardingCenter.shared
    @Bindable private var importer = LibraryImportCenter.shared

    func body(content: Content) -> some View {
        // Read here, not inside the bindings' closures, so Observation re-renders the hook when they change.
        let coverShown = onboarding.isCoverShown
        return content
            .fullScreenCover(isPresented: Binding(get: { coverShown }, set: { _ in }),
                             onDismiss: { onboarding.coverDidDismiss() }) {
                OnboardingCover(store: store, seam: seam)
                    .environment(onboarding)
                    .environment(seam)
                    .interactiveDismissDisabled()
            }
            .onChange(of: coverShown, initial: true) { _, shown in PhoneOnboardingOrientation.coverChanged(shown: shown) }
            .onChange(of: importer.isRunning, initial: true) { _, running in
                if running { onboarding.importStarted() }
            }
            .onChange(of: finishedReport) { _, report in
                if let report { onboarding.importFinished(report, editorOpen: seam.showsEditor) }
            }
            // The importer raises its own sheet when a run starts or ends; during onboarding the cover (screen C)
            // and the import summary show the run instead, so that request is taken back here (RootView's sheet binding
            // hides it meanwhile).
            .onChange(of: importer.showsSheet, initial: true) { _, shows in
                if shows && onboarding.hidesImportSheet { importer.showsSheet = false }
                if !shows { onboarding.importSheetClosed() }
            }
    }

    private var finishedReport: LibraryImportReport? {
        if case .finished(let report) = importer.phase { report } else { nil }
    }
}

/// The cover's content: the current screen, cross-faded when it changes (a plain fade with Reduce Motion).
struct OnboardingCover: View {
    let store: LibraryStore
    let seam: EditorSeam
    @Environment(OnboardingCenter.self) private var onboarding

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            switch onboarding.screen {
            case .intro1: IntroScreen(page: .write).transition(.opacity)
            case .intro2: IntroScreen(page: .kinds).transition(.opacity)
            case .intro3: IntroScreen(page: .find).transition(.opacity)
            case .start: WelcomeScreen(store: store, seam: seam).transition(.opacity)
            case .guide: GuideScreen(store: store).transition(.opacity)
            case .arriving: ArrivingScreen(store: store, seam: seam).transition(.opacity)
            case nil: Color.clear
            }
        }
        // Every control on every screen in Nib's accent (the app's tint is the system blue).
        .tint(Color.nibAccent)
        // The Mac: the cover holds the keyboard (Return presses the main button, `OnboardingButtonBlock`), Right and
        // Left turn the intro pages as the swipe does, Escape skips the intro or leaves the guide.
        .background {
            if InputStyleMode.isPointerFirst {
                MacKeyCatcher(keys: [.left, .right, .escape],
                              reclaim: onboarding.screen.flatMap { OnboardingScreenID.allCases.firstIndex(of: $0) } ?? -1) { key in
                    macKey(key)
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func macKey(_ key: MacKeyCatcher.Key) {
        let intro = [OnboardingScreenID.intro1, .intro2, .intro3].contains(onboarding.screen)
        switch key {
        case .right where intro: onboarding.continueIntro()
        case .left where intro: onboarding.backIntro()
        case .left where onboarding.screen == .guide, .escape where onboarding.screen == .guide: onboarding.leaveGuide()
        case .escape where intro: onboarding.skipIntro()
        default: break
        }
    }
}
