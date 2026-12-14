import UIKit
import NibFormat
import NibMarkdown
import NibStore
import NibVault
import os

/// Rename and move in the library keep links working. After Betternotes renames or
/// moves a note or a folder, the notes whose links pointed there are counted and the person is
/// asked once: "Update N links in M notes?" with Always Update, Update and Don't Update. Each note is then read, only
/// the target text of its affected links is replaced (`VaultRename.edits`): in its editor when it is open, else by a
/// coordinated replace of the file that only happens while the file still holds the bytes read (`rewrite`). Each file
/// is atomic; the set is not: a file that fails is named, the others stay updated. A rename made outside Betternotes (Finder, Obsidian) only
/// re-indexes: links that broke show as unresolved, nothing is rewritten.
@MainActor
enum VaultLinkUpdater {
    static let alwaysKey = "nib.vault.alwaysUpdateLinks"

    static var alwaysUpdate: Bool {
        get { UserDefaults.standard.bool(forKey: alwaysKey) }
        set { UserDefaults.standard.set(newValue, forKey: alwaysKey) }
    }

    /// Runs one after another: a second rename (or an Undo) plans from the index the first one left.
    private static var tail: Task<Void, Never>?

    /// Betternotes moved `old` to `new` (library-relative; a note or a folder).
    static let log = Logger(subsystem: "com.matyasrathonyi.nib", category: "vault")

    static func moved(from old: String, to new: String, vault: VaultLibrary) {
        log.info("moved \(old, privacy: .private) ready \(vault.isReady) notes \(vault.index.notes.count)")
        guard vault.isReady, old != new else { return }
        vault.hold()
        let previous = tail
        tail = Task {
            await previous?.value
            await run(from: old, to: new, vault: vault)
            vault.release()
        }
    }

    private static func run(from old: String, to new: String, vault: VaultLibrary) async {
        let before = vault.index
        var moves: [VaultRename.Move] = []
        for p in before.allPaths {
            if p == old {
                moves.append(.init(from: p, to: new))
            } else if p.hasPrefix(old + "/") {
                moves.append(.init(from: p, to: new + p.dropFirst(old.count)))
            }
        }
        guard !moves.isEmpty else { return }
        let (after, files) = VaultRename.plan(before: before, moves: moves)
        let blocked = VaultRename.blocked(before: before, after: after, moves: moves)
        log.info("plan: \(moves.count) moves, \(files.count) files, \(blocked) blocked")
        vault.adopt(after)
        let note = blocked == 0 ? "" : "\n\n" + blockedText(blocked, name: VaultPath.title(of: new))
        guard !files.isEmpty else {
            if blocked > 0 { await ask(title: "Links will break", message: blockedText(blocked, name: VaultPath.title(of: new)), choices: false) }
            return
        }
        let links = files.values.reduce(0, +)
        if !alwaysUpdate {
            let what = moves.count == 1 ? "this file" : "these files"
            let message = "Do you want to update internal links that link to \(what)? This will affect "
                + "\(links == 1 ? "1 link" : "\(links) links") in \(files.count == 1 ? "1 note" : "\(files.count) notes")." + note
            guard await ask(title: "Update links?", message: message, choices: true) else { return }
        }
        var failed: [String] = []
        for path in files.keys.sorted() {
            do {
                try await rewrite(vault.url(of: path), path: path, before: before, after: after, moves: moves, vault: vault)
            } catch {
                failed.append(VaultPath.title(of: path))
            }
        }
        if !failed.isEmpty {
            await ask(title: "Some links were not updated",
                      message: "These notes could not be changed: \(failed.joined(separator: ", ")). Their links still name the old place.",
                      choices: false)
        }
    }

    private static func blockedText(_ n: Int, name: String) -> String {
        "\(n == 1 ? "1 link" : "\(n) links") cannot name \u{201C}\(name)\u{201D}: a link cannot hold #, |, [ or ]. "
            + "\(n == 1 ? "It" : "They") will not open the note until it is renamed."
    }

