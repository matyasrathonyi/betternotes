import UIKit

extension EditorViewController {
    /// The sub-bars dock at the top (under the tool row), the bottom, or as a
    /// vertical bar on the left or right; a long press and drag moves them. The page number and the
    /// bottom hints keep clear of a bottom-docked bar.
    func installSubBarDock() {
        let dock = subBarDock
        dock.toolsAtBottom = topBar.toolsAtBottom
        dock.bottomAnchor = { [weak self] in
            guard let self, topBar.toolsAtBottom else { return nil }
            return topBar.toolRow.topAnchor
        }
        // Under the toolbar the capsule keeps clear of undo and redo (it moves aside in a narrow page area).
        dock.topExtras = { [weak self] bar in
            guard let self else { return [] }
            return chromeLayout.undoOnRight
                ? [bar.trailingAnchor.constraint(lessThanOrEqualTo: undoCapsule.leadingAnchor, constant: -8)]
                : [bar.leadingAnchor.constraint(greaterThanOrEqualTo: undoCapsule.trailingAnchor, constant: 8)]
        }
        dock.chipSource = { [weak self] in
            guard let self else { return nil }
            return topBar.selectedItem.flatMap { topBar.button(for: $0) }
        }
        dock.onEdgeChange = { [weak self] _ in self?.placePagePill() }
        dock.add(options)
        dock.apply()
        placePagePill()
    }

    /// The page number at the bottom left: over the sub-bar's row when the bar docks at the bottom.
    func placePagePill() {
        NSLayoutConstraint.deactivate([pagePillBottom.usual, pagePillBottom.overBar].compactMap { $0 })
        let usual = topBar.toolsAtBottom
            ? pagePill.bottomAnchor.constraint(equalTo: topBar.toolRow.topAnchor, constant: -16)
            : pagePill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        let overBar = pagePill.bottomAnchor.constraint(equalTo: subBarDock.bottomRow.topAnchor, constant: -8)
        pagePillBottom = (usual, overBar)
        (subBarDock.edge == .bottom ? overBar : usual).isActive = true
    }
}
