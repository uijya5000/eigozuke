import ActivityKit
import AppIntents
import WidgetKit
import SwiftUI

@main
struct EigozukeWidgets: WidgetBundle {
    var body: some Widget {
        DailyWidget()
        SessionWidget()
    }
}

private let violet = Color(red: 0.34, green: 0.31, blue: 0.84)
private typealias LessonContext = ActivityViewContext<LiveLesson>

private struct SessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveLesson.self) { context in
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label(context.attributes.mode, systemImage: context.state.microphone ? "mic.fill" : "mic.slash")
                    Text(context.attributes.theme).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Text("正解 " + context.state.score).monospacedDigit()
                }.font(.subheadline.bold())
                HStack {
                    Text(context.state.phase).bold()
                    Countdown(state: context.state)
                    Spacer()
                    if let since = context.state.runningSince {
                        Text(since, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
                    } else { Text("\(context.state.elapsed / 60)分") }
                }.font(.caption)
                if !context.state.question.isEmpty { Text(context.state.question).lineLimit(1) }
                if !context.state.example.isEmpty { Text(context.state.example).bold().lineLimit(1) }
                ControlStrip(context: context)
            }.padding(.horizontal).padding(.vertical, 10)
                .activitySystemActionForegroundColor(violet)
                .widgetURL(URL(string: "eigozuke://lesson"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.mode, systemImage: context.state.microphone ? "mic.fill" : "mic.slash")
                        .font(.caption.bold())
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("正解 " + context.state.score).font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        HStack {
                            Text(context.state.phase)
                            Countdown(state: context.state)
                        }.font(.caption.bold())
                        if !context.state.question.isEmpty {
                            Text(context.state.question).lineLimit(1)
                        }
                        ControlStrip(context: context)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.microphone ? "waveform" : "pause.fill")
            } compactTrailing: {
                if context.state.next == nil {
                    Text(context.state.score).font(.caption.bold().monospacedDigit())
                } else {
                    Countdown(state: context.state)
                }
            } minimal: {
                Image(systemName: context.state.paused ? "pause.fill" : "waveform")
            }
            .widgetURL(URL(string: "eigozuke://lesson"))
        }
    }
}

private struct Countdown: View {
    let state: LiveLesson.ContentState
    var body: some View {
        if let deadline = state.next {
            Text(timerInterval: min(Date(), deadline)...deadline, countsDown: true)
                .font(.caption.monospacedDigit()).frame(width: 50)
        }
    }
}

private struct ControlStrip: View {
    let context: LessonContext
    var body: some View {
        HStack(spacing: 8) {
            control(.previous, "backward.end.fill", "前の問題")
            control(.replay, "arrow.counterclockwise", "もう一度")
            control(context.state.paused ? .resume : .pause, context.state.paused ? "play.fill" : "pause.fill",
                    context.state.paused ? "再開" : "一時停止")
            control(.answer, "text.bubble.fill", "お手本")
            control(.next, "forward.end.fill", "次の問題")
            control(.stop, "stop.fill", "学習終了")
        }
    }

    private func control(_ command: LessonAction, _ symbol: String, _ title: String) -> some View {
        Button(intent: LessonControl(command, session: context.attributes.session)) {
            Image(systemName: symbol).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 31)
        }.buttonStyle(.plain)
            .background(command == .stop ? Color.red.opacity(0.28) : Color.indigo.opacity(0.23), in: Capsule())
            .accessibilityLabel(title)
    }
}

private struct DailyEntry: TimelineEntry {
    let date: Date
    let minutes: Int?
}

private struct DailyProvider: TimelineProvider {
    func placeholder(in context: Context) -> DailyEntry { DailyEntry(date: Date(), minutes: 0) }
    func getSnapshot(in context: Context, completion: @escaping (DailyEntry) -> Void) {
        completion(entry(Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DailyEntry>) -> Void) {
        let now = Date()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))
        completion(Timeline(entries: [entry(now)], policy: .after(tomorrow ?? now.addingTimeInterval(3600))))
    }
    private func entry(_ date: Date) -> DailyEntry {
        guard let preferences = StudyWidgetData.defaults else { return DailyEntry(date: date, minutes: nil) }
        let saved = preferences.object(forKey: "date") as? Date ?? .distantPast
        let minutes = Calendar.current.isDate(saved, inSameDayAs: date) ? preferences.integer(forKey: "minutes") : 0
        return DailyEntry(date: date, minutes: minutes)
    }
}

private struct DailyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DailyEnglish", provider: DailyProvider()) { entry in
            DailyCard(entry: entry)
        }.configurationDisplayName("今日の英語")
            .description("今日の基本フレーズと学習時間を確認し、タップして練習を始めます。")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct DailyCard: View {
    @Environment(\.widgetFamily) private var family
    let entry: DailyEntry

    var body: some View {
        let item = Lessons.basics[StudyWidgetData.phrase(on: entry.date)]
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("今日の英語", systemImage: "waveform")
                Spacer()
                if let minutes = entry.minutes { Text("\(minutes)分") }
            }.font(.caption2.bold())
            Text(item.english).font(.headline).minimumScaleFactor(0.7).lineLimit(2)
            if family != .accessoryRectangular {
                Text(item.japanese).font(.caption).lineLimit(2)
                Spacer(minLength: 0)
                Label("練習を始める", systemImage: "play.circle.fill").font(.caption.bold()).foregroundStyle(.indigo)
            }
        }.containerBackground(.indigo.opacity(0.12), for: .widget)
            .widgetURL(URL(string: "eigozuke://daily"))
    }
}
