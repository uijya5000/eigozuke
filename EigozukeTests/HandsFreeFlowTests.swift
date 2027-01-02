import XCTest
@testable import Eigozuke

/// Runs the production session controller and clock. Only the microphone,
/// speaker and HTTP calls are substituted. No device permissions are needed.
@MainActor
private final class FlowAudio: LessonAudio {
    var onCommand: ((String) -> Void)?
    var onInterruption: ((String) -> Void)?
    var replies: [String?] = []
    var holdPlayback: String?
    var spoken: [String] = []
    var rates: [Double] = []
    var timeouts: [TimeInterval] = []
    var starts = 0
    var stops = 0

    func start() async throws { starts += 1 }
    func stop() { stops += 1 }
    func interruptTurn() {}

    func speak(_ text: String, rate: Double, mp3: Data?) async throws {
        try Task.checkCancellation()
        spoken.append(text)
        rates.append(rate)
        while holdPlayback == text { try await Task.sleep(for: .milliseconds(10)) }
    }

    func listen(timeout: TimeInterval) async throws -> VoiceSample? {
        try Task.checkCancellation()
        timeouts.append(timeout)
        // An empty script waits for a command. An explicit nil simulates silence.
        while replies.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard let text = replies.removeFirst() else { return nil }
        return VoiceSample(audio: Data(text.utf8), reaction: 0.4, duration: 1.8, pauses: 1)
    }
}

/// Deliberately ignores cancellation to exercise a response racing with Stop.
@MainActor
private final class LateResponse {
    var pending: CheckedContinuation<Void, Never>?
    var returned = false

    func hold() async {
        await withCheckedContinuation { pending = $0 }
        returned = true
    }

    func release() {
        pending?.resume()
        pending = nil
    }
}

private enum FlowFailure: Error {
    case timeout, unexpectedChat
}

final class HandsFreeFlowTests: XCTestCase {
    @MainActor
    private func makeSession(_ audio: FlowAudio) -> Immersion {
        let key = "lesson.settings"
        let saved = UserDefaults.standard.data(forKey: key)
        addTeardownBlock { UserDefaults.standard.set(saved, forKey: key) }
        let session = Immersion(voice: audio)
        session.config = LessonSettings()
        session.config.systemVoice = true
        return session
    }

    private func services(
        transcribe: @escaping (Data) async throws -> String = { String(decoding: $0, as: UTF8.self) },
        grade: @escaping (Phrase, String, String) async throws -> (Bool, String) = { _, _, _ in
            XCTFail("Unexpected AI grading")
            return (false, "")
        },
        chat: @escaping (ChatScene, String, [AIMessage]) async throws -> AICoaching = { _, _, _ in
            XCTFail("Unexpected conversation request")
            throw FlowFailure.unexpectedChat
        }
    ) -> LessonServices {
        LessonServices(transcribe: transcribe, grade: grade, chat: chat)
    }

