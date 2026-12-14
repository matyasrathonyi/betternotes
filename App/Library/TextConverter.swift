import NibTextExchange
import UIKit
import UniformTypeIdentifiers

/// File > Convert > Markdown to Word... and Word to Markdown... (the Mac menu bar, the iPad's Command menu) and + New >
/// Convert a File... (one picker for both; the picked file sets the direction): pick a file, get the other format
/// saved where you choose, nothing added to the library (NibTextExchange `TextConversion` does the work).
///
/// 1. An open panel for the source file (read in place, not copied, so images beside a Markdown file can be found).
/// 2. Markdown with images the sandbox will not let the app read: one alert offers the file's folder (a folder panel
///    opened there) or converting without the images.
/// 3. The conversion runs off the main thread while the source (and folder) access is held; then access ends.
/// 4. The finished file is staged whole in a temporary folder, and the system's save panel (Mac) or Files' export
///    sheet (iPad, iPhone) copies it to the folder picked, starting in the source's folder with the source's name.
///    Replacing an existing file is the system's question. The staged copy is removed when the panel closes.
@MainActor
enum TextConverter {
    enum Direction {
        case markdownToWord, wordToMarkdown

        var sourceTypes: [UTType] {
            switch self {
            case .markdownToWord: [.markdownText, UTType(filenameExtension: "markdown") ?? .markdownText]
            case .wordToMarkdown: [.wordDocument]
            }
        }

        /// A Word file (.docx) becomes Markdown; anything else the picker offers is Markdown and becomes Word.
        init(source: URL) {
            let type = UTType(filenameExtension: source.pathExtension.lowercased())
            self = type?.conforms(to: .wordDocument) == true ? .wordToMarkdown : .markdownToWord
        }

        var title: String {
            switch self {
            case .markdownToWord: "Convert Markdown to Word\u{2026}"
            case .wordToMarkdown: "Convert Word to Markdown\u{2026}"
            }
        }
    }

    /// Starts a conversion from the key window (the menu bar) or from `presenter`.
    static func start(_ direction: Direction, from presenter: UIViewController? = nil) {
        pick(direction.sourceTypes, from: presenter) { _ in direction }
    }

    /// + New > Convert a File...: one picker for Markdown and Word files; the picked file's type sets the direction.
    static func startAny(from presenter: UIViewController? = nil) {
        pick(Direction.markdownToWord.sourceTypes + Direction.wordToMarkdown.sourceTypes, from: presenter) {
            Direction(source: $0)
        }
    }

    private static func pick(_ types: [UTType], from presenter: UIViewController?, direction: @escaping (URL) -> Direction) {
        guard let host = presenter ?? topController() else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        let delegate = DocumentPickerDelegate { urls in
            guard let source = urls.first else { return }
            Task { @MainActor in await convert(source, direction(source), host: host) }
        }
        DocumentPickerDelegate.attach(delegate, to: picker)
        SavePanel.show(picker, on: host)
    }

    // MARK: Steps

    /// One conversion at a time: a second Convert while one runs does nothing.
    private static var busy = false

