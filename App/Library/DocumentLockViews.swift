import CryptoKit
import SwiftUI
import NibFormat
import NibStore

/// Add Lock and Settings > Setup Password Protection.
/// Without a master password: the "Lock your documents" sheet, Create Password, then the recovery
/// key, then the notebook is locked. With one: a notebook is locked after Face ID or the password;
/// from Settings the password is managed (change, Face ID, new recovery key, turn off).
/// Locking is real encryption (DocumentLock in NibStore).
struct DocumentLockSheet: View {
    let store: LibraryStore
    /// The notebook to lock; nil from Settings.
    let item: LibraryItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var path: [Page] = []
    @State private var center = DocumentLockCenter.shared
    /// The library key once the password is set up here, to lock `item` with.
    @State private var libraryKey: SymmetricKey?

    enum Page: Hashable {
        case password
        case recovery(String)
        case changePassword
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .password:
                        CreatePasswordPage { key, recovery in
                            libraryKey = key
                            path.append(.recovery(recovery))
                        }
                    case .recovery(let key):
                        RecoveryKeyPage(recoveryKey: key, lockTitle: item?.title) {
                            await finishSetUp()
                        }
                    case .changePassword:
                        ChangePasswordPage(store: store) { path.removeLast() }
                    }
                }
        }
        // The intro sheet is about 580 x 660 pt. Pages with text fields are
        // shorter, so the sheet's bar (Set Up, Lock) stays on screen above the keyboard in landscape.
        // A narrow window (Split View): the sheet takes the window's width, so its pages fit; a fixed 580 pt ran past
        // both edges of a 320 pt column. Decided by the window's width, not the size
        // class: from Settings (itself a sheet) the size class is compact in a full-width window too, and the
        // fitted sheet then shrank to its content (100 pt).
        .frame(width: sheetWidth, height: height)
        .presentationSizing(.fitted)
        // The sheet is #1C1C1E in dark (the system's sheet glass read green-grey).
        .presentationBackground(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1) : .systemBackground }))
        .accessibilityIdentifier("lock.sheet")
    }

    /// 580 pt, or the window's width when the window is narrower than the sheet with a margin. Reads the size class
    /// so a Split View change re-evaluates it.
    private var sheetWidth: CGFloat {
        _ = horizontalSize
        let window = DisplayPixel.frontWindowWidth
        return window < 580 + 40 ? window : 580
    }

    private var height: CGFloat {
        switch path.last {
        // The fitted sheet comes out 19 pt taller than its frame (measured on the 11 inch): 640
        // gives a 659 pt sheet.
        case nil: showsIntro ? 640 : 460
        case .recovery: 600
        case .password, .changePassword: 460
        }
    }

    /// Decided once when the sheet opens, so the root does not change under the pushed pages when
    /// the password is saved.
    @State private var showsIntro = !DocumentLockCenter.shared.hasMasterPassword

    @ViewBuilder private var root: some View {
        if showsIntro {
            LockIntroPage { path.append(.password) }
        } else if let item {
            LockNotebookPage(store: store, item: item)
        } else {
            ManagePasswordPage(store: store) { path.append(.changePassword) }
        }
    }

    /// After the recovery key page: lock the notebook this flow was opened for. Returns an error
    /// message, nil when done (the sheet closes).
    private func finishSetUp() async -> String? {
        if let item, let libraryKey {
            if let message = await store.lock(item, libraryKey: libraryKey) { return message }
        }
        // Locked from the open notebook: the sheet is already gone and the editor reopened.
        if !OpenNotebookLock.takeClosedLive() { dismiss() }
        return nil
    }
}

