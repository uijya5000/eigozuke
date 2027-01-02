import SwiftUI
import UIKit
import AVFoundation
import MediaPlayer
import ActivityKit

enum LessonKind: String, CaseIterable, Codable {
    case periodic = "定期出題"
    case reflex = "反射練習"
    case conversation = "AI英会話"
}

struct LessonSettings: Codable, Equatable {
    var kind = LessonKind.periodic
    var level = "standard"
    var interval = 30
    var goal = 3
    var rate = 1.0
    var minutes = 30
    var maxMisses = 3
    var systemVoice = false
    var continuousChat: Bool? = true
    static let intervals = [10, 30, 60, 180, 300, 600, 900, 1800]
    func delay() -> Int {
        if kind == .conversation && continuousChat != false { return 0 }
        guard kind != .reflex else { return 1 }
        return interval == 0 ? Self.intervals.randomElement() ?? 30 : interval
    }
}

struct ChatScene {
    var name: String
    var scenario: String
    var role: String
    var news: NewsArticle?
    var isPrivate = true
}

struct LessonProgress: Equatable {
    let goal: Int
    let missLimit: Int
    private(set) var correct = 0
    private(set) var missed = 0
    private(set) var attempts = 0
    private(set) var due: Date?
    private(set) var pausedFor: Double?
    private var lastTurn: UUID?
    init(goal: Int, missLimit: Int) {
        self.goal = goal
        self.missLimit = missLimit
    }
    var completed: Bool { goal > 0 && correct >= goal }
    var exhausted: Bool { missed >= missLimit }

    @discardableResult
    mutating func register(_ result: Bool?, turn: UUID) -> Bool {
        guard lastTurn != turn, !completed, !exhausted else { return false }
        lastTurn = turn
        if let result {
            attempts += 1
            missed = 0
            if result { correct += 1 }
        } else { missed += 1 }
        return true
    }

    mutating func wait(after feedbackEnd: Date, delay: Int) {
        guard !completed && !exhausted else { return }
        due = feedbackEnd.addingTimeInterval(Double(delay))
        pausedFor = nil
    }

    mutating func pause(at date: Date) {
        if let due { pausedFor = max(0, due.timeIntervalSince(date)) }
        due = nil
    }

    mutating func resume(at date: Date) {
        if let pausedFor { due = date.addingTimeInterval(pausedFor) }
        pausedFor = nil
    }

    mutating func clearWait() { due = nil; pausedFor = nil }
}

@MainActor
protocol LessonAudio: AnyObject {
    var onCommand: ((String) -> Void)? { get set }
    var onInterruption: ((String) -> Void)? { get set }
    func start() async throws
    func stop()
    func interruptTurn()
    func speak(_ text: String, rate: Double, mp3: Data?) async throws
    func listen(timeout: TimeInterval) async throws -> VoiceSample?
}
extension HandsFreeAudio: LessonAudio {}

struct LessonServices {
    let transcribe: (Data) async throws -> String
    let grade: (Phrase, String, String) async throws -> (Bool, String)
    let chat: (ChatScene, String, [AIMessage]) async throws -> AICoaching
    init(transcribe: @escaping (Data) async throws -> String,
         grade: @escaping (Phrase, String, String) async throws -> (Bool, String),
         chat: @escaping (ChatScene, String, [AIMessage]) async throws -> AICoaching) {
        self.transcribe = transcribe
        self.grade = grade
        self.chat = chat
    }

    init(client: AIClient) {
        transcribe = { try await client.transcribe($0, allowEmpty: true) }
        grade = { phrase, answer, level in
            let result = try await client.grade(phrase: phrase, answer: answer, level: level)
            let response = [result.feedback, result.correction ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
            return (result.correct, response)
        }
        chat = { scene, level, history in
            try await client.coach(scenario: scene.scenario, level: level, role: scene.role,
                                   history: history, news: scene.news)
        }
    }
}

@MainActor
final class Immersion: ObservableObject {
    enum Phase: String {
        case idle = "準備"
        case starting = "マイクを準備中"
        case asking = "出題中"
        case listening = "英語で答えてください"
        case checking = "回答を確認中"
        case feedback = "フィードバック"
        case waiting = "次の問題まで"
        case paused = "一時停止中"
        case suspended = "接続を確認してください"
        case finished = "学習終了"
    }

