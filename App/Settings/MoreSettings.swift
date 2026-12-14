import SwiftUI
import Vision
import NibEditing
import NibTips

// MARK: Document Privacy

/// `Document Privacy`: the blue `Setup Password Protection` row, then the footer with
/// `Learn more`. The row opens the library's lock flow: the intro, Create Password and the recovery
/// key, or, once a password exists, `Password Protection` to change it, use Face ID or turn it off.
/// A presenter can still route the row elsewhere with `\.setupPasswordProtection`.
struct DocumentPrivacySettingsView: View {
    /// The library, for the lock flow (Change Password re-encrypts locked notebooks).
    var store: LibraryStore? = nil
    @Environment(\.setupPasswordProtection) private var setup
    @State private var center = DocumentLockCenter.shared
    @State private var showsLock = false
    @State private var showsInfo = false

    var body: some View {
        List {
            Section {
                Button(center.hasMasterPassword ? "Password Protection" : "Set Up Password Protection") {
                    if let setup { setup() } else { showsLock = true }
                }
                .tint(Color.nibAccentText)
                .disabled(setup == nil && store == nil)
                .accessibilityIdentifier("settings.setupPassword")
                .macTabStop(cornerRadius: 10, wholeRow: true, activate: {
                    guard setup != nil || store != nil else { return }
                    if let setup { setup() } else { showsLock = true }
                })
            } footer: {
                HStack(spacing: 0) {
                    Text("Lock your documents with a unique password on this device. ")
                    Button("Learn more") { showsInfo = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.nibAccentText)
                        .accessibilityIdentifier("settings.passwordLearnMore")
                        .macTabStop(cornerRadius: 4, activate: { showsInfo = true })
                }
            }
        }
        .settingsPage("Privacy", top: 22)
        .navigationDestination(isPresented: $showsInfo) { PasswordProtectionInfoView() }
        .sheet(isPresented: $showsLock, onDismiss: { center.refresh() }) {
            if let store { DocumentLockSheet(store: store, item: nil) }
        }
        .onAppear { center.refresh() }
    }
}

/// `Learn more` under Setup Password Protection: what the lock does, offline.
struct PasswordProtectionInfoView: View {
    var body: some View {
        List {
            Section {
                Text("One password locks any notebook you choose. A locked notebook is encrypted on this device and shows a lock on its cover until you open it with the password or Face ID.")
                Text("The password never leaves this \(PhoneLayout.isOn ? "iPhone" : "iPad"). Keep the recovery key you see when you set it up: it is the only way back in if you forget the password.")
            }
        }
        .settingsPage("Password Protection")
    }
}

extension EnvironmentValues {
    /// Overrides what Setup Password Protection does (RootView presents the lock flow over Settings).
    @Entry var setupPasswordProtection: (@MainActor () -> Void)? = nil
}

// MARK: Stylus & Palm Rejection

/// `Stylus & Palm Rejection`: Smart Stylus; with Apple Pencil a red
/// `Disconnect`. Pencil Only (once `Single Finger Panning` here) is on Settings > Editor. No Palm Rejection
/// section: iPadOS handles palms, and fingers follow the system's Only Draw with Apple Pencil.
struct StylusSettingsView: View {
    var body: some View {
        List { StylusSections() }
            .settingsPage("Pencil", top: 9)
    }
}

/// Smart Stylus and, with Apple Pencil chosen, Disconnect: the Pencil page (from Editor's Pencil and Fingers and the
/// board's panel) and the Stylus section of Settings > Handwriting (`header`).
struct StylusSections: View {
    var header: String? = nil
    @State private var model = PreferencesModel.shared

    var body: some View {
        Section {
            SettingsValueLink(title: "Smart Stylus", value: model.value.smartStylus.title,
                              identifier: "settings.smartStylus") {
                SettingsChoiceList(title: "Smart Stylus", values: EditorPreferences.SmartStylus.allCases,
                                   selection: model.binding(\.smartStylus), label: \.title,
                                   identifier: { "smartStylus.\($0.id)" })
            }
        } header: {
            if let header { Text(header) }
        }
        if model.value.smartStylus == .applePencil {
            Section {
                // Pencil Only (once Single Finger Panning here) lives on Editor, its one home.
                // Says what it turns off; the footer says what it does not.
                Button("Disconnect Apple Pencil", role: .destructive) { model.value.smartStylus = .none }
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("settings.disconnectStylus")
                    .macTabStop(cornerRadius: 10, wholeRow: true, activate: { model.value.smartStylus = .none })
            } header: {
                Text("Apple Pencil Settings")
            } footer: {
                Text("Disconnect turns off Apple Pencil options in Betternotes, Pencil Only on Editor included. The Pencil stays paired with your iPad.")
            }
        }
    }
}

// MARK: Handwriting

/// `Handwriting`: the stylus you write with (Smart Stylus), the recognition language (the AI response row is cloud
/// only) and whether handwriting is indexed for search. One page since the settings tabs were cut to five:
/// Language and Pencil (Smart Stylus alone) were their own pages.
struct HandwritingSettingsView: View {
    @State private var model = PreferencesModel.shared

