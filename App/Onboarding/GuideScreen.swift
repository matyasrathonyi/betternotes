import AVFoundation
import NibDemoPlayback
import NibImportWording
import SwiftUI
import UniformTypeIdentifiers
import os

/// The ink gestures on the drawn fallback cards, in one place: a finger pressing a button and an hourglass. (The PiP
/// drawing is `OnboardingDrawing.guideAway`.)
enum GuideVisuals {
    static let tap = "onboarding-guide-tap"
    static let wait = "onboarding-guide-wait"
}

extension DemoManifest {
    /// The manifest bundled with the app (`Demo/demo.json` in the app bundle). Nil when it is missing or
    /// broken: the guide then keeps only its file picker.
    static let bundled: DemoManifest? = {
        guard let url = Bundle.main.url(forResource: "demo", withExtension: "json", subdirectory: "Demo")
                ?? Bundle.main.url(forResource: "demo", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            // Until the Demo files are in the build: the guide keeps its file picker, steps and video wait.
            Logger(subsystem: "com.matyasrathonyi.nib", category: "Onboarding").error("demo.json is not in the app bundle")
            return nil
        }
        do {
            return try DemoManifest.decode(data)
        } catch {
            assertionFailure("\(error)")
            return nil
        }
    }()

    /// The clip next to the manifest; nil (drawn fallback) when it is not there.
    var videoURL: URL? {
        let name = (video.file as NSString).deletingPathExtension, ext = (video.file as NSString).pathExtension
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-NibGuideNoVideo") { return nil }
        #endif
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Demo")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }
}

/// Screen B of the first-run onboarding: how to make a backup, shown by the demo video
/// (inline and in Picture in Picture through `DemoPlayer`) and by the step list from `demo.json`; the backup
/// arrives through the share sheet, the file picker or a drop. A file that is not a backup keeps the
/// person here with one red line; a good one starts the import, and the cover moves on to screen C by itself.
struct GuideScreen: View {
    let store: LibraryStore
    var manifest: DemoManifest? = .bundled
    @Environment(OnboardingCenter.self) private var onboarding

    @State private var player: DemoPlayer?
    @State private var currentStep: Int?
    @State private var timeObserver: Any?
    @State private var picking = false
    @State private var checking = false
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The same block height the onboarding screen lays out with, so the regions computed here match its own.
    @ScaledMetric(relativeTo: .body) private var blockHeight = OnboardingLayout.buttonBlockHeight
    /// Room for the title, body, six steps and two notes in the narrow layout (portrait): the card gives up its spare
    /// height above it so the notes end above the buttons instead of under the fade.
    @ScaledMetric(relativeTo: .body) private var textRoom: CGFloat = 440
    /// Bottom of the text content on screen: below the text region's bottom means more to scroll to.
    @State private var textBottom: CGFloat = 0

    static let title = ImportWording.guideTitle

    init(store: LibraryStore) {
        self.store = store
    }

