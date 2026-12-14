import SwiftUI
import UIKit
import NibInkFile
import NibFormat
import NibStore
import NibInk

/// The open study set: the cards as edited, their images and handwriting loaded through the
/// lock layer, undo, and autosave. One per study set tab.
@MainActor @Observable
final class StudySetModel {
    private(set) var set = StudySet()
    var title = ""
    /// The Cards sidebar: the tool row's sidebar button shows it at the left, like a notebook's.
    var showsSidebar = false { didSet { onSidebarChange?(showsSidebar) } }
    @ObservationIgnored var onSidebarChange: ((Bool) -> Void)?
    private(set) var isWritable = false
    private(set) var isLoaded = false
    /// A card a library search hit named: the list scrolls to it and marks it for a moment (StudySetOpenPlace.swift).
    var revealedCard: String?
    /// Rendered handwriting and images by package path (content-addressed, so never stale).
    private(set) var pictures: [String: UIImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored var package: StudySetPackage?
    @ObservationIgnored let undo: UndoManager
    /// Called after every change (autosave, the tab's undo buttons).
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private(set) var editGeneration: UInt64 = 0
    @ObservationIgnored var scheduler = StudyScheduler()

    init(undo: UndoManager) { self.undo = undo }

    func loaded(_ set: StudySet, title: String, writable: Bool) {
        self.set = set
        self.title = title
        isWritable = writable
        isLoaded = true
    }

    /// Replaces the set with what the package wrote or read (a merge with another writer).
    func adopt(_ merged: StudySet) {
        guard merged != set else { return }
        set = merged
    }

    // MARK: Editing

    /// Changes the set as one undoable step.
    func edit(_ actionName: String, _ change: (inout StudySet) -> Void) {
        guard isWritable else { return }
        let before = set
        var next = set
        change(&next)
        guard next != before else { return }
        apply(next, actionName: actionName, previous: before)
    }

    private func apply(_ next: StudySet, actionName: String, previous: StudySet) {
        set = next
        editGeneration &+= 1
        undo.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.apply(previous, actionName: actionName, previous: next) }
        }
        undo.setActionName(actionName)
        onChange?()
    }

    /// A review answer is not an undoable edit (it is history), but it is saved.
    func answer(_ cardID: String, _ answer: StudyScheduler.Answer, lowersEase: Bool) {
        guard isWritable, let i = set.cards.firstIndex(where: { $0.id == cardID }) else { return }
        set.cards[i].review = scheduler.review(set.cards[i].review, answer, at: Date(), lowersEase: lowersEase)
        editGeneration &+= 1
        onChange?()
    }

    func addCard(at index: Int? = nil, _ card: StudyCard = StudyCard()) {
        edit("Add Card") { s in s.cards.insert(card, at: min(index ?? s.cards.count, s.cards.count)) }
    }

    func duplicate(_ id: String) {
        edit("Duplicate Card") { s in
            guard let i = s.cards.firstIndex(where: { $0.id == id }) else { return }
            var copy = s.cards[i]
            copy.id = UUID().uuidString
            copy.review = nil
            copy.createdAt = .wholeSecondNow()
            s.cards.insert(copy, at: i + 1)
        }
    }

    func delete(_ ids: Set<String>) {
        edit(ids.count == 1 ? "Delete Card" : "Delete Cards") { s in s.cards.removeAll { ids.contains($0.id) } }
    }

    func move(from source: IndexSet, to destination: Int) {
        edit("Move Card") { s in s.cards.move(fromOffsets: source, toOffset: destination) }
    }

    func replace(_ card: StudyCard) {
        edit("Edit Card") { s in
            guard let i = s.cards.firstIndex(where: { $0.id == card.id }) else { return }
            s.cards[i] = card
        }
    }

    func resetProgress(_ ids: Set<String>? = nil) {
        edit("Reset Progress") { s in
            for i in s.cards.indices where ids?.contains(s.cards[i].id) ?? true { s.cards[i].review = nil }
        }
    }

    func setOptions(startWith: StudyStartSide? = nil, shuffle: Bool? = nil) {
        edit("Study Options") { s in
            if let startWith { s.startWith = startWith }
            if let shuffle { s.shuffle = shuffle }
        }
    }

    // MARK: Files

    /// The picture for a side's ink or image path, loading it on first use (nil until loaded).
    func picture(_ path: String) -> UIImage? {
        if let p = pictures[path] { return p }
        guard !loading.contains(path), let package else { return nil }
        loading.insert(path)
        let isInk = CardInk.isInk(path)
        Task { [weak self] in
            let data = try? await package.readFile(path)
            guard let self else { return }
            loading.remove(path)
            guard let data else { return }
            let image = isInk ? CardInk.render(data: data) : UIImage(data: data)
            if let image { pictures[path] = image }
        }
        return nil
    }

    /// Puts a picture in the cache (a side just stored, so the list shows it without a reload).
    func remember(_ image: UIImage, for path: String) { pictures[path] = image }

    /// Stores a side's handwriting (`CardInk`, the one place that knows the card ink format) and caches its picture.
    func storeInk(_ drawing: NibDrawing) async throws -> String? {
        guard CardInk.isStorable(drawing), let package else { return nil }
        let path = try await CardInk.store(drawing, in: package)
        remember(CardInk.render(drawing), for: path)
        return path
    }

    func storeImage(_ data: Data, ext: String) async throws -> String? {
        guard let package else { return nil }
        let path = try await package.addAsset(data, ext: ext)
        if let image = UIImage(data: data) { remember(image, for: path) }
        return path
    }

    // MARK: Counts

    var dueCount: Int { self.set.due(at: Date()).count + set.newCards.filter { !($0.front.isEmpty && $0.back.isEmpty) }.count }
    var studyableCount: Int { self.set.cards.filter { !($0.front.isEmpty && $0.back.isEmpty) }.count }
}