/// The intro: close button, art, title, the two paragraphs, Learn more,
/// "Setup Password Protection". On the 11 inch (sheet 580 x 659):
/// the art (Nib's own Line and wash drawing, 148 x 130) from about 141 pt, title 25 pt bold, body 15 pt on an 18 pt line, 538 pt wide, 20.5 pt
/// between the paragraphs, Learn more 15 pt 51 pt lower, the button 508 x 43 with a 15 pt label
/// 60 pt under it and 40 pt above the sheet's bottom. Everything hangs from the bottom so the art
/// lands at 141 pt.
private struct LockIntroPage: View {
    var next: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var learnMore = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            // Line and wash still: a strapped notebook, its padlock and key.
            InkStill("lock-intro", accessibilityLabel: "")
                .frame(width: 148, height: 130)
                .padding(.bottom, 23)
            Text("Lock your documents")
                .font(.system(size: 25, weight: .bold))
                .padding(.bottom, 12)
            Group {
                Text("Create a master password to protect your documents on this device. This will be your one password to lock any documents that you want to protect. For easier access you can also enable Face ID to unlock your documents.")
                    .padding(.bottom, 20.5)
                Text("If you forget your password, Betternotes can\u{2019}t reset it and your locked documents can\u{2019}t be recovered.")
            }
            .font(.system(size: 15))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 21)
            if learnMore {
                Text("A locked notebook is encrypted on this device. Its key is kept in the Keychain and opened with your master password or Face ID. Covers and search results of locked notebooks stay hidden. You also get a recovery key: with it you can set a new password if you forget yours. Without the password or the recovery key, nobody can open a locked notebook, not even Betternotes.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 21)
                    .padding(.top, 14)
                    .accessibilityIdentifier("lock.learnMore.text")
            }
            Button(learnMore ? "Show less" : "Learn more") { withAnimation(NibMotion.curve(NibMotion.panel)) { learnMore.toggle() } }
                .font(.system(size: 15))
                .accessibilityIdentifier("lock.learnMore")
                .padding(.top, learnMore ? 20 : 51)
                .padding(.bottom, learnMore ? 24 : 60)
            Button(action: next) {
                Text("Set Up Password Protection")
                    .font(.system(size: 15))
                    .frame(maxWidth: .infinity, minHeight: 43)
                    .foregroundStyle(.white)
                    .background(Capsule().fill(Color.nibAccent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lock.setup")
            .padding(.horizontal, 36)
            .padding(.bottom, 31)  // 40 pt to the sheet's edge on screen (the bottom inset adds 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .bottom)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(role: .close) { dismiss() } label: { Label("Close", systemImage: "xmark") }
                    .accessibilityIdentifier("lock.close")
            }
        }
    }
}

/// The master password page: Password, Verify Password, Hint, Use Face ID.
private struct CreatePasswordPage: View {
    var created: (SymmetricKey, String) -> Void
    @State private var center = DocumentLockCenter.shared
    @State private var password = ""
    @State private var verify = ""
    @State private var hint = ""
    @State private var biometrics = true
    @State private var busy = false
    @State private var error: String?

    static let minimumLength = 6

    private var problem: String? {
        if password.count < Self.minimumLength { return nil }
        if !verify.isEmpty, verify != password { return "The passwords do not match." }
        if !hint.isEmpty, hint.localizedCaseInsensitiveContains(password) { return "The hint must not contain the password." }
        return nil
    }

    private var canSetUp: Bool {
        password.count >= Self.minimumLength && verify == password && problem == nil && !busy
    }

    var body: some View {
        Form {
            Section {
                SecureField("Password", text: $password)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("lock.password")
                SecureField("Verify Password", text: $verify)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("lock.verify")
                    .onSubmit { if canSetUp { setUp() } }
            } footer: {
                Text(error ?? problem ?? "Use at least \(Self.minimumLength) characters.")
                    .foregroundStyle(error == nil && problem == nil ? Color.secondary : Color.red)
                    .accessibilityIdentifier("lock.password.footer")
            }
            Section {
                TextField("Hint (Optional)", text: $hint)
                    .accessibilityIdentifier("lock.hint")
            } footer: {
                Text("The hint is shown when Betternotes asks for the password. Anyone holding this device can read it.")
            }
            if let name = center.biometryName {
                Section {
                    Toggle("Use \(name)", isOn: $biometrics)
                        .accessibilityIdentifier("lock.faceID")
                }
            }
            Section {
                Label {
                    Text("If you forget this password, only your recovery key can open your locked notebooks. Betternotes shows it on the next page, once.")
                } icon: {
                    Image(nib: "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Create Password")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button(role: .confirm) { setUp() } label: { Label("Set Up", systemImage: "checkmark") }
                        .tint(Color.nibConfirm) // The sheets' pale confirm check
                        .disabled(!canSetUp)
                        .accessibilityIdentifier("lock.confirm")
                }
            }
        }
        .disabled(busy)
    }