    private static func convert(_ source: URL, _ direction: Direction, host: UIViewController) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let scoped = source.startAccessingSecurityScopedResource()
        var folderScope: URL?
        defer {
            // Held until the conversion below has read everything (the file and its images).
            if scoped { source.stopAccessingSecurityScopedResource() }
            if let folderScope { folderScope.stopAccessingSecurityScopedResource() }
        }
        if direction == .markdownToWord, await needsFolder(source) {
            switch await askForFolder(source, host: host) {
            case .cancelled: return
            case .withoutImages: break
            case .granted(let folder): folderScope = folder
            }
        }
        switch await produce(source, direction) {
        case .success(let staged): presentSave(staged, startingIn: source.deletingLastPathComponent(), host: host)
        case .failure(let failure): showError(failure.message, host: host)
        }
    }

    struct Failure: Error { var message: String }

    /// Converts `source` off the main thread (its access held by the caller) and stages the result whole in a new
    /// temporary folder: the file or folder to save.
    static func produce(_ source: URL, _ direction: Direction) async -> Result<TextConversion.Staged, Failure> {
        let result: Result<TextConversion.Output, Error> = await Task.detached(priority: .userInitiated) {
            Result { try coordinatedRead(source) { url in
                switch direction {
                case .markdownToWord: try TextConversion.word(fromMarkdownAt: url)
                case .wordToMarkdown: try TextConversion.markdown(fromWordAt: url)
                }
            } }
        }.value
        switch result {
        case .failure(let error):
            return .failure(Failure(message: message(for: error, source: source)))
        case .success(let output):
            let name = source.deletingPathExtension().lastPathComponent
            do {
                return .success(try TextConversion.stage(output, name: name, in: FileManager.default.temporaryDirectory))
            } catch {
                return .failure(Failure(message: "The converted file could not be written."))
            }
        }
    }

    #if DEBUG
    /// MacProbe `convertfile:`: the conversion without the panels, for a file the app can read; the staged result is
    /// copied into `folder`. Returns what happened, for the probe's log.
    static func probeConvert(_ source: URL, _ direction: Direction, into folder: URL) async -> String {
        let needs = direction == .markdownToWord ? await needsFolder(source) : false
        switch await produce(source, direction) {
        case .failure(let failure): return "convert failed: \(failure.message)"
        case .success(let staged):
            let target = folder.appending(path: staged.item.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            defer { try? FileManager.default.removeItem(at: staged.folder) }
            do { try FileManager.default.copyItem(at: staged.item, to: target) } catch { return "convert copy failed: \(error)" }
            return "convert ok \(target.lastPathComponent) needsFolder=\(needs)"
        }
    }
    #endif

    /// Off the main thread: whether images beside the Markdown file are out of the app's reach.
    static func needsFolder(_ source: URL) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            (try? coordinatedRead(source) { TextConversion.imagesNeedFolderAccess(markdownAt: $0) }) ?? false
        }.value
    }

    private enum FolderAnswer { case granted(URL), withoutImages, cancelled }

    /// "Images" alert, then a folder panel opened at the file's folder. A folder that does not hold the file reads no
    /// images (the converter takes images only from the file's own folder), so the answer is checked.
    private static func askForFolder(_ source: URL, host: UIViewController) async -> FolderAnswer {
        let alert = UIAlertController(
            title: "Include the images?",
            message: "\u{201C}\(source.lastPathComponent)\u{201D} shows images from its folder. To put them in the Word file, choose that folder.",
            preferredStyle: .alert)
        let choice = await SavePanel.ask(alert, actions: [("Choose Folder\u{2026}", .default, 0),
                                                          ("Convert Without Images", .default, 1), ("Cancel", .cancel, 2)],
                                         cancel: 2, on: host)
        switch choice {
        case 1: return .withoutImages
        case 2: return .cancelled
        default: break
        }
        let folder = source.deletingLastPathComponent()
        let picked: URL? = await withCheckedContinuation { done in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            picker.directoryURL = folder
            let delegate = DocumentPickerDelegate(cancelled: { done.resume(returning: nil) }) { urls in done.resume(returning: urls.first) }
            DocumentPickerDelegate.attach(delegate, to: picker)
            SavePanel.show(picker, on: host)
        }
        guard let picked else { return .cancelled }
        guard picked.startAccessingSecurityScopedResource() else { return .withoutImages }
        let base = picked.standardizedFileURL.resolvingSymlinksInPath().path
        let file = source.standardizedFileURL.resolvingSymlinksInPath().path
        if !file.hasPrefix(base.hasSuffix("/") ? base : base + "/") {
            picked.stopAccessingSecurityScopedResource()
            return .withoutImages
        }
        return .granted(picked)
    }

    /// The save panel, starting in the source's folder; the staging folder goes when it closes.
    private static func presentSave(_ staged: TextConversion.Staged, startingIn folder: URL, host: UIViewController) {
        SavePanel.present(staged.item, startingIn: folder, removing: staged.folder, from: host)
    }

    // MARK: Helpers

    /// A coordinated read, so a file in iCloud Drive or another provider is downloaded first.
    nonisolated private static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { u in
            result = Result { try body(u) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private static func message(for error: Error, source: URL) -> String {
        let name = "\u{201C}\(source.lastPathComponent)\u{201D}"
        switch error {
        case DocxImport.Failure.notAWordDocument: return "\(name) is not a Word document."
        case DocxImport.Failure.tooLarge, MarkdownImport.Failure.tooLarge: return "\(name) is too large to convert."
        case DocxImport.Failure.damaged: return "\(name) is damaged and could not be read."
        default: return "\(name) could not be read."
        }
    }

    private static func showError(_ text: String, host: UIViewController) {
        let alert = UIAlertController(title: "Could Not Convert", message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        SavePanel.show(alert, on: host)
    }

    private static func topController() -> UIViewController? {
        guard let scene = MacMenu.keyWindowScene() else { return nil }
        var top = (scene.keyWindow ?? scene.windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
