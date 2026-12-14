import Foundation

// FORMAT.md section 13: a study set's cards and their review schedule, `cards/set.json`.

/// One side of a card: typed text, handwriting, an image, or any mix. Empty when all three are absent.
public struct CardSide: Codable, Sendable, Hashable {
    /// Typed text, drawn centred on the card.
    public var text: String?
    /// `cards/ink/<sha256>.nibink`: Nib's ink file (FORMAT.md section 15) in card face coordinates
    /// (`StudyCard.faceSize`), content-addressed and never modified. Sets made by older builds name
    /// `.pkdrawing` files (PencilKit data), which Nib no longer reads.
    public var ink: String?
    /// `assets/<sha256>.<ext>`: an image drawn aspect-fit under the text and the ink.
    public var image: String?
    public var extra: JSONObject

    public init(text: String? = nil, ink: String? = nil, image: String? = nil, extra: JSONObject = [:]) {
        self.text = text
        self.ink = ink
        self.image = image
        self.extra = extra
    }

    public var isEmpty: Bool {
        (text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && ink == nil && image == nil
    }

    /// The trimmed text, nil when there is none.
    public var plainText: String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    enum CodingKeys: String, KnownKeys { case text, ink, image }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        ink = try c.decodeIfPresent(String.self, forKey: .ink)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        // Both are joined to the package folder: a path that leads out of it (`..`, absolute) reads as none.
        if ink.map(ContainedPath.isRelative) == false { ink = nil }
        if image.map(ContainedPath.isRelative) == false { image = nil }
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let text, !text.isEmpty { try c.encode(text, forKey: .text) }
        try c.encodeIfPresent(ink, forKey: .ink)
        try c.encodeIfPresent(image, forKey: .image)
        try encoder.encodeUnknownFields(extra)
    }
}

/// Where a card was made from (lasso > Create Card): the notebook and page, so the card can lead back.
public struct CardSource: Codable, Sendable, Hashable {
    /// The notebook's manifest id (stable across renames and moves).
    public var notebookID: String
    public var pageID: PageID
    /// The notebook's title when the card was made, shown while the notebook cannot be found.
    public var title: String?
    /// 1-based page number when the card was made (informational; the page id decides).
    public var pageNumber: Int?
    /// The selection's bounds on that page, in page points.
    public var rect: Rect?
    public var extra: JSONObject

    public init(notebookID: String, pageID: PageID, title: String? = nil, pageNumber: Int? = nil, rect: Rect? = nil,
                extra: JSONObject = [:]) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.title = title
        self.pageNumber = pageNumber
        self.rect = rect
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case notebookID, pageID, title, pageNumber, rect }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notebookID = try c.decode(String.self, forKey: .notebookID)
        pageID = try c.decode(PageID.self, forKey: .pageID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        pageNumber = try c.decodeIfPresent(Int.self, forKey: .pageNumber)
        rect = try c.decodeIfPresent(Rect.self, forKey: .rect)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(notebookID, forKey: .notebookID)
        try c.encode(pageID, forKey: .pageID)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(pageNumber, forKey: .pageNumber)
        try c.encodeIfPresent(rect, forKey: .rect)
        try encoder.encodeUnknownFields(extra)
    }
}

/// A card's spaced repetition state (SM-2, `StudyScheduler`). Absent on a card never studied.
public struct CardReview: Codable, Sendable, Hashable {
    /// SM-2 easiness factor, at least 1.3; new cards start at 2.5.
    public var ease: Double
    /// Days until the next review after the last answer.
    public var interval: Int
    /// Answers in a row that were Knew It (SM-2's n); 0 after Still Learning.
    public var repetitions: Int
    /// How many times a card that was known became Still Learning again.
    public var lapses: Int
    /// When the card is next due (the start of a local day).
    public var due: Date
    public var lastReviewed: Date
    public var extra: JSONObject

    public init(ease: Double = StudyScheduler.startEase, interval: Int = 0, repetitions: Int = 0, lapses: Int = 0,
                due: Date, lastReviewed: Date, extra: JSONObject = [:]) {
        self.ease = ease
        self.interval = interval
        self.repetitions = repetitions
        self.lapses = lapses
        self.due = due
        self.lastReviewed = lastReviewed
        self.extra = extra
    }