    private func setUp() {
        guard canSetUp else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let (key, recovery) = try await center.setUp(password: password, hint: hint,
                                                             useBiometrics: biometrics && center.biometryName != nil)
                password = ""
                verify = ""
                created(key, recovery)
            } catch {
                self.error = DocumentLockCenter.message(for: error)
            }
        }
    }
}

/// The recovery key, shown once, with what it is for.
private struct RecoveryKeyPage: View {
    let recoveryKey: String
    /// The notebook that is locked when this page is done; nil from Settings.
    let lockTitle: String?
    /// Returns an error message, or nil when the flow is done.
    var done: () async -> String?
    @State private var busy = false
    @State private var error: String?
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            // Line and wash still: a key tied to a written tag.
            InkStill("lock-recovery-key", accessibilityLabel: "")
                .frame(width: 176, height: 58)
                .padding(.top, 18)
            Text("Save Your Recovery Key")
                .font(.system(size: 24, weight: .bold))
            Text("If you forget your password, this key is the only way to open your locked notebooks and set a new password. Write it down or keep it in a password manager. Betternotes does not keep a copy it can show you again.")
                .font(.system(size: 16))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(recoveryKey)
                .font(.system(size: 21, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
                .padding(.vertical, 14)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
                .accessibilityIdentifier("lock.recoveryKey")
            Button {
                UIPasteboard.general.string = recoveryKey
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy Recovery Key", nib: copied ? "checkmark" : "doc.on.doc")
            }
            .accessibilityIdentifier("lock.recoveryKey.copy")
            Spacer(minLength: 8)
            if let error {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center).accessibilityIdentifier("lock.error")
            }
            Button {
                busy = true
                Task {
                    error = await done()
                    busy = false
                }
            } label: {
                Group {
                    if busy {
                        ProgressView()
                    } else {
                        Text(lockTitle.map { "I Saved It, Lock \u{201C}\($0)\u{201D}" } ?? "I Saved It")
                    }
                }
                .font(.system(size: 17))
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(busy)
            .accessibilityIdentifier("lock.recoveryKey.done")
            .padding(.bottom, 28)
        }
        .padding(.horizontal, 30)
        .navigationTitle("Recovery Key")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
    }
}

/// A master password exists: lock this notebook after Face ID or the password.
private struct LockNotebookPage: View {
    let store: LibraryStore
    let item: LibraryItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PasswordPrompt(store: store,
                       request: UnlockRequest(target: .master, title: "Lock \u{201C}\(item.title)\u{201D}",
                                              message: "Betternotes encrypts this notebook on this device. It opens again with your password or Face ID. Backups made before you lock it are not changed.",
                                              actionTitle: "Lock") { _ in },
                       work: { key in
                           guard let key else { return "Set up a password first." }
                           let message = await store.lock(item, libraryKey: key)
                           if message == nil, !OpenNotebookLock.takeClosedLive() { dismiss() }
                           return message
                       })
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) { dismiss() } label: { Label("Close", systemImage: "xmark") }
                        .accessibilityIdentifier("lock.close")
                }
            }
    }
}

/// Settings > Document Privacy with a master password set up.
private struct ManagePasswordPage: View {
    let store: LibraryStore
    var changePassword: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var center = DocumentLockCenter.shared
    @State private var ask: Ask?
    @State private var typed = ""
    @State private var message: String?
    @State private var recoveryKey: String?

    enum Ask: Identifiable {
        case biometricsOn, newRecoveryKey, turnOff
        var id: Self { self }
    }