    @Published var config: LessonSettings {
        didSet {
            if let saved = try? JSONEncoder().encode(config) {
                UserDefaults.standard.set(saved, forKey: "lesson.settings")
            }
        }
    }
    @Published var openLesson = false
    @Published var scene: ChatScene?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var progress = LessonProgress(goal: 3, missLimit: 3)
    @Published private(set) var prompt = ""
    @Published private(set) var answer = ""
    @Published private(set) var feedback = ""
    @Published private(set) var example = ""
    @Published private(set) var status = ""
    @Published private(set) var measurement = ""
    @Published private(set) var corrections: [String] = []
    @Published private(set) var since: Date?
    @Published private(set) var elapsed = 0
    @Published private(set) var microphone = false
    var active: Bool { phase != .idle && phase != .finished }
    var paused: Bool { phase == .paused || phase == .suspended }
    var chatting: Bool { config.kind == .conversation }
    var title: String { chatting ? (scene?.name ?? "AI英会話") : deck.title }
    var liveQuestion: String { !chatting && deck.bundled ? prompt : "" }
    var liveExample: String { !chatting && deck.bundled ? example : "" }

    private let voice: LessonAudio
    private let sleepUntil: (Date) async throws -> Void
    private weak var study: Study?
    private weak var player: AudioEngine?
    private var services: LessonServices?
    private var deck = Deck.basic
    private var order = [Int]()
    private var cursor = 0
    private var history: [AIMessage] = []
    private var coaching: AICoaching?
    private var runID = ""
    private var task: Task<Void, Never>?
    private var cutoff: Task<Void, Never>?
    private var pauseTimer: Task<Void, Never>?
    private var live: Activity<LiveLesson>?
    private var limit = Date.distantPast
    private var current: Phrase { deck.phrases[order[cursor]] }
    private var nextAfterPause = false
    private var tempo = 1.0

    init(voice: LessonAudio? = nil, sleepUntil: @escaping (Date) async throws -> Void = { due in
        try await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
    }) {
        self.voice = voice ?? HandsFreeAudio()
        self.sleepUntil = sleepUntil
        let stored = UserDefaults.standard.data(forKey: "lesson.settings") ?? Data()
        config = (try? JSONDecoder().decode(LessonSettings.self, from: stored)) ?? LessonSettings()
        self.voice.onCommand = { [weak self] text in
            if let action = LessonAction(speech: text) { self?.perform(action) }
        }
        self.voice.onInterruption = { [weak self] reason in self?.suspend(reason) }
    }

    func connect(study: Study, player: AudioEngine) {
        self.study = study
        self.player = player
        LessonControl.handle = { [weak self] session, action in
            guard let self, self.runID == session else { return }
            self.perform(action)
        }
        for stale in Activity<LiveLesson>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func openReflex() { open(.reflex) }
    func open(_ kind: LessonKind, chat: ChatScene? = nil, level: Level? = nil, speed: Double? = nil) {
        guard !active else { return }
        reset()
        config.kind = kind
        scene = chat
        if let level { config.level = level.rawValue }
        if let speed { config.rate = speed }
        openLesson = true
    }

    func start() {
        guard let client = study?.client, client.consentGranted else { study?.sheet = .settings; return }
        guard let study, !active, !chatting || scene != nil else { return }
        player?.cancelRecording()
        begin(deck: study.deck, order: study.data.orderedIndices(in: study.deck), services: LessonServices(client: client))
    }

    func begin(deck: Deck, order: [Int], services: LessonServices) {
        guard !active, !deck.phrases.isEmpty else { return }
        resetResults()
        self.deck = deck
        self.order = order.isEmpty ? Array(deck.phrases.indices) : order
        cursor = 0
        self.services = services
        runID = UUID().uuidString
        progress = LessonProgress(goal: config.goal, missLimit: config.maxMisses)
        tempo = config.rate
        limit = Date().addingTimeInterval(Double(config.minutes * 60))
        cutoff = Task { [weak self] in
            do { try await Task.sleep(for: .seconds((self?.config.minutes ?? 30) * 60)) } catch { return }
            self?.finish("設定した学習時間になりました。")
        }
        launch()
    }

    private func launch() {
        player?.reserveForLesson { [weak self] action in self?.perform(action) }
        status = ""
        transition(.starting)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await voice.start()
                try check()
                microphone = true
                since = Date().addingTimeInterval(-Double(elapsed))
                startLive()
                progress.resume(at: Date())
                try await cycle(.resume)
            } catch { handle(error) }
        }
    }

    private func check() throws {
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        guard Date() < limit else {
            finish("設定した学習時間になりました。")
            throw CancellationError()
        }
    }

