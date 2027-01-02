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
                    NavigationLink("学習リマインダー") { ReminderPreferences() }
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
                if let client = study.client {
                    AIUsageSection(client: client)
                }
                Section("データの送信先") {
                    Label("DeepSeek または Kimi", systemImage: "sparkles")
                    Text("お題とメモを作問に使います。AI判定をオンにすると、登録例と一致しない回答を問題と一緒に送信します。").supportText()
                    Label("OpenAI", systemImage: "waveform")
                    Text("録音、会話内容、読み上げる文章を送信します。読み上げはAI生成音声です。手動録音は画面を閉じると破棄します。ハンズフリーでは開始後、画面ロック中もマイクを使用します。").supportText()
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
            message = ""
            if remove { dismiss() }
        } catch {
            message = error.localizedDescription
        }
    }
}

struct PhraseDetails: View {
    let phrase: Phrase
    var deck: Deck? = nil

    var body: some View {
        if let vocabulary = phrase.vocabulary {
            Label(vocabulary, systemImage: "book").font(.subheadline.weight(.medium))
        }
        if let background = phrase.background { Text(background).supportText() }
        if let article = deck?.news, let url = article.link {
            Link("\(article.source)　\(article.title)", destination: url).font(.footnote)
            Text("掲載 \(NewsArticle.dateLabel(article.publishedAt))　取得 \(NewsArticle.dateLabel(article.fetchedAt)) JST")
                .supportText()
        }
    }
}

struct DeckLibrary: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Deck?
    @State private var detail: Deck?
    @State private var search = ""
    @State private var favoritesOnly = false

    private var sections: [String: [Deck]] {
        let filtered = study.data.decks.filter { deck in
            if favoritesOnly && !study.data.favorites.contains(where: { $0.hasPrefix(deck.id + "/") }) {
                return false
            }
            let term = search.trimmed
            return term.isEmpty || deck.title.localizedCaseInsensitiveContains(term)
                || deck.category?.localizedCaseInsensitiveContains(term) == true
                || deck.phrases.contains { phrase in
                    phrase.japanese.localizedCaseInsensitiveContains(term)
                    || phrase.english.localizedCaseInsensitiveContains(term)
                    || phrase.vocabulary?.localizedCaseInsensitiveContains(term) == true
                }
        }
        return Dictionary(grouping: filtered) { deck in
            if deck.bundled { return "基本教材" }
            return deck.category?.trimmed.nonEmpty ?? "マイ教材"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Toggle("お気に入りのある教材", isOn: $favoritesOnly)
                let groups = sections
                if groups.isEmpty {
                    ContentUnavailableView("教材がありません", systemImage: "books.vertical")
                }
                ForEach(groups.keys.sorted(), id: \.self) { category in
                    Section(category) {
                        ForEach(groups[category] ?? []) { deck in
                            row(deck)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "テーマ、日英フレーズ、単語")
            .navigationDestination(isPresented: Binding(get: { detail != nil },
                                                         set: { if !$0 { detail = nil } })) {
                if let detail { DeckDetail(deck: detail) }
            }
            .navigationTitle("教材を選ぶ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .confirmationDialog("この教材・専用音声とお気に入りの登録を削除しますか？",
                                isPresented: Binding(get: { deleting != nil },
                                                     set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { deck in
                Button("削除", role: .destructive) {
                    let wasActive = study.deck.id == deck.id
                    study.data.remove(deck.id)
                    audio.removeOffline(deck.tracks, keeping: study.data.custom.flatMap(\.tracks))
                    if wasActive { study.select(Deck.basic.id, audio: audio) }
                }
            }
        }
    }

    private func row(_ deck: Deck) -> some View {
        HStack {
            Button {
                study.select(deck.id, audio: audio)
                dismiss()
            } label: {
                HStack {
                    Image(systemName: deck.id == study.deck.id ? "checkmark.circle.fill" : "book.closed")
                        .foregroundStyle(Color.brand)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(deck.title).font(.headline).foregroundStyle(Color.ink)
                        HStack {
                            Text("\(deck.phrases.count) フレーズ")
                            if !deck.bundled, let date = deck.createdAt {
                                Text(date, style: .date)
                            }
                            if deck.bundled || audio.hasOffline(deck.tracks) {
                                Image(systemName: "checkmark.icloud").accessibilityLabel("端末に保存済み")
                            }
                        }.supportText()
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                detail = deck
            } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("教材の詳細・音声の管理")
            .frame(width: 56)
        }
        .swipeActions {
            if !deck.bundled {
                Button("削除", role: .destructive) { deleting = deck }
                    .disabled(audio.downloads > 0 || audio.reserved)
            }
        }
    }
}

private struct DeckDetail: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    let deck: Deck
    @State private var draft: Deck
    @State private var action: String?
    @State private var operation: Task<Void, Never>?
    @State private var status = ""

    init(deck: Deck) {
        self.deck = deck
        _draft = State(initialValue: deck)
    }

    private var records: [ReviewItem] {
        let keys = Set(deck.phrases.map(\.reviewID))
        return study.data.reviewItems().filter { keys.contains($0.id) }
    }

    var body: some View {
        Form {
            Section("教材") {
                if deck.bundled {
                    Text(deck.title)
                } else {
                    TextField("教材名", text: $draft.title)
                    TextField("テーマ", text: Binding(get: { draft.category ?? "" }, set: { draft.category = $0 }))
                    VoicePicker(voice: Binding(get: { draft.voice ?? "coral" }, set: { draft.voice = $0 }))
                    if let date = deck.createdAt { LabeledContent("作成日") { Text(date, style: .date) } }
                }
                if let summary = deck.summary { Text(summary).font(.subheadline) }
                if !records.isEmpty { NavigationLink("学習履歴") { ReviewHistory(records: records) } }
            }
            if !deck.bundled { offline }
            Section("フレーズ") {
                ForEach(draft.phrases.indices, id: \.self) { index in
                    NavigationLink {
                        PhraseEditor(phrase: $draft.phrases[index], readOnly: deck.bundled, deck: deck)
                    } label: {
                        Text(draft.phrases[index].japanese)
                    }
                }
            }
        }
        .disabled(operation != nil)
        .navigationTitle("教材の詳細")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if operation != nil {
                    Button("中止") { operation?.cancel() }
                } else if !deck.bundled {
                    Button("保存") { save() }
                        .disabled(draft.title.trimmed.isEmpty || draft.title.count > 100
                                  || audio.reserved || deck == draft)
                }
            }
        }
        .onDisappear { operation?.cancel() }
        .confirmationDialog(action == "remove" ? "この教材専用の音声を端末から削除しますか？" :
                                "フレーズをOpenAIへ送信します。利用料がかかります。",
                            isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                            titleVisibility: .visible, presenting: action) { selected in
            if selected == "remove" {
                Button("音声を削除", role: .destructive) {
                    audio.removeOffline(deck.tracks,
                        keeping: study.data.custom.filter { $0.id != deck.id }.flatMap(\.tracks))
                    status = "他の教材と共有している音声は残しました。"
                }
            } else {
                Button(selected == "replace" ? "再生成" : "保存") { download(replace: selected == "replace") }
            }
        }
    }

    private var offline: some View {
        Section("オフライン音声") {
            if operation != nil {
                ProgressView("日英の音声を保存中…")
            } else if draft.tracks != deck.tracks {
                Text("編集した内容を保存すると、新しい音声を作れます。").supportText()
            } else {
                let ready = audio.hasOffline(deck.tracks)
                Label(ready ? "端末に保存済み" : "未保存の音声があります",
                      systemImage: ready ? "checkmark.circle.fill" : "arrow.down.circle")
                if !ready {
                    Button("不足分を生成して保存") { action = "save" }
                }
                Button("音声をすべて再生成") { action = "replace" }
                Button("端末の音声を削除", role: .destructive) { action = "remove" }
            }
            if !status.isEmpty { Text(status).supportText() }
        }.disabled(audio.reserved)
    }

    private func save() {
        draft.title = draft.title.trimmed
        study.data.update(draft)
        if draft.tracks != deck.tracks {
            audio.removeOffline(deck.tracks, keeping: study.data.custom.flatMap(\.tracks))
            if study.deck.id == deck.id { study.select(deck.id, audio: audio) }
        }
        dismiss()
    }

    private func download(replace: Bool) {
        guard operation == nil else { return }
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                try await audio.saveOffline(deck.tracks, regenerate: replace)
                status = "再生の準備ができました。"
            } catch {
                status = Task.isCancelled ? "中止しました。作成済みの音声は保存されています。" : error.localizedDescription
            }
        }
    }
}