    var body: some View {
        List {
            // Smart Stylus and Disconnect Apple Pencil only where there is ink input (`InkInputMode`; not iPhone or Mac).
            if InkInputMode.policy.shows(.stylus) {
                StylusSections(header: "Stylus")
            }
            Section {
                SettingsLink("Handwriting Recognition Language") { InstalledLanguagesView() }
                    .accessibilityIdentifier("settings.recognitionLanguage")
            } header: {
                Text("Language")
            } footer: {
                Text("Used to index, search and understand your handwriting")
            }
            Section {
                Toggle("Index PDF and Handwritten Notes", isOn: model.binding(\.indexHandwriting))
                    .accessibilityIdentifier("settings.indexHandwriting")
            } header: {
                Text("Search")
            } footer: {
                Text("Notebooks will be searchable when enabled")
            }
        }
        .settingsPage("Handwriting")
    }
}

/// `Installed Languages`: the languages the user reads handwriting in (swipe to
/// remove), `Add Language`, then `Recognition Language` with the default for new documents. Every
/// language is built into iPadOS; adding one downloads nothing.
struct InstalledLanguagesView: View {
    @State private var model = PreferencesModel.shared
    @State private var supported: [String] = []

    private var installed: [String] { Self.installed(model.value.installedRecognitionLanguages, supported: supported) }

    var body: some View {
        List {
            Section {
                if supported.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                }
                let list = installed
                ForEach(Array(list.enumerated()), id: \.element) { i, code in
                    Text(RecognitionLanguage.title(code))
                        .accessibilityIdentifier("installedLanguage.\(code)")
                        .settingsEditableRow(index: i, count: list.count, canMove: false, canRemove: list.count > 1,
                                             removeTitle: "Remove Language", identifier: "installedLanguage.\(code)",
                                             move: { _, _ in }) { remove(IndexSet(integer: i)) }
                }
                .onDelete(perform: remove)
            } header: {
                Text("Installed Languages")
            }
            Section {
                SettingsLink("Add Language") {
                    AddRecognitionLanguageView(supported: supported, installed: installed) { code in
                        model.value.installedRecognitionLanguages = installed + [code]
                    }
                }
                .accessibilityIdentifier("settings.addLanguage")
            } footer: {
                Text("Install languages to enable handwriting search and recognition")
            }
            Section("Recognition Language") {
                SettingsMenuRow(title: "Default Language for New Documents",
                                value: RecognitionLanguage.title(model.value.defaultRecognitionLanguage),
                                identifier: "settings.defaultLanguage",
                                items: {
                                    ([RecognitionLanguage.autoDetect] + installed).map { code in
                                        .action(RecognitionLanguage.title(code),
                                                checked: code == model.value.defaultRecognitionLanguage,
                                                id: "settings.defaultLanguage.\(code)") {
                                            model.value.defaultRecognitionLanguage = code
                                        }
                                    }
                                }) {
                    Picker("Default Language for New Documents", selection: model.binding(\.defaultRecognitionLanguage)) {
                        Text(RecognitionLanguage.title(RecognitionLanguage.autoDetect)).tag(RecognitionLanguage.autoDetect)
                        ForEach(installed, id: \.self) { code in Text(RecognitionLanguage.title(code)).tag(code) }
                    }
                }
            }
        }
        .settingsPage("Installed Languages")
        .task { supported = await Self.supportedLanguages() }
    }

    private func remove(_ offsets: IndexSet) {
        var list = installed
        guard list.count > offsets.count else { return }
        list.remove(atOffsets: offsets)
        model.value.installedRecognitionLanguages = list
        if !list.contains(model.value.defaultRecognitionLanguage) {
            model.value.defaultRecognitionLanguage = RecognitionLanguage.autoDetect
        }
    }

    /// The chosen languages that iPadOS supports; before any choice, the device's preferred languages
    /// iPadOS can read (English (US) when none match).
    static func installed(_ chosen: [String], supported: [String]) -> [String] {
        guard !supported.isEmpty else { return chosen }
        if !chosen.isEmpty { return chosen.filter(supported.contains) }
        var out: [String] = []
        for pref in Locale.preferredLanguages {
            let lang = Locale(identifier: pref).language.languageCode?.identifier
            if let hit = supported.first(where: { $0 == pref })
                ?? supported.first(where: { Locale(identifier: $0).language.languageCode?.identifier == lang }),
               !out.contains(hit) {
                out.append(hit)
            }
        }
        if out.isEmpty, let en = supported.first(where: { $0.hasPrefix("en") }) { out = [en] }
        return out
    }

    /// Vision's handwriting languages (accurate recognition), read off the main thread.
    static func supportedLanguages() async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let codes = (try? request.supportedRecognitionLanguages()) ?? []
            return RecognitionLanguage.sorted(codes)
        }.value
    }
}

