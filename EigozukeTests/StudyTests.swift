import AVFoundation
import MediaPlayer
import XCTest
@testable import Eigozuke

final class StudyTests: XCTestCase {
    func testBasicTracksAndCueAlignment() throws {
        let tracks = Deck.basic.tracks
        XCTAssertEqual(tracks.count, 10)
        XCTAssertEqual(tracks.count, Lessons.cues.count)
        XCTAssertEqual(tracks.map(\.english), Lessons.basics.map(\.english))
        XCTAssertEqual(tracks.map(\.japanese), Lessons.basics.map(\.japanese))
        XCTAssertEqual(tracks.first?.japanese, "念のため確認ですが")
        XCTAssertEqual(tracks.last?.english, "I'll get back to you later.")

        var end = 0.0
        for (index, track) in tracks.enumerated() {
            XCTAssertEqual(track.bundledIndex, index)
            let cue = try XCTUnwrap(track.bundledCue)
            XCTAssertEqual(cue.start, end, accuracy: 0.0001)
            XCTAssertGreaterThan(cue.gap, 0)
            XCTAssertEqual(cue.answer - cue.gap, 3, accuracy: 0.0001)
            XCTAssertLessThan(cue.answer, cue.repeatStart)
            XCTAssertLessThan(cue.repeatStart, cue.duration)
            end = cue.end
        }
        XCTAssertEqual(end, 99.014, accuracy: 0.001)
        let custom = Deck(id: "practice", title: "練習", phrases: Lessons.basics)
        XCTAssertTrue(custom.tracks.allSatisfy { $0.bundledCue == nil })
    }

    func testBundledRecordingsInHostApp() async throws {
        func duration(_ name: String) async throws -> Double {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "m4a"), name)
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertFalse(tracks.isEmpty, name)
            let time = try await asset.load(.duration)
            return time.seconds
        }

        let recording = try await duration("lesson")
        let finalCue = try XCTUnwrap(Lessons.cues.last)
        XCTAssertEqual(recording, finalCue.end, accuracy: 0.05)
        XCTAssertEqual(Lessons.meetings.count, 6)
        XCTAssertEqual(Set(Lessons.meetings.map(\.id)).count, 6)
        for meeting in Lessons.meetings {
            for part in ["question", "example", "reply"] {
                let path = "\(meeting.id)-\(part)"
                let seconds = try await duration(path)
                XCTAssertGreaterThan(seconds, 0, path)
            }
        }
    }

    func testAllModelAnswersAndAlternativesAreAccepted() {
        for phrase in Lessons.basics {
            XCTAssertFalse(phrase.point.isEmpty)
            for answer in [phrase.english] + phrase.alternatives {
                XCTAssertTrue(phrase.matches(answer), answer)
            }
        }
        for meeting in Lessons.meetings {
            for answer in [meeting.english] + meeting.alternatives {
                XCTAssertTrue(meeting.matches(answer), answer)
            }
        }
    }

    func testSpeechVariantsAndChangedMeaning() {
        XCTAssertTrue(Lessons.basics[5].matches("Sorry, could you please say that again?"))
        XCTAssertTrue(Lessons.basics[8].matches("  I’M on my way!  "))
        XCTAssertTrue(Lessons.basics[9].matches("I will get back to you later"))
        XCTAssertTrue(Lessons.meetings[2].matches("Which task should we prioritise?"))
        XCTAssertTrue(Lessons.matches("Thank you!", english: "Thank you.", alternatives: []))
        XCTAssertFalse(Lessons.basics[8].matches("I'm not on my way."))
        XCTAssertFalse(Lessons.basics[0].matches(" ... "))
        XCTAssertFalse(Lessons.meetings[5].matches("I'll send you an update tomorrow."))
        XCTAssertFalse(Lessons.meetings[1].matches("Accounting has approved it already."))
        XCTAssertFalse(Lessons.meetings[3].matches("budget"))
    }

    func testDeckRemovalKeepsOtherFavoritesAndResumePositions() {
        let short = Deck(id: "a", title: "仕事", phrases: Array(Lessons.basics.prefix(2)))
        let other = Deck(id: "ab", title: "日常", phrases: Array(Lessons.basics.suffix(2)))
        var data = StudyData(custom: [short, other])
        data.positions = [Deck.basic.id: 8, short.id: 1, other.id: 1]
        data.toggleFavorite(0)
        data.deckID = other.id
        XCTAssertFalse(data.isFavorite(0))
        data.toggleFavorite(0)
        data.deckID = short.id
        data.toggleFavorite(0)
        XCTAssertEqual(data.position, 1)
        data.remove(short.id)
        XCTAssertEqual(data.deckID, Deck.basic.id)
        XCTAssertEqual(data.decks, [Deck.basic, other])
        XCTAssertNil(data.positions[short.id])
        XCTAssertEqual(data.position, 8)
        XCTAssertTrue(data.isFavorite(0))
        XCTAssertEqual(data.favorites.count, 2)
        data.remove(Deck.basic.id)
        XCTAssertEqual(data.position, 8)
        data.deckID = other.id
        XCTAssertEqual(data.position, 1)
        XCTAssertTrue(data.isFavorite(0))
        data.toggleFavorite(0)
        XCTAssertFalse(data.isFavorite(0))
    }

    func testInvalidSelectionAndPositionsFallBackToPlayableLesson() {
        let empty = Deck(id: "empty", title: "空", phrases: [])
        var data = StudyData(custom: [empty])
        for id in ["missing", empty.id] {
            data.deckID = id
            XCTAssertEqual(data.deck, Deck.basic)
            for invalid in [-1, Lessons.basics.count] {
                data.positions[Deck.basic.id] = invalid
                XCTAssertEqual(data.position, 0)
            }
        }
    }

    func testSavedDataRoundTripAndLocalDayRollover() throws {
        let deck = Deck(id: "work", title: "仕事", phrases: Array(Lessons.basics.prefix(2)))
        let morning = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: morning))
        var original = StudyData(custom: [deck], deckID: deck.id)
        original.toggleFavorite(1)
        original.positions[deck.id] = 1
        original.nextMeeting = 3
        original.stats = DailyStats(date: morning, seconds: 90, attempts: 5, hits: 4, periodic: 2, turns: 7)
        let bytes = try JSONEncoder().encode(original)
        var data = try JSONDecoder().decode(StudyData.self, from: bytes)
        data.stats.startDayIfNeeded(morning.addingTimeInterval(3600))
        XCTAssertEqual(data.stats, original.stats)
        data.stats.startDayIfNeeded(tomorrow)
        XCTAssertEqual(data.stats, DailyStats(date: tomorrow))
        XCTAssertEqual(data.deck, deck)
        XCTAssertEqual(data.position, 1)
        XCTAssertEqual(data.nextMeeting, 3)
        XCTAssertTrue(data.isFavorite(1))
    }
}

