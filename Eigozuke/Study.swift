import Foundation
import SwiftUI

struct Deck: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let phrases: [Phrase]

    static let basic = Deck(id: "basic", title: "基本のフレーズ", phrases: Lessons.basics)

    var bundled: Bool { id == Self.basic.id }
    var tracks: [AudioTrack] {
        phrases.enumerated().map { i, phrase in
            AudioTrack(japanese: phrase.japanese, english: phrase.english, bundledIndex: bundled ? i : nil)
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
        if deckID == id { deckID = Deck.basic.id }
        custom.removeAll { $0.id == id }
        positions[id] = nil
        favorites = favorites.filter { !$0.hasPrefix(id + "/") }
    }
}

enum Sheet: String, Identifiable {
    case settings, stats, decks, create
    var id: String { rawValue }
}

@MainActor
final class Study: ObservableObject {
    private static let key = "study.v1"
    @Published var data: StudyData {
        didSet {
            if let encoded = try? JSONEncoder().encode(data) {
                UserDefaults.standard.set(encoded, forKey: Self.key)
            }
        }
    }
    @Published var client = AIClient.load()
    @Published var sheet: Sheet?
    @Published var notice: String?
    var deck: Deck { data.deck }

    init() {
        let bytes = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        data = (try? JSONDecoder().decode(StudyData.self, from: bytes)) ?? StudyData()
        data.stats.startDayIfNeeded()
    }

    func refreshVoice(_ audio: AudioEngine) {
        audio.speech = { [weak self] text in
            guard let client = self?.client else { throw SetupError() }
            return try await client.speak(text)
        }
    }

    func select(_ id: String, audio: AudioEngine) {
        data.deckID = id
        audio.load(deck.tracks, at: data.position)
    }

    func record(correct: Bool, periodic: Bool) {
        data.stats.startDayIfNeeded()
        data.stats.attempts += 1
        if correct {
            data.stats.hits += 1
            if periodic { data.stats.periodic += 1 }
        }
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
