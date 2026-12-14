import SwiftUI
import NibFormat

/// Study mode: one card at a time, tap to flip,
/// then Still Learning or Knew It. Each answer goes through SM-2
/// (`StudyScheduler`) and is saved. A finish screen sums the session up.
struct StudySessionView: View {
    /// A narrow window (Split View): the finish and caught-up buttons take their labels' width, as 180 + 140 pt ran
    /// past both edges of a 320 pt column.
    @Environment(\.horizontalSizeClass) private var horizontalSize
    private var compactWidth: Bool { horizontalSize == .compact }
    let model: StudySetModel
    let onClose: () -> Void
    @State private var mode: StudySessionQueue.Mode
    @State private var queue: StudySessionQueue
    @State private var flipped = false
    /// Turns of the card in degrees (0 front up, 180 back up); animated.
    @State private var turn: Double = 0
    @State private var started = Date()
    @State private var showsOptions = false
    /// The card just answered, thrown to the back of the deck (`dealProgress` 0 to 1),
    /// and whether it showed its second side.
    @State private var dealt: StudyCard?
    @State private var dealtFlipped = false
    @State private var dealProgress: Double = 0
    /// DEBUG scenes: `flip` turns the first card, `finish` answers every card (the first Still Learning).
    let debugAction: String?

    init(model: StudySetModel, mode: StudySessionQueue.Mode, debugAction: String? = nil, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        self.debugAction = debugAction
        _mode = State(initialValue: mode)
        _queue = State(initialValue: StudySessionQueue(model.set, mode: mode, now: Date()))
    }