    @MainActor
    private func waitFor(_ predicate: @MainActor () -> Bool,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let limit = Date().addingTimeInterval(5)
        while !predicate() {
            guard Date() < limit else {
                XCTFail("Session did not reach the expected state", file: file, line: line)
                throw FlowFailure.timeout
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func testWrongThenCorrectAdvancesOnlyAfterFeedbackFinishes() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        session.config.kind = .reflex
        session.config.goal = 1
        let first = Lessons.basics[0]
        let second = Lessons.basics[1]
        audio.replies = ["Different meaning", second.english]
        audio.holdPlayback = first.english
        let api = services(grade: { phrase, reply, _ in
            XCTAssertEqual(phrase, first)
            XCTAssertEqual(reply, "Different meaning")
            return (false, "意味が異なります。")
        })
        session.begin(deck: .basic, order: [0, 1], services: api)
        try await waitFor { audio.spoken.last == first.english }
        XCTAssertEqual(session.phase, .feedback)
        XCTAssertEqual(session.progress.attempts, 1)
        XCTAssertEqual(session.progress.correct, 0)
        XCTAssertNil(session.progress.due)
        XCTAssertTrue(session.microphone)
        let released = Date()
        audio.holdPlayback = nil
        try await waitFor { session.phase == .waiting }
        let deadline = try XCTUnwrap(session.progress.due)
        XCTAssertGreaterThanOrEqual(deadline.timeIntervalSince(released), 0.99)
        try await waitFor { session.phase == .finished }
        XCTAssertTrue(audio.spoken.contains(second.japanese))
        XCTAssertEqual(audio.spoken.last, second.english)
        XCTAssertEqual(session.progress.attempts, 2)
        XCTAssertEqual(session.progress.correct, 1)
        XCTAssertEqual(audio.timeouts, [10, 10])
        XCTAssertEqual(audio.stops, 1)
        XCTAssertFalse(session.microphone)
        XCTAssertNil(session.progress.due)
    }

    @MainActor
    func testConsecutiveSilenceStopsWithoutUploadingOrScoring() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        session.config.kind = .reflex
        session.config.maxMisses = 2
        audio.replies = [nil, nil]
        session.begin(deck: .basic, order: [0], services: services(transcribe: { _ in
            XCTFail("Silent input must stay on the device")
            return ""
        }))
        try await waitFor { session.phase == .finished }
        XCTAssertEqual(session.progress.missed, 2)
        XCTAssertEqual(session.progress.attempts, 0)
        XCTAssertEqual(session.progress.correct, 0)
        XCTAssertEqual(audio.timeouts.count, 2)
        XCTAssertEqual(audio.stops, 1)
        XCTAssertFalse(session.microphone)
    }

    @MainActor
    func testCommandsPreserveWaitAndInterruptCurrentQuestionWithoutScoringIt() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        audio.replies = [Lessons.basics[0].english]
        session.begin(deck: .basic, order: [0, 1, 2], services: services())
        try await waitFor { session.phase == .waiting }
        let original = try XCTUnwrap(session.progress.due)
        audio.onCommand?("一時停止")
        XCTAssertEqual(session.phase, .paused)
        XCTAssertNotNil(session.progress.pausedFor)
        XCTAssertNil(session.progress.due)
        audio.onCommand?("次の問題")
        XCTAssertEqual(session.phase, .paused)
        audio.onCommand?("再開")
        try await waitFor { session.phase == .waiting }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(session.progress.due), original)
        audio.onCommand?("Next")
        try await waitFor { audio.timeouts.count == 2 }
        XCTAssertEqual(audio.spoken.last, Lessons.basics[1].japanese)
        audio.onCommand?("ヒント")
        try await waitFor { audio.timeouts.count == 3 }
        XCTAssertEqual(audio.spoken.last, Lessons.basics[1].point)
        audio.onCommand?("答えを教えて")
        try await waitFor { audio.timeouts.count == 4 }
        XCTAssertEqual(audio.spoken.last, Lessons.basics[1].english)
        audio.onCommand?("ゆっくり話して")
        try await waitFor { audio.timeouts.count == 5 }
        XCTAssertLessThan(try XCTUnwrap(audio.rates.last), 1)
        audio.onCommand?("止めて")
        XCTAssertEqual(session.phase, .finished)
        XCTAssertEqual(session.progress.correct, 1)
        XCTAssertEqual(session.progress.attempts, 1)
        XCTAssertEqual(audio.starts, 1)
        XCTAssertEqual(audio.stops, 1)
    }

    @MainActor
    func testStopDuringTranscriptionRejectsLateResultEvenAfterRestart() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        let delayed = LateResponse()
        defer { delayed.release(); session.reset() }
        audio.replies = ["pending"]
        let api = services(transcribe: { _ in
            await delayed.hold()
            return Lessons.basics[0].english
        })
        session.begin(deck: .basic, order: [0], services: api)
        try await waitFor { delayed.pending != nil }
        XCTAssertEqual(session.phase, .checking)
        session.begin(deck: .basic, order: [0], services: api)
        XCTAssertEqual(session.phase, .checking)
        XCTAssertEqual(audio.starts, 1)
        audio.onCommand?("Stop")
        XCTAssertEqual(session.phase, .finished)
        XCTAssertFalse(session.microphone)
        session.begin(deck: .basic, order: [1], services: services())
        try await waitFor { session.phase == .listening }
        delayed.release()
        try await waitFor { delayed.returned }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(session.progress.attempts, 0)
        XCTAssertEqual(audio.spoken, [Lessons.basics[0].japanese, Lessons.basics[1].japanese])
        XCTAssertEqual(audio.starts, 2)
        XCTAssertEqual(audio.stops, 1)
    }

    @MainActor
    func testHeadsetDisconnectDuringChatDoesNotPlayLateReplyOnSpeaker() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        let delayed = LateResponse()
        defer { delayed.release(); session.reset() }
        session.config.kind = .conversation
        session.scene = ChatScene(name: "日常会話", scenario: "カフェ", role: "店員", news: nil)
        let api = services(chat: { _, _, history in
            XCTAssertTrue(history.isEmpty)
            await delayed.hold()
            return AICoaching(text: "Coffee or tea?", hint: "", example: "", correction: "", review: "", correct: nil)
        })
        session.begin(deck: .basic, order: [0], services: api)
        try await waitFor { delayed.pending != nil }
        audio.onInterruption?("イヤホン切断")
        XCTAssertEqual(session.phase, .suspended)
        XCTAssertFalse(session.microphone)
        delayed.release()
        try await waitFor { delayed.returned }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.phase, .suspended)
        XCTAssertTrue(audio.spoken.isEmpty)
        XCTAssertTrue(audio.timeouts.isEmpty)
        XCTAssertEqual(audio.stops, 1)
    }

    @MainActor
    func testTranscribedStopAsFallbackIsNeverGraded() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        audio.replies = ["Stop."]
        session.begin(deck: .basic, order: [0], services: services())
        try await waitFor { session.phase == .finished }
        XCTAssertEqual(session.progress.attempts, 0)
        XCTAssertEqual(session.progress.missed, 0)
        XCTAssertEqual(audio.spoken.count, 1)
        XCTAssertEqual(audio.stops, 1)
        XCTAssertFalse(session.microphone)
    }

    @MainActor
    func testPeriodicThreeCorrectWithWrongAnswerAtBothAcceptanceIntervals() async throws {
        let saved = UserDefaults.standard.data(forKey: "lesson.settings")
        defer { UserDefaults.standard.set(saved, forKey: "lesson.settings") }
        for interval in [30, 300] {
            let audio = FlowAudio()
            let phrases = Lessons.basics
            audio.replies = [phrases[0].english, "That is not my answer.", phrases[2].english, phrases[3].english]
            var waits = 0
            let session = Immersion(voice: audio, sleepUntil: { due in
                // Accelerate just the wait, after really finishing the example.
                XCTAssertEqual(audio.spoken.last, phrases[waits].english)
                XCTAssertEqual(due.timeIntervalSinceNow, Double(interval), accuracy: 1)
                waits += 1
            })
            session.config = LessonSettings()
            session.config.interval = interval
            session.config.goal = 3
            session.config.systemVoice = true
            session.begin(deck: .basic, order: [0, 1, 2, 3], services: services(grade: { _, _, _ in
                (false, "別の意味になります。")
            }))
            try await waitFor { session.phase == .finished }
            XCTAssertEqual(waits, 3)
            XCTAssertEqual(session.progress.attempts, 4)
            XCTAssertEqual(session.progress.correct, 3)
            XCTAssertEqual(audio.stops, 1)
            XCTAssertNil(session.progress.due)
            XCTAssertFalse(session.microphone)
        }
    }

    @MainActor
    func testNewsConversationUsesSelectedSourceButHidesItOnLockScreen() async throws {
        let article = NewsArticle(id: "t", title: "Example verified headline", source: "Test source",
                                  publishedAt: "2026-01-01", fetchedAt: "2026-01-01",
                                  url: "https://example.org/test", topic: "Finance")
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        session.config.kind = .conversation
        session.scene = ChatScene(name: "ニュース", scenario: "discussion", role: "colleague", news: article)
        audio.replies = ["I think so too."]
        let api = services(chat: { scene, _, history in
            XCTAssertEqual(scene.news, article)
            return AICoaching(text: history.isEmpty ? "Do you agree?" : "Why?",
                              hint: "理由", example: "Because it costs less.",
                              correction: history.isEmpty ? "" : "I agree.", review: "",
                              correct: history.isEmpty ? nil : true)
        })
        session.begin(deck: .basic, order: [0], services: api)
        try await waitFor { audio.timeouts.count == 2 }
        XCTAssertEqual(audio.spoken, ["Do you agree?", "I agree.", "Why?"])
        XCTAssertEqual(session.progress.correct, 1)
        XCTAssertEqual(session.corrections, ["I agree."])
        XCTAssertEqual(session.liveQuestion, "")
        XCTAssertEqual(session.liveExample, "")
        audio.onCommand?("Stop")
        XCTAssertEqual(session.phase, .finished)
        XCTAssertNil(session.scene)
    }

    @MainActor
    func testVoiceStopOverridesGoalDuringConversationFeedback() async throws {
        let audio = FlowAudio()
        let session = makeSession(audio)
        defer { session.reset() }
        session.config.kind = .conversation
        session.config.goal = 1
        session.scene = ChatScene(name: "会議", scenario: "Meeting notes", role: "同僚", news: nil)
        audio.replies = ["Next Friday."]
        audio.holdPlayback = "Friday is correct."
        let api = services(chat: { _, _, history in
            if history.isEmpty {
                return AICoaching(text: "When can we meet?", hint: "", example: "", correction: "",
                                  review: "", correct: nil)
            }
            XCTAssertEqual(history.map(\.role), ["assistant", "user"])
            XCTAssertEqual(history.last?.content, "Next Friday.")
            return AICoaching(text: "What time?", hint: "", example: "",
                              correction: "Friday is correct.", review: "", correct: true)
        })
        session.begin(deck: .basic, order: [0], services: api)
        try await waitFor { audio.spoken.last == "Friday is correct." }
        XCTAssertTrue(session.progress.completed)
        XCTAssertEqual(session.phase, .feedback)
        XCTAssertEqual(session.liveQuestion, "")
        audio.onCommand?("止めて")
        XCTAssertEqual(session.phase, .finished)
        XCTAssertFalse(session.microphone)
        XCTAssertNil(session.progress.due)
        XCTAssertEqual(audio.timeouts, [15])
        XCTAssertEqual(audio.stops, 1)
        XCTAssertEqual(audio.spoken, ["When can we meet?", "Friday is correct."])
    }
}
