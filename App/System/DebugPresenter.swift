import SwiftUI
import UIKit
import NibFormat
import NibRender

/// DEBUG scene step `present:<id>`: shows a sheet on its own, for screenshots of views
/// that have no caller yet (the template sheet before the editor opens it). Release builds present nothing.
@MainActor
enum DebugPresenter {
    static func present(_ id: String) -> Bool {
        #if DEBUG
        guard let top = topViewController() else { return false }
        let sample = PaperCatalog.paper(PaperCatalog.grid, color: PaperCatalog.yellow)
        let cover = CoverCatalog.defaultDesign.cover(CoverCatalog.defaultVariant)
        let controller: UIViewController
        switch id {
        case "template-sheet":
            controller = TemplateSheet.hostingController(paper: sample, size: PaperCatalog.standard.portrait,
                                                         cover: cover) { _ in }
        case "settings":
            guard let storage = StorageSession.current, let store = storage.store else { return false }
            let view = AnyView(SettingsView(store: store, storage: storage).settingsWindowSizing())
            controller = sheet(view, width: SettingsMetrics.windowSize.width, height: SettingsMetrics.windowSize.height)
        case "cloud-backup":
            guard let storage = StorageSession.current, let store = storage.store else { return false }
            // As the app menu opens it.
            controller = sheet(AnyView(CloudBackupSheet(store: store, storage: storage).settingsSheetSizing()),
                               width: 580, height: 660)
        case "settings-editor":
            // The editor's deep link (`EditorSettingsLinks.show`), from the editor on screen when there is one (its
            // This Notebook section), else over whatever is on screen.
            EditorSettingsLinks.show(.editor, from: visibleEditor(under: top) ?? top)
            return true
        case "settings-document-editing-bottom":
            // Reference 050: Editor scrolled down to Bookmarks.
            guard let storage = StorageSession.current, let store = storage.store else { return false }
            let page = SettingsView(store: store, storage: storage, page: .editor, editorAtBookmarks: true)
                .settingsWindowSizing()
            controller = sheet(AnyView(page), width: SettingsMetrics.windowSize.width,
                               height: SettingsMetrics.windowSize.height)
        case "about":
            // The same 580 x 660 sheet as Settings (660 asked here drew 680).
            controller = sheet(AnyView(AboutView().settingsSheetSizing()), width: 580, height: 660)
        case "export":
            // The library's Export sheet for its first notebook (Mac pointer checks).
            guard let store = StorageSession.current?.store, let item = store.items.first(where: \.isNotebook)
            else { return false }
            LibraryExport.present([(url: item.url, title: item.title)], root: store.root) { _ in }
            return true
        case "move":
            // The library's Move to Folder sheet for its first item.
            guard let store = StorageSession.current?.store, let item = store.items.first else { return false }
            let move = UIHostingController(rootView: MoveSheet(store: store, items: [item]))
            move.modalPresentationStyle = .formSheet
            controller = move
        case "notebook-templates":
            controller = NotebookTemplatesView.hostingController()
        case "toolbar-customization":
            // The editor's entry (`topBar.onToolbarCustomization`) presents the same sheet.
            CustomizeToolbarSheet.present(from: top)
            return true
        default:
            return false
        }
        top.present(controller, animated: false)
        return true
        #else
        return false
        #endif
    }

    /// The editor shown in `top`'s window: `top` itself, a child, or a parent's child.
    private static func visibleEditor(under top: UIViewController) -> EditorViewController? {
        func search(_ vc: UIViewController) -> EditorViewController? {
            if let e = vc as? EditorViewController, e.view.window != nil, !e.view.isHidden { return e }
            for c in vc.children { if let e = search(c) { return e } }
            return nil
        }
        var root = top
        while let p = root.parent ?? root.presentingViewController { root = p }
        var vc: UIViewController? = root
        while let v = vc {
            if let e = search(v) { return e }
            vc = v.presentedViewController
        }
        return nil
    }

    private static func sheet(_ view: AnyView, width: CGFloat, height: CGFloat) -> UIViewController {
        let c = UIHostingController(rootView: view)
        c.modalPresentationStyle = .formSheet
        c.preferredContentSize = CGSize(width: width, height: height)
        return c
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
