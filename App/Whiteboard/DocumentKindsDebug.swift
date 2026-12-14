import UIKit
import NibInkFile
import NibFormat
import NibStore
import NibInk
import NibStroke
import NibEditing
import NibTextLayout

/// DEBUG launch hooks for whiteboards and text documents (UI scenes, screenshots, speed):
/// - `-NibNewWhiteboard <title>`: opens that whiteboard, creating it first. With `-NibBoardStrokes N`
///   it is filled with N synthetic strokes spread over many tiles plus a template (speed checks).
///   `-NibBoardLegacyTiles N` adds N Nib Ink strokes as legacy `.pkdrawing` tiles.
/// - `-NibConvertWhiteboard <notebook>`: converts that notebook to a whiteboard and opens it.
/// - `-NibNewTextDoc <title>`: opens that text document, creating it with sample blocks first
///   (`-NibTextSample sixty|mixed|formatting|tables|cells`: the paginator's generated documents instead).
///   `-NibBoardSample` instead fills it like a small real board (a template and a few lines of
///   handwriting), for UI scenes; the synthetic strokes are for speed checks only.
///   `-NibHybridTextDoc` makes it a Hybrid Document.
/// - `-NibBoardPanel minimap|add|gallery|more|sidebar|template|tip|export` and
///   `-NibTextPanel slash|format|more|caretEnd` open a panel once the editor is up.
extension LibraryStore {
    func openDocumentKindFromLaunchArguments(in seam: EditorSeam, _ args: [String]) async -> Bool {
        #if DEBUG
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let title = value("-NibNewWhiteboard") {
            if let existing = items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == title }) {
                open(existing, in: seam)
                return true
            }
            let strokes = value("-NibBoardStrokes").flatMap(Int.init) ?? 0
            do {
                let seed = args.contains("-NibBoardSample") ? DebugBoards.sample() : DebugBoards.seed(strokes: strokes)
                let pkg = try await WhiteboardPackage.create(in: root.documents, title: title, seeds: seed.map { [$0] } ?? [],
                                                             root: root, createdBy: Self.createdBy)
                let url = await pkg.url
                // `-NibBoardLegacyTiles N`: tiles in the legacy `.pkdrawing` form (UI tests).
                if let n = value("-NibBoardLegacyTiles").flatMap(Int.init), let board = await pkg.boardList.first {
                    try LegacyInkFixtures.writeBoardTiles(strokes: n, board: board.id, package: url, tileSize: board.tileSize)
                }
                await reload()
                open(url: url, in: seam)
            } catch {
                report(error)
            }
            return true
        }
        // `-NibConvertWhiteboard <notebook>` runs Convert to
        // Whiteboard on that notebook (as `Yes, convert` does) and opens the new board, so the first
        // open is judged on a real conversion, not on the 18000 pt speed seed.
        if let name = value("-NibConvertWhiteboard") {
            if let existing = items.first(where: { $0.url.deletingPathExtension().lastPathComponent == "\(name) - Whiteboard" }) {
                open(existing, in: seam)
                return true
            }
            guard let notebook = items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == name }) else {
                return false
            }
            do {
                let made = try await WhiteboardConvert.convert(url: notebook.url, title: name, store: self)
                await reload()
                open(url: made, in: seam)
            } catch {
                report(error)
            }
            return true
        }
        if let title = value("-NibNewTextDoc") {
            if let existing = items.first(where: { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == title }) {
                open(existing, in: seam)
                return true
            }
            do {
                // `-NibTextSample sixty|mixed|formatting|tables|cells`: the paginator's generated documents (TextSamples), for the page view checks.
                let sample = value("-NibTextSample").flatMap(DebugBoards.paginatorSample)
                var document: TextDocument = args.contains("-NibEmptyTextDoc") ? .empty(defaultFont: TextDocFont.family) : sample ?? DebugBoards.sampleText(title)
                // `-NibHybridTextDoc`: a Hybrid Document (Markdown formats as you type).
                if args.contains("-NibHybridTextDoc") { document.markdownTyping = true }
                let pkg = try await TextDocumentPackage.create(in: root.documents, title: title, document: document,
                                                               root: root, createdBy: Self.createdBy)
                if let sample { try await DebugBoards.addSampleImages(sample, to: pkg) }
                let url = await pkg.url
                await reload()
                open(url: url, in: seam)
            } catch {
                report(error)
            }
            return true
        }
        #endif
        return false
    }
}