    enum CodingKeys: String, KnownKeys { case ease, interval, repetitions, lapses, due, lastReviewed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ease = max(StudyScheduler.minEase, try c.decodeIfPresent(Double.self, forKey: .ease) ?? StudyScheduler.startEase)
        interval = max(0, try c.decodeIfPresent(Int.self, forKey: .interval) ?? 0)
        repetitions = max(0, try c.decodeIfPresent(Int.self, forKey: .repetitions) ?? 0)
        lapses = max(0, try c.decodeIfPresent(Int.self, forKey: .lapses) ?? 0)
        due = try c.decode(Date.self, forKey: .due)
        lastReviewed = try c.decodeIfPresent(Date.self, forKey: .lastReviewed) ?? due
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode((ease * 1000).rounded() / 1000, forKey: .ease)
        try c.encode(interval, forKey: .interval)
        try c.encode(repetitions, forKey: .repetitions)
        try c.encode(lapses, forKey: .lapses)
        try c.encode(due, forKey: .due)
        try c.encode(lastReviewed, forKey: .lastReviewed)
        try encoder.encodeUnknownFields(extra)
    }
}

public struct StudyCard: Codable, Sendable, Hashable, Identifiable {
    /// The card face's coordinate space in points (3:2). Ink is stored in it; readers scale it to fit.
    public static let faceSize = Size(w: 480, h: 320)

    public var id: String
    public var front: CardSide
    public var back: CardSide
    public var source: CardSource?
    public var review: CardReview?
    public var createdAt: Date
    public var extra: JSONObject

    public init(id: String = UUID().uuidString, front: CardSide = CardSide(), back: CardSide = CardSide(),
                source: CardSource? = nil, review: CardReview? = nil, createdAt: Date = .wholeSecondNow(),
                extra: JSONObject = [:]) {
        self.id = id
        self.front = front
        self.back = back
        self.source = source
        self.review = review
        self.createdAt = createdAt
        self.extra = extra
    }

    public enum Progress: Sendable, Hashable { case new, stillLearning, knewIt }

    /// New: never studied. Still Learning: the last answer was Still Learning. Knew It: otherwise.
    public var progress: Progress {
        guard let review else { return .new }
        return review.repetitions == 0 ? .stillLearning : .knewIt
    }

    /// Searchable text of both sides.
    public var plainText: String {
        [front.plainText, back.plainText].compactMap { $0 }.joined(separator: "\n")
    }

    /// Every package file the card refers to (ink and images).
    public var files: [String] {
        [front.ink, front.image, back.ink, back.image].compactMap { $0 }
    }

    enum CodingKeys: String, KnownKeys { case id, front, back, source, review, createdAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        front = try c.decodeIfPresent(CardSide.self, forKey: .front) ?? CardSide()
        back = try c.decodeIfPresent(CardSide.self, forKey: .back) ?? CardSide()
        source = try c.decodeIfPresent(CardSource.self, forKey: .source)
        review = try c.decodeIfPresent(CardReview.self, forKey: .review)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(front, forKey: .front)
        try c.encode(back, forKey: .back)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(review, forKey: .review)
        try c.encode(createdAt, forKey: .createdAt)
        try encoder.encodeUnknownFields(extra)
    }
}

extension Date {
    /// Now, to the whole second: what the file keeps (NibJSON writes whole seconds), so a value made
    /// in memory equals the one read back.
    public static func wholeSecondNow() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }
}

/// Which side a study session shows first.
public enum StudyStartSide: OpenStringEnum {
    case front, back
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "front": self = .front
        case "back": self = .back
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .front: "front"
        case .back: "back"
        case .other(let s): s
        }
    }
}

/// `cards/set.json` (format `nib.studyset`).
public struct StudySet: Codable, Sendable, Hashable {
    public static let formatName = "nib.studyset"
    public static let currentVersion = 0
    public static let path = "\(DocumentKind.studySetFolder)/set.json"
    public static let previousPath = "\(DocumentKind.studySetFolder)/set.prev.json"
    public static let inkFolder = "\(DocumentKind.studySetFolder)/ink"

    public var format: String
    public var formatVersion: Int
    public var minReaderFormatVersion: Int
    public var cards: [StudyCard]
    /// Study options: which side comes first and whether the order is shuffled.
    public var startWith: StudyStartSide
    public var shuffle: Bool
    public var extra: JSONObject

    public init(cards: [StudyCard] = [], startWith: StudyStartSide = .front, shuffle: Bool = false, extra: JSONObject = [:]) {
        format = Self.formatName
        formatVersion = Self.currentVersion
        minReaderFormatVersion = 0
        self.cards = cards
        self.startWith = startWith
        self.shuffle = shuffle
        self.extra = extra
    }

    public func access(readerVersion: Int = StudySet.currentVersion) -> FormatAccess {
        FormatGate.access(format: format, expected: Self.formatName, minReader: minReaderFormatVersion,
                          supported: readerVersion)
    }