/// `Add Language`: the languages iPadOS reads that are not installed yet; tapping one adds it.
struct AddRecognitionLanguageView: View {
    let supported: [String]
    let installed: [String]
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(supported.filter { !installed.contains($0) }, id: \.self) { code in
                    Button {
                        add(code)
                        dismiss()
                    } label: {
                        Text(RecognitionLanguage.title(code)).foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("addLanguage.\(code)")
                    .macTabStop(cornerRadius: 10, wholeRow: true, activate: {
                        add(code)
                        dismiss()
                    })
                }
            } footer: {
                Text("Betternotes reads handwriting with the languages built into iPadOS. Nothing is downloaded or sent anywhere.")
            }
        }
        .settingsPage("Add Language")
    }
}

// MARK: Empty states

/// A settings page with nothing in it: the title in
/// semibold and the message in the sheet's body size, both secondary, an optional glyph above and an
/// optional action below, centred in the page. `ContentUnavailableView` set its message larger than
/// every row of the sheet.
struct SettingsEmptyState<Actions: View>: View {
    var symbol: String? = nil
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 4) {
            if let symbol {
                // The UIKit image, which SwiftUI draws for a Nib icon in any container.
                Image(barIcon: symbol, pointSize: 30)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
            }
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
            actions()
                .font(.body)
                .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension SettingsEmptyState where Actions == EmptyView {
    init(symbol: String? = nil, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

// MARK: Troubleshooting

/// Nib's one-time tips: the Text tool's hint and its Pin and Highlight
/// coaches (ObjectsController+Coach), the board's Start with Templates tip and every tip of the tip system
/// (NibTips ledger). Restore forgets that they were shown, closed or learned. The Show Tips switch (Settings > Help)
/// and the onboarding path stay as they are.
enum Lessons {
    static let keys = [ObjectsController.textCoachKey, ObjectsController.pinCoachKey,
                       ObjectsController.highlightCoachKey, WhiteboardViewController.templatesTipKey,
                       OnboardingCenter.stageKey, TipLedger.key]

    static func restore() {
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
    }
}

/// `Help`: Betternotes Help (the built-in guide, `HelpGuideView`), the Show Tips switch (on by default), then what was
/// Troubleshooting: restore hidden built-in templates, redraw template and cover thumbnails, and Restore Lessons
/// (Nib's one-time tips show again). `Advanced` > `Debug Mode` records timings and exports a
/// diagnostic report. Tips and Troubleshooting were two pages until the settings tabs were cut to six.
struct HelpSettingsView: View {
    let store: LibraryStore
    @Environment(\.openURL) private var openURL
    @AppStorage(TipSettings.enabledKey) private var tipsEnabled = true
    @State private var done: String?

    var body: some View {
        List {
            // The built-in guide, shortcuts, What's New and Contact: the same screen as
            // Help > Betternotes Help in the menu bar.
            Section {
                SettingsLink("Betternotes Help") { HelpGuideView() }
                    .accessibilityIdentifier("settings.helpGuide")
            } footer: {
                Text("How to start, what each kind is for, sync, keyboard shortcuts, what\u{2019}s new and how to reach us.")
            }
            Section {
                Toggle("Show Tips", isOn: $tipsEnabled)
                    .accessibilityIdentifier("settings.tipsEnabled")
            } header: {
                Text("Tips")
            } footer: {
                Text("Short tips show up right where they help, each one once. Restore Lessons below shows them again.")
            }
            Section {
                centered("Restore Default Templates", id: "troubleshooting.restoreTemplates") {
                    TemplateLibrary.shared.restoreDefaultTemplates()
                    done = "Default templates restored."
                }
            } header: {
                Text("Default Templates")
            } footer: {
                Text("Templates and groups you have imported and created will remain unchanged")
            }
            Section {
                centered("Regenerate Missing Thumbnails", id: "troubleshooting.thumbnails") {
                    TemplateThumbnailCache.shared.removeAll()
                    Task { await store.reload() }
                    done = "Thumbnails will be drawn again."
                }
                centered("Restore Lessons", id: "troubleshooting.restoreLessons") {
                    Lessons.restore()
                    done = "Tips will show again."
                }
            }
            Section("Advanced") {
                SettingsLink("Debug Mode") { DebugModeSettingsView(store: store, storage: StorageSession.current) }
                    .accessibilityIdentifier("troubleshooting.debugMode")
            }
            Section("Legal") {
                // Opens in the browser, like the About sheet's links.
                Button { openURL(AppLinks.privacyPolicy) } label: {
                    HStack {
                        Text("Privacy Policy").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.forward.square")
                            .foregroundStyle(Color.accentColor)
                            .font(.system(size: 20))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.privacyPolicy")
                .macTabStop(cornerRadius: 10, wholeRow: true, activate: { openURL(AppLinks.privacyPolicy) })
                .accessibilityHint("Opens in the browser")
            }
        }
        .settingsPage("Help")
        .alert(done ?? "", isPresented: Binding(get: { done != nil }, set: { if !$0 { done = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    /// Centred white titles, not tinted links.
    private func centered(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .tint(.primary)
        .foregroundStyle(.primary)
        .accessibilityIdentifier(id)
        .macTabStop(cornerRadius: 10, wholeRow: true, activate: action)
    }
}