private struct PhraseEditor: View {
    @Binding var phrase: Phrase
    let readOnly: Bool
    let deck: Deck
    @Environment(\.dismiss) private var dismiss
    @State private var japanese = ""
    @State private var english = ""
    @State private var note = ""

    var body: some View {
        Form {
            Section("日本語") { TextField("日本語", text: $japanese, axis: .vertical).disabled(readOnly) }
            Section("英語") { TextField("英語", text: $english, axis: .vertical).disabled(readOnly) }
            Section("解説") { TextField("解説", text: $note, axis: .vertical).disabled(readOnly) }
            PhraseDetails(phrase: phrase, deck: deck)
            if !readOnly {
                Button("編集内容を反映") {
                    let changed = phrase.japanese != japanese.trimmed || phrase.english != english.trimmed
                    phrase = Phrase(japanese: japanese.trimmed, english: english.trimmed,
                                    alternatives: changed ? [] : phrase.alternatives, point: note.trimmed,
                                    vocabulary: changed ? nil : phrase.vocabulary,
                                    background: changed ? nil : phrase.background)
                    dismiss()
                }
                .disabled(japanese.trimmed.isEmpty || english.trimmed.isEmpty
                          || japanese.count > 100 || english.count > 180 || note.count > 300)
                Text("日英文の変更で別解と復習記録がリセットされます。教材の詳細で「保存」を押すと確定します。").supportText()
            }
        }
        .onAppear {
            japanese = phrase.japanese
            english = phrase.english
            note = phrase.point
        }
        .navigationTitle("フレーズ")
    }
}

struct VoicePicker: View {
    @Binding var voice: String
    var body: some View {
        Picker("読み上げ音声", selection: $voice) {
            Text("Coral").tag("coral")
            Text("Alloy").tag("alloy")
            Text("Nova").tag("nova")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
