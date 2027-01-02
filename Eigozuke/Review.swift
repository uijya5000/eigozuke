import Foundation

struct StudyStore {
    var directory = URL.applicationSupportDirectory.appending(path: "Learning", directoryHint: .isDirectory)
    private var file: URL { directory.appending(path: "study.json") }

    func load(legacy: Data?) throws -> StudyData? {
        do {
            let bytes = try Data(contentsOf: file)
            return try JSONDecoder().decode(StudyData.self, from: bytes)
        } catch CocoaError.fileReadNoSuchFile {
            guard let legacy else { return nil }
            return try JSONDecoder().decode(StudyData.self, from: legacy)
        }
    }

    func save(_ data: StudyData) throws {
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var folder = directory
        if try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        let bytes = try JSONEncoder().encode(data)
        try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension Meeting {
    var reviewPhrase: Phrase {
        Phrase(japanese: task, english: english, alternatives: alternatives, point: hint)
    }
}

struct PhraseReview: Codable, Equatable {
    var attempts = 0
    var misses = 0
    var lastAttempt: Date?
    var lastMistake: Date?
    var next: Date?
    var mastery = 0
    var reaction: Double?
    var duration: Double?
    var pauses: Int?

    // An error or a response slower than the three-second thinking window
    // returns a phrase to today's queue. Clean attempts space out later reviews.
    private static let days = [0, 1, 3, 7, 14, 30]

    mutating func register(correct: Bool, reaction: Double?, duration: Double?, pauses: Int?, now: Date) {
        attempts += 1
        lastAttempt = now
        self.reaction = reaction
        self.duration = duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.pauses = pauses.flatMap { $0 >= 0 ? $0 : nil }
        if !correct {
            misses += 1
            lastMistake = now
        }
        if !correct || (reaction ?? 0) > 3 {
            mastery = 0
            next = now
        } else if next == nil || (next ?? now) <= now {
            mastery = min(max(mastery, 0) + 1, Self.days.count - 1)
            next = Calendar.current.date(byAdding: .day, value: Self.days[mastery],
                                         to: Calendar.current.startOfDay(for: now))
        }
    }
}

struct ReviewItem: Identifiable {
    var id: String { phrase.reviewID }
    let phrase: Phrase
    let record: PhraseReview
    let deck: Deck?
    let index: Int
    let meeting: Meeting?
}

extension StudyData {
    mutating func startDayIfNeeded(_ now: Date = Date()) {
        guard !Calendar.current.isDate(stats.date, inSameDayAs: now) else { return }
        if stats.active {
            if history == nil { history = [] }
            history?.append(stats)
        }
        stats.startDayIfNeeded(now)
    }

    mutating func recordTime(_ seconds: Int, now: Date = Date()) {
        guard seconds > 0 else { return }
        startDayIfNeeded(now)
        stats.seconds += seconds
    }

    mutating func register(correct: Bool, periodic: Bool, phrase: Phrase? = nil,
                           reaction: Double? = nil, duration: Double? = nil, pauses: Int? = nil,
                           now: Date = Date()) {
        startDayIfNeeded(now)
        stats.attempts += 1
        if correct {
            stats.hits += 1
            if periodic { stats.periodic += 1 }
        }
        let measured = reaction.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if let measured {
            stats.reactionSum = (stats.reactionSum ?? 0) + measured
            stats.reactionCount = (stats.reactionCount ?? 0) + 1
        }
        guard let phrase else { return }
        var record = reviews?[phrase.reviewID] ?? PhraseReview()
        record.register(correct: correct, reaction: measured, duration: duration, pauses: pauses, now: now)
        if reviews == nil { reviews = [:] }
        reviews?[phrase.reviewID] = record
    }

    var total: DailyStats {
        (history ?? []).reduce(into: stats) { sum, day in
            sum.seconds += day.seconds
            sum.attempts += day.attempts
            sum.hits += day.hits
            sum.periodic += day.periodic
            sum.turns += day.turns
            sum.reactionCount = (sum.reactionCount ?? 0) + (day.reactionCount ?? 0)
            sum.reactionSum = (sum.reactionSum ?? 0) + (day.reactionSum ?? 0)
        }
    }

    func streak(now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let days = Set(((history ?? []) + [stats]).filter(\.active).map { calendar.startOfDay(for: $0.date) })
        var date = calendar.startOfDay(for: now)
        if !days.contains(date), let yesterday = calendar.date(byAdding: .day, value: -1, to: date) {
            date = yesterday
        }
        var count = 0
        while days.contains(date) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }

    func reviewDue(_ phrase: Phrase, now: Date = Date()) -> Bool {
        guard let date = reviews?[phrase.reviewID]?.next else { return false }
        return date <= now
    }

    func reviewPriority(_ phrase: Phrase, now: Date = Date()) -> Double {
        guard let review = reviews?[phrase.reviewID], let next = review.next else { return 0 }
        guard next <= now else { return -1 }
        return 1 + now.timeIntervalSince(next) / 86_400 + Double(review.misses) + ((review.reaction ?? 0) > 3 ? 1 : 0)
    }

    func reviewIndices(in deck: Deck, now: Date = Date()) -> [Int] {
        orderedIndices(in: deck, now: now).filter { reviewDue(deck.phrases[$0], now: now) }
    }

    func orderedIndices(in deck: Deck, now: Date = Date()) -> [Int] {
        let scores = deck.phrases.map { reviewPriority($0, now: now) }
        return deck.phrases.indices.sorted { scores[$0] > scores[$1] }
    }

    func reviewItems(now: Date = Date()) -> [ReviewItem] {
        guard let reviews, !reviews.isEmpty else { return [] }
        var seen: Set<String> = []
        var items: [ReviewItem] = []
        for deck in decks {
            for (index, phrase) in deck.phrases.enumerated() {
                guard let record = reviews[phrase.reviewID], seen.insert(phrase.reviewID).inserted else { continue }
                items.append(ReviewItem(phrase: phrase, record: record, deck: deck, index: index, meeting: nil))
            }
        }
        for meeting in Lessons.meetings {
            let phrase = meeting.reviewPhrase
            guard let record = reviews[phrase.reviewID], seen.insert(phrase.reviewID).inserted else { continue }
            items.append(ReviewItem(phrase: phrase, record: record, deck: nil, index: 0, meeting: meeting))
        }
        return items.sorted { reviewPriority($0.phrase, now: now) > reviewPriority($1.phrase, now: now) }
    }
}