    public func card(_ id: String) -> StudyCard? { cards.first { $0.id == id } }

    /// Plain text of every card, one card per paragraph (search, export, older readers).
    public var plainText: String { cards.map(\.plainText).filter { !$0.isEmpty }.joined(separator: "\n\n") }

    /// Cards due at `now` (studied before, due date reached), soonest first.
    public func due(at now: Date) -> [StudyCard] {
        cards.filter { ($0.review?.due ?? .distantFuture) <= now }.sorted { $0.review!.due < $1.review!.due }
    }

    public var newCards: [StudyCard] { cards.filter { $0.review == nil } }

    /// The next due date after `now` among studied cards, if any.
    public func nextDue(after now: Date) -> Date? {
        cards.compactMap(\.review?.due).filter { $0 > now }.min()
    }

    public func count(_ p: StudyCard.Progress) -> Int { cards.filter { $0.progress == p }.count }

    enum CodingKeys: String, KnownKeys { case format, formatVersion, minReaderFormatVersion, cards, startWith, shuffle }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        minReaderFormatVersion = try c.decodeIfPresent(Int.self, forKey: .minReaderFormatVersion) ?? 0
        cards = try c.decodeIfPresent([StudyCard].self, forKey: .cards) ?? []
        startWith = try c.decodeIfPresent(StudyStartSide.self, forKey: .startWith) ?? .front
        shuffle = try c.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        extra = try decoder.unknownFields(known: CodingKeys.names)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(minReaderFormatVersion, forKey: .minReaderFormatVersion)
        try c.encode(cards, forKey: .cards)
        if startWith != .front { try c.encode(startWith, forKey: .startWith) }
        if shuffle { try c.encode(shuffle, forKey: .shuffle) }
        try encoder.encodeUnknownFields(extra)
    }
}

// MARK: Merge

extension StudySet {
    /// Three-way merge for a `set.json` another writer changed since we read it (FORMAT.md section 13).
    /// `base` is what we read, `ours` what we want to write, `theirs` what is on disk now.
    ///
    /// Per card: a card only one side changed takes that side's version; a card both changed takes
    /// ours, except its `review`, where the later `lastReviewed` wins (so studying on two devices
    /// keeps the newest answer). A card we deleted stays deleted unless they changed it; a card they
    /// deleted stays deleted unless we changed it. New cards of both sides are kept. Order: ours,
    /// with their new cards inserted after the card that precedes them on their side.
    public static func merge(base: StudySet, ours: StudySet, theirs: StudySet) -> StudySet {
        let baseByID = Dictionary(base.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let theirsByID = Dictionary(theirs.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oursIDs = Set(ours.cards.map(\.id))

        var out: [StudyCard] = []
        for card in ours.cards {
            let b = baseByID[card.id]
            guard let t = theirsByID[card.id] else {
                // Gone on their side: keep it only if it is new or we changed it.
                if b == nil || b != card { out.append(card) }
                continue
            }
            let oursChanged = b == nil || card != b
            let theirsChanged = b == nil || t != b
            if !oursChanged { out.append(t) } else if !theirsChanged { out.append(card) } else {
                out.append(merged(ours: card, theirs: t, base: b))
            }
        }
        // Their cards that we do not have: new on their side, or deleted by us.
        var position: [String: Int] = [:]
        for (i, c) in out.enumerated() { position[c.id] = i }
        var previous: String?
        for card in theirs.cards {
            defer { previous = card.id }
            if oursIDs.contains(card.id) { continue }
            if let b = baseByID[card.id], b == card { continue } // we deleted it, they did not touch it
            let at = previous.flatMap { position[$0] }.map { $0 + 1 } ?? out.count
            out.insert(card, at: min(at, out.count))
            position = [:]
            for (i, c) in out.enumerated() { position[c.id] = i }
        }
        var result = ours
        result.cards = out
        // Options: ours if we changed them, else theirs.
        if ours.startWith == base.startWith { result.startWith = theirs.startWith }
        if ours.shuffle == base.shuffle { result.shuffle = theirs.shuffle }
        for (k, v) in theirs.extra where result.extra[k] == nil { result.extra[k] = v }
        return result
    }

    /// Both sides changed one card (or both added the same id): ours, with the newer review.
    private static func merged(ours: StudyCard, theirs: StudyCard, base: StudyCard?) -> StudyCard {
        if ours == theirs { return ours }
        var out = ours
        if base != nil, ours.front == base?.front, ours.back == base?.back, ours.source == base?.source {
            // We only studied it: their content edits survive.
            out.front = theirs.front
            out.back = theirs.back
            out.source = theirs.source
        }
        switch (ours.review, theirs.review) {
        case (nil, let t?): out.review = t
        case (let o?, let t?) where t.lastReviewed > o.lastReviewed: out.review = t
        default: break
        }
        return out
    }
}

// MARK: Scheduling

/// SM-2 (Wozniak, 1990) with two answers: Knew It and Still Learning. Knew It is SM-2 quality 4
/// (easiness unchanged), Still Learning is quality 2 (easiness down 0.32, repetitions back to 0).
/// Intervals: 1 day, then 6, then the last interval times the easiness. Due dates are the start of a
/// local day, so a card answered at night is due the whole of its day.
public struct StudyScheduler: Sendable {
    public static let startEase = 2.5
    public static let minEase = 1.3

    public enum Answer: Sendable, Hashable { case knewIt, stillLearning }

    public var calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    /// SM-2 quality of an answer.
    static func quality(_ a: Answer) -> Int { a == .knewIt ? 4 : 2 }

    /// SM-2's easiness update: EF' = EF + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)), at least 1.3.
    static func ease(_ ef: Double, quality q: Int) -> Double {
        let d = Double(5 - q)
        return max(minEase, ef + (0.1 - d * (0.08 + d * 0.02)))
    }

    /// The card's state after an answer at `now`. `lowersEase` is false for a repeated Still
    /// Learning on the same card within one session, so a hard card loses easiness once per session.
    public func review(_ state: CardReview?, _ answer: Answer, at now: Date, lowersEase: Bool = true) -> CardReview {
        var s = state ?? CardReview(due: now, lastReviewed: now)
        let q = Self.quality(answer)
        switch answer {
        case .knewIt:
            s.repetitions += 1
            switch s.repetitions {
            case 1: s.interval = 1
            case 2: s.interval = 6
            default: s.interval = max(s.interval + 1, Int((Double(s.interval) * s.ease).rounded()))
            }
            s.ease = Self.ease(s.ease, quality: q)
        case .stillLearning:
            if state != nil, s.repetitions > 0 { s.lapses += 1 }
            s.repetitions = 0
            // Due again today: it comes back in this session and stays due until known.
            s.interval = 0
            if lowersEase { s.ease = Self.ease(s.ease, quality: q) }
        }
        s.lastReviewed = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let today = calendar.startOfDay(for: now)
        s.due = calendar.date(byAdding: .day, value: s.interval, to: today) ?? today
        return s
    }
}

/// One study session's queue (pure, so it is tested on the host): which card is up, answers, and
/// the counts for the finish screen. Still Learning puts a card back at the end of the queue until
/// it is known.
public struct StudySessionQueue: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        /// Due cards and new cards (Smart Learn).
        case due
        /// Every card in the set (Practice All).
        case all
    }