#if DEBUG
@MainActor enum DebugBoards {
    static func arg(_ flag: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    /// N strokes in a 60-column grid 300 pt apart around the centre, and a Brainstorming template. The strokes are Nib
    /// Ink ball pen strokes (FORMAT.md section 14), drawn through the engine's builder: tiles store engine strokes
    /// only, so `-NibBoardEngineStrokes` no longer changes anything.
    static func seed(strokes n: Int) -> BoardSeed? {
        guard n > 0 else { return nil }
        let meta = BoardMeta(title: "Board 1")
        var list = NibDrawing()
        for i in 0..<n {
            let x = CGFloat(i % 60) * 300 - 9000, y = CGFloat(i / 60) * 300 - 4000
            let s = SyntheticInk.stroke(name: "wave", duration: 0.2, seed: UInt64(i + 1)) { u in
                (Double(x) + 138 * u, Double(y) + 18 * sin(46 * u / 3))
            }
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0))
            b.add(s.samples)
            if let e = b.finish() { list.append(e) }
        }
        let ink = BoardInkStore.tiles(list, tileSize: meta.tileSize)
        var objects: [BoardTile: [PageItem]] = [:]
        if let b = Blueprint.named("brainstorming-large") {
            for item in b.place(at: CGPoint(x: -700, y: -500), after: nil) {
                guard let f = BoardItems.frame(item) else { continue }
                objects[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: meta.tileSize), default: []].append(item)
            }
        }
        return BoardSeed(meta: meta, ink: ink, objects: objects)
    }

    /// A small board like one in use: the Project Planning template and handwriting beside it, all
    /// within about 2000 pt, so the first open zooms to fit it at about 45%.
    static func sample() -> BoardSeed {
        let meta = BoardMeta(title: "Board 1")
        var list = NibDrawing()
        for line in 0..<7 {
            let y = CGFloat(line) * 70 + 40
            let words = [3, 4, 2, 5, 3, 4, 2][line]
            var x: CGFloat = 1120
            for w in 0..<words {
                let width = CGFloat(50 + (line * 7 + w * 13) % 60)
                let x0 = Double(x), y0 = Double(y), phase = Double(w), span = Double(width)
                let s = SyntheticInk.stroke(name: "word", duration: 0.25, jitter: 0, seed: UInt64(line * 8 + w + 1)) { u in
                    let t = span * u
                    return (x0 + t, y0 + sin(t / 6 + phase) * 9 + cos(t / 17) * 4)
                }
                var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 1.8, stabilization: 0))
                b.add(s.samples)
                if let e = b.finish() { list.append(e) }
                x += width + 22
            }
        }
        let ink = BoardInkStore.tiles(list, tileSize: meta.tileSize)
        var objects: [BoardTile: [PageItem]] = [:]
        if let b = Blueprint.named("project-planning") {
            for item in b.place(at: CGPoint(x: 0, y: 0), after: nil) {
                guard let f = BoardItems.frame(item) else { continue }
                objects[BoardTile(containing: Double(f.midX), Double(f.midY), tileSize: meta.tileSize), default: []].append(item)
            }
        }
        return BoardSeed(meta: meta, ink: ink, objects: objects)
    }

    static func paginatorSample(_ name: String) -> TextDocument? {
        switch name {
        case "sixty": TextSamples.sixtyPages()
        case "mixed": TextSamples.mixed()
        case "formatting": TextSamples.formatting()
        case "tables": TextSamples.tables()
        case "cells": TextSamples.cells()
        default: nil
        }
    }

    /// The samples' synthetic images as real package assets, so image blocks show pictures.
    static func addSampleImages(_ doc: TextDocument, to pkg: TextDocumentPackage) async throws {
        var doc = doc
        let assets = TextSamples.assets()
        for i in doc.blocks.indices where doc.blocks[i].type == .image {
            guard let name = doc.blocks[i].asset, let image = assets.image(name),
                  let png = UIImage(cgImage: image).pngData() else { continue }
            doc.blocks[i].asset = try await pkg.addAsset(png, ext: "png")
        }
        _ = try await pkg.save(doc)
    }

    static func sampleText(_ title: String) -> TextDocument {
        TextDocument(blocks: [
            TextBlock(type: .title, text: title),
            TextBlock(type: .paragraph, text: "Cells are the basic unit of life. This summary covers membranes and organelles.",
                      runs: [TextRun(start: 0, length: 5, bold: true)]),
            TextBlock(type: .heading1, text: "Membranes"),
            TextBlock(type: .bullet, text: "Phospholipid bilayer"),
            TextBlock(type: .bullet, text: "Hydrophobic tails face inward", indent: 1),
            TextBlock(type: .number, text: "Passive transport"),
            TextBlock(type: .number, text: "Active transport"),
            TextBlock(type: .heading2, text: "To do"),
            TextBlock(type: .check, text: "Read chapter 4", checked: true),
            TextBlock(type: .check, text: "Flashcards for organelles", checked: false),
            TextBlock(type: .toggle, text: "Exam tips (collapsed)", collapsed: true),
            TextBlock(type: .paragraph, text: "HIDDEN CHILD: should not show", indent: 1),
            TextBlock(type: .toggle, text: "Sources (open)", collapsed: false),
            TextBlock(type: .paragraph, text: "Campbell Biology, chapter 7", indent: 1),
            TextBlock(type: .quote, text: "Omnis cellula e cellula."),
            TextBlock(type: .table, rows: [["Organelle", "Role"], ["Nucleus", "Holds DNA"], ["Mitochondrion", "Makes ATP"]]),
            TextBlock(type: .divider),
            TextBlock(type: .columns, columns: [[TextBlock(type: .paragraph, text: "Plant cell")],
                                                [TextBlock(type: .paragraph, text: "Animal cell")]]),
            TextBlock(type: .code, text: "ATP -> ADP + Pi"),
            TextBlock(type: .paragraph, text: ""),
        ])
    }
}

