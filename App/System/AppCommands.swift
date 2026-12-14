import SwiftUI
import UIKit
import NibEditing

/// What the focused window can do from the menus. The library and the editor publish one with
/// `.focusedSceneValue(\.nibMenuTarget, NibMenuTarget(actions: [...]) { action in ... })`.
struct NibMenuTarget {
    var actions: Set<AppMenu.Action>
    var perform: @MainActor (AppMenu.Action) -> Void
}

extension FocusedValues {
    @Entry var nibMenuTarget: NibMenuTarget?
}

/// The menu bar's app and library commands (Mac and iPad), built from `AppMenu`. Settings, About,
/// Customize Toolbar, New Window and the sidebar side work on their own; the rest go to the focused window's
/// `NibMenuTarget` and are disabled while no window offers them. The document commands are `MacMenu`'s, from the
/// `MacMenuBar` table, on both.
struct AppCommands: Commands {
    @FocusedValue(\.nibMenuTarget) private var target
    @State private var model = PreferencesModel.shared

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { items(AppMenu.appItems.filter { $0.action == .about }) }
        CommandGroup(replacing: .appSettings) { items(AppMenu.appItems.filter { $0.action == .settings }) }
        CommandGroup(replacing: .newItem) {
            items(AppMenu.file.items(newDefault: .current, menuOwnsNewKey: NewDefault.menuOwnsKey))
        }
        CommandMenu(AppMenu.go.title) { items(AppMenu.go.items) }
        CommandGroup(before: .toolbar) { items(AppMenu.view.items) }
        // The system's Help item asked for a help book the app does not have ("Help isn't available"): the app's own.
        CommandGroup(replacing: .help) { items(AppMenu.helpItems) }
    }

    @ViewBuilder
    private func items(_ list: [AppMenu.Item]) -> some View {
        // The document menus replace the editor's Jump to Page and Show Sidebar (`MacMenuBar.replacedAppActions`).
        let shown = list.filter { !MacMenuBar.replacedAppActions.contains($0.action) }
        ForEach(AppMenu.entries(shown)) { entry in
            if entry.startsSection { Divider() }
            if let title = entry.submenu {
                Menu(title) { ForEach(entry.items) { row($0) } }
            } else {
                row(entry.items[0])
            }
        }
    }

    @ViewBuilder
    private func row(_ item: AppMenu.Item) -> some View {
        switch item.action {
        case .sidebarLeft, .sidebarRight:
            let side: EditorPreferences.SidebarPosition = item.action == .sidebarLeft ? .left : .right
            Toggle(item.title, isOn: Binding(get: { model.value.sidebarPosition == side },
                                             set: { if $0 { model.value.sidebarPosition = side } }))
        default:
            let button = Button(item.title) { MenuActions.perform(item.action, target: target) }
                .disabled(!MenuActions.isEnabled(item.action, target: target))
            if item.menuOwnsKey, let key = item.key, let c = key.first {
                button.keyboardShortcut(KeyEquivalent(c), modifiers: Self.modifiers(item.modifiers))
            } else {
                button
            }
        }
    }

    static func modifiers(_ m: EditorShortcut.Modifiers) -> EventModifiers {
        var out: EventModifiers = []
        if m.contains(.command) { out.insert(.command) }
        if m.contains(.shift) { out.insert(.shift) }
        if m.contains(.option) { out.insert(.option) }
        if m.contains(.control) { out.insert(.control) }
        return out
    }
}

extension NewDefault {
    /// What New makes on this device: a notebook on the iPad, a Document on the Mac and the iPhone.
    @MainActor static var current: NewDefault { resolve(device: InkInputMode.device) }

    /// The Mac's menu takes Command-N itself, so it works with a document open too. Elsewhere the library page binds
    /// it (`LibraryView.keyboardShortcuts`), as before.
    @MainActor static var menuOwnsKey: Bool { current == .document && InputStyleMode.isPointerFirst }

    /// File menu items for this device (`AppMenu.allItems(newDefault:)`).
    @MainActor static var menuItems: [AppMenu.Item] { AppMenu.allItems(newDefault: current, menuOwnsNewKey: menuOwnsKey) }
}

/// Runs menu actions: the app's own, else the focused window's target.
@MainActor
enum MenuActions {
    /// Actions the app can run without a window target.
    static let standalone: Set<AppMenu.Action> = AppMenu.appHandled.union([.about, .settings, .customizeToolbar])

    static func isEnabled(_ action: AppMenu.Action, target: NibMenuTarget?) -> Bool {
        standalone.contains(action) || target?.actions.contains(action) == true
    }

    static func perform(_ action: AppMenu.Action, target: NibMenuTarget?) {
        // Mac: Settings is its own window, whichever window asks.
        if action == .settings, SettingsWindow.isOn { return SettingsWindow.open() }
        // A window that handles Settings or About itself (the library's own sheets) wins.
        if let target, target.actions.contains(action) { return target.perform(action) }
        switch action {
        case .newWindow:
            WindowOpener.newWindow()
        case .about:
            // Settings' sheet size (a bare 660 drew 680 from y 77).
            present(AnyView(AboutView().settingsSheetSizing()), size: CGSize(width: 580, height: 660))
        case .settings:
            guard let storage = StorageSession.current, let store = storage.store else { return }
            present(AnyView(SettingsView(store: store, storage: storage).settingsWindowSizing()),
                    size: SettingsMetrics.windowSize)
        case .customizeToolbar:
            present(AnyView(CustomizeToolbarSheet()), size: CGSize(width: 580, height: 660))
        case .help:
            HelpGuideView.present()
        case .convertMarkdownToWord:
            TextConverter.start(.markdownToWord)
        case .convertWordToMarkdown:
            TextConverter.start(.wordToMarkdown)
        default:
            break
        }
    }

    /// Presents a sheet over the key window's top view controller (once: an open one is not stacked).
    static func present(_ view: AnyView, size: CGSize) {
        guard let top = DebugPresenter.topViewController(), !(top is UIHostingController<AnyView>) || coversWindow(top)
        else { return }
        let c = UIHostingController(rootView: view)
        c.modalPresentationStyle = .formSheet
        c.preferredContentSize = size
        top.present(c, animated: true)
    }

    /// Mac: the open notebook (the library's full-screen cover, a SwiftUI hosting controller too) is a window's
    /// content, not a sheet: Command-comma there opens Settings over it, as from the library. A sheet on top still
    /// blocks. The iPad keeps the old rule.
    private static func coversWindow(_ top: UIViewController) -> Bool {
        InputStyleMode.isPointerFirst && top.presentingViewController != nil && MacMenu.coversWindow(top)
    }
}

/// `Customize Toolbar...` from the View menu, and the editor's own Toolbar Customization item
/// (`topBar.onToolbarCustomization`): Toolbar Customization in its own sheet.
struct CustomizeToolbarSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack { ToolbarCustomizationView() }
            .environment(\.settingsDismiss, SettingsDismiss { dismiss() })
    }

    /// Presents the sheet over `presenter` (the editor), 580 pt wide like Settings.
    @MainActor static func present(from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let c = UIHostingController(rootView: CustomizeToolbarSheet())
        c.modalPresentationStyle = .formSheet
        c.preferredContentSize = CGSize(width: 580, height: 660)
        presenter.present(c, animated: true)
    }
}