    private var startsWithBack: Bool { model.set.startWith == .back }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if queue.total == 0 {
                caughtUp
            } else if queue.isFinished {
                finish
            } else if let id = queue.current, let card = model.set.card(id) {
                cardArea(card)
            } else {
                // The card was deleted elsewhere while studying: skip it.
                Color.clear.onAppear { queue.answer(.knewIt) }
            }
        }
        .background(StudyPalette.surround.ignoresSafeArea())
        // The Mac: the cover never gets the keyboard (the set under it keeps it), so the shortcuts below did nothing
        // there; this takes it and runs them: Space flips, 1 and 2 answer, Escape closes.
        .background {
            if InputStyleMode.isPointerFirst {
                MacKeyCatcher(keys: [.space, .escape, .init("1"), .init("2")]) { macKey($0) }
                    .accessibilityHidden(true)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.screen")
        .task {
            #if DEBUG
            guard let debugAction else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if debugAction == "flip" { flip() }
            if debugAction == "finish" {
                var first = true
                while !queue.isFinished {
                    answerCurrent(first ? .stillLearning : .knewIt)
                    first = false
                }
            }
            #endif
        }
    }

    private func macKey(_ key: MacKeyCatcher.Key) {
        if key == .escape { return onClose() }
        guard queue.total > 0, !queue.isFinished, queue.current != nil else { return }
        switch key.input {
        case " ": flip()
        case "1" where flipped: answerCurrent(.stillLearning)
        case "2" where flipped: answerCurrent(.knewIt)
        default: break
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 16) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(StudyPalette.card))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("study.close")
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(mode == .due ? "Smart Learn" : "Practice All").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if queue.total > 0 && !queue.isFinished {
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(queue.knewIt.count) of \(queue.total) known")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("study.progressText")
                    ProgressView(value: queue.progress)
                        .tint(StudyPalette.knewIt)
                        .frame(width: 180)
                        // The progress thumb slides to its new place in about 150 ms.
                        .animation(.easeOut(duration: NibMotion.progress), value: queue.progress)
                }
            }
            // Nib's popover menu under the button, one icon column for every row and the
            // checks at the trailing end. The system menu grew out of the button over the progress, and
            // its unchecked order items started 31 pt left of the items with icons.
            optionsButton
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    /// Study Options: on the Mac the app's own menu under the button (`PointerMenu`), elsewhere Nib's popover menu.
    @ViewBuilder private var optionsButton: some View {
        let label = Image(systemName: "ellipsis")
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 36, height: 36)
            .background(Circle().fill(StudyPalette.card))
        if PointerMenu.isOn {
            PointerMenuButton(id: "study.options", items: {
                // The same rows and groups; a choice closes the menu, as in a macOS menu.
                var groups: [[PointerMenuItem]] = [[]]
                for r in optionRows {
                    groups[groups.count - 1].append(.action(r.title, icon: r.symbol, checked: r.checked,
                                                            id: "study.option.\(r.id)", r.action))
                    if r.divider { groups.append([]) }
                }
                return PointerMenuItem.sections(groups.map { (nil, $0) })
            }) { label }
            .buttonStyle(.plain)
            .accessibilityLabel("Study Options")
        } else {
            Button { showsOptions = true } label: { label }
                .buttonStyle(.plain)
                .popover(isPresented: $showsOptions, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    StudyOptionsMenu(rows: optionRows) { showsOptions = false }
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel("Study Options")
                .accessibilityIdentifier("study.options")
        }
    }

    private var optionRows: [StudyOptionsMenu.Row] {
        [
            .init(id: "frontFirst", title: "Front First", symbol: "rectangle.lefthalf.inset.filled", checked: !startsWithBack,
                  keepsOpen: true) { model.setOptions(startWith: .front) },
            .init(id: "backFirst", title: "Back First", symbol: "rectangle.righthalf.inset.filled", checked: startsWithBack,
                  keepsOpen: true, divider: true) { model.setOptions(startWith: .back) },
            .init(id: "shuffle", title: "Shuffle", symbol: "shuffle", checked: model.set.shuffle, keepsOpen: true,
                  divider: true) { model.setOptions(shuffle: !model.set.shuffle) },
            .init(id: "startOver", title: "Start Over", symbol: "arrow.counterclockwise") { restart(mode) },
        ]
    }

    // MARK: Card

    private func cardArea(_ card: StudyCard) -> some View {
        let first = startsWithBack ? card.back : card.front
        let second = startsWithBack ? card.front : card.back
        return GeometryReader { geo in
            let width = min(760, geo.size.width - 80, (geo.size.height - 200) * CardFaceView.aspect)
            VStack(spacing: 22) {
                Spacer(minLength: 0)
                Text(flipped ? (startsWithBack ? "FRONT" : "BACK") : (startsWithBack ? "BACK" : "FRONT"))
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                ZStack {
                    // The deck. The cards still to come peek out under the top card.
                    ForEach(0..<min(2, max(0, queue.remaining - 1)), id: \.self) { i in
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(StudyPalette.face.opacity(0.55 - Double(i) * 0.2))
                            .aspectRatio(CardFaceView.aspect, contentMode: .fit)
                            .frame(width: width)
                            .scaleEffect(0.97 - CGFloat(i) * 0.03)
                            .offset(y: 9 + CGFloat(i) * 8)
                    }
                    if let dealt { dealtCard(dealt, width: width, front: false) }
                    TurningCard(turn: turn,
                                front: CardFaceView(side: first, model: model, cornerRadius: 16),
                                back: CardFaceView(side: second, model: model, placeholder: "No back yet", cornerRadius: 16))
                        .frame(width: width)
                        .aspectRatio(CardFaceView.aspect, contentMode: .fit)
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                        .contentShape(Rectangle())
                        .onTapGesture { flip() }
                    if let dealt { dealtCard(dealt, width: width, front: true) }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Flips the card")
                .accessibilityIdentifier("study.card")
                answers
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .id(card.id)
    }

    @ViewBuilder private var answers: some View {
        if flipped {
            HStack(spacing: 16) {
                answerButton("Still Learning", "arrow.uturn.backward", StudyPalette.stillLearning, "1", .stillLearning)
                answerButton("Knew It", "checkmark", StudyPalette.knewIt, "2", .knewIt)
            }
            .frame(height: 52)
        } else {
            Button(action: flip) {
                Text(InputStyleMode.isPointerFirst ? "Click the card or press Space to flip it" : "Tap the card to flip it")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(height: 52)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityIdentifier("study.flip")
        }
    }

    private func answerButton(_ title: String, _ symbol: String, _ color: Color, _ key: KeyEquivalent,
                              _ answer: StudyScheduler.Answer) -> some View {
        Button {
            answerCurrent(answer)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(nib: symbol).fontWeight(NibIcon.isIcon(symbol) ? .regular : nil)
            }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 210, height: 50)
                .background(Capsule().fill(color))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: [])
        .macHelp("\(title) (\(String(key.character)))")
        .accessibilityIdentifier(answer == .knewIt ? "study.knewIt" : "study.stillLearning")
    }

    /// The Practice turn: about a nearly horizontal axis,
    /// strong perspective, the new side sharpening as it lands; `NibMotion.cardTurn`.
    private func flip() {
        withAnimation(.easeInOut(duration: NibMotion.cardTurn)) {
            turn += 180
            flipped.toggle()
        }
    }

    private func answerCurrent(_ answer: StudyScheduler.Answer) {
        guard let id = queue.current else { return }
        // The answered card is thrown left with a tilt and tucked behind the deck while the
        // next one is revealed on top (about 560 ms; `NibMotion.cardDeal`).
        if !queue.isFinished, queue.remaining > 1, let card = model.set.card(id) {
            dealt = card
            dealtFlipped = flipped
            dealProgress = 0
            withAnimation(.linear(duration: NibMotion.cardDeal)) {
                dealProgress = 1
            } completion: {
                if dealProgress >= 1 { dealt = nil }
            }
        }
        let lowers = queue.answer(answer)
        model.answer(id, answer, lowersEase: lowers)
        flipped = false
        turn = 0
    }

    /// The answered card on its way to the back: in front of the new top card for the throw, behind
    /// it (and the deck) for the tuck.
    private func dealtCard(_ card: StudyCard, width: CGFloat, front: Bool) -> some View {
        let first = startsWithBack ? card.back : card.front
        let second = startsWithBack ? card.front : card.back
        return CardFaceView(side: dealtFlipped ? second : first, model: model, cornerRadius: 16)
            .frame(width: width)
            .aspectRatio(CardFaceView.aspect, contentMode: .fit)
            .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
            .modifier(DealEffect(progress: dealProgress, width: width, front: front))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func restart(_ m: StudySessionQueue.Mode) {
        mode = m
        queue = StudySessionQueue(model.set, mode: m, now: Date())
        flipped = false
        turn = 0
        started = Date()
    }

    // MARK: Finish and empty

    private var finish: some View {
        let missed = queue.stillLearning.count
        return VStack(spacing: 18) {
            Spacer()
            // Line and wash still (study-complete): a stack of cards with a big tick.
            InkStill("study-complete", accessibilityLabel: "")
                .frame(width: 200, height: 125)
            Text("Session Complete")
                .font(.system(size: 28, weight: .bold))
                .accessibilityIdentifier("study.finished")
            Text(queue.total == 1 ? "You studied 1 card." : "You studied \(queue.total) cards.")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                stat("\(queue.total - missed)", "Knew It", StudyPalette.knewIt)
                stat("\(missed)", "Still Learning", StudyPalette.stillLearning)
            }
            .padding(.top, 6)
            if let next = model.set.nextDue(after: Date()) {
                Text("Next review \(Self.dayText(next))")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("study.nextReview")
            }
            HStack(spacing: 12) {
                Button { restart(.all) } label: {
                    Text("Practice All Cards").font(.system(size: 16, weight: .medium)).frame(minWidth: compactWidth ? nil : 180, minHeight: 40)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("study.practiceAgain")
                Button(action: onClose) {
                    Text("Done").font(.system(size: 16, weight: .semibold)).frame(minWidth: compactWidth ? nil : 140, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("study.done")
            }
            .padding(.top, 12)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 30, weight: .bold)).foregroundStyle(color).monospacedDigit()
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .frame(width: 150, height: 92)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(StudyPalette.card))
    }

    private var caughtUp: some View {
        VStack(spacing: 16) {
            Spacer()
            // Line and wash still (study-caught-up): a calendar page, the days done ticked, the
            // next review day ringed.
            InkStill("study-caught-up", accessibilityLabel: "")
                .frame(width: 150, height: 128)
            Text("All Caught Up")
                .font(.system(size: 26, weight: .bold))
                .accessibilityIdentifier("study.caughtUp")
            Group {
                if let next = model.set.nextDue(after: Date()) {
                    Text("No cards are due. Next review \(Self.dayText(next)).")
                } else {
                    Text("This set has no cards to study yet.")
                }
            }
            .font(.system(size: 16))
            .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if model.studyableCount > 0 {
                    Button { restart(.all) } label: {
                        Text("Practice All Cards").font(.system(size: 16, weight: .medium)).frame(minWidth: compactWidth ? nil : 180, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
                Button(action: onClose) {
                    Text("Done").font(.system(size: 16, weight: .semibold)).frame(minWidth: compactWidth ? nil : 140, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
            .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    /// "today", "tomorrow" or "on Nov 13".
    static func dayText(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "today" }
        if cal.isDateInTomorrow(date) { return "tomorrow" }
        return "on " + date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// The study session's options in Nib's dark popover (CardMenu's panel, rows card and
/// hairlines): every row has the same icon slot, so the titles form one column; a chosen option has a
/// check at the trailing end. Choices that are states keep the menu open; Start Over closes it first.
struct StudyOptionsMenu: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var checked = false
        var keepsOpen = false
        /// A group ends after this row: its hairline runs the full width.
        var divider = false
        let action: () -> Void
    }

    let rows: [Row]
    let close: () -> Void
    @State private var pending: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    DocumentMenu.hairline.frame(height: 1)
                        .padding(.leading, rows[index - 1].divider ? 0 : 52)
                }
                Button {
                    if row.keepsOpen {
                        row.action()
                    } else {
                        pending = row.action
                        close()
                    }
                } label: {
                    HStack(spacing: 13.5) {
                        Image(nib: row.symbol)
                            .font(.system(size: 17))
                            .fontWeight(.light)
                            .frame(width: 24, height: 24)
                        Text(row.title).font(.system(size: 15))
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .opacity(row.checked ? 1 : 0)
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 16)
                    .frame(width: CardMenu.rowWidth, height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.checked ? .isSelected : [])
                .accessibilityIdentifier("study.option.\(row.id)")
            }
        }
        .frame(width: CardMenu.rowWidth)
        .background(DocumentMenu.cardColor)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(16)
        .frame(width: CardMenu.width)
        .presentationBackground(DocumentMenu.panelColor)
        .onDisappear {
            if let pending {
                self.pending = nil
                pending()
            }
        }
    }
}

/// A study card that turns over:
/// a 3D turn about an axis tilted about 13 degrees off the horizontal, the top edge swinging toward the
/// viewer, with strong perspective. The side coming in arrives blurred and sharpens as it lands.
struct TurningCard<Front: View, Back: View>: View, Animatable {
    var turn: Double
    let front: Front
    let back: Back
    /// Tilted about 13 degrees (tan 13 = 0.23): the edge-on band runs down to the right.
    static var axis: (x: CGFloat, y: CGFloat, z: CGFloat) { (x: 1, y: -0.23, z: 0) }

    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }

    var body: some View {
        let a = (turn.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let backUp = a >= 90 && a < 270
        // Progress through the current half turn: past half way the new side shows, blurred at first.
        let half = (turn.truncatingRemainder(dividingBy: 180) + 180).truncatingRemainder(dividingBy: 180) / 180
        let blur = half > 0.5 ? 7 * (1 - half) / 0.5 : 0
        ZStack {
            front
                .blur(radius: backUp ? 0 : blur)
                .opacity(backUp ? 0 : 1)
            back
                .blur(radius: backUp ? blur : 0)
                .rotation3DEffect(.degrees(180), axis: Self.axis)
                .opacity(backUp ? 1 : 0)
        }
        .rotation3DEffect(.degrees(-turn), axis: Self.axis, perspective: 0.75)
    }
}

/// Next (a swipe or the Next button): the top card is
/// thrown left with a counter-clockwise tilt of about 10 degrees, then tucks behind the deck. `front`
/// draws the throw (over the new top card), the other copy the tuck (under it).
struct DealEffect: ViewModifier, Animatable {
    var progress: Double
    let width: CGFloat
    let front: Bool
    /// The throw ends and the tuck begins here.
    static let split = 0.42

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(1, max(0, progress))
        let s = Self.split
        let throwing = p < s
        let t = throwing ? p / s : (p - s) / (1 - s)
        let out = 1 - (1 - t) * (1 - t)  // ease-out for the throw
        let tuck = t * t * (3 - 2 * t)  // smooth tuck
        let x: CGFloat = throwing ? -0.58 * width * out : -0.58 * width * (1 - tuck)
        let angle: Double = throwing ? -10 * out : -10 * (1 - tuck)
        let y: CGFloat = throwing ? 0 : 14 * tuck
        let scale: CGFloat = throwing ? 1 : 1 - 0.05 * tuck
        let opacity: Double = front ? (throwing && p < 1 ? 1 : 0) : (throwing || p >= 1 ? 0 : 1 - max(0, (t - 0.6) / 0.4))
        return content
            .scaleEffect(scale)
            .rotationEffect(.degrees(angle))
            .offset(x: x, y: y)
            .opacity(opacity)
    }
}