extension WhiteboardViewController {
    /// `-NibBoardPanel`: opens a panel once, for screenshots.
    func runDebugPanel() {
        guard let panel = DebugBoards.arg("-NibBoardPanel") else { return }
        switch panel {
        case "minimap": zoomCapsule.toggleMinimap()
        // App Store screenshots: the board without its zoom control.
        case "nozoom": zoomCapsule.isHidden = true
        case "add": showAddMenu()
        case "gallery": showTemplatesGallery()
        case "more": showMorePanel()
        case "sidebar": setSidebar(shown: true)
        case "template": addBlueprint("kwl")
        case "export": presentExport(selected: current?.id)
        case "tip": showTemplatesTip()
        // Board objects through the notebook's object tools.
        case "shape":
            debugObject(shape: true, comment: nil, select: true)
            // A just-drawn shape shows Zoom | Add Link | Add Comment
            // under its bar; the scene adds its shape directly, so it asks for that pill itself.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.objects.showShapeEditMenu() }
        case "sticky": debugObject(shape: false, comment: nil, select: true)
        case "shapeMore":
            debugObject(shape: true, comment: nil, select: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.objects.debugCommand("dismissMenu") }
        case "comment": debugObject(shape: true, comment: "Ask about the second step", select: false)
        // Search, Laser Pointer and Page Text on boards.
        case "search", "searchNext":
            search.open()
            search.debugType(DebugBoards.arg("-NibSearchQuery") ?? "Doing", next: panel == "searchNext")
        case "searchBar":
            search.open()
            search.debugType(DebugBoards.arg("-NibSearchQuery") ?? "Doing", next: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.search.closePanel() }
        case "laser": laserTapped()
        case "laserPopover":
            laserTapped()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.laserTapped() }
        case "commentOpen":
            debugObject(shape: true, comment: "Ask about the second step", select: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.objects.debugCommand("openComment") }
        default: break
        }
    }

    /// A rectangle (or a sticky note) at the middle of the screen, selected with a tap as a person
    /// would, or left unselected with a comment to show its mark.
    private func debugObject(shape: Bool, comment: String?, select tap: Bool) {
        select(.lasso)
        let c = screenCenter
        var header = ObjectHeader(z: (try? FractionalIndex.keyBetween(topZ, nil)) ?? "a1",
                                  frame: Rect(x: c.x - 110, y: c.y - 70, w: 220, h: 140))
        header.comment = comment
        let item: PageItem = shape
            ? .shape(ShapeObject(header: header, shape: .rectangle, stroke: ShapeStroke(rgba: RGBA(hex: "#1E1B1BFF")!, width: 1.7),
                                 fill: RGBA(hex: "#1E1B1B1A")))
            : .text(TextObject(header: header, text: "", style: TextStyle(size: 18, background: StickyNotes.colors[0], padding: 12),
                               sticky: StickyNote()))
        setItems(boardView.items + [item], actionName: "Add")
        guard tap else { return }
        let p = CGPoint(x: c.x + boardView.extent, y: c.y + boardView.extent)
        objects.overlay(boardView.selectionOverlay, tapAt: p)
    }
}

