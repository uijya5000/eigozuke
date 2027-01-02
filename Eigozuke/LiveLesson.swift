import ActivityKit
import AppIntents
import Foundation

enum LessonAction: String {
    case stop, pause, resume, toggle, previous, next, replay, slower, hint, answer

    init?(speech: String) {
        let text = speech.lowercased().filter { $0.isLetter || $0.isNumber }
        switch text {
        case "止めて", "とめて", "やめて", "止めてください", "終了", "しゅうりょう", "ストップ", "stop": self = .stop
        case "一時停止", "いちじていし", "一時停止して", "pause": self = .pause
        case "再開", "再開して", "さいかい", "resume": self = .resume
        case "もう一度", "もう1度", "もういちど", "リピート", "repeat": self = .replay
        case "ゆっくり話して", "ゆっくりはなして", "ゆっくり", "slower": self = .slower
        case "ヒント", "ひんと", "hint": self = .hint
        case "答えを教えて", "こたえをおしえて", "答え", "お手本", "answer": self = .answer
        case "次の問題", "つぎのもんだい", "次へ", "ネクスト", "next": self = .next
        case "前の問題", "previous": self = .previous
        default: return nil
        }
    }
}

struct LiveLesson: ActivityAttributes {
    let session: String
    let mode: String
    let theme: String

    struct ContentState: Codable, Hashable {
        var phase: String
        var question: String
        var example: String
        var next: Date?
        var correct: Int
        var goal: Int
        var runningSince: Date?
        var elapsed: Int
        var microphone: Bool
        var paused: Bool

        var score: String { goal == 0 ? "\(correct)問" : "\(correct)/\(goal)" }
    }
}

struct LessonControl: LiveActivityIntent {
    static var title: LocalizedStringResource = "英語漬けを操作"
    static var isDiscoverable: Bool = false
    @Parameter(title: "操作") var action: String
    @Parameter(title: "セッション") var session: String
    @MainActor static var handle: ((String, LessonAction) -> Void)?

    init() {}
    init(_ command: LessonAction, session: String) {
        self.action = command.rawValue
        self.session = session
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let command = LessonAction(rawValue: action) {
            Self.handle?(session, command)
        }
        return .result()
    }
}

enum StudyWidgetData {
    static let group = "group.com.uijya5000.eigozuke"
    static var defaults: UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else { return nil }
        return UserDefaults(suiteName: group)
    }

    static func phrase(on date: Date) -> Int {
        ((Calendar.current.ordinality(of: .day, in: .year, for: date) ?? 1) - 1) % Lessons.basics.count
    }
}