    /// Shows an alert and waits. `choices`: Always Update, Update, Don't Update (true for either update); else OK.
    @discardableResult
    private static func ask(title: String, message: String, choices: Bool) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = AnswerOnce(continuation)
            let done = once.answer
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.view.accessibilityIdentifier = choices ? "vault.updateLinks" : "vault.linksNotice"
            if choices {
                alert.addAction(UIAlertAction(title: "Always Update", style: .default) { _ in
                    alwaysUpdate = true
                    done(true)
                })
                alert.addAction(UIAlertAction(title: "Update", style: .default) { _ in done(true) })
                alert.addAction(UIAlertAction(title: "Don\u{2019}t Update", style: .cancel) { _ in done(false) })
                alert.preferredAction = alert.actions[1]
            } else {
                alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done(false) })
            }
            present(alert) { done(false) }
        }
    }

    /// Changes the note's links. Open in an editor: made there, link by link, in the text it shows (unsaved typing
    /// included), and saved by its own save. Otherwise a coordinated replace of the file that happens only while it
    /// still holds the bytes read (else read again and redo, three times at most): a link update never merges over
    /// someone's newer edit. The replace keeps the file's extended attributes and creation date (`FileReplace`). A note
    /// that is not downloaded (iCloud) or not UTF-8 is left alone; a read or write that takes over 20 seconds gives
    /// up. The index learns the new text at once.
    static func rewrite(_ url: URL, path: String, before: VaultIndex, after: VaultIndex,
                        moves: [VaultRename.Move], vault: VaultLibrary) async throws {
        if let editor = MarkdownNoteViewController.openEditor(for: url) {
            let edits = VaultRename.edits(in: editor.linkUpdateText, sourceAfter: path, before: before, after: after, moves: moves)
            guard editor.applyLinkEdits(edits) else { throw CocoaError(.fileWriteUnknown) }
            try await editor.saveNow()
            return
        }
        if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           status != .current {
            throw CocoaError(.fileReadUnknown)
        }
        let transform: @Sendable (String) -> String? = {
            VaultRename.rewrite($0, sourceAfter: path, before: before, after: after, moves: moves)?.text
        }
        let io = PackageIO(label: "nib.vault-links")
        for _ in 0..<3 {
            let data = try await io.read(url, timeout: .seconds(20)) { u in try Data(contentsOf: u) }
            guard let text = MarkdownFileText(data: data), let new = transform(text.text) else { return }
            let out = MarkdownFileText(text: new, hasBOM: text.hasBOM).data
            let written = try await io.write(url, options: .forReplacing, timeout: .seconds(20)) { u -> Bool in
                guard (try? Data(contentsOf: u)) == data else { return false }
                try FileReplace.replace(u, with: out)
                return true
            }
            if written {
                vault.noteSaved(url, text: new)
                return
            }
        }
        throw CocoaError(.fileWriteUnknown)
    }

    /// The alert's own window, above every other (a rename ends while the item's menu card is still up, which
    /// would cover an alert presented in the library's window).
    private static var alertWindow: UIWindow?

    private static func present(_ alert: UIAlertController, failed: @escaping () -> Void = {}) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return failed() }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        let host = UIViewController()
        host.view.backgroundColor = .clear
        window.rootViewController = host
        alertWindow?.isHidden = true
        alertWindow = window
        window.makeKeyAndVisible()
        host.present(alert, animated: true)
        // Gone without a tap (its window's scene closed): `failed` answers Don't Update, so later updates do not wait
        // on it forever. After a tap the answer is already given and this does nothing.
        AlertWindowCloser.watch(alert, in: window) {
            if alertWindow === window {
                window.isHidden = true
                alertWindow = nil
            }
            failed()
        }
    }
}

/// Hides the alert's window after the alert went away.
@MainActor
private enum AlertWindowCloser {
    static func watch(_ alert: UIAlertController, in window: UIWindow, then done: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let dismissed = alert.presentingViewController == nil && alert.viewIfLoaded?.window == nil
            let sceneGone = window.windowScene == nil || window.windowScene?.activationState == .unattached
            if dismissed || sceneGone { done() } else { watch(alert, in: window, then: done) }
        }
    }
}

/// Resumes a prompt's continuation exactly once: by the tapped button, or with false when the alert went away untapped.
@MainActor
private final class AnswerOnce {
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
    func answer(_ value: Bool) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