    var body: some View {
        Form {
            Section {
                Button("Change Password", action: changePassword)
                    .accessibilityIdentifier("lock.manage.change")
            } footer: {
                Text("\(store.lockedNotebooks.count) locked \(store.lockedNotebooks.count == 1 ? "notebook" : "notebooks") in this library.")
            }
            if let name = center.biometryName {
                Section {
                    Toggle("Use \(name)", isOn: Binding(get: { center.usesBiometrics }, set: { on in
                        if on { typed = ""; ask = .biometricsOn } else { try? center.setBiometrics(false, libraryKey: nil) }
                    }))
                    .accessibilityIdentifier("lock.manage.faceID")
                }
            }
            Section {
                Button("Create New Recovery Key") { typed = ""; ask = .newRecoveryKey }
                    .accessibilityIdentifier("lock.manage.recovery")
                if let recoveryKey {
                    Text(recoveryKey)
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("lock.recoveryKey")
                    Button("Copy Recovery Key") { UIPasteboard.general.string = recoveryKey }
                }
            } footer: {
                Text(recoveryKey == nil
                     ? "The recovery key opens your locked notebooks and sets a new password when you forget yours. A new key replaces the old one."
                     : "Save this key now. The old recovery key no longer opens notebooks in this library.")
            }
            Section {
                Button("Turn Off Password Protection", role: .destructive) { typed = ""; ask = .turnOff }
                    .disabled(!store.lockedNotebooks.isEmpty)
                    .accessibilityIdentifier("lock.manage.turnOff")
            } footer: {
                if !store.lockedNotebooks.isEmpty {
                    Text("Remove the lock from every notebook first.")
                }
            }
            if let message {
                Text(message).foregroundStyle(.red).accessibilityIdentifier("lock.error")
            }
        }
        .navigationTitle("Password Protection")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(role: .close) { dismiss() } label: { Label("Close", systemImage: "xmark") }
                    .accessibilityIdentifier("lock.close")
            }
        }
        .alert("Enter Your Password", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } })) {
            SecureField("Password", text: $typed)
                .accessibilityIdentifier("lock.manage.password")
            Button("Cancel", role: .cancel) { ask = nil }
            Button("Continue") { run(ask) }
                .accessibilityIdentifier("lock.manage.continue")
        }
    }

    private func run(_ ask: Ask?) {
        guard let ask else { return }
        let password = typed
        typed = ""
        Task {
            do {
                let key = try await center.libraryKey(password: password)
                message = nil
                switch ask {
                case .biometricsOn:
                    try center.setBiometrics(true, libraryKey: key)
                case .newRecoveryKey:
                    recoveryKey = try center.newRecoveryKey(libraryKey: key)
                    if await store.rewrapLockedNotebooks() > 0 {
                        message = "Some locked notebooks could not be updated; they keep the old recovery key."
                    }
                case .turnOff:
                    guard store.lockedNotebooks.isEmpty else { return }
                    try center.turnOff()
                    dismiss()
                }
            } catch {
                message = DocumentLockCenter.message(for: error)
            }
        }
    }
}

/// Current password, new password twice, hint.
private struct ChangePasswordPage: View {
    let store: LibraryStore
    var done: () -> Void
    @State private var center = DocumentLockCenter.shared
    @State private var current = ""
    @State private var password = ""
    @State private var verify = ""
    @State private var hint = ""
    @State private var busy = false
    @State private var error: String?

    private var canChange: Bool {
        !current.isEmpty && password.count >= CreatePasswordPage.minimumLength && verify == password && !busy
    }

    var body: some View {
        Form {
            Section {
                SecureField("Current Password", text: $current)
                    .textContentType(.password)
                    .accessibilityIdentifier("lock.change.current")
            } footer: {
                if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("lock.error") }
            }
            Section {
                SecureField("New Password", text: $password)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("lock.change.new")
                SecureField("Verify Password", text: $verify)
                    .textContentType(.newPassword)
                    .accessibilityIdentifier("lock.change.verify")
            } footer: {
                Text("Use at least \(CreatePasswordPage.minimumLength) characters. Copies of locked notebooks made earlier (backups, exports) still open with the old password.")
            }
            Section {
                TextField("Hint (Optional)", text: $hint)
            }
        }
        .navigationTitle("Change Password")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button(role: .confirm) { change() } label: { Label("Change", systemImage: "checkmark") }
                        .tint(Color.nibConfirm)
                        .disabled(!canChange)
                        .accessibilityIdentifier("lock.change.confirm")
                }
            }
        }
    }

    private func change() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let key = try await center.libraryKey(password: current)
                try await center.changePassword(libraryKey: key, to: password, hint: hint)
                if await store.rewrapLockedNotebooks() > 0 {
                    error = "Some locked notebooks could not be updated; they still open with the old password."
                    return
                }
                done()
            } catch {
                self.error = DocumentLockCenter.message(for: error)
            }
        }
    }
}

