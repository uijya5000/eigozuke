import SwiftUI
import Combine
import UserNotifications

/// The time between questions starts on a correct answer. A wrong answer
/// leaves the session at the same question, regardless of the elapsed time.
struct Round: Codable {
    let goal: Int
    let interval: Int
    var correct = 0
    var deadline: Date?
    var pausedSeconds: Int?
    var done: Bool { correct >= goal }
    var waiting: Bool { deadline != nil || pausedSeconds != nil }

    mutating func solve(at now: Date) {
        guard !waiting, !done else { return }
        correct += 1
        if !done { deadline = now.addingTimeInterval(Double(interval)) }
    }

    func remaining(at now: Date) -> Int {
        pausedSeconds ?? max(0, Int(ceil(deadline?.timeIntervalSince(now) ?? 0)))
    }

    mutating func pause(at now: Date) {
        guard deadline != nil else { return }
        pausedSeconds = remaining(at: now)
        deadline = nil
    }

    mutating func resume(at now: Date) {
        guard let pausedSeconds else { return }
        deadline = now.addingTimeInterval(Double(pausedSeconds))
        self.pausedSeconds = nil
    }

    mutating func advance() {
        pausedSeconds = nil
        deadline = nil
    }
}

struct PendingInterval: Codable {
    let round: Round
    let deckID: String?
    let first: Int
}

