import AVFoundation
import CryptoKit
import XCTest
@testable import Eigozuke

final class ImmersionTests: XCTestCase {
    func testVoiceCommandsMustStandAlone() {
        for text in ["止めて", "終了。", "STOP!", "とめて", "ストップ"] {
            XCTAssertEqual(LessonAction(speech: text), .stop)
        }
        let commands: [(String, LessonAction)] = [
            ("一時停止", .pause), ("再開", .resume), ("もう一度", .replay), ("ゆっくり話して", .slower),
            ("ヒント", .hint), ("答えを教えて", .answer), ("次の問題", .next),
            ("Next.", .next), ("Repeat!", .replay)
        ]
        for (phrase, expected) in commands { XCTAssertEqual(LessonAction(speech: phrase), expected) }
        XCTAssertNil(LessonAction(speech: "Could you repeat that?"))
        XCTAssertNil(LessonAction(speech: "The next stop is Tokyo."))
        XCTAssertNil(LessonAction(speech: "もう一度言ってもらえますか？"))
    }

    func testAttemptsAreIdempotentAndSilenceIsNotAnAnswer() {
        var progress = LessonProgress(goal: 3, missLimit: 2)
        let id = UUID()
        XCTAssertTrue(progress.register(false, turn: id))
        XCTAssertFalse(progress.register(true, turn: id))
        progress.register(nil, turn: UUID())
        XCTAssertEqual(progress.correct, 0)
        XCTAssertEqual(progress.attempts, 1)
        for i in 1...3 {
            progress.register(true, turn: UUID())
            XCTAssertEqual(progress.correct, i)
            XCTAssertEqual(progress.completed, i == 3)
        }
        progress.wait(after: Date(), delay: 30)
        XCTAssertNil(progress.due)
    }

    func testAllIntervalsBeginAfterFeedbackAndFreezeWhilePaused() {
        let end = Date(timeIntervalSince1970: 100)
        var settings = LessonSettings()
        for seconds in [10, 30, 60, 180, 300, 600, 900, 1800] {
            var progress = LessonProgress(goal: 0, missLimit: 3)
            progress.register(true, turn: UUID())
            XCTAssertFalse(progress.completed)
            settings.interval = seconds
            progress.wait(after: end, delay: settings.delay())
            XCTAssertEqual(progress.due, end.addingTimeInterval(Double(seconds)))
            progress.pause(at: end.addingTimeInterval(2))
            XCTAssertNil(progress.due)
            progress.resume(at: end.addingTimeInterval(12))
            XCTAssertEqual(progress.due, end.addingTimeInterval(Double(seconds + 10)))
        }
        settings.interval = 0
        for _ in 0..<100 { XCTAssertTrue(LessonSettings.intervals.contains(settings.delay())) }
    }

    @MainActor
    func testShuffleVisitsTheEntireDeckAndRestoresSeekPosition() async {
        let audio = AudioEngine()
        let tracks = Deck.basic.tracks
        audio.load(tracks, restore: false)
        audio.shuffle = true
        var visited = Set<Int>()
        for _ in tracks {
            visited.insert(audio.index)
            audio.next()
        }
        XCTAssertEqual(visited.count, tracks.count)
        XCTAssertEqual(audio.index, 0)
        audio.seek(to: 1.9)
        audio.load(tracks)
        XCTAssertEqual(audio.elapsed, 1.9, accuracy: 0.001)
        audio.seek(to: 0)
        audio.stop()
    }

    @MainActor
    func testDownloadedSpeechSurvivesNewLibraryAndNoNetwork() async throws {
        let source = AudioLibrary()
        var count = 0
        let track = AudioTrack(japanese: "テスト", english: "An offline example", voice: "alloy")
        source.removeOffline([track], keeping: [])
        defer { source.removeOffline([track], keeping: []) }
        let input = try XCTUnwrap(Bundle.main.url(forResource: "delay-reply", withExtension: "m4a"))
        let audio = try Data(contentsOf: input)
        source.speech = { _, voice in
            count += 1
            XCTAssertEqual(voice, "alloy")
            return audio
        }
        try await source.saveOffline([track, track], regenerate: false)
        XCTAssertEqual(count, 2)
        let offline = AudioLibrary()
        XCTAssertTrue(offline.hasOffline([track]))
        let deck = try await offline.deck(for: [track, track])
        XCTAssertEqual(deck.cues.count, 2)
        for cue in deck.cues {
            XCTAssertEqual(cue.answer - cue.gap, 3, accuracy: 0.001)
            XCTAssertTrue(cue.repeatStart > cue.answer)
        }
        source.removeOffline([track], keeping: [track])
        XCTAssertTrue(offline.hasOffline([track]))
        try await source.saveOffline([track], regenerate: true)
        XCTAssertEqual(count, 4)
        source.removeOffline([track], keeping: [])
        XCTAssertFalse(offline.hasOffline([track]))
    }

    @MainActor
    func testExistingDownloadsMigrateWithoutAnotherTTSRequest() async throws {
        let library = AudioLibrary()
        let old = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let track = AudioTrack(japanese: "音声の移行", english: "Migrate the saved lesson.")
        defer {
            try? FileManager.default.removeItem(at: old)
            library.removeOffline([track], keeping: [])
        }
        let file = try XCTUnwrap(Bundle.main.url(forResource: "approval-example", withExtension: "m4a"))
        let sample = try Data(contentsOf: file)
        for text in [track.japanese, track.english] {
            let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            try sample.write(to: old.appending(path: digest + ".mp3"))
        }
        try library.migrate([track], from: old)
        XCTAssertTrue(library.hasOffline([track]))
        XCTAssertFalse(library.hasOffline([AudioTrack(japanese: track.japanese, english: track.english, voice: "nova")]))
        let data = try await library.speechData(track.english, voice: "coral", ephemeral: false)
        XCTAssertEqual(sample, data)
    }

    func testWidgetConfigurationAndRotation() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool, true)
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription"))
        let date = Date(timeIntervalSince1970: 1_680_000_000)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: date)!
        XCTAssertNotEqual(StudyWidgetData.phrase(on: date), StudyWidgetData.phrase(on: tomorrow))
    }
}
