import Foundation
import NibFormat
import NibEditing

extension LibraryStore {
    /// DEBUG (and ink field builds, test libraries only): `-NibOpenNotebook <title>` opens that notebook in the editor at launch, creating it
    /// on grid paper first if the library has no notebook with that title. Used for Catalyst checks
    /// and screenshots without driving the library UI.
    func openNotebookFromLaunchArguments(in seam: EditorSeam,
                                         _ arguments: [String] = ProcessInfo.processInfo.arguments) async {
        #if DEBUG
        // Study sets (App/StudySets/StudySetsDebug.swift).
        if await openStudySetFromLaunchArguments(in: seam, arguments) { return }
        // Whiteboards and text documents (DocumentKindsDebug.swift).
        if await openDocumentKindFromLaunchArguments(in: seam, arguments) { return }
        // `-NibImportPDF <path>`: import that PDF as a new notebook and open it (file pickers are system
        // panels on Catalyst, hard to drive in checks). `<path>,<path>,...`: each one, opened as tabs in that order,
        // the last one active (tab switch to a heavy PDF, TabPicturesUITests).
        if let i = arguments.firstIndex(of: "-NibImportPDF"), i + 1 < arguments.count {
            var urls: [URL] = []
            for p in arguments[i + 1].split(separator: ",") {
                if let url = await importPDF(from: URL(filePath: String(p)), in: "") { urls.append(url) }
            }
            guard let last = urls.last else { return }
            var tabs = seam.tabs
            for url in urls.dropLast() {
                let path = relativePath(of: url)
                guard let item = items.first(where: { $0.isNotebook && $0.entry.relativePath == path }) else { continue }
                tabs.open(DocumentTab(notebookID: item.notebookID, path: path, title: item.title))
            }
            seam.tabs = tabs
            open(url: last, in: seam)
            return
        }
        // `-NibImportText <path>`: import that Markdown or Word file as a text document and open it (the Files
        // picker is a system panel, hard to drive in checks; TextExchangeUITests).
        if let i = arguments.firstIndex(of: "-NibImportText"), i + 1 < arguments.count {
            if let url = await importTextFile(from: URL(filePath: arguments[i + 1]), in: "") {
                await reload()
                open(url: url, in: seam)
            }
            return
        }
        #endif
        #if DEBUG || NIB_INK
        #if !DEBUG
        // Ink field builds (NIB_INK, Release): only inside a test library (`-NibStorageRoot`), so the
        // instrument scripts never open or create anything in the real library.
        // (Storage's own rule: a missing or empty root opens the real library, so nothing happens then.)
        guard LaunchArguments.testLibrary(in: arguments) != nil else { return }
        #endif
        guard let i = arguments.firstIndex(of: "-NibOpenNotebook"), i + 1 < arguments.count else { return }
        let title = arguments[i + 1]
        #if DEBUG
        // `-NibOpenTabs "Math,History,Journal"`: those notebooks open as tabs first, in that order, so
        // the `-NibOpenNotebook` one is the last, active tab (a screenshot scene for the tab row).
        if let k = arguments.firstIndex(of: "-NibOpenTabs"), k + 1 < arguments.count {
            var tabs = seam.tabs
            for name in arguments[k + 1].split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                guard let item = items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == name })
                else { continue }
                tabs.open(DocumentTab(notebookID: item.notebookID, path: item.entry.relativePath, title: item.title))
            }
            seam.tabs = tabs
        }
        #endif
        if let existing = items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == title }) {
            open(existing, in: seam)
            return
        }
        // `-NibOpenNotebookPaper blank` (width calibration): plain white paper instead.
        let blank = arguments.firstIndex(of: "-NibOpenNotebookPaper").map { $0 + 1 < arguments.count && arguments[$0 + 1] == "blank" } ?? false
        let defaults = NotebookDefaults(pageSize: .letter,
                                        paper: blank ? .blank : .template(.grid, spacing: 20, rgba: RGBA(hex: "#F9F7E9FF")!))
        if let url = await createNotebook(title: title, cover: nil, defaults: defaults, in: "") {
            open(url: url, in: seam)
        }
        #endif
    }
}