    var body: some View {
        // The onboarding screen's own regions (same inputs as OnboardingScreen), so the card can line up with the
        // text column and the scroll cue can sit on the text region's bottom edge.
        GeometryReader { proxy in
            let layout = OnboardingLayout(size: proxy.size, safeArea: OnboardingCorner.safeArea(proxy), buttonBlockHeight: blockHeight,
                                          textRoom: textRoom)
            OnboardingScreen(.guide, buttons: buttons, textRoom: textRoom,
                             topLeading: AnyView(OnboardingBackButton { onboarding.leaveGuide() })) {
                visual(layout)
            } text: {
                OnboardingText(title: Self.title, message: presentation.bodyText) {
                    if let manifest { steps(manifest) }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: NibMotion.panel), value: presentation.body)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { textBottom = $0 }
            }
            .overlay(alignment: .topLeading) { scrollCue(layout) }
        }
        .ignoresSafeArea()
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.nibAccent, lineWidth: 3)
                    .padding(8)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: GuideFiles.dropTypes, isTargeted: $dropTargeted) { providers in
            let staging = GuideFiles.dropStaging(store)
            Task {
                let urls = await GuideFiles.load(providers, staging: staging)
                handle(urls)
            }
            return true
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: GuideFiles.pickerTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            handle(urls)
        }
        .onAppear(perform: appear)
        .onDisappear(perform: disappear)
    }

    private var presentation: DemoPresentation {
        player?.presentation ?? DemoPresentation(mainButton: .hidden, body: .standard,
                                                 visual: manifest == nil ? .drawnFallback : .video, note: nil)
    }

    // MARK: Buttons

    private var buttons: OnboardingButtons {
        let main: OnboardingAction? = presentation.mainButtonTitle.map { title in
            OnboardingAction(title, id: "guide.watch", isEnabled: mainEnabled) { player?.mainButtonTapped() }
        }
        // One line: the wrong file (or a run that failed at its start) wins over the player's PiP note.
        let note: OnboardingNote? = onboarding.guideNote.map(OnboardingNote.error) ?? presentation.note.map(OnboardingNote.quiet)
        return OnboardingButtons(
            main: main,
            second: OnboardingAction("Choose backup file", id: "libraryImport.chooseFile", isEnabled: !checking) {
                onboarding.guideNote = nil
                picking = true
            },
            third: OnboardingAction("Not now", id: "guide.notNow") { onboarding.startFresh() },
            note: note)
    }

    private var mainEnabled: Bool {
        switch presentation.mainButton {
        case .hidden: false
        case .watch(let enabled), .showStepsHere(let enabled): enabled
        }
    }

    // MARK: Visual

    /// Where the card sits in the visual region. Narrow: the text column's width, so its edges line up with the
    /// title, steps and buttons, low in the region (room above it under the status bar). Wide: as large as the
    /// region allows, its top level with the title's.
    private func cardPlacement(_ layout: OnboardingLayout, ratio: Double) -> (size: CGSize, top: CGFloat) {
        let region = layout.visual, column = layout.text
        if layout.isWide {
            let top = max(0, column.minY - region.minY)
            let width = min(region.width, (region.height - top) * ratio)
            return (CGSize(width: width, height: width / ratio), top)
        }
        if PhoneLayout.isOn {
            // iPhone: the screen's reader ignores the safe area, so the region starts under the status bar and the
            // Dynamic Island; the card starts below the back chevron instead, smaller if it must.
            let clear = max(0, OnboardingCorner.top(EdgeInsets()) + OnboardingCorner.height(at: typeSize) + 10
                            + OnboardingCorner.clearance - region.minY)
            let room = max(0, region.height - clear)
            let width = min(column.width, region.width, room * ratio)
            let height = width / ratio
            return (CGSize(width: width, height: height), clear + ((room - height) * 2 / 3).rounded())
        }
        let width = min(column.width, region.width, region.height * ratio)
        let height = width / ratio
        // Two thirds of the spare height above the card: room under the status bar, and the card stays near its title.
        return (CGSize(width: width, height: height), ((region.height - height) * 2 / 3).rounded())
    }

    private func visual(_ layout: OnboardingLayout) -> some View {
        let ratio = manifest?.video.aspectRatio ?? 4.0 / 3.0
        let place = cardPlacement(layout, ratio: ratio)
        return card(ratio: ratio)
            .frame(width: place.size.width, height: place.size.height)
            .padding(.top, place.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// A fade over the text region's bottom edge while more text lies below it (a small window, large type): the
    /// steps and notes never end at a hard cut.
    @ViewBuilder private func scrollCue(_ layout: OnboardingLayout) -> some View {
        let region = layout.text
        // Scrolling buttons follow the text, so the content ends a button block lower.
        let contentBottom = textBottom + (layout.buttonsScroll ? 24 + layout.buttons.height : 0)
        if contentBottom > region.maxY + 1 {
            LinearGradient(colors: [Color(.systemBackground).opacity(0), Color(.systemBackground)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: region.width, height: 32)
                .offset(x: region.minX, y: region.maxY - 32)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// The card the video, the PiP drawing and the drawn fallback share: the video's own aspect ratio, the same size
    /// and corners in every state, so nothing jumps when PiP starts or stops.
    private func card(ratio: Double) -> some View {
        ZStack {
            Color(.secondarySystemBackground)
            if presentation.visual == .drawnFallback {
                if let manifest {
                    GuideFallbackCards(manifest: manifest, current: $currentStep)
                } else {
                    // No recorded steps in this build: notebooks arriving, decorative (the text says what to do).
                    InkStill("misc-import-arriving", accessibilityLabel: "")
                        .padding(24)
                }
            } else {
                // The video card stays mounted while PiP runs: the small window animates back into this layer when
                // it closes. The ink drawing covers it meanwhile.
                videoCard
                    .accessibilityHidden(presentation.visual == .pictureInPictureInk)
                if presentation.visual == .pictureInPictureInk {
                    ZStack {
                        Color(.secondarySystemBackground)
                        OnboardingInkVisual(.guideAway, accessibilityText: ImportWording.guideAwayLabel)
                            .padding(24)
                    }
                    .transition(.opacity)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color(.separator), lineWidth: 0.5)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: NibMotion.panel), value: presentation.visual)
    }

    @ViewBuilder private var videoCard: some View {
        if let player {
            ZStack {
                // The demo is a light recording: the same in both appearances.
                Color.white
                DemoVideoCard(player: player)
                if player.state.reduceMotion {
                    // Reduce Motion: no autoplay; the poster frame and a system play button.
                    Button {
                        player.state.isPlaying ? player.pauseInline() : player.playInline()
                    } label: {
                        Image(systemName: player.state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .tint(Color.nibAccent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: player.state.isPlaying ? .bottomTrailing : .center)
                    .padding(16)
                    .accessibilityLabel(player.state.isPlaying ? "Pause" : "Play the steps")
                    .accessibilityIdentifier("guide.play")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ImportWording.guideVideoLabel)
            .accessibilityIdentifier("guide.video")
        }
    }

    // MARK: Steps

    private func steps(_ manifest: DemoManifest) -> some View {
        // Compact rows (callout, 24 pt numbers): six steps and the notes fit under the card in portrait.
        VStack(alignment: .leading, spacing: 6) {
            ForEach(manifest.steps) { step in
                let on = step.number == currentStep
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    ZStack {
                        Circle().fill(on ? Color.nibAccent : Color(.tertiarySystemFill))
                            .frame(width: 24, height: 24)
                        Text("\(step.number)")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    Text(step.text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("guide.step.\(step.number)")
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(manifest.notes, id: \.key) { note in
                    Text(note.text)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
        .padding(.top, 4)
        .animation(reduceMotion ? nil : .easeOut(duration: NibMotion.control), value: currentStep)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("guide.steps")
    }

    // MARK: Files

    private func handle(_ urls: [URL]) {
        guard !urls.isEmpty, !checking else { return }
        onboarding.guideNote = nil
        checking = true
        Task {
            let verdict = await GuideFiles.check(urls)
            checking = false
            guard verdict == .backup else {
                onboarding.guideNote = GuideFiles.wrongFileLine
                GuideFiles.removeDropsWhenIdle(store) // a refused drop leaves no copy behind
                return
            }
            // The cover sees the run and moves to C (OnboardingCenter.importStarted); this screen then goes and shuts
            // the player down. Dropped copies go when this run ends.
            GuideFiles.startImport(urls, store: store)
            GuideFiles.removeDropsWhenIdle(store)
        }
    }

    // MARK: Lifetime

    private func appear() {
        GuideFiles.removeDropsWhenIdle(store) // copies left by a run that was killed and has ended since
        if player == nil, let manifest {
            let p = DemoPlayer(videoURL: manifest.videoURL, posterTime: manifest.video.posterTime)
            // Return in the PiP window: the guide is the cover's page for as long as the player lives.
            p.onRestore = { true }
            player = p
            watchPlayhead(p, manifest: manifest)
        }
        #if DEBUG
        // `-NibGuidePick <path>`: hands that file to the guide as the picker would (UI tests; the system picker is not
        // driven by tests).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-NibGuidePick"), i + 1 < args.count {
            handle([URL(filePath: args[i + 1])])
        }
        #endif
    }

    private func disappear() {
        // Leaving without an import (Not now): dropped copies go now; with one running, when it ends.
        GuideFiles.removeDropsWhenIdle(store)
        if let timeObserver { player?.videoView.playerLayer.player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.shutDown()
        player = nil
    }

    /// Highlights the step the video shows (the list is the video's text equivalent).
    private func watchPlayhead(_ p: DemoPlayer, manifest: DemoManifest) {
        guard let avPlayer = p.videoView.playerLayer.player else { return }
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { t in
            MainActor.assumeIsolated {
                // Paused on the poster under Reduce Motion: no step is "playing".
                let step = avPlayer.rate == 0 ? nil : manifest.step(at: t.seconds)?.number
                if step != currentStep { currentStep = step }
            }
        }
    }
}

/// The drawn fallback: used when the video cannot play. The same steps from `demo.json`, one large
/// numbered card each, with an ink gesture; inline only. Pages turn at the video's own pace unless Reduce Motion is
/// on; they can always be swiped.
struct GuideFallbackCards: View {
    let manifest: DemoManifest
    @Binding var current: Int?
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(manifest.steps.enumerated()), id: \.element.id) { i, step in
                card(step).tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .onChange(of: index, initial: true) { _, i in
            current = manifest.steps.indices.contains(i) ? manifest.steps[i].number : nil
        }
        .task(id: index) {
            guard !reduceMotion, manifest.steps.indices.contains(index) else { return }
            let step = manifest.steps[index]
            try? await Task.sleep(for: .seconds(max(step.end - step.start, 2.5)))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: NibMotion.sidebar)) { index = (index + 1) % manifest.steps.count }
        }
        // Found by label in UI tests: the onboarding screen's visual region gives its own identifier to everything in it.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The steps, one card each.")
        .accessibilityIdentifier("guide.fallback")
    }

    private func card(_ step: DemoManifest.Step) -> some View {
        // Compact: in a narrow window the card is about 240 x 180 pt, where the 64 pt number,
        // the caption and a drawing half the card wide did not fit (number clipped, caption under the page dots).
        // There the number is smaller, the padding tighter and the drawing at most 30 percent of the card; the caption
        // may shrink rather than run out of the card at the largest text sizes.
        GeometryReader { g in
            let compact = g.size.width < 400
            HStack(spacing: compact ? 12 : 24) {
                VStack(alignment: .leading, spacing: compact ? 6 : 12) {
                    Text("\(step.number)")
                        .font(.system(size: compact ? 40 : 64, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.nibAccent)
                    Text(step.caption)
                        .font(.title3.weight(.semibold))
                        .minimumScaleFactor(0.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                let gesture = step.tapAt == nil ? GuideVisuals.wait : GuideVisuals.tap
                InkAnimation(gesture, palette: .lineWash(gesture),
                             accessibilityLabel: step.tapAt == nil ? "Wait." : "Tap.")
                    .frame(maxWidth: compact ? g.size.width * 0.3 : .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, compact ? 16 : 28)
            .padding(.top, compact ? 14 : 24)
            .padding(.bottom, compact ? 34 : 40) // the page dots
        }
        .accessibilityElement(children: .combine)
    }
}