final class RoundTests: XCTestCase {
    func testPendingIntervalSurvivesRelaunch() throws {
        var session = Round(goal: 3, interval: 10)
        let now = Date(timeIntervalSince1970: 100)
        session.solve(at: now)
        var study = StudyData()
        study.pending = PendingInterval(round: session, deckID: Deck.basic.id, first: 2)
        let bytes = try JSONEncoder().encode(study)
        let saved = try JSONDecoder().decode(StudyData.self, from: bytes)
        let pending = try XCTUnwrap(saved.pending)
        XCTAssertEqual(pending.first, 2)
        XCTAssertEqual(pending.deckID, Deck.basic.id)
        XCTAssertEqual(pending.round.remaining(at: now.addingTimeInterval(4)), 6)
        XCTAssertEqual(pending.round.correct, 1)
    }

    func testOnlyOneCorrectAnswerPerQuestion() {
        var set = Round(goal: 2, interval: 30)
        let start = Date(timeIntervalSince1970: 50)
        set.solve(at: start)
        set.solve(at: start)
        XCTAssertEqual(set.correct, 1)
        XCTAssertEqual(set.remaining(at: start.addingTimeInterval(8.3)), 22)
        set.pause(at: start.addingTimeInterval(10))
        XCTAssertEqual(set.remaining(at: start.addingTimeInterval(60)), 20)
        set.resume(at: start.addingTimeInterval(60))
        XCTAssertEqual(set.remaining(at: start.addingTimeInterval(80)), 0)
        set.advance()
        XCTAssertFalse(set.waiting)
        set.solve(at: start.addingTimeInterval(82))
        XCTAssertTrue(set.done)
        XCTAssertNil(set.deadline)
    }
}

