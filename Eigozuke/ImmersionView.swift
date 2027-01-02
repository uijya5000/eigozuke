import SwiftUI

struct ImmersionView: View {
    @EnvironmentObject private var lesson: Immersion
    @EnvironmentObject private var study: Study
    @State private var detail = false
    @State private var confirm = false
    @State private var scene = ChatDraft()
    @State private var configuredScene = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if lesson.phase == .idle {
                    setup
                } else {
                    session
                    if lesson.phase == .finished { summary } else { controls }
                }
                if lesson.phase != .finished {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("「止めて」「終了」「Stop」でマイクと出題を終了します。")
                            Text("「一時停止」「再開」「もう一度」「ゆっくり話して」「ヒント」「答えを教えて」「次の問題」「Repeat」「Next」")
                            Text("電話やイヤホンの切断で音声が止まった場合は、出力先を確認してアプリから再開してください。")
                        }.supportText().padding(.top, 8)
                    } label: {
                        Label("声で操作するには", systemImage: "waveform").font(.subheadline.bold())
                    }.padding(17).panel()
                }
            }.padding(16).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("ロック中もマイクを使用します", isPresented: $confirm, titleVisibility: .visible) {
            Button("同意して開始") { lesson.start(); scene.memo = "" }
        } message: {
            Text(disclosure)
        }
    }

    private var disclosure: String {
        let grading = lesson.chatting ? "選んだ話題と直近の会話をOpenAIに送ります。"
            : "問題と回答を\(study.client?.providerName ?? "設定したAI")に送って採点します。"
        return "待機中の音声操作は端末内で認識します。回答中に検出した音声は周囲の声を含めOpenAIに送ります。" + grading
            + (lesson.config.systemVoice ? "" : " 読み上げる文章もOpenAIに送ります。")
    }

    private var setup: some View {
        VStack(spacing: 0) {
            SceneHeader(image: "live", title: "英語漬け")
            VStack(alignment: .leading, spacing: 16) {
                Text("声だけで、英語の練習").font(.title2.bold())
                Picker("練習の種類", selection: $lesson.config.kind) {
                    ForEach(LessonKind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                }.pickerStyle(.segmented)
                if lesson.chatting {
                    if let preset = lesson.scene, !configuredScene {
                        HStack {
                            Label(preset.name, systemImage: "bubble.left.and.bubble.right.fill").font(.headline)
                            Spacer()
                            Button("話題を変更") { lesson.scene = nil; configuredScene = true }
                        }
                        Text(preset.news?.title ?? preset.scenario).supportText().textSelection(.enabled)
                        Text("AIの役割　" + preset.role).supportText()
                    } else {
                        ChatOptions(draft: $scene)
                    }
                } else {
                    DeckBar()
                    Text(lesson.config.kind == .reflex
                         ? "日本語のあとに英語で答えます。お手本を聞いたら、すぐ次の問題です。"
                         : "最初の1問はすぐに出題します。解説を聞き終えた時点から次の出題までの時間を計ります。")
                        .supportText()
                }
                if lesson.chatting {
                    Toggle("会話をすぐに続ける", isOn: Binding(
                        get: { lesson.config.continuousChat != false },
                        set: { lesson.config.continuousChat = $0 }
                    )).font(.subheadline.bold())
                }
                if lesson.config.kind == .periodic || (lesson.chatting && lesson.config.continuousChat == false) {
                    HStack {
                        Label("出題間隔", systemImage: "timer").font(.subheadline.bold())
                        Spacer()
                        Picker("出題間隔", selection: $lesson.config.interval) {
                            ForEach(LessonSettings.intervals, id: \.self) { time in
                                Text(time < 60 ? "\(time) 秒" : "\(time / 60) 分").tag(time)
                            }
                            Text("ランダム").tag(0)
                        }.labelsHidden()
                    }
                }
                Text("目標正解数").font(.subheadline.bold())
                Picker("目標正解数", selection: $lesson.config.goal) {
                    ForEach([1, 3, 5, 10, 0], id: \.self) { n in
                        Text(n == 0 ? "継続" : "\(n) 問").tag(n)
                    }
                }.pickerStyle(.segmented)
                settings
                if study.client?.consentGranted == true {
                    Button {
                        if lesson.chatting && (lesson.scene == nil || configuredScene) { lesson.scene = scene.context }
                        confirm = true
                    } label: {
                        Label("英語漬けを始める", systemImage: "mic.fill")
                    }.buttonStyle(ActionStyle())
                        .disabled(lesson.chatting && (lesson.scene == nil || configuredScene) && !scene.valid)
                } else {
                    Button { study.sheet = .settings } label: {
                        Label("AI接続と送信先を設定", systemImage: "gearshape.fill")
                    }.buttonStyle(ActionStyle())
                }
                Text("マイクは学習中と一時停止後の最大2分間オンです。待機だけでAIへの送信はありません。")
                    .supportText()
            }.padding(18)
        }.panel()
    }

    private var settings: some View {
        DisclosureGroup(isExpanded: $detail) {
            VStack(alignment: .leading, spacing: 13) {
                Picker("英語レベル", selection: $lesson.config.level) {
                    ForEach(Level.allCases) { option in Text(option.label).tag(option.rawValue) }
                }.pickerStyle(.segmented)
                HStack {
                    Text("速度")
                    Spacer()
                    Picker("速度", selection: $lesson.config.rate) {
                        ForEach([0.75, 1, 1.25, 1.5], id: \.self) { speed in
                            Text("\(speed.formatted())×").tag(speed)
                        }
                    }.labelsHidden()
                }
                Stepper("上限 \(lesson.config.minutes) 分", value: $lesson.config.minutes, in: 5...180, step: 5)
                Stepper("無回答 \(lesson.config.maxMisses) 回で終了", value: $lesson.config.maxMisses, in: 1...10)
                Toggle("iPhoneの音声で読み上げる", isOn: $lesson.config.systemVoice)
                Text("回答にはネット接続と日本語の端末内音声認識が必要です。練習中の読み上げはAI生成音声です。").supportText()
            }.font(.subheadline).padding(.top, 12)
        } label: {
            HStack {
                Label("詳細", systemImage: "slider.horizontal.3").font(.subheadline.bold())
                Spacer()
                Text("\(Level(rawValue: lesson.config.level)?.label ?? "中級")  ·  \(lesson.config.rate.formatted())×  ·  \(lesson.config.minutes)分")
                    .supportText()
            }
        }
    }

    private var session: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(lesson.config.kind.rawValue, systemImage: "headphones").font(.headline)
                Spacer()
                Label(lesson.microphone ? "マイク使用中" : "マイク停止",
                      systemImage: lesson.microphone ? "mic.fill" : "mic.slash")
                    .font(.caption.bold()).foregroundStyle(lesson.microphone ? Color.rose : Color.detail)
            }
            Text(lesson.title).supportText()
            HStack {
                let p = lesson.progress
                Text(p.goal == 0 ? "正解 \(p.correct) 問" : "正解 \(p.correct) / \(p.goal) 問")
                    .font(.title3.bold())
                Spacer()
                if let since = lesson.since {
                    Text(since, style: .timer).monospacedDigit().multilineTextAlignment(.trailing)
                } else {
                    Text(String.clock(Double(lesson.elapsed))).monospacedDigit()
                }
            }
            if lesson.progress.goal > 0 {
                ProgressView(value: Double(lesson.progress.correct), total: Double(lesson.progress.goal))
            }
            VStack(spacing: 14) {
                Text(lesson.phase.rawValue).font(.subheadline.bold()).foregroundStyle(Color.brand)
                if let due = lesson.progress.due {
                    Text(timerInterval: min(Date(), due)...due, countsDown: true)
                        .font(.system(size: 41, weight: .bold, design: .rounded)).monospacedDigit()
                }
                if !lesson.prompt.isEmpty { Text(lesson.prompt).font(.title2.bold()) }
                if !lesson.example.isEmpty { Text(lesson.example).font(.headline).foregroundStyle(Color.brand) }
                if !lesson.answer.isEmpty { Text("回答　" + lesson.answer).font(.body) }
                if !lesson.feedback.isEmpty { Text(lesson.feedback) }
                if !lesson.measurement.isEmpty { Text(lesson.measurement).supportText()
                    Text("発音・流暢さは採点対象外です。").supportText() }
                if !lesson.status.isEmpty { Text(lesson.status).font(.headline) }
            }.multilineTextAlignment(.center).padding(18).frame(maxWidth: .infinity, minHeight: 150)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 18))
        }.padding(18).panel()
    }

    private var controls: some View {
        VStack(spacing: 15) {
            if !lesson.paused {
                HStack {
                    control(.previous, "前へ", "backward.end.fill")
                    control(.replay, "もう一度", "arrow.counterclockwise")
                    control(.hint, "ヒント", "lightbulb")
                    control(.answer, "お手本", "speaker.wave.2.fill")
                    control(.next, "次へ", "forward.end.fill")
                }.disabled(lesson.phase == .starting)
            }
            HStack {
                Button(lesson.paused ? "再開" : "一時停止") { lesson.perform(.toggle) }
                    .buttonStyle(ActionStyle()).disabled(lesson.phase == .starting)
                Button("終了") { lesson.perform(.stop) }.buttonStyle(ActionStyle(primary: false))
            }
        }.padding(16).panel()
    }

    private func control(_ action: LessonAction, _ title: String, _ symbol: String) -> some View {
        Button { lesson.perform(action) } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity, minHeight: 46)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("振り返り").font(.headline)
            Text("回答 \(lesson.progress.attempts) 回　正解 \(lesson.progress.correct) 回")
            ForEach(Array(lesson.corrections.suffix(6).enumerated()), id: \.offset) { item in
                Text(item.element).font(.subheadline).textSelection(.enabled)
            }
            Button("設定に戻る") { lesson.reset(); scene = ChatDraft(); configuredScene = false }
                .buttonStyle(ActionStyle())
        }.padding(18).panel()
    }
}
