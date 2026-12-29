import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showEnglish") private var showEnglish = true
    @AppStorage("gradeAI") private var gradeAI = false
    @AppStorage("speakReplies") private var speakReplies = true
    @State private var server = ""
    @State private var pass = ""
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("学習") {
                    Toggle("聞き流しで英語を表示", isOn: $showEnglish)
                    Toggle("AI英会話の返答を読み上げる", isOn: $speakReplies)
                    Toggle("別解をAIで判定", isOn: $gradeAI)
                        .disabled(study.client == nil)
                }
                Section {
                    TextField("https://…", text: $server)
                        .textContentType(.URL).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(study.client == nil ? "練習用パスワード" : "変更するときだけ入力",
                                text: $pass)
                        .textContentType(.password)
                    if !message.isEmpty { Text(message).foregroundStyle(.red).font(.footnote) }
                    Button("接続設定を保存") { configure(remove: false) }
                        .disabled(server.trimmed.isEmpty)
                    if study.client != nil {
                        Button("接続設定を削除", role: .destructive) { configure(remove: true) }
                    }
                } header: {
                    Text(study.client == nil ? "AIサーバー・未設定" : "AIサーバー・設定済み")
                } footer: {
                    Text("管理者が用意したモバイルAPIのHTTPSアドレスを入力してください。接続情報はこのiPhoneのキーチェーンに保存します。APIキーは入力しないでください。")
                }
                Section("データの送信先") {
                    Label("DeepSeek または Kimi", systemImage: "sparkles")
                    Text("お題とメモを作問に使います。AI判定をオンにすると、登録例と一致しない回答を問題と一緒に送信します。").supportText()
                    Label("OpenAI", systemImage: "waveform")
                    Text("録音、会話内容、読み上げる文章を送信します。読み上げはAI生成音声です。録音はバックグラウンドに移ると破棄します。").supportText()
                    Text("AI機能にはAPI利用料がかかります。個人情報や機密情報を含めないでください。").supportText()
                }
            }
            .navigationTitle("設定").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }.onAppear { server = study.client?.server ?? "" }
        }
    }

    private func configure(remove: Bool) {
        do {
            if remove {
                try AIClient.clear()
                gradeAI = false
            } else {
                try AIClient.save(server: server, password: pass)
            }
            pass = ""
            audio.stop()
            study.client = AIClient.load()
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}

struct StatsView: View {
    @EnvironmentObject private var study: Study
    @Environment(\.dismiss) private var dismiss
    private var stats: DailyStats { study.data.stats }

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("聞き流し", value: String.clock(Double(stats.seconds)))
                LabeledContent("回答した回数", value: "\(stats.attempts) 回")
                LabeledContent("正解した回数", value: "\(stats.hits) 回")
                LabeledContent("うち定期出題", value: "\(stats.periodic) 回")
                LabeledContent("英会話での発言", value: "\(stats.turns) 回")
            }
            .navigationTitle("今日の学習記録").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct DeckLibrary: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Deck?

    var body: some View {
        NavigationStack {
            List {
                ForEach(study.data.decks) { deck in
                    Button {
                        study.select(deck.id, audio: audio)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: deck.bundled ? "books.vertical" : "sparkles")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(deck.title).font(.headline).foregroundStyle(Color.ink)
                                Text("\(deck.phrases.count) フレーズ").supportText()
                            }
                            Spacer()
                            if deck.id == study.deck.id { Image(systemName: "checkmark") }
                        }.padding(.vertical, 5)
                    }
                    .swipeActions {
                        if !deck.bundled {
                            Button("削除", role: .destructive) { deleting = deck }
                        }
                    }
                }
            }
            .navigationTitle("教材を選ぶ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .confirmationDialog("この教材とお気に入りの登録を削除しますか？",
                                isPresented: Binding(get: { deleting != nil },
                                                     set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { deck in
                Button("削除", role: .destructive) {
                    let wasActive = study.deck.id == deck.id
                    study.data.remove(deck.id)
                    if wasActive { study.select(Deck.basic.id, audio: audio) }
                }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct CreateDeck: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var topic = ""
    @State private var notes = ""
    @State private var count = 5
    @State private var level = Level.standard
    @State private var errorText = ""
    @State private var progress: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("テーマ") {
                    TextField("例　海外出張でのあいさつ", text: $topic)
                    TextField("会議メモ（任意）", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                }
                Section("難易度") { LevelPicker(level: $level) }
                Section("フレーズ数") {
                    Picker("フレーズ数", selection: $count) {
                        ForEach([3, 5, 10], id: \.self) { n in Text("\(n) 問").tag(n) }
                    }.pickerStyle(.segmented)
                }
                Section {
                    if !errorText.isEmpty { Text(errorText).font(.footnote).foregroundStyle(.red) }
                    if study.client == nil {
                        Button("AIサーバーを設定") { study.sheet = .settings }
                    } else {
                        Button(action: create) {
                            if progress != nil {
                                HStack { ProgressView(); Text("作成中…") }
                            } else {
                                Label("作成して保存", systemImage: "sparkles")
                            }
                        }.disabled(topic.trimmed.isEmpty && notes.trimmed.isEmpty)
                    }
                } footer: {
                    Text("テーマまたはメモをDeepSeekかKimiに送信します。生成した教材はこの端末に保存し、初回再生時にOpenAIで音声を作ります。メモには機密情報を含めないでください。")
                }
            }
            .disabled(progress != nil)
            .navigationTitle("お題を作る").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { progress?.cancel(); dismiss() }
                }
            }
        }.onDisappear { progress?.cancel() }
    }

    private func create() {
        guard let client = study.client, progress == nil else { return }
        guard topic.unicodeScalars.count <= 120, notes.unicodeScalars.count <= 6000 else {
            errorText = "テーマは120文字、メモは6000文字までです。"
            return
        }
        errorText = ""
        progress = Task { @MainActor in
            defer { progress = nil }
            do {
                let result = try await client.generate(topic: topic.trimmed, notes: notes.trimmed,
                                                       level: level.rawValue, count: count)
                try Task.checkCancellation()
                let deck = Deck(id: UUID().uuidString, title: result.title, phrases: result.phrases)
                study.data.custom.insert(deck, at: 0)
                study.select(deck.id, audio: audio)
                dismiss()
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}
