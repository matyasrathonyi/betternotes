import SwiftUI
import NibFormat

/// What the set editor asks of its view controller.
@MainActor
struct StudySetActions {
    var editSide: (_ cardID: String, _ back: Bool) -> Void
    var study: (_ mode: StudySessionQueue.Mode) -> Void
    var goToSource: (_ card: StudyCard) -> Void
    /// Opens the editor for a new card, which joins the set only when saved.
    var addCard: () -> Void = {}
}

/// The study set editor's page (in the editor's
/// language): a header with the progress and Study buttons, then one row per card with its front and
/// back side by side. Tap a side to edit it; drag to reorder; swipe or the card's menu to delete.
struct StudySetEditorView: View {
    @Bindable var model: StudySetModel
    let actions: StudySetActions
    @Environment(\.editMode) private var editMode

    static let columnWidth: CGFloat = 820
    /// The undo capsule's right and bottom edges in the list's coordinates (StudySetViewController).
    static let undoCapsuleRight: CGFloat = 12 + 88
    static let undoCapsuleBottom: CGFloat = 12 + 45
    /// The header's top inset in its row when the capsule is beside it (landscape).
    static let headerTop: CGFloat = 28

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                if model.showsSidebar {
                    StudySetSidebar(model: model) { id in
                        withAnimation(NibMotion.curve(NibMotion.sidebar)) { proxy.scrollTo(id, anchor: .top) }
                    }
                    .transition(.move(edge: .leading))
                }
                cards
            }
            .onChange(of: model.revealedCard) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .center)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studyset.list")
    }

    private var cards: some View {
        GeometryReader { geo in
            let side = max(24, (geo.size.width - Self.columnWidth) / 2)
            // The floating undo capsule (88 x 45 pt, 12 pt in from the list's top left)
            // sits over the title once the column is wider than the space beside it (portrait): the
            // header then starts under the capsule.
            // On iPad the drop was first a row inset, and a List row kept the top inset
            // it was first laid out with (a set opened or created in landscape, then turned to portrait,
            // kept 28 pt while its leading inset followed). The drop is now the list's top content
            // margin, a scroll view inset that follows every width change.
            let clearsUndo = side >= Self.undoCapsuleRight + 12
            List {
                header
                    .listRowInsets(EdgeInsets(top: Self.headerTop, leading: side, bottom: 12, trailing: side))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .moveDisabled(true)
                    .deleteDisabled(true)
                ForEach(Array(model.set.cards.enumerated()), id: \.element.id) { index, card in
                    CardRow(index: index, card: card, model: model, actions: actions)
                        .listRowInsets(EdgeInsets(top: 6, leading: side, bottom: 6, trailing: side))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .onMove { model.move(from: $0, to: $1) }
                .onDelete { offsets in model.delete(Set(offsets.map { model.set.cards[$0].id })) }
                if model.isWritable {
                    addRow
                        .listRowInsets(EdgeInsets(top: 6, leading: side, bottom: 40, trailing: side))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .moveDisabled(true)
                        .deleteDisabled(true)
                }
            }
            .listStyle(.plain)
            .contentMargins(.top, clearsUndo ? 0 : Self.undoCapsuleBottom + 16 - Self.headerTop, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(StudyPalette.surround)
            .environment(\.defaultMinListRowHeight, 10)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(2)
                    .accessibilityIdentifier("studyset.title")
                Text(model.set.cards.count == 1 ? "1 Card" : "\(model.set.cards.count) Cards")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("studyset.count")
            }
            if !model.set.cards.isEmpty { progress }
            HStack(spacing: 12) {
                // The bordered button styles drew no icon for
                // a custom symbol named by `Image(_:)` (the same as in toolbar items), so both capsules
                // are drawn here with the UIKit image, the same height, padding and minimum width; Study is
                // the filled primary, Practice All the grey secondary with accent text.
                headerButton(model.dueCount > 0 ? "Study \(model.dueCount)" : "Study", symbol: "studyset",
                             primary: true, id: "studyset.study") { actions.study(.due) }
                headerButton("Practice All", symbol: "arrow.trianglehead.2.clockwise",
                             primary: false, id: "studyset.practice") { actions.study(.all) }
                Spacer(minLength: 0)
            }
        }
    }

    private func headerButton(_ title: String, symbol: String, primary: Bool, id: String,
                              action: @escaping () -> Void) -> some View {
        let enabled = model.studyableCount > 0
        return Button(action: action) {
            HStack(spacing: 7) {
                Image(barIcon: symbol, pointSize: 15)
                Text(title)
            }
            .font(.system(size: 15, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? Color.white : Color.accentColor)
            .padding(.horizontal, 20)
            .frame(minWidth: 132, minHeight: 36)
            .background(Capsule().fill(primary ? Color.accentColor : Color(uiColor: .tertiarySystemFill)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        // At 0 cards both read as disabled, not as grey buttons.
        .opacity(enabled ? 1 : 0.4)
        .accessibilityIdentifier(id)
    }

    private var progress: some View {
        let known = model.set.count(.knewIt), learning = model.set.count(.stillLearning), new = model.set.count(.new)
        let total = max(1, known + learning + new)
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    if known > 0 { StudyPalette.knewIt.frame(width: g.size.width * CGFloat(known) / CGFloat(total)) }
                    if learning > 0 { StudyPalette.stillLearning.frame(width: g.size.width * CGFloat(learning) / CGFloat(total)) }
                    if new > 0 { StudyPalette.new.opacity(0.45) }
                }
                .clipShape(Capsule())
            }
            .frame(height: 6)
            HStack(spacing: 18) {
                legend(StudyPalette.knewIt, "Knew It", known)
                legend(StudyPalette.stillLearning, "Still Learning", learning)
                legend(StudyPalette.new.opacity(0.7), "Not Studied", new)
            }
        }
        // The bar runs the card list's full width (it stopped at 520 pt).
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("studyset.progress")
    }

    private func legend(_ color: Color, _ title: String, _ n: Int) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            // A system text style, so it follows Text Size. Subheadline,
            // because the footnote read about 9 pt under the bar.
            Text("\(title) \(n)").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    // MARK: Add

    private var addRow: some View {
        Button {
            actions.addCard()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").fontWeight(.light)
                Text("Add Card")
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .foregroundStyle(Color.secondary.opacity(0.5))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("studyset.addCard")
    }
}

/// One card: its number, front and back side by side, the source link and a menu.
private struct CardRow: View {
    let index: Int
    let card: StudyCard
    let model: StudySetModel
    let actions: StudySetActions
    @State private var showsMenu = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(index + 1)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                progressDot
                Spacer(minLength: 0)
                // The card's menu is the document menu's dark popover (solid
                // panel, rows card, hairlines), not a translucent system menu that turned light over
                // the light card faces. A long press keeps the system context menu, which dims.
                cardMenuButton
            }
            HStack(alignment: .top, spacing: 16) {
                face(card.front, back: false, label: "Front")
                face(card.back, back: true, label: "Back")
            }
            if let source = card.source {
                Button {
                    actions.goToSource(card)
                } label: {
                    Label(Self.sourceText(source), nib: "arrow.right.square")
                        .font(.system(size: 13))
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("studyset.card.\(index).source")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(StudyPalette.card))
        // A library search hit on this card: marked until the next tap or a moment later (StudySetOpenPlace.swift).
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.yellow, lineWidth: 3)
                .opacity(model.revealedCard == card.id ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: model.revealedCard)
                .allowsHitTesting(false)
        }
        .modifier(CardContextMenu(pointerItems: pointerItems) { menuItems })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studyset.card.\(index)")
    }

    static func sourceText(_ s: CardSource) -> String {
        let title = s.title ?? "Notebook"
        return s.pageNumber.map { "\(title), Page \($0)" } ?? title
    }

    private var progressDot: some View {
        let (color, label): (Color, String) = switch card.progress {
        case .new: (StudyPalette.new.opacity(0.6), "Not Studied")
        case .stillLearning: (StudyPalette.stillLearning, "Still Learning")
        case .knewIt: (StudyPalette.knewIt, "Knew It")
        }
        return Circle().fill(color).frame(width: 7, height: 7).accessibilityLabel(label)
    }

    private func face(_ side: CardSide, back: Bool, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                actions.editSide(card.id, back)
            } label: {
                CardFaceView(side: side, model: model, placeholder: model.isWritable ? "\(InputStyleMode.isPointerFirst ? "Click" : "Tap") to add the \(label.lowercased())" : nil)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.black.opacity(0.12), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(!model.isWritable)
            .accessibilityIdentifier("studyset.card.\(index).\(back ? "back" : "front")")
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// The card's `...`: on the Mac the app's own menu under it (`PointerMenu`), elsewhere the dark popover.
    @ViewBuilder private var cardMenuButton: some View {
        let label = Image(systemName: "ellipsis")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 24)
            .contentShape(Rectangle())
        if PointerMenu.isOn {
            PointerMenuButton(id: "studyset.card.\(index).more", items: { pointerItems }) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Card Options")
        } else {
            Button { showsMenu = true } label: { label }
                .buttonStyle(.plain)
                .popover(isPresented: $showsMenu, arrowEdge: .top) {
                    CardMenu(rows: menuRows) { showsMenu = false }
                        .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel("Card Options")
                .accessibilityIdentifier("studyset.card.\(index).more")
        }
    }

    /// The card menu's rows in the app's own Mac menu: the same rows, Delete set apart.
    private var pointerItems: [PointerMenuItem] {
        let rows = menuRows
        let item = { (r: CardMenu.Row) in
            PointerMenuItem.action(r.title, icon: r.symbol, destructive: r.destructive, id: "studyset.cardMenu.\(r.id)", r.action)
        }
        return PointerMenuItem.sections([(nil, rows.filter { !$0.destructive }.map(item)),
                                         (nil, rows.filter(\.destructive).map(item))])
    }

    /// The same items as `menuItems`, for the dark popover.
    private var menuRows: [CardMenu.Row] {
        var rows: [CardMenu.Row] = []
        if model.isWritable {
            rows.append(.init(id: "addAbove", title: "Add Card Above", symbol: "arrow.up.doc") { model.addCard(at: index) })
            rows.append(.init(id: "addBelow", title: "Add Card Below", symbol: "addPage") { model.addCard(at: index + 1) })
            rows.append(.init(id: "duplicate", title: "Duplicate", symbol: "duplicate") { model.duplicate(card.id) })
        }
        if card.source != nil {
            rows.append(.init(id: "goToPage", title: "Go to Page", symbol: "arrow.right.square") { actions.goToSource(card) })
        }
        if model.isWritable {
            if card.review != nil {
                rows.append(.init(id: "resetProgress", title: "Reset Progress", symbol: "arrow.counterclockwise") { model.resetProgress([card.id]) })
            }
            rows.append(.init(id: "delete", title: "Delete", symbol: "trash", destructive: true) { model.delete([card.id]) })
        }
        return rows
    }

    @ViewBuilder private var menuItems: some View {
        if model.isWritable {
            Button { model.addCard(at: index) } label: { Label("Add Card Above", nib: "arrow.up.doc") }
            Button { model.addCard(at: index + 1) } label: { Label("Add Card Below", nib: "addPage") }
            Button { model.duplicate(card.id) } label: { Label("Duplicate", nib: "duplicate") }
        }
        if card.source != nil {
            Button { actions.goToSource(card) } label: { Label("Go to Page", nib: "arrow.right.square") }
        }
        if model.isWritable {
            if card.review != nil {
                Button { model.resetProgress([card.id]) } label: { Label("Reset Progress", nib: "arrow.counterclockwise") }
            }
            Button(role: .destructive) { model.delete([card.id]) } label: { Label("Delete", nib: "trash") }
        }
    }
}

