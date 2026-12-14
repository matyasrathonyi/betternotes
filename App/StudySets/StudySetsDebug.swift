import UIKit
import NibFormat
import NibStore
import NibStroke
import NibInk
import NibInkFile

/// DEBUG launch hooks for study sets (screenshot scenes, UI tests):
/// - `-NibSeedStudySet <title>`: makes that study set with sample cards if the library has none by
///   that name (library scenes); repeatable, comma separated.
/// - `-NibStudySet <title>`: opens that study set, making it first. `-NibStudySetEmpty` makes it empty.
///   `-NibStudySetLegacyInk` stores the sample's handwritten front as `.pkdrawing`, the form before stage 3c.
/// - `-NibStudyPanel <state>` (StudySetViewController.runDebugPanel) opens a state once it is up.
extension LibraryStore {
    func openStudySetFromLaunchArguments(in seam: EditorSeam, _ args: [String]) async -> Bool {
        #if DEBUG
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        func existing(_ title: String) -> LibraryItem? {
            items.first { $0.isNotebook && $0.url.deletingPathExtension().lastPathComponent == title }
        }
        if let seeds = value("-NibSeedStudySet") {
            for title in seeds.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where existing(title) == nil {
                let (set, files) = StudySetsDebug.sample(title)
                await createStudySet(in: "", title: title, set: set, files: files, seam: nil, open: false)
            }
        }
        guard let title = value("-NibStudySet") else { return false }
        if let item = existing(title) {
            open(item, in: seam)
            return true
        }
        let (set, files) = args.contains("-NibStudySetEmpty") ? (StudySet(), [:]) : StudySetsDebug.sample(title)
        await createStudySet(in: "", title: title, set: set, files: files, seam: seam, open: true)
        return true
        #else
        return false
        #endif
    }
}

#if DEBUG
@MainActor enum StudySetsDebug {
    /// Spanish vocabulary: typed cards, one handwritten front, one card made from notes, and a mix of
    /// progress so the bar shows all three states.
    static func sample(_ title: String) -> (StudySet, [String: Data]) {
        let pairs: [(String, String)] = title.lowercased().contains("bio")
            ? [("Mitochondrion", "Makes ATP for the cell"), ("Ribosome", "Builds proteins from mRNA"),
               ("Nucleus", "Holds the DNA"), ("Chloroplast", "Photosynthesis in plant cells"), ("Golgi apparatus", "Packs and ships proteins")]
            : [("hablar", "to speak"), ("comer", "to eat"), ("vivir", "to live"), ("la biblioteca", "the library"),
               ("el cuaderno", "the notebook"), ("aprender", "to learn")]
        var cards = pairs.map { StudyCard(front: CardSide(text: $0.0), back: CardSide(text: $0.1)) }
        var files: [String: Data] = [:]
        // A handwritten front. `-NibStudySetLegacyInk`: stored in the older PencilKit form (`.pkdrawing`).
        let legacy = ProcessInfo.processInfo.arguments.contains("-NibStudySetLegacyInk") ? LegacyInkFixtures.cardInk() : nil
        let ink = legacy?.data ?? CardInk.encode(handwriting())
        let path = legacy?.path ?? CardInk.path(for: ink)
        files[path] = ink
        cards.insert(StudyCard(front: CardSide(ink: path), back: CardSide(text: "to write (escribir)"),
                               source: CardSource(notebookID: "debug", pageID: PageID("debug"), title: "Biology", pageNumber: 1)), at: 2)
        let s = StudyScheduler()
        let now = Date()
        cards[0].review = s.review(s.review(nil, .knewIt, at: now.addingTimeInterval(-7 * 86400)), .knewIt, at: now.addingTimeInterval(-6 * 86400))
        cards[1].review = s.review(nil, .knewIt, at: now.addingTimeInterval(-2 * 86400))
        cards[3].review = s.review(nil, .stillLearning, at: now.addingTimeInterval(-86400))
        return (StudySet(cards: cards), files)
    }

    /// A few words of synthetic handwriting in card coordinates: Nib Ink ball pen strokes (card ink stores engine
    /// strokes only, `CardInk`).
    static func handwriting() -> NibDrawing {
        var strokes: [EngineStroke] = []
        let words: [(Double, Double)] = [(110, 70), (196, 96), (308, 64)]
        for (i, (x, w)) in words.enumerated() {
            let s = SyntheticInk.stroke(name: "card", duration: 0.3, jitter: 0, seed: UInt64(i + 1)) { u in
                let t = w * u
                return (x + t, 160 + sin(t / 6) * 16 + cos(t / 15) * 7)
            }
            var b = StrokeBuilder(style: StrokeStyle(tool: .ballPen, color: .inkBlack, width: 2.6, stabilization: 0))
            b.add(s.samples)
            if let e = b.finish() { strokes.append(e) }
        }
        return NibDrawing(strokes: strokes)
    }
}
#endif