    public private(set) var queue: [String]
    public private(set) var total: Int
    public private(set) var knewIt: Set<String> = []
    public private(set) var stillLearning: Set<String> = []
    /// Answers given, for "Card n of m".
    public private(set) var answered = 0

    public init(_ set: StudySet, mode: Mode, now: Date, shuffle: Bool? = nil, seed: UInt64? = nil) {
        var ids: [String]
        switch mode {
        case .all: ids = set.cards.filter { !($0.front.isEmpty && $0.back.isEmpty) }.map(\.id)
        case .due:
            ids = set.due(at: now).map(\.id) + set.newCards.filter { !($0.front.isEmpty && $0.back.isEmpty) }.map(\.id)
        }
        if shuffle ?? set.shuffle {
            var rng = SplitMix(seed: seed ?? UInt64(now.timeIntervalSince1970 * 1000))
            ids.shuffle(using: &rng)
        }
        queue = ids
        total = ids.count
    }

    public var current: String? { queue.first }
    public var isFinished: Bool { queue.isEmpty }
    /// Cards known so far out of the session's cards (the progress bar).
    public var progress: Double { total == 0 ? 1 : Double(knewIt.count) / Double(total) }
    public var remaining: Int { queue.count }

    /// Answers the current card. Returns whether this answer may lower the card's easiness (the first
    /// Still Learning of the card in this session).
    @discardableResult
    public mutating func answer(_ a: StudyScheduler.Answer) -> Bool {
        guard let id = queue.first else { return false }
        queue.removeFirst()
        answered += 1
        switch a {
        case .knewIt:
            knewIt.insert(id)
            return true
        case .stillLearning:
            let first = !stillLearning.contains(id)
            stillLearning.insert(id)
            queue.append(id)
            return first
        }
    }
}

/// Small seeded generator so a shuffle can be repeated in tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