/// Face ID or the password for a locked notebook, or the master password.
struct UnlockSheet: View {
    let store: LibraryStore
    let request: UnlockRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PasswordPrompt(store: store, request: request) { key in
                dismiss()
                request.then(key)
                return nil
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                        .accessibilityIdentifier("unlock.cancel")
                }
            }
        }
        // The system form size: it keeps the bar (Unlock) above the keyboard and does not
        // re-measure when the error or hint under the field changes.
        .presentationSizing(.form)
        .accessibilityIdentifier("unlock.sheet")
    }
}

/// The password field, hint, Face ID and "Forgot Password?" (recovery key, then a new password).
/// `work` runs with the library key (nil for a notebook unlocked through its own password wrap when
/// none was opened) and returns an error message to show, or nil when done.
private struct PasswordPrompt: View {
    let store: LibraryStore
    let request: UnlockRequest
    var work: (SymmetricKey?) async -> String?
    @State private var center = DocumentLockCenter.shared
    @State private var mode = Mode.password
    @State private var password = ""
    @State private var recoveryKey = ""
    @State private var newPassword = ""
    @State private var verify = ""
    @State private var showsHint = false
    @State private var busy = false
    @State private var error: String?
    @State private var recoveredKey: SymmetricKey?
    @State private var triedBiometrics = false

    enum Mode { case password, recovery, newPassword }

    private var hint: String? {
        switch request.target {
        case .notebook(let url): LockInfo.read(package: url)?.hint
        case .master: center.master?.hint
        }
    }