extension TextDocumentViewController {
    func runDebugPanel() {
        // `-NibHideSoftwareKeyboard`: no on-screen keyboard.
        if ProcessInfo.processInfo.arguments.contains("-NibHideSoftwareKeyboard") {
            textView.inputView = UIView(frame: .zero)
            textView.reloadInputViews()
        }
        // `-NibSimulatedKeyboard <height>` (DebugKeyboard.swift).
        if DebugKeyboard.height != nil {
            DebugKeyboard.attach(textView)
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        DebugTrigger.listen { [weak self] panel in self?.openDebugPanel(panel) }
        scheduleDebugRemoteEdit()
        guard let panel = DebugBoards.arg("-NibTextPanel") else { return }
        openDebugPanel(panel)
    }

    /// `-NibTextRemoteEdit other|same` (UI tests of TextDocSync.swift): another device saves the document after
    /// `-NibTextRemoteDelay` seconds (default 5) through a package of its own (its own coordinated write, no read by
    /// this editor), as iCloud's download of another device's save looks here. `other`: it opens the document just
    /// before (it had every save made here) and adds a paragraph after the title. `same`: it opened the document when
    /// this editor did and appends to the last text paragraph, so an edit typed here in that paragraph meanwhile is an
    /// edit on both devices; its save merges like any device's.
    func scheduleDebugRemoteEdit() {
        guard let mode = DebugBoards.arg("-NibTextRemoteEdit") else { return }
        let delay = Double(DebugBoards.arg("-NibTextRemoteDelay") ?? "") ?? 5
        let url = self.url
        Task { [weak self] in
            func other() async -> TextDocumentPackage? { try? await TextDocumentPackage.open(url, io: PackageIO(label: "other-device")) }
            var device = mode == "same" ? await other() : nil
            try? await Task.sleep(for: .seconds(delay))
            if device == nil { device = await other() }
            guard let device else { self?.debugNote("remote: unreadable"); return }
            var doc = await device.document
            if mode == "same" {
                if let i = doc.blocks.lastIndex(where: { !$0.type.isAtomic && $0.type != .title }) {
                    doc.blocks[i].text += " (edited on another device)"
                }
            } else {
                doc.blocks.insert(TextBlock(type: .paragraph, text: "Written on another device"), at: min(1, doc.blocks.count))
            }
            let done = (try? await device.save(doc)) ?? false
            self?.debugNote("remote: wrote=\(done ? 1 : 0)")
        }
    }

    /// One `-NibTextPanel` panel (also from `DebugTrigger`).
    func openDebugPanel(_ panel: String) {
        switch panel {
        case "format":
            // In the first paragraph after the title, so Paragraph is the current style.
            let ns = textView.text as NSString
            let first = ns.range(of: "\n").location
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: first == NSNotFound ? 0 : first + 1, length: 0)
            formatButton.sendActions(for: .primaryActionTriggered)
        case "slash":
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: (textView.text as NSString).length, length: 0)
            // Typed once the keyboard is up, as a person would (the menu is placed above it).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self else { return }
                textView.insertText("/")
                if slashMenu == nil { checkSlash() }
            }
        case "more": moreButton.sendActions(for: .primaryActionTriggered)
        case "wordCount": showWordCount(from: moreButton)
        // The sidebar's Outline and Audio segments.
        case "sidebar": setSidebar(shown: true, animated: false)
        case "sidebarAudio":
            setSidebar(shown: true, animated: false)
            docSidebar.showRecordings()
        case "caretEnd":
            // The caret at the very end (the empty last paragraph), keyboard up, for typing tests.
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: (textView.text as NSString).length, length: 0)
            textViewDidChangeSelection(textView)
        case let p where p.hasPrefix("select:"):
            // Comments (TextDocComments.swift): the first occurrence of the text after `select:` selected, keyboard up.
            let r = (textView.text as NSString).range(of: String(p.dropFirst(7)))
            guard r.location != NSNotFound else { return }
            textView.becomeFirstResponder()
            textView.selectedRange = r
            textViewDidChangeSelection(textView)
        default: break
        }
    }
}
#endif
