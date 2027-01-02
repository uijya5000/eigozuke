import Foundation
import SwiftUI

struct Deck: Codable, Equatable, Identifiable {
    let id: String
    var title: String
    var phrases: [Phrase]
    var news: NewsArticle? = nil
    var voice: String? = nil
    var createdAt: Date? = Date()
    var category: String? = nil
    var summary: String? = nil

    static let basic = Deck(id: "basic", title: "基本のフレーズ", phrases: Lessons.basics)

    var bundled: Bool { id == Self.basic.id }
    var tracks: [AudioTrack] {
        phrases.enumerated().map { i, phrase in
            AudioTrack(japanese: phrase.japanese, english: phrase.english, bundledIndex: bundled ? i : nil,
                       voice: voice)
        }
    }
}

struct DailyStats: Codable, Equatable {
    var date = Date()
    var seconds = 0
    var attempts = 0
    var hits = 0
    var periodic = 0
    var turns = 0
    var reactionSum: Double?
    var reactionCount: Int?

    var active: Bool { attempts > 0 || turns > 0 || seconds > 0 }
    var accuracy: String { attempts == 0 ? "—" : String(format: "%.0f%%", Double(hits) / Double(attempts) * 100) }
    var meanReaction: Double? {
        guard let reactionCount, reactionCount > 0, let reactionSum else { return nil }
        return reactionSum / Double(reactionCount)
    }

    mutating func startDayIfNeeded(_ now: Date = Date()) {
        if !Calendar.current.isDate(date, inSameDayAs: now) {
            self = DailyStats(date: now)
        }
    }
}

struct StudyData: Codable {
    var custom: [Deck] = []
    var deckID = Deck.basic.id
    var favorites: Set<String> = []
    var positions: [String: Int] = [:]
    var nextMeeting = 0
    var stats = DailyStats()
    var pending: PendingInterval?
    // Optional keys permit decoding records created by 1.0 (1).
    var history: [DailyStats]?
    var reviews: [String: PhraseReview]?

    var decks: [Deck] { [.basic] + custom }
    var deck: Deck { custom.first { $0.id == deckID && !$0.phrases.isEmpty } ?? .basic }
    var position: Int {
        let index = positions[deck.id] ?? 0
        return deck.phrases.indices.contains(index) ? index : 0
    }

    func isFavorite(_ index: Int) -> Bool { favorites.contains("\(deck.id)/\(index)") }

    mutating func toggleFavorite(_ index: Int) {
        let key = "\(deck.id)/\(index)"
        if !favorites.insert(key).inserted { favorites.remove(key) }
    }

    mutating func remove(_ id: String) {
        guard id != Deck.basic.id else { return }
        let old = custom.first { $0.id == id }
        if deckID == id { deckID = Deck.basic.id }
        custom.removeAll { $0.id == id }
        positions[id] = nil
        favorites = favorites.filter { !$0.hasPrefix(id + "/") }
        if pending?.deckID == id { pending = nil }
        if let old { forgetRemovedPhrases(from: old) }
    }

    mutating func update(_ deck: Deck) {
        guard !deck.bundled, let i = custom.firstIndex(where: { $0.id == deck.id }),
              !deck.phrases.isEmpty, deck.phrases.count == custom[i].phrases.count else { return }
        let old = custom[i]
        custom[i] = deck
        forgetRemovedPhrases(from: old)
    }

    private mutating func forgetRemovedPhrases(from old: Deck) {
        let remaining = Set((decks.flatMap(\.phrases) + Lessons.meetings.map(\.reviewPhrase)).map(\.reviewID))
        for phrase in old.phrases where !remaining.contains(phrase.reviewID) {
            reviews?[phrase.reviewID] = nil
        }
    }
}

enum Sheet: String, Identifiable {
    case settings, stats, decks, create
    var id: String { rawValue }
}

@MainActor
final class Study: ObservableObject {
    private static let key = "study.v1"
    private let store: StudyStore
    private let defaults: UserDefaults
    private var canSave = true
    private var trackingTime = false
    private var checkpoint: Task<Void, Never>?

    @Published var data: StudyData {
        didSet {
            guard canSave else { return }
            if oldValue.custom.count != data.custom.count {
                StudyReminders.updateHeadlines(data: data)
            }
            if trackingTime {
                // Frequent player ticks should not rewrite the entire library every second.
                if checkpoint == nil {
                    checkpoint = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(10))
                        if !Task.isCancelled { self?.persist() }
                    }
                }
            } else { persist() }
        }
    }
    @Published var client = AIClient.load()
    @Published var sheet: Sheet?
    @Published var notice: String?
    var deck: Deck { data.deck }

    init(store: StudyStore = StudyStore(), defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        data = StudyData()
        do {
            if let stored = try store.load(legacy: defaults.data(forKey: Self.key)) {
                data = stored
                data.startDayIfNeeded()
                persist()
            }
        } catch {
            // Never overwrite an unreadable or temporarily protected file with an empty library.
            canSave = false
            notice = "教材を読み込めません。元のデータを保護するため保存を一時停止しました。端末をロック解除して再起動してください。"
        }
    }

    private func persist() {
        guard canSave else { return }
        checkpoint?.cancel()
        checkpoint = nil
        do {
            try store.save(data)
            if defaults.object(forKey: Self.key) != nil {
                defaults.removeObject(forKey: Self.key)
            }
        } catch {
            notice = "学習記録を保存できません。端末の空き容量を確認してください。"
        }
    }

    func refreshVoice(_ audio: AudioEngine) {
        audio.speech = { [weak self] text, voice in
            guard let client = self?.client else { throw SetupError() }
            return try await client.speak(text, voice: voice ?? "coral")
        }
    }

    func select(_ id: String, audio: AudioEngine) {
        data.deckID = id
        audio.load(deck.tracks, at: data.position)
    }

    func record(correct: Bool, periodic: Bool, phrase: Phrase? = nil, reaction: Double? = nil,
                duration: Double? = nil, pauses: Int? = nil) {
        let firstMistake = !correct && phrase != nil && data.reviews?.values.contains { item in
            guard let last = item.lastMistake else { return false }
            return Calendar.current.isDateInToday(last)
        } != true
        data.register(correct: correct, periodic: periodic, phrase: phrase, reaction: reaction,
                      duration: duration, pauses: pauses)
        if firstMistake { StudyReminders.scheduleMistakeReview(data: data) }
    }

    func recordTime(_ seconds: Int) {
        trackingTime = true
        defer { trackingTime = false }
        data.recordTime(seconds)
    }

    func flushTime() {
        if checkpoint != nil { persist() }
    }

    func recordTurn() {
        data.startDayIfNeeded()
        data.stats.turns += 1
    }
}

struct SetupError: LocalizedError {
    var errorDescription: String? { "設定でAIサーバーに接続してください。" }
}

enum Level: String, CaseIterable, Identifiable {
    case easy, standard, advanced
    var id: String { rawValue }
    var label: String {
        switch self {
        case .easy: return "初級"
        case .standard: return "中級"
        case .advanced: return "上級"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    static func clock(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Swift.max(0, Int(seconds)) : 0
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    static func number(_ n: Int) -> String { String(format: "%02d", n) }
}