struct IntervalView: View {
    let active: Bool
    @EnvironmentObject private var lesson: Immersion
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.scenePhase) private var phase
    @AppStorage("goal") private var goal = 3
    @AppStorage("interval") private var interval = 60
    @AppStorage("reminder") private var reminder = false
    @State private var selected = ""
    @State private var source: Deck?
    @State private var first = 0
    @State private var round: Round?
    @State private var now = Date()
    @State private var feedback = ""
    @State private var permission: Task<Void, Never>?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let reminderID = "next-question"

    private var index: Int {
        (first + (round?.correct ?? 0)) % (source?.phrases.count ?? Lessons.meetings.count)
    }
    private var meeting: Meeting? { source == nil ? Lessons.meetings[index] : nil }
    private var phrase: Phrase {
        if let source { return source.phrases[index] }
        let item = Lessons.meetings[index]
        return Phrase(japanese: item.task, english: item.english,
                      alternatives: item.alternatives, point: item.hint)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let round {
                    progress(round)
                    if round.done {
                        completed(round)
                    } else if round.waiting {
                        waitView(round)
                    } else {
                        ExerciseView(phrase: phrase, meeting: meeting, periodic: true,
                                     promptAudio: prompt, exampleAudio: example,
                                     next: advance, solved: solve)
                            .id(round.correct).panel()
                    }
                } else {
                    setup
                }
            }.padding(16).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: study.data.custom.count) { old, new in
            if new > old && active { selected = study.data.custom.first?.id ?? "" }
            if !study.data.custom.contains(where: { $0.id == selected }) { selected = "" }
        }
        .onAppear { restoreIfNeeded() }
        .onChange(of: active) { _, value in
            if value {
                restoreIfNeeded()
            } else {
                permission?.cancel()
                round?.pause(at: Date())
                cancelReminder()
            }
        }
        .onChange(of: phase) { _, value in if value == .active { checkDeadline() } }
        .onReceive(timer) { _ in checkDeadline() }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            SceneHeader(image: "meeting", title: "定期出題")
            VStack(alignment: .leading, spacing: 17) {
                Button {
                    if !selected.isEmpty { study.select(selected, audio: audio) }
                    lesson.open(.periodic)
                    lesson.config.goal = goal
                    lesson.config.interval = interval
                } label: {
                    Label("ロック中の音声練習を設定", systemImage: "mic.fill")
                }.buttonStyle(ActionStyle(primary: false))
                Text("会議の英語を、少しずつ").font(.title2.bold())
                Text("最初の1問はすぐに再生します。正解すると、指定した時間のあとに次の問題が流れます。")
                    .supportText()
                HStack {
                    Text("教材").font(.headline)
                    Spacer()
                    Picker("教材", selection: $selected) {
                        Text("収録済みの会議").tag("")
                        ForEach(study.data.decks) { deck in Text(deck.title).tag(deck.id) }
                    }.labelsHidden()
                }
                Button { study.sheet = .create } label: {
                    Label("AIでお題を作る", systemImage: "sparkles").font(.subheadline.bold())
                }
                Divider()
                HStack {
                    Label("出題間隔", systemImage: "clock").font(.headline)
                    Spacer()
                    Picker("出題間隔", selection: $interval) {
                        ForEach([10, 30, 60, 180, 300, 600, 900, 1800], id: \.self) { time in
                            Text(time < 60 ? "\(time) 秒" : "\(time / 60) 分").tag(time)
                        }
                    }.labelsHidden()
                }
                Text("目標の正解数").font(.headline)
                Picker("目標の正解数", selection: $goal) {
                    ForEach([1, 3, 5, 10], id: \.self) { n in Text("\(n) 問").tag(n) }
                }.pickerStyle(.segmented)
                Toggle("画面を閉じたら通知でお知らせ", isOn: $reminder)
                    .font(.subheadline)
                Text("自動再生はこの画面を開いている間だけです。ロック中は通知をタップして続けられます。")
                    .supportText()
                Button(action: start) {
                    Label("定期出題を始める", systemImage: "play.fill")
                }.buttonStyle(ActionStyle()).disabled(permission != nil)
            }.padding(20)
        }.panel()
    }

    private func progress(_ session: Round) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text("正解  \(session.correct) / \(session.goal) 問").font(.headline)
                Spacer()
                if !session.done {
                    Button("終了", action: end).frame(minHeight: 40)
                }
            }
            ProgressView(value: Double(session.correct), total: Double(session.goal))
        }.padding(16).panel()
    }

    private func waitView(_ session: Round) -> some View {
        VStack(spacing: 21) {
            Label("正解です！", systemImage: "checkmark.circle.fill")
                .font(.title3.bold()).foregroundStyle(Color.teal)
            Text(feedback).multilineTextAlignment(.center)
            Divider()
            Text(session.pausedSeconds == nil ? "次の問題まで" : "一時停止中").supportText()
            Text(String.clock(Double(session.remaining(at: now))))
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(Color.brand)
            HStack {
                Button(session.pausedSeconds == nil ? "一時停止" : "再開") {
                    now = Date()
                    if session.pausedSeconds == nil {
                        round?.pause(at: now)
                        cancelReminder()
                    } else {
                        round?.resume(at: now)
                        scheduleReminder()
                    }
                }.buttonStyle(ActionStyle(primary: false))
                Button("今すぐ次へ", action: advance).buttonStyle(ActionStyle())
            }
        }.padding(20).panel()
    }

    private func completed(_ session: Round) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 54))
                .foregroundStyle(Color.teal)
            Text("\(session.goal) 問正解！").font(.title.bold())
            Text(feedback).multilineTextAlignment(.center)
            Button("設定に戻る", action: end).buttonStyle(ActionStyle())
        }.padding(22).panel()
    }

    private func start() {
        guard permission == nil else { return }
        permission = Task { @MainActor in
            defer { permission = nil }
            if reminder && goal > 1 {
                let allowed = try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
                guard !Task.isCancelled else { return }
                if allowed != true {
                    reminder = false
                    study.notice = "通知はオフです。出題画面を開いたまま続けられます。"
                }
            }
            guard !Task.isCancelled else { return }
            source = study.data.decks.first { $0.id == selected }
            first = source == nil ? study.data.nextMeeting : 0
            round = Round(goal: goal, interval: interval)
            prompt()
        }
    }

    private func prompt() {
        if let meeting {
            audio.playMeeting(id: meeting.id, part: "question", text: meeting.prompt)
        } else if let source {
            audio.playSample(source.tracks[index], english: false)
        }
    }

    private func example() {
        if let meeting {
            audio.playMeeting(id: meeting.id, part: "example", text: meeting.english)
        } else if let source {
            audio.playSample(source.tracks[index], english: true)
        }
    }

    private func solve(_ comment: String) {
        if let meeting {
            feedback = meeting.reply
            study.data.nextMeeting = (index + 1) % Lessons.meetings.count
            audio.playMeeting(id: meeting.id, part: "reply", text: meeting.reply)
        } else {
            feedback = comment + "\n" + phrase.english
            example()
        }
        now = Date()
        round?.solve(at: now)
        scheduleReminder()
    }

    private func restoreIfNeeded() {
        guard active, round == nil, let saved = study.data.pending else { return }
        if let id = saved.deckID {
            guard let deck = study.data.decks.first(where: { $0.id == id && !$0.phrases.isEmpty }) else {
                cancelReminder()
                return
            }
            source = deck
            selected = id
        }
        first = saved.first
        now = Date()
        feedback = "前回の続きから再開します。"
        round = saved.round
    }

    private func checkDeadline() {
        guard active, phase == .active, study.sheet == nil, let deadline = round?.deadline else { return }
        now = Date()
        if now >= deadline { advance() }
    }

    private func advance() {
        cancelReminder()
        round?.advance()
        prompt()
    }

    private func end() {
        cancelReminder()
        audio.stop()
        round = nil
        source = nil
    }

    private func scheduleReminder() {
        guard reminder, let round, let deadline = round.deadline else { return }
        study.data.pending = PendingInterval(round: round, deckID: source?.id, first: first)
        let content = UNMutableNotificationContent()
        content.title = "えいご漬け"
        content.body = "次の問題に挑戦しましょう。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, deadline.timeIntervalSinceNow),
                                                       repeats: false)
        let request = UNNotificationRequest(identifier: reminderID, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if error != nil {
                Task { @MainActor in study.notice = "通知を予約できませんでした。" }
            }
        }
    }

    private func cancelReminder() {
        if study.data.pending != nil { study.data.pending = nil }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [reminderID])
        center.removeDeliveredNotifications(withIdentifiers: [reminderID])
    }
}
