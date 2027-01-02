import AppIntents
import SwiftUI

@MainActor
final class LessonRoute: ObservableObject {
    static let shared = LessonRoute()
    enum Target { case listen, lesson, today }
    @Published var destination: Target?
}

struct BeginListening: AppIntent {
    static var title: LocalizedStringResource = "聞き流しを始める"
    static var description = IntentDescription("基本教材の聞き流しを開始します。マイクは使いません。")
    static var openAppWhenRun: Bool = true
    @MainActor
    func perform() async throws -> some IntentResult {
        LessonRoute.shared.destination = .listen
        return .result()
    }
}

struct PrepareLesson: AppIntent {
    static var title: LocalizedStringResource = "英語漬けを開く"
    static var description = IntentDescription("音声練習の設定画面を開きます。マイクは開始の確認後に使います。")
    static var openAppWhenRun: Bool = true
    @MainActor
    func perform() async throws -> some IntentResult {
        LessonRoute.shared.destination = .lesson
        return .result()
    }
}

struct LessonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: BeginListening(),
                    phrases: ["\(.applicationName)で聞き流しを始める"],
                    shortTitle: "聞き流しを始める", systemImageName: "headphones")
        AppShortcut(intent: PrepareLesson(),
                    phrases: ["\(.applicationName)で英語の練習"],
                    shortTitle: "英語漬けを開く", systemImageName: "waveform")
    }
}