    func perform(_ action: LessonAction) {
        guard active else { return }
        if action == .stop { finish("音声と通信を停止しました。"); return }
        if action == .toggle { perform(paused ? .resume : .pause); return }
        if phase == .starting { return }
        if action == .pause {
            guard !paused else { return }
            pause()
            return
        }
        if action == .resume {
            guard paused else { return }
            guard Date() < limit else { finish("設定した学習時間になりました。"); return }
            pauseTimer?.cancel()
            if phase == .suspended {
                // Once input is released the user must reopen the app to rearm it.
                guard UIApplication.shared.applicationState == .active else { return }
                launch()
                return
            }
            status = ""
            since = Date().addingTimeInterval(-Double(elapsed))
            progress.resume(at: Date())
        } else {
            guard !paused else { return }
            progress.clearWait()
            nextAfterPause = false
        }
        interrupt()
        if action == .slower { tempo = max(0.65, tempo - 0.15) }
        task = Task { [weak self] in
            guard let self else { return }
            do { try await cycle(action) } catch { handle(error) }
        }
    }

    private func interrupt() {
        task?.cancel()
        task = nil
        voice.interruptTurn()
    }

    private func pause() {
        progress.pause(at: Date())
        interrupt()
        freezeClock()
        status = "「再開」で続けられます。音声操作のためあと最大2分間マイクを使用します。"
        transition(.paused)
        pauseTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.suspend("マイクを停止しました。アプリで再開できます。")
        }
    }

    private func freezeClock() {
        if let since { elapsed = max(0, Int(-since.timeIntervalSinceNow)) }
        since = nil
    }

    private func handle(_ error: Error) {
        if !Task.isCancelled && active && phase != .suspended {
            suspend(error.localizedDescription)
        }
    }

    private func suspend(_ reason: String) {
        guard active else { return }
        progress.pause(at: Date())
        shutdown()
        status = reason
        phase = .suspended
    }

    private func shutdown() {
        pauseTimer?.cancel()
        interrupt()
        voice.stop()
        microphone = false
        freezeClock()
        player?.releaseLesson()
        if let live {
            self.live = nil
            Task { await live.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func finish(_ reason: String) {
        guard active else { return }
        cutoff?.cancel()
        shutdown()
        progress.clearWait()
        status = reason
        history = []
        coaching = nil
        services = nil
        scene = nil
        phase = .finished
    }

    func reset() {
        if active { finish("") }
        scene = nil
        resetResults()
        phase = .idle
    }

    private func resetResults() {
        prompt = ""
        example = ""
        answer = ""
        feedback = ""
        status = ""
        measurement = ""
        elapsed = 0
        corrections = []
        nextAfterPause = false
        history = []
        coaching = nil
    }

    private func waitIfNeeded() async throws {
        if let due = progress.due {
            transition(.waiting)
            try await sleepUntil(due)
            try check()
            progress.clearWait()
        }
        if nextAfterPause { advance(); nextAfterPause = false }
    }

    private func advance(by delta: Int = 1) {
        if !chatting { cursor = (cursor + order.count + delta) % order.count }
        answer = ""
        example = ""
        feedback = ""
        measurement = ""
    }

    private func cycle(_ action: LessonAction) async throws {
        try check()
        guard let services else { throw SetupError() }
        if action == .next || action == .previous {
            if chatting {
                if action == .next {
                    history.append(AIMessage(role: "user", content: "Please ask a different question."))
                    coaching = nil
                } else if let index = history.dropLast().lastIndex(where: { $0.role == "assistant" }) {
                    history = Array(history.prefix(index + 1))
                    prompt = history[index].content
                    coaching = nil
                }
            }
            advance(by: action == .next ? 1 : -1)
        }
        var request = action
        while true {
            try check()
            if progress.completed { finish("目標を達成しました！"); return }
            if progress.exhausted { finish("回答がなかったため終了しました。"); return }
            try await waitIfNeeded()
            transition(.asking)
            if chatting, let scene {
                if history.last?.role != "assistant" {
                    let reply = try await services.chat(scene, config.level, history)
                    try check()
                    coaching = reply
                    history.append(AIMessage(role: "assistant", content: reply.text))
                }
                prompt = history.last?.content ?? ""
            } else {
                prompt = current.japanese
            }
            let utterance: String
            switch request {
            case .hint:
                utterance = chatting ? (coaching?.hint.nonempty ?? "短い文で答えてみましょう。")
                    : (current.point.nonempty ?? "最初の単語は " + String(current.english.prefix(while: { !$0.isWhitespace })))
            case .answer:
                example = chatting ? (coaching?.example.nonempty ?? coaching?.hint.nonempty ?? prompt) : current.english
                utterance = example
            default:
                utterance = prompt
            }
            request = .replay
            transition(.asking)
            try await say(utterance, save: !chatting && (utterance == current.japanese || utterance == current.english))
            let token = UUID()
            transition(.listening)
            let sample = try await voice.listen(timeout: chatting ? 15 : 10)
            try check()
            if let sample {
                transition(.checking)
                let text = try await services.transcribe(sample.audio).trimmed
                try check()
                if let command = LessonAction(speech: text) {
                    if command == .resume { continue }
                    perform(command)
                    return
                }
                if !text.isEmpty {
                    try await evaluate(text, sample: sample, services: services, token: token)
                    try check()
                    if !progress.completed {
                        nextAfterPause = true
                        progress.wait(after: Date(), delay: config.delay())
                    }
                    continue
                }
            }
            progress.register(nil, turn: token)
            feedback = "回答を検出できませんでした。"
            transition(.feedback)
            if !progress.exhausted {
                try await say(feedback, local: true)
                nextAfterPause = false
                progress.wait(after: Date(), delay: max(1, config.delay()))
            }
        }
    }

    private func evaluate(_ text: String, sample: VoiceSample, services: LessonServices, token: UUID) async throws {
        answer = text
        measurement = String(format: "反応 %.1f秒　発話 %.1f秒　間 %d回", sample.reaction, sample.duration, sample.pauses)
        let correct: Bool
        if chatting, let scene {
            var outgoing = history + [AIMessage(role: "user", content: text)]
            let reply = try await services.chat(scene, config.level, outgoing)
            try check()
            correct = reply.correct == true
            coaching = reply
            outgoing.append(AIMessage(role: "assistant", content: reply.text))
            history = Array(outgoing.suffix(12))
            feedback = reply.correction.nonempty ?? (correct ? "Good job!" : "もう一度考えてみましょう。")
            if !reply.correction.isEmpty { corrections.append(reply.correction) }
            study?.recordTurn()
        } else {
            if current.matches(text) {
                correct = true
                feedback = "Perfect! That's correct."
            } else {
                let result = try await services.grade(current, text, config.level)
                try check()
                correct = result.0
                feedback = (correct ? "正解です。" : "惜しいです。") + result.1
            }
            example = current.english
            if !correct { corrections.append(current.english + "  " + feedback) }
        }
        guard progress.register(correct, turn: token) else { return }
        study?.record(correct: correct, periodic: config.kind == .periodic, phrase: chatting ? nil : current,
                      reaction: sample.reaction, duration: sample.duration, pauses: sample.pauses)
        nextAfterPause = true
        transition(.feedback)
        try await say(feedback)
        if !chatting { try await say(example, save: true) }
    }

    private func say(_ text: String, save: Bool = false, local: Bool = false) async throws {
        try check()
        var data: Data?
        if !local && !config.systemVoice {
            data = try await player?.speechData(text, voice: chatting ? nil : deck.voice, ephemeral: !save)
        }
        try check()
        try await voice.speak(text, rate: tempo, mp3: data)
        try check()
    }

    private var content: ActivityContent<LiveLesson.ContentState> {
        let state = LiveLesson.ContentState(phase: phase.rawValue, question: String(liveQuestion.prefix(90)),
            example: String(liveExample.prefix(90)), next: progress.due, correct: progress.correct, goal: progress.goal,
            runningSince: since, elapsed: elapsed, microphone: microphone, paused: paused)
        return ActivityContent(state: state, staleDate: limit)
    }

    private func startLive() {
        guard player != nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = LiveLesson(session: runID, mode: config.kind.rawValue,
                                    theme: chatting ? "会話練習" : deck.bundled ? deck.title : "マイ教材")
        live = try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }

    private func transition(_ new: Phase) {
        phase = new
        if let live {
            let update = content
            Task { await live.update(update) }
        }
        guard player != nil else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: liveQuestion.nonempty ?? config.kind.rawValue,
            MPMediaItemPropertyArtist: "えいご漬け · \(new.rawValue) · 正解 \(progress.correct)",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: since.map { max(0, -$0.timeIntervalSinceNow) } ?? Double(elapsed),
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : 1.0
        ]
    }
}

private extension String {
    var nonempty: String? { trimmed.isEmpty ? nil : trimmed }
}
