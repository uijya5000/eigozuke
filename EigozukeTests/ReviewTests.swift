import XCTest
import UserNotifications
@testable import Eigozuke

final class ReviewTests: XCTestCase {
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
    private let phrase = Phrase(japanese: "午後から空いています。", english: "I'm free this afternoon.",
                                alternatives: [], point: "free", vocabulary: "free　暇な")

    private func after(_ days: Int, from date: Date) throws -> Date {
        try XCTUnwrap(Calendar.current.date(byAdding: .day, value: days, to: date))
    }

    func testMigratesV1WithoutLosingSelectedLessonOrFavorites() throws {
        let legacy = Data("""
        {"custom":[{"id":"a","title":"旧教材","phrases":[
            {"japanese":"出発します。","english":"I'm leaving.","alternatives":[],"point":"leave"}]}],
         "deckID":"a","favorites":["a/0"],"positions":{"a":0},"nextMeeting":3,
         "stats":{"date":0,"seconds":360,"attempts":8,"hits":5,"periodic":2,"turns":6}}
        """.utf8)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = StudyStore(directory: folder)
        var data = try XCTUnwrap(store.load(legacy: legacy))
        XCTAssertEqual(data.deck.title, "旧教材")
        XCTAssertNil(data.deck.createdAt)
        XCTAssertNil(data.deck.phrases.first?.vocabulary)
        XCTAssertTrue(data.isFavorite(0))
        XCTAssertEqual(data.total.hits, 5)
        data.startDayIfNeeded(day)
        data.register(correct: false, periodic: false, phrase: data.deck.phrases[0], now: day)
        try store.save(data)
        let restored = try XCTUnwrap(store.load(legacy: legacy))
        XCTAssertTrue(restored.isFavorite(0))
        XCTAssertEqual(restored.total.attempts, 9)
        XCTAssertEqual(restored.nextMeeting, 3)
        XCTAssertEqual(restored.stats.attempts, 1)
        XCTAssertEqual(restored.reviewIndices(in: restored.deck, now: day), [0])
        let file = folder.appending(path: "study.json")
        try Data("invalid".utf8).write(to: file)
        XCTAssertThrowsError(try store.load(legacy: legacy))
    }

    func testSpacedReviewAndSlowAnswerReset() throws {
        var data = StudyData()
        var now = day
        for spacing in [1, 3, 7, 14, 30, 30] {
            data.register(correct: true, periodic: true, phrase: phrase, reaction: 1, now: now)
            let due = try after(spacing, from: now)
            XCTAssertFalse(data.reviewDue(phrase, now: due.addingTimeInterval(-1)))
            XCTAssertTrue(data.reviewDue(phrase, now: due))
            now = due
        }
        data.register(correct: true, periodic: false, phrase: phrase, reaction: 3.8,
                      duration: 2.3, pauses: 2, now: now)
        XCTAssertTrue(data.reviewDue(phrase, now: now))
        let record = try XCTUnwrap(data.reviews?[phrase.reviewID])
        XCTAssertEqual(record.duration, 2.3)
        XCTAssertEqual(record.pauses, 2)
        XCTAssertEqual(record.misses, 0)
        data.register(correct: true, periodic: false, phrase: phrase, reaction: 1.2, now: now)
        XCTAssertEqual(data.reviews?[phrase.reviewID]?.next, try after(1, from: now))
        data.register(correct: true, periodic: false, phrase: phrase, reaction: 1, now: now)
        XCTAssertEqual(data.reviews?[phrase.reviewID]?.next, try after(1, from: now))
    }

    func testWrongAnswersAndSlowRepliesPrecedeNewAndMastered() {
        let deck = Deck.basic
        var data = StudyData()
        data.register(correct: true, periodic: false, phrase: deck.phrases[0], reaction: 1, now: day)
        data.register(correct: true, periodic: false, phrase: deck.phrases[5], reaction: 4, now: day)
        data.register(correct: false, periodic: true, phrase: deck.phrases[4], now: day)
        data.register(correct: false, periodic: true, phrase: deck.phrases[4], now: day)
        XCTAssertEqual(data.reviewIndices(in: deck, now: day), [4, 5])
        XCTAssertEqual(data.orderedIndices(in: deck, now: day), [4, 5, 1, 2, 3, 6, 7, 8, 9, 0])
        XCTAssertEqual(data.stats.meanReaction, 2.5)
        XCTAssertEqual(data.stats.accuracy, "50%")
        XCTAssertEqual(data.stats.periodic, 0)
        XCTAssertEqual(data.reviews?[deck.phrases[4].reviewID]?.misses, 2)
    }