    private var canUseBiometrics: Bool {
        guard center.usesBiometrics else { return false }
        if case .notebook(let url) = request.target { return center.isOwnLibrary(url) }
        return true
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    Image(nib: mode == .password ? "lock.fill" : "key.horizontal")
                        .font(.system(size: 40, weight: .regular))
                        .foregroundStyle(Color.nibAccent)
                    Text(title)
                        .font(.system(size: 22, weight: .bold))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("unlock.title")
                    Text(message)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }
            switch mode {
            case .password: passwordSection
            case .recovery: recoverySection
            case .newPassword: newPasswordSection
            }
        }
        .disabled(busy)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button(role: .confirm) { submit() } label: { Text(buttonTitle) }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("unlock.confirm")
                }
            }
        }
        .task {
            // Face ID right away; the password stays as the fallback.
            guard canUseBiometrics, !triedBiometrics else { return }
            triedBiometrics = true
            await biometrics()
        }
    }

    private var title: String {
        switch mode {
        case .password: request.title
        case .recovery: "Use Your Recovery Key"
        case .newPassword: "Set a New Password"
        }
    }

    private var message: String {
        switch mode {
        case .password: request.message
        case .recovery: "Type the recovery key you saved when you set up the password."
        case .newPassword: "Your recovery key worked. Choose a new master password for this device."
        }
    }

    private var buttonTitle: String {
        switch mode {
        case .password: request.actionTitle
        case .recovery: "Continue"
        case .newPassword: "Save"
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .password: !password.isEmpty
        case .recovery: PackageLock.normalizeRecoveryKey(recoveryKey).count == 32
        case .newPassword: newPassword.count >= CreatePasswordPage.minimumLength && verify == newPassword
        }
    }

    @ViewBuilder private var passwordSection: some View {
        Section {
            SecureField("Password", text: $password)
                .textContentType(.password)
                .accessibilityIdentifier("unlock.password")
                .onSubmit { if canSubmit { submit() } }
        } footer: {
            // Right under the field, so it is seen above the keyboard.
            if let error {
                errorText(error)
            } else if showsHint, let hint {
                Text("Hint: \(hint)").accessibilityIdentifier("unlock.hint.text")
            }
        }
        Section {
            if canUseBiometrics, let name = center.biometryName {
                Button {
                    Task { await biometrics() }
                } label: {
                    Label("Use \(name)", systemImage: name == "Touch ID" ? "touchid" : "faceid")
                }
                .accessibilityIdentifier("unlock.biometrics")
            }
            if hint != nil {
                Button(showsHint ? "Hide Hint" : "Show Hint") { showsHint.toggle() }
                    .accessibilityIdentifier("unlock.hint")
            }
            Button("Forgot Password?") {
                error = nil
                mode = .recovery
            }
            .accessibilityIdentifier("unlock.forgot")
        }
    }

    @ViewBuilder private var recoverySection: some View {
        Section {
            TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $recoveryKey)
                .font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .accessibilityIdentifier("unlock.recoveryKey")
        } footer: {
            if let error {
                errorText(error)
            } else {
                Text("Without the password or the recovery key, a locked notebook cannot be opened. Betternotes has no other way in.")
            }
        }
        Section {
            Button("Back to Password") {
                error = nil
                mode = .password
            }
        }
    }

    @ViewBuilder private var newPasswordSection: some View {
        Section {
            SecureField("New Password", text: $newPassword)
                .textContentType(.newPassword)
                .accessibilityIdentifier("unlock.newPassword")
            SecureField("Verify Password", text: $verify)
                .textContentType(.newPassword)
                .accessibilityIdentifier("unlock.newPassword.verify")
        } footer: {
            if let error {
                errorText(error)
            } else {
                Text("Use at least \(CreatePasswordPage.minimumLength) characters.")
            }
        }
    }

    private func errorText(_ message: String) -> some View {
        Text(message).foregroundStyle(.red).accessibilityIdentifier("unlock.error")
    }

    private func biometrics() async {
        busy = true
        defer { busy = false }
        let reason = request.title
        let key: SymmetricKey?
        switch request.target {
        case .notebook(let url): key = await center.unlockWithBiometrics(url, reason: reason)
        case .master: key = await center.libraryKeyWithBiometrics(reason: reason)
        }
        guard let key else { return }
        error = await work(key)
    }

    private func submit() {
        guard canSubmit else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                switch mode {
                case .password:
                    let key: SymmetricKey
                    switch request.target {
                    case .notebook(let url): key = try await center.unlock(url, password: password)
                    case .master: key = try await center.libraryKey(password: password)
                    }
                    password = ""
                    error = await work(key)
                case .recovery:
                    let key: SymmetricKey
                    switch request.target {
                    case .notebook(let url): key = try center.unlock(url, recoveryKey: recoveryKey)
                    case .master: key = try center.libraryKey(recoveryKey: recoveryKey)
                    }
                    recoveryKey = ""
                    recoveredKey = key
                    if ownLibrary {
                        mode = .newPassword
                    } else {
                        error = await work(key)
                    }
                case .newPassword:
                    guard let key = recoveredKey else { return }
                    try await center.changePassword(libraryKey: key, to: newPassword, hint: "")
                    newPassword = ""
                    verify = ""
                    _ = await store.rewrapLockedNotebooks()
                    error = await work(key)
                }
            } catch {
                self.error = DocumentLockCenter.message(for: error)
            }
        }
    }

    /// The recovered key is this device's library key, so a new master password can be set.
    private var ownLibrary: Bool {
        switch request.target {
        case .notebook(let url): center.isOwnLibrary(url)
        case .master: center.hasMasterPassword
        }
    }
}

/// The cover of a locked notebook: no page, no cover art, just a closed padlock on a neutral book.
struct LockedCoverFace: View {
    let width: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.24, green: 0.27, blue: 0.31), Color(red: 0.15, green: 0.17, blue: 0.20)],
                           startPoint: .top, endPoint: .bottom)
            Image(nib: "lock.fill")
                .font(.system(size: max(14, width * 0.22), weight: .regular))
                .foregroundStyle(Color.white.opacity(0.85))
        }
        .accessibilityElement()
        .accessibilityLabel("Locked")
        .accessibilityIdentifier("cover.locked")
    }
}