final class ListeningTests: XCTestCase {
    func testAppDeclaresBackgroundPlayback() throws {
        let modes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(modes.contains("audio"))
    }

    @MainActor
    func testSkipSeekAndCuePositions() async throws {
        let player = AudioEngine()
        defer { player.stop() }
        player.load(Deck.basic.tracks)
        player.previous()
        XCTAssertEqual(player.index, 9)
        player.next()
        XCTAssertEqual(player.index, 0)
        let cue = try XCTUnwrap(Lessons.cues.first)
        player.seek(to: cue.gap + 0.05)
        XCTAssertEqual(player.stage, 1)
        player.seek(to: cue.answer + 0.05)
        XCTAssertEqual(player.stage, 2)
        player.seek(to: cue.repeatStart + 0.05)
        XCTAssertEqual(player.stage, 3)
        player.seek(to: cue.duration + 10)
        XCTAssertEqual(player.elapsed, cue.duration, accuracy: 0.001)
        player.seek(to: -.infinity)
        XCTAssertEqual(player.elapsed, cue.duration, accuracy: 0.001)
        player.seek(to: -10)
        XCTAssertEqual(player.elapsed, 0)
        player.next()
        XCTAssertEqual(player.index, 1)
        XCTAssertEqual(player.elapsed, 0)
        XCTAssertEqual(player.stage, 0)
        XCTAssertFalse(player.playing)
    }

    @MainActor
    func testPlaybackAndRemoteControlLifecycle() async throws {
        let engine = AudioEngine()
        let commands = MPRemoteCommandCenter.shared()
        defer { engine.stop() }
        engine.load(Deck.basic.tracks)
        XCTAssertFalse(commands.playCommand.isEnabled)
        engine.play()
        // Let AVPlayer prepare and run instead of treating a requested rate as playback.
        let cutoff = Date().addingTimeInterval(12)
        while engine.elapsed < 0.2 && engine.errorMessage == nil && Date() < cutoff {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(engine.errorMessage)
        XCTAssertTrue(engine.playing)
        XCTAssertGreaterThan(engine.elapsed, 0)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        XCTAssertTrue(commands.pauseCommand.isEnabled)
        XCTAssertTrue(commands.nextTrackCommand.isEnabled)
        XCTAssertTrue(commands.previousTrackCommand.isEnabled)
        XCTAssertTrue(commands.changePlaybackPositionCommand.isEnabled)

        engine.pause()
        XCTAssertFalse(engine.playing)
        XCTAssertTrue(commands.playCommand.isEnabled)
        let card = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(card[MPMediaItemPropertyTitle] as? String, Lessons.basics[0].japanese)
        XCTAssertEqual(card[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertEqual(card[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, Lessons.basics.count)
        engine.next()
        XCTAssertEqual(engine.index, 1)
        let next = MPNowPlayingInfoCenter.default().nowPlayingInfo
        XCTAssertEqual(next?[MPMediaItemPropertyTitle] as? String, Lessons.basics[1].japanese)
        XCTAssertFalse(engine.playing)
        engine.previous()
        XCTAssertEqual(engine.index, 0)
        engine.seek(to: 2.5)
        XCTAssertEqual(engine.stage, 1)
        engine.toggle()
        XCTAssertTrue(engine.playing)
        engine.stop()
        XCTAssertFalse(engine.playing)
        XCTAssertFalse(commands.playCommand.isEnabled)
        XCTAssertFalse(commands.nextTrackCommand.isEnabled)
    }

    @MainActor
    func testLockedPlaybackUsesOneLocalAssetWithNoNetwork() async throws {
        let library = AudioLibrary()
        library.speech = { _, _ in
            XCTFail("The bundled lesson must not request generated speech.")
            throw AudioFailure.missingSpeech
        }
        let deck = try await library.deck(for: Deck.basic.tracks)
        let file = try XCTUnwrap((deck.asset as? AVURLAsset)?.url)
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(deck.cues, Lessons.cues)
        let last = try XCTUnwrap(deck.cues.last)
        let duration = try await deck.asset.load(.duration)
        XCTAssertEqual(duration.seconds, last.end, accuracy: 0.05)
    }
}
