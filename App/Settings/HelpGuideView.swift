import SwiftUI
import NibEditing

/// The app's built-in help, from `HelpGuide` (NibKit): how to start, the kinds,
/// sync, then Keyboard Shortcuts (iPad and Mac), What's New and Contact. Help > Betternotes Help (Mac and iPad menu
/// bar) shows it as a sheet (`present()`); Settings > Help pushes it from its first row. No help book, no web page,
/// nothing that opens by itself.
struct HelpGuideView: View {
    @Environment(\.openURL) private var openURL
    private var device: HelpGuide.Device { InkInputMode.device }

    var body: some View {
        List {
            ForEach(HelpGuide.topics(for: device)) { topic in
                Section(topic.title) {
                    ForEach(topic.rows, id: \.self) { row in
                        HelpRowText(row: row)
                    }
                }
            }
            Section {
                if HelpGuide.showsShortcuts(device) {
                    SettingsLink("Keyboard Shortcuts") { HelpShortcutsView() }
                        .accessibilityIdentifier("help.shortcuts")
                }
                SettingsLink("What\u{2019}s New") { WhatsNewView() }
                    .accessibilityIdentifier("help.whatsNew")
            }
            if let url = HelpContact.url(subject: "Betternotes \(AboutView.versionText)") {
                Section {
                    Button { openURL(url) } label: {
                        HStack {
                            Text(HelpContact.label()).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "envelope")
                                .foregroundStyle(Color.accentColor)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("help.contact")
                    .macTabStop(cornerRadius: 10, wholeRow: true, activate: { openURL(url) })
                    .accessibilityHint("Opens a new email in your mail app")
                } header: {
                    Text("Contact")
                } footer: {
                    Text("Questions, problems or ideas: write to us. Your mail app opens with a new email, and nothing is sent until you send it.")
                }
            }
        }
        .settingsPage("Betternotes Help")
        .accessibilityIdentifier("help.guide")
    }

    /// Help > Betternotes Help: the guide in a sheet over the window in front, sized as About.
    @MainActor static func present() {
        MenuActions.present(AnyView(HelpGuideSheet().settingsSheetSizing()), size: CGSize(width: 580, height: 660))
    }
}

/// The guide in its own sheet, with the Done check closing it.
private struct HelpGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack { HelpGuideView() }
            .environment(\.settingsDismiss, SettingsDismiss { dismiss() })
    }
}

/// A kind's name over its text, or the text alone.
private struct HelpRowText: View {
    let row: HelpGuide.Row
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = row.title {
                Text(title).font(.body.weight(.semibold))
            }
            Text(row.text)
                .foregroundStyle(row.title == nil ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Every key the menus and editors bind on this device, by menu, from the tables (`HelpGuide.shortcuts`).
struct HelpShortcutsView: View {
    var body: some View {
        List {
            ForEach(HelpGuide.shortcuts(policy: InkInputMode.policy, newDefault: .current)) { section in
                Section(section.title) {
                    ForEach(section.rows, id: \.self) { row in
                        LabeledContent(row.title) {
                            Text(row.keys).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .settingsPage("Keyboard Shortcuts")
        .accessibilityIdentifier("help.shortcutsList")
    }
}

/// The running version's notes (`WhatsNew`); shown from Help only.
struct WhatsNewView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        let release = WhatsNew.release(for: version, device: InkInputMode.device)
        List {
            if let release {
                Section("Version \(release.version)") {
                    ForEach(release.notes, id: \.self) { note in
                        Text(note.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 2)
                    }
                }
            }
        }
        .settingsPage("What\u{2019}s New")
        .accessibilityIdentifier("help.whatsNewList")
    }
}
