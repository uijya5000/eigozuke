import SwiftUI
import UserNotifications

enum ReminderKind: String, CaseIterable, Identifiable, Codable {
    case morning = "朝の英語フレーズ"
    case reflex = "ランダムな瞬間英作文"
    case word = "今日の重要単語"
    case mistake = "昨日間違えた問題"
    case news = "ニュースの英語質問"
    var id: String { rawValue }
}

struct ReminderSettings: Codable, Equatable {
    var kinds: Set<ReminderKind> = []
    var hour = 8
    var minute = 0
    var includeHeadline: Bool?
}

@MainActor
enum StudyReminders {
    private static let key = "study.reminders"
    private static let updated = "study.reminders.last"
    private static var task: Task<Void, Never>?

    static var settings: ReminderSettings {
        guard let bytes = UserDefaults.standard.data(forKey: key),
              let plan = try? JSONDecoder().decode(ReminderSettings.self, from: bytes) else {
            return ReminderSettings()
        }
        return plan
    }

    static func refreshIfNeeded(data: StudyData) {
        guard !settings.kinds.isEmpty else { return }
        if let day = UserDefaults.standard.object(forKey: updated) as? Date,
           Calendar.current.isDateInToday(day) { return }
        refresh(data)
    }

    static func scheduleMistakeReview(data: StudyData) {
        if settings.kinds.contains(.mistake) { refresh(data) }
    }

    static func updateHeadlines(data: StudyData) {
        let plan = settings
        if plan.kinds.contains(.news), plan.includeHeadline == true { refresh(data) }
    }

    private static func refresh(_ data: StudyData) {
        task?.cancel()
        task = Task {
            do { try await schedule(settings, data: data) }
            catch { if !Task.isCancelled { UserDefaults.standard.removeObject(forKey: updated) } }
        }
    }

    static func save(_ plan: ReminderSettings, data: StudyData) async throws -> Bool {
        task?.cancel()
        if !plan.kinds.isEmpty {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard allowed else { return false }
        }
        try Task.checkCancellation()
        UserDefaults.standard.set(try JSONEncoder().encode(plan), forKey: key)
        UserDefaults.standard.removeObject(forKey: updated)
        try await schedule(plan, data: data)
        return true
    }

    // Reserve at most 35 pending requests and never remove a periodic-session reminder.
    private static func schedule(_ plan: ReminderSettings, data: StudyData) async throws {
        let center = UNUserNotificationCenter.current()
        let previous = await center.pendingNotificationRequests()
        try Task.checkCancellation()
        center.removePendingNotificationRequests(withIdentifiers:
            previous.map(\.identifier).filter { $0.hasPrefix("daily-study-") })
        if let index = ReminderKind.allCases.firstIndex(of: .news) {
            center.removeDeliveredNotifications(withIdentifiers: (0..<7).map { "daily-study-\(index)-\($0)" })
        }
        let now = Date()
        for request in requests(plan, data: data, now: now) {
            try Task.checkCancellation()
            try await center.add(request)
        }
        UserDefaults.standard.set(now, forKey: updated)
    }

