import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var study: Study
    @Environment(\.dismiss) private var dismiss
    @State private var showAll = false
    @State private var queue: [ReviewItem] = []
    @State private var practicing = false
    private var items: [ReviewItem] { study.data.reviewItems() }
    private var due: [ReviewItem] { items.filter { study.data.reviewDue($0.phrase) } }
    private var missed: [ReviewItem] {
        items.filter { $0.record.misses > 0 }.sorted { $0.record.misses > $1.record.misses }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("集計期間", selection: $showAll) {
                        Text("今日").tag(false)
                        Text("累計").tag(true)
                    }.pickerStyle(.segmented)
                    summary(showAll ? study.data.total : study.data.stats)
                    LabeledContent("連続学習", value: "\(study.data.streak()) 日")
                }
                Section {
                    if due.isEmpty {
                        Text("いま復習する問題はありません。").supportText()
                    } else {
                        Button("復習を始める（\(due.count) 問）") {
                            queue = due
                            practicing = true
                        }
                    }
                    if !items.isEmpty {
                        NavigationLink("フレーズごとの記録") { ReviewHistory(records: items) }
                    }
                } header: {
                    Text("復習")
                } footer: {
                    Text("間違えた問題と発話までに3秒を超えた問題を優先します。復習で正解すると、次の出題は1、3、7、14、30日後へと延びます。反応時間はハンズフリーで発話を検出できた場合だけ記録します。")
                }
                if !missed.isEmpty {
                    Section("間違えたフレーズ・重要語") {
                        ForEach(missed.prefix(8)) { item in
                            NavigationLink {
                                ReviewPractice(queue: [item])
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.phrase.japanese)
                                    if let term = item.phrase.vocabulary { Text(term).supportText() }
                                    Text("誤答 \(item.record.misses) 回").supportText()
                                }
                            }
                        }
                    }
                }
                if let days = study.data.history, !days.isEmpty {
                    Section("過去の記録") {
                        ForEach(days.indices.reversed(), id: \.self) { index in
                            let day = days[index]
                            LabeledContent(day.date.formatted(date: .abbreviated, time: .omitted),
                                           value: "\(String.clock(Double(day.seconds))) ・ \(day.hits) / \(day.attempts) 問")
                        }
                    }
                }
            }
            .navigationTitle("学習記録").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $practicing) { ReviewPractice(queue: queue) }
            .onAppear { study.data.startDayIfNeeded() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }
        }
    }

    @ViewBuilder private func summary(_ stats: DailyStats) -> some View {
        LabeledContent("学習時間", value: String.clock(Double(stats.seconds)))
        LabeledContent("回答", value: "\(stats.attempts) 回")
        LabeledContent("正解 / 誤答", value: "\(stats.hits) / \(stats.attempts - stats.hits) 回")
        LabeledContent("正答率", value: stats.accuracy)
        LabeledContent("定期出題の正解", value: "\(stats.periodic) 回")
        LabeledContent("英会話での発言", value: "\(stats.turns) 回")
        LabeledContent("平均反応時間", value: stats.meanReaction.map { String(format: "%.1f 秒", $0) } ?? "未測定")
    }
}

struct ReviewHistory: View {
    let records: [ReviewItem]
    var body: some View {
        List(records) { item in
            let record = item.record
            VStack(alignment: .leading, spacing: 6) {
                Text(item.phrase.japanese).font(.headline)
                Text(item.phrase.english).foregroundStyle(Color.brand)
                Text("回答 \(record.attempts) 回　誤答 \(record.misses) 回").supportText()
                if let next = record.next { Text("次回復習 \(next.formatted(date: .abbreviated, time: .omitted))").supportText() }
                if let reaction = record.reaction {
                    Text("直近の発話開始まで \(String(format: "%.1f", reaction)) 秒").supportText()
                }
                if let duration = record.duration {
                    Text("回答時間 \(String(format: "%.1f", duration)) 秒").supportText()
                }
                if let pauses = record.pauses {
                    Text("発話中の無音 \(pauses) 回").supportText()
                }
            }.padding(.vertical, 6)
        }
        .navigationTitle("フレーズごとの記録")
    }
}

private struct ReviewPractice: View {
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [ReviewItem]
    @State private var index = 0

    init(queue: [ReviewItem]) {
        // Solving a question updates the parent list. Keep this session's queue stable.
        _queue = State(initialValue: queue)
    }

    var body: some View {
        ScrollView {
            if queue.indices.contains(index) {
                let item = queue[index]
                ExerciseView(phrase: item.phrase, meeting: item.meeting,
                             promptAudio: { play(item, english: false) },
                             exampleAudio: { play(item, english: true) },
                             next: { index += 1 }, deck: item.deck)
                    .id(index)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(Color.teal)
                    Text("今回の復習は終了です。").font(.headline)
                    Button("記録に戻る") { dismiss() }
                }.padding()
            }
        }
        .navigationTitle("復習 \(min(index + 1, queue.count)) / \(queue.count)")
        .onDisappear { if audio.sampling { audio.pause() } }
    }

    private func play(_ item: ReviewItem, english: Bool) {
        if let meeting = item.meeting {
            audio.playMeeting(id: meeting.id, part: english ? "example" : "question",
                              text: english ? meeting.english : meeting.prompt)
        } else if let deck = item.deck {
            audio.playSample(deck.tracks[item.index], english: english)
        }
    }
}