    func testCumulativeResultsAndStreakUseLocalDays() throws {
        var data = StudyData()
        XCTAssertEqual(data.total.accuracy, "—")
        data.register(correct: false, periodic: false, phrase: phrase, reaction: .nan, now: day)
        XCTAssertNil(data.stats.meanReaction)
        let tomorrow = try after(1, from: day)
        data.register(correct: true, periodic: true, phrase: phrase, reaction: 2, now: tomorrow)
        data.recordTime(55, now: tomorrow)
        XCTAssertEqual(data.streak(now: tomorrow), 2)
        let later = try after(3, from: day)
        data.startDayIfNeeded(later)
        XCTAssertEqual(data.streak(now: later), 0)
        XCTAssertEqual(data.total.seconds, 55)
        XCTAssertEqual(data.total.meanReaction, 2)
        XCTAssertEqual(data.total.periodic, 1)
        XCTAssertEqual(data.total.attempts, 2)
        XCTAssertEqual(data.total.accuracy, "50%")
        XCTAssertNoThrow(try JSONEncoder().encode(data))
    }

    func testVoiceChangeRetainsHistoryAndDeletionForgetsOrphans() {
        var first = Deck(id: "1", title: "A", phrases: [Lessons.basics[0], phrase])
        let second = Deck(id: "2", title: "B", phrases: [phrase])
        var data = StudyData(custom: [first, second], deckID: first.id)
        data.toggleFavorite(1)
        data.positions[first.id] = 1
        data.register(correct: false, periodic: false, phrase: phrase)
        first.voice = "nova"
        data.update(first)
        XCTAssertEqual(data.deck.tracks.last?.voice, "nova")
        XCTAssertTrue(data.isFavorite(1))
        XCTAssertEqual(data.position, 1)
        XCTAssertEqual(data.reviewItems().count, 1)
        data.remove(first.id)
        XCTAssertEqual(data.reviews?[phrase.reviewID]?.misses, 1)
        data.remove(second.id)
        XCTAssertNil(data.reviews?[phrase.reviewID])
        XCTAssertEqual(data.stats.attempts, 1)
    }

    @MainActor
    func testTimerWritesOnPauseAndBeforeOtherProgressChanges() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let directory = URL.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = StudyStore(directory: directory)
        let study = Study(store: store, defaults: defaults)
        study.recordTime(2)
        study.recordTime(3)
        XCTAssertEqual(study.data.stats.seconds, 5)
        XCTAssertNil(try store.load(legacy: nil))
        study.flushTime()
        XCTAssertEqual(try store.load(legacy: nil)?.stats.seconds, 5)
        study.recordTime(10)
        study.recordTurn()
        XCTAssertEqual(try store.load(legacy: nil)?.stats.seconds, 15)
        XCTAssertEqual(try store.load(legacy: nil)?.stats.turns, 1)
    }

    @MainActor
    func testNewsReminderRequiresConsentAndChecksFreshnessAtDelivery() async throws {
        var plan = ReminderSettings(kinds: [.news])
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let article = NewsArticle(id: "article", title: "公開見出し", source: "日刊テスト",
                                  publishedAt: formatter.string(from: day.addingTimeInterval(-1800)),
                                  fetchedAt: formatter.string(from: day),
                                  url: "https://news.example.org/1", topic: "検索語")
        var deck = Deck(id: "example", title: "私的な教材", phrases: [phrase])
        deck.news = article
        var data = StudyData(custom: [deck])
        let hidden = StudyReminders.requests(plan, data: data, now: day)
        XCTAssertFalse(hidden.contains { $0.content.body.contains(article.title) })
        plan.includeHeadline = true
        let visible = StudyReminders.requests(plan, data: data, now: day)
        let headline = try XCTUnwrap(visible.first)
        XCTAssertTrue(headline.content.body.contains(article.title))
        XCTAssertTrue(headline.content.body.contains(article.source))
        XCTAssertFalse(headline.content.body.contains(article.topic))
        XCTAssertFalse(visible.dropFirst().contains { $0.content.body.contains(article.title) })
        data.remove(deck.id)
        let removed = StudyReminders.requests(plan, data: data, now: day)
        XCTAssertFalse(removed.contains { $0.content.body.contains(article.title) })
    }

    @MainActor
    func testDailyRemindersRespectOptInAndProtectPrivateText() async throws {
        var data = StudyData()
        let plan = ReminderSettings(kinds: Set(ReminderKind.allCases))
        XCTAssertTrue(StudyReminders.requests(ReminderSettings(), data: data, now: day).isEmpty)
        data.register(correct: false, periodic: true, phrase: phrase, now: day)
        let requests = StudyReminders.requests(plan, data: data, now: day)
        XCTAssertLessThanOrEqual(requests.count, 35)
        XCTAssertEqual(Set(requests.map(\.identifier)).count, requests.count)
        let mistakes = requests.filter { $0.content.title == ReminderKind.mistake.rawValue }
        XCTAssertEqual(mistakes.count, 1)
        let reminder = try XCTUnwrap(mistakes.first?.trigger as? UNCalendarNotificationTrigger)
        let expected = try after(1, from: day)
        XCTAssertEqual(reminder.dateComponents.day, Calendar.current.component(.day, from: expected))
        XCTAssertTrue(requests.allSatisfy { $0.identifier.hasPrefix("daily-study-")
            && !$0.content.body.contains(phrase.japanese) && !$0.content.body.contains(phrase.english) })
    }
}