    static func requests(_ plan: ReminderSettings, data: StudyData, now: Date) -> [UNNotificationRequest] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        var scheduled: [UNNotificationRequest] = []
        for day in 0..<7 {
            guard let date = calendar.date(byAdding: .day, value: day, to: start),
                  let base = calendar.date(bySettingHour: plan.hour, minute: plan.minute, second: 0, of: date)
            else { continue }
            for (index, kind) in ReminderKind.allCases.enumerated() where plan.kinds.contains(kind) {
                guard let fire = calendar.date(byAdding: .minute, value: 15 * index, to: base),
                      fire > now, calendar.isDate(fire, inSameDayAs: date) else { continue }
                let phrase = Lessons.basics[StudyWidgetData.phrase(on: date)]
                let content = UNMutableNotificationContent()
                content.title = kind.rawValue
                content.sound = .default
                // Never display user-entered topics, custom phrases or meeting notes.
                switch kind {
                case .morning: content.body = phrase.english + "　" + phrase.japanese
                case .reflex: content.body = "英語でどう言う？　" + (Lessons.basics.randomElement() ?? phrase).japanese
                case .word: content.body = phrase.vocabulary ?? phrase.english
                case .mistake:
                    guard let previous = calendar.date(byAdding: .day, value: -1, to: date),
                          let records = data.reviews,
                          records.values.contains(where: { review in
                              guard let missed = review.lastMistake else { return false }
                              return calendar.isDate(missed, inSameDayAs: previous)
                          }) else { continue }
                    content.body = "学習記録で、昨日の間違いを復習しましょう。"
                case .news:
                    if plan.includeHeadline == true,
                       let item = freshHeadline(in: data, now: now, fire: fire) {
                        content.body = "\(item.source)「\(item.title.prefix(80))」\nWhat do you think about this news?"
                    } else {
                        content.body = "Which headline caught your eye today, and why?"
                    }
                }
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                let id = "daily-study-\(index)-\(day)"
                scheduled.append(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
        return scheduled
    }

    // Evaluate freshness at delivery time, including requests scheduled for tomorrow.
    private static func freshHeadline(in data: StudyData, now: Date, fire: Date) -> NewsArticle? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func parse(_ date: String) -> Date? { full.date(from: date) ?? plain.date(from: date) }
        var latest: NewsArticle?
        var newest = fire.addingTimeInterval(-86_400)
        for article in data.custom.compactMap(\.news) {
            guard article.link != nil, !article.title.trimmed.isEmpty, !article.source.trimmed.isEmpty,
                  let published = parse(article.publishedAt), let fetched = parse(article.fetchedAt),
                  published > newest, published <= fetched, fetched <= now else { continue }
            newest = published
            latest = article
        }
        return latest
    }
}

struct ReminderPreferences: View {
    @EnvironmentObject private var study: Study
    @State private var plan = ReminderSettings()
    @State private var result = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                Picker("基準時刻", selection: $plan.hour) {
                    ForEach(0...22, id: \.self) { hour in Text("\(hour) 時").tag(hour) }
                }
                ForEach(Array(ReminderKind.allCases.enumerated()), id: \.offset) { index, kind in
                    Toggle(isOn: Binding(
                        get: { plan.kinds.contains(kind) },
                        set: { enabled in
                            if enabled { plan.kinds.insert(kind) } else { plan.kinds.remove(kind) }
                        }
                    )) {
                        VStack(alignment: .leading) {
                            Text(kind.rawValue)
                            Text(String(format: "%02d:%02d", plan.hour + index / 4, index * 15 % 60))
                                .font(.caption.monospacedDigit()).foregroundStyle(Color.detail)
                        }
                    }
                }
                if plan.kinds.contains(.news) {
                    Toggle("保存したニュースの見出しを通知に表示", isOn: Binding(
                        get: { plan.includeHeadline == true },
                        set: { plan.includeHeadline = $0 }
                    ))
                    Text("オンにすると、掲載から24時間以内の見出しと媒体名がロック画面にも表示されます。該当する教材がない日は一般的な質問を表示します。").supportText()
                }
            } footer: {
                Text("端末の時刻に合わせて最大1週間分を予約し、アプリを開くと更新します。前日に誤答がある場合だけ復習を通知します。会議メモや検索語は表示しません。")
            }
            Section {
                Button("通知設定を保存") {
                    saving = true
                    Task { @MainActor in
                        defer { saving = false }
                        do {
                            let ok = try await StudyReminders.save(plan, data: study.data)
                            result = ok ? "設定を保存しました。" : "iPhoneの設定で通知を許可してください。"
                        } catch { result = "通知を予約できませんでした。再度お試しください。" }
                    }
                }
                if !result.isEmpty { Text(result).supportText() }
            }
        }
        .onAppear { plan = StudyReminders.settings }
        .disabled(saving)
        .navigationTitle("学習リマインダー")
    }
}