/// A card's right-click: the app's own menu on the Mac (`PointerMenu`), the system's context menu elsewhere.
private struct CardContextMenu<Items: View>: ViewModifier {
    let pointerItems: [PointerMenuItem]
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if PointerMenu.isOn {
            content.pointerContextMenu(id: "studyset.card") { pointerItems }
        } else {
            content.contextMenu { items() }
        }
    }
}

/// The Cards sidebar: every card by number with its progress dot and the start
/// of its front, in the notebook sidebar's colours; a tap scrolls the set to that card.
private struct StudySetSidebar: View {
    let model: StudySetModel
    let select: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Cards").font(.system(size: 15, weight: .semibold))
                HStack {
                    Spacer()
                    Button { withAnimation(NibMotion.curve(NibMotion.sidebar)) { model.showsSidebar = false } } label: {
                        Image(nib: "xmark").font(.system(size: 17, weight: .light)).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("studyset.sidebar.close")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            List {
                ForEach(Array(model.set.cards.enumerated()), id: \.element.id) { index, card in
                    Button { select(card.id) } label: {
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(minWidth: 20, alignment: .trailing)
                            Circle().fill(Self.color(card.progress)).frame(width: 7, height: 7)
                            Text(Self.label(card))
                                .lineLimit(1)
                                .foregroundStyle(card.front.isEmpty ? .secondary : .primary)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("studyset.sidebar.card.\(index)")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if model.set.cards.isEmpty {
                    VStack(spacing: 10) {
                        // Line and wash still (study-no-cards): a blank card and a plus.
                        InkStill("study-no-cards", accessibilityLabel: "")
                            .frame(width: 120, height: 66)
                        Text("No Cards").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(width: 280)
        .background(Color(uiColor: EditorPalette.sidebar))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studyset.sidebar")
    }

    static func label(_ card: StudyCard) -> String {
        if let t = card.front.plainText { return t }
        return card.front.isEmpty ? "Empty" : CardFaceView.describe(card.front)
    }

    static func color(_ p: StudyCard.Progress) -> Color {
        switch p {
        case .new: StudyPalette.new.opacity(0.6)
        case .stillLearning: StudyPalette.stillLearning
        case .knewIt: StudyPalette.knewIt
        }
    }
}

/// A study set card's menu in the document menu's dark popover style (DocumentMenu's
/// panel, rows card and hairlines; light keeps the system greys). The action runs once the popover is
/// gone, so a change to the list does not move the popover's anchor while it closes.
struct CardMenu: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var destructive = false
        let action: () -> Void
    }

    let rows: [Row]
    let close: () -> Void
    @State private var pending: (() -> Void)?

    static let width: CGFloat = 272
    static let rowWidth: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { DocumentMenu.hairline.frame(height: 1).padding(.leading, 52) }
                Button {
                    pending = row.action
                    close()
                } label: {
                    HStack(spacing: 13.5) {
                        Image(nib: row.symbol)
                            .font(.system(size: 19))
                            .frame(width: 24, height: 24)
                        Text(row.title).font(.system(size: 15))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(row.destructive ? Color.red : Color.primary)
                    .padding(.horizontal, 16)
                    .frame(width: Self.rowWidth, height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("studyset.cardMenu.\(row.id)")
            }
        }
        .frame(width: Self.rowWidth)
        .background(RoundedRectangle(cornerRadius: 22).fill(DocumentMenu.cardColor))
        .padding(16)
        .frame(width: Self.width)
        .presentationBackground(DocumentMenu.panelColor)
        .onDisappear {
            if let pending {
                self.pending = nil
                pending()
            }
        }
    }
}
