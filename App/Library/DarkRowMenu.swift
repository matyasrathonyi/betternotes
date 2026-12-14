import SwiftUI
import UIKit

/// The short item menus (Trash Bin item, board row, audio
/// row) use the dark custom popover the document menu uses, instead of a compact
/// system menu: a #1A1D1E panel 252 pt wide, a #2A2D2E card 6.5 pt in and 10 pt
/// under the top, 50 pt rows, the icon at 16 pt and the title 15 pt.
struct DarkRowMenuItem: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var destructive = false
    var enabled = true
    let action: () -> Void
}

extension DarkRowMenuItem {
    /// The same row in the app's own Mac menu.
    var pointerItem: PointerMenuItem {
        .action(title, icon: symbol, destructive: destructive, enabled: enabled, id: id, action)
    }
}

/// The SwiftUI menu body (Trash Bin). The action runs after the popover is gone, so a confirmation
/// alert can come up.
struct DarkRowMenu: View {
    let items: [DarkRowMenuItem]
    let close: () -> Void
    @State private var pending: (() -> Void)?

    static let width: CGFloat = 252
    static let cardInset: CGFloat = 6.5
    static let rowHeight: CGFloat = 50

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { DocumentMenu.hairline.frame(height: 1).padding(.leading, 52) }
                Button {
                    pending = item.action
                    close()
                } label: {
                    HStack(spacing: 13.5) {
                        Image(nib: item.symbol)
                            .font(.system(size: 19))
                            .frame(width: 24, height: 24)
                        Text(item.title).font(.system(size: 15))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(item.destructive ? Color.red : (item.enabled ? Color.primary : Color.secondary))
                    .padding(.horizontal, 16)
                    .frame(height: Self.rowHeight - 1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.enabled)
                .accessibilityIdentifier(item.id)
            }
        }
        .background(RoundedRectangle(cornerRadius: 22).fill(Color.nibSheetRow))
        .padding(.horizontal, Self.cardInset)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: Self.width)
        .presentationBackground(Color.nibSheet)
        .presentationCompactAdaptation(.popover)
        .onDisappear {
            if let pending {
                self.pending = nil
                pending()
            }
        }
    }
}

/// The UIKit side (board and audio rows): the same rows in the editor's panel popover, no title bar,
/// sized to its rows.
enum DarkRowMenuPopover {
    @MainActor
    static func present(_ items: [DarkRowMenuItem], from source: UIView, arrow: UIPopoverArrowDirection,
                        width: CGFloat = 278) {
        // The Mac: the app's own menu under the button (`PointerMenu`), the same rows and icons.
        if PointerMenu.isOn {
            PointerMenu.present(items.map(\.pointerItem), from: source, identifier: items.first.map { _ in "darkRowMenu" })
            return
        }
        guard let host = sequence(first: source as UIResponder, next: { $0.next })
            .first(where: { $0 is UIViewController }) as? UIViewController else { return }
        let rows = items.map { item in
            PanelRow(id: item.id, title: item.title, image: NibIcon.image(item.symbol), isDestructive: item.destructive,
                     isEnabled: item.enabled, action: item.action, accessibilityID: item.id)
        }
        var page = PanelPage(title: "", sections: [PanelSection(rows: rows)],
                             size: CGSize(width: width, height: 600), fitsContent: true)
        page.hidesBar = true
        page.topGap = 12
        page.bottomGap = 12
        // iPhone: stays a popover sized to its rows under its button (compact width made it a tall dark sheet over the
        // whole window). The iPad, a narrow iPad window included, keeps the system's choice.
        // iPhone held landscape (402 pt tall): under a row the menu ran past the window's bottom edge (Export and Delete
        // out of reach). There it may open above or below, wherever UIKit finds more room, and its rows scroll. (The
        // system's own compact presentation was a full-screen sheet an outside tap could not close.)
        let short = (source.window?.bounds.height ?? .infinity) < 500
        PanelController.present(page, from: source, in: host, arrow: PhoneLayout.isOn && short ? [.up, .down] : arrow,
                                compactPopover: PhoneLayout.isOn)
    }
}
