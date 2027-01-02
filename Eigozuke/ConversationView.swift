import SwiftUI

struct ChatDraft {
    var kind = 0
    var place = "カフェで注文"
    var role = "会話の相手"
    var purpose = "会議の説明"
    var memo = ""
    var topic = ""
    var news: NewsArticle?

    var context: ChatScene {
        switch kind {
        case 1: return ChatScene(name: "指定テーマ", scenario: topic.trimmed, role: role)
        case 2: return ChatScene(name: "会議の練習", scenario: purpose + "\n" + memo.trimmed, role: role)
        case 3: return ChatScene(name: "ニュース", scenario: "選んだ見出しについて英語で質問する", role: role, news: news)
        default: return ChatScene(name: place, scenario: place, role: role, isPrivate: false)
        }
    }
    var valid: Bool {
        if context.scenario.unicodeScalars.count > 6000 || role.trimmed.isEmpty || role.count > 80 { return false }
        switch kind {
        case 1: return !topic.trimmed.isEmpty
        case 2: return !memo.trimmed.isEmpty
        case 3: return news?.link != nil
        default: return true
        }
    }
}

struct ChatOptions: View {
    @Binding var draft: ChatDraft
    @State private var news = false
    var body: some View {
        Group {
            Picker("話題", selection: $draft.kind) {
                Text("日常").tag(0)
                Text("テーマ").tag(1)
                Text("議事録").tag(2)
                Text("ニュース").tag(3)
            }.pickerStyle(.segmented)
            switch draft.kind {
            case 0:
                HStack {
                    Text("場面").font(.headline)
                    Spacer()
                    Picker("場面", selection: $draft.place) {
                        ForEach(["カフェで注文", "買い物・返品", "海外旅行", "ホテルにチェックイン", "レストラン",
                                 "道案内", "初対面の雑談", "週末の予定"], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }
            case 1: editor("例　海外事業の戦略", $draft.topic)
            case 2:
                Picker("練習内容", selection: $draft.purpose) {
                    ForEach(["会議の説明", "意思決定の理由", "進捗報告", "課題の説明", "海外担当者への説明", "想定問答"],
                            id: \.self) { Text($0).tag($0) }
                }
                editor("送信を許可された範囲だけ貼り付け", $draft.memo)
                Text("この欄の内容を確認してください。会話の開始後、OpenAIに送ります。公開検索には使用しません。").supportText()
            default:
                if let article = draft.news {
                    Text(article.title).font(.headline)
                    Text("\(article.source)  ·  掲載 \(NewsArticle.dateLabel(article.publishedAt))\n取得 \(NewsArticle.dateLabel(article.fetchedAt))").supportText()
                    if let link = article.link { Link("情報源を開く", destination: link) }
                }
                Button { news = true } label: { Label("ニュースを選ぶ", systemImage: "newspaper") }
                    .sheet(isPresented: $news) { NewsView { draft.news = $0 } }
            }
            HStack {
                Text("AIの役割").font(.subheadline.bold())
                TextField("例　取引先の担当者", text: $draft.role).multilineTextAlignment(.trailing)
            }
            if draft.context.scenario.unicodeScalars.count > 6000 || draft.role.count > 80 {
                Text("話題は6,000文字以内、役割は80文字以内で入力してください。").supportText()
            }
        }
    }

    private func editor(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text, axis: .vertical).lineLimit(3...7)
            .padding(14).background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ConversationView: View {
    @EnvironmentObject private var lesson: Immersion
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @AppStorage("speakReplies") private var speakReplies = true
    @State private var level = Level.standard
    @State private var options = ChatDraft()
    @State private var speed = 1.0
    @State private var coach: AICoaching?
    @State private var showHint = false
    @State private var review = ""
    @State private var conversation = ""
    @State private var history: [AIMessage] = []
    @State private var draft = ""
    @State private var request: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var errorText = ""
    @State private var confirmEnd = false
    @FocusState private var typing: Bool

    private var title: String { options.context.name }

    var body: some View {
        ZStack {
            if conversation.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        SceneHeader(image: "live", title: "AI英会話")
                        setup
                    }.panel().padding(16).frame(maxWidth: 600).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
            } else {
                room
            }
        }
        .onDisappear {
            if request != nil {
                cancel()
                errorText = "通信を中断しました。再送できます。"
            }
        }
        .onChange(of: study.client?.server) { _, _ in
            if !conversation.isEmpty { finish() }
        }
        .confirmationDialog("会話履歴を消去して終了しますか？",
                            isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("AIと振り返る") { send(reviewing: true) }
            Button("会話を終了", role: .destructive, action: finish)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("今日は何を話しますか？").font(.title2.bold())
            ChatOptions(draft: $options)
            HStack {
                Text("会話速度").font(.headline)
                Spacer()
                Picker("会話速度", selection: $speed) {
                    ForEach([0.75, 1, 1.25, 1.5], id: \.self) { value in
                        Text("\(value.formatted())×").tag(value)
                    }
                }.labelsHidden()
            }
            Text("難易度").font(.headline)
            LevelPicker(level: $level)
            Divider()
            Toggle("AIの返答を読み上げる", isOn: $speakReplies)
                .font(.subheadline)
            Text("話題と直近の会話、録音した音声をOpenAIに送ります。返答はAI生成音声です。会話履歴は終了時に消えます。")
                .supportText()
            if study.client?.consentGranted != true {
                Button { study.sheet = .settings } label: {
                    Label("AIサーバーを設定", systemImage: "gearshape")
                }.buttonStyle(ActionStyle())
            } else {
                Button(action: begin) {
                    Label("タップして会話する", systemImage: "bubble.left.and.bubble.right")
                }.buttonStyle(ActionStyle(primary: false)).disabled(!options.valid)
                Button {
                    lesson.open(.conversation, chat: options.context, level: level, speed: speed)
                    options.memo = ""
                } label: {
                    Label("ハンズフリーで練習", systemImage: "waveform")
                }.buttonStyle(ActionStyle()).disabled(!options.valid)
            }
        }.padding(20)
    }

    private var room: some View {
        VStack(spacing: 0) {
            HStack {
                Label(title, systemImage: "waveform").font(.headline).lineLimit(1)
                Spacer()
                if audio.sampling {
                    Button { audio.pause() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2)
                    }.accessibilityLabel("音声を停止")
                }
                Button("終了") { confirmEnd = true }.frame(minHeight: 44)
            }.padding(.horizontal, 17).background(.white)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(history.indices, id: \.self) { i in
                            bubble(history[i])
                        }
                        if let coach, !coach.correction.isEmpty {
                            Text(coach.correction).font(.subheadline).padding(14).panel()
                        }
                        if !review.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("振り返り").font(.headline)
                                Text(review).textSelection(.enabled)
                                Button("会話履歴を消して終了", action: finish).buttonStyle(ActionStyle())
                            }.padding(16).panel()
                        }
                        if request != nil {
                            HStack {
                                ProgressView("返答を待っています…")
                                Spacer()
                                Button("中止") {
                                    cancel()
                                    errorText = "通信を中断しました。"
                                }
                            }
                        }
                        if !errorText.isEmpty {
                            Text(errorText).supportText()
                            Button("もう一度送信") { send() }.disabled(request != nil || audio.recording)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: history.count) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: review) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: typing) { _, focused in
                    if focused { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            if !history.isEmpty && review.isEmpty {
                composer
            }
        }.frame(maxWidth: 600).frame(maxWidth: .infinity)
    }

    private func bubble(_ line: AIMessage) -> some View {
        let user = line.role == "user"
        return HStack(alignment: .bottom, spacing: 8) {
            if user { Spacer(minLength: 34) }
            Text(line.content)
                .textSelection(.enabled).padding(15)
                .foregroundStyle(user ? .white : Color.ink)
                .background(user ? Color.brand : Color.white, in: RoundedRectangle(cornerRadius: 20))
            if !user {
                Button { audio.speak(line.content, speed: speed) } label: {
                    Image(systemName: "speaker.wave.2.fill").frame(width: 40, height: 44)
                }.accessibilityLabel("返答を聞く").disabled(audio.recording)
                Spacer(minLength: 0)
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if let coach {
                DisclosureGroup("日本語ヒント", isExpanded: $showHint) {
                    Text(coach.hint).supportText()
                    Text(coach.example).font(.subheadline.bold()).textSelection(.enabled)
                }.font(.subheadline)
            }
            HStack {
                TextField("英語で返信", text: $draft, axis: .vertical)
                    .focused($typing).lineLimit(1...4)
                    .textInputAutocapitalization(.sentences)
                    .padding(12).background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
                    .disabled(audio.recording)
                Button(action: { send() }) {
                    Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("送信").disabled(draft.trimmed.isEmpty || audio.recording)
            }
            if !typing { VoiceInput(text: $draft) }
        }
        .disabled(request != nil)
        .padding(.horizontal, 15).padding(.vertical, 10).background(.white)
    }

    private func begin() {
        guard options.valid else { return }
        let context = options.context.scenario
        conversation = context
        send()
    }

    private func send(reviewing: Bool = false) {
        guard request == nil, let client = study.client else { return }
        let text = reviewing ? "" : draft.trimmed
        guard reviewing || history.isEmpty || !text.isEmpty else { return }
        guard text.unicodeScalars.count <= 1200 else {
            study.notice = "1回の発言は1200文字までです。"
            return
        }
        audio.pause()
        typing = false
        errorText = ""
        let outgoing = history + (text.isEmpty ? [] : [AIMessage(role: "user", content: text)])
        let token = UUID()
        requestID = token
        request = Task { @MainActor in
            defer { if requestID == token { request = nil } }
            do {
                let reply = try await client.coach(scenario: conversation, level: level.rawValue,
                                                   role: options.role, history: outgoing, news: options.context.news,
                                                   review: reviewing)
                try Task.checkCancellation()
                if reviewing {
                    review = reply.review.isEmpty ? reply.text : reply.review
                    return
                }
                if !text.isEmpty { study.recordTurn() }
                draft = ""
                coach = reply
                showHint = false
                history = outgoing + [AIMessage(role: "assistant", content: reply.text)]
                if speakReplies { audio.speak(reply.text, speed: speed) }
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }

    private func cancel() {
        request?.cancel()
        requestID = UUID()
        request = nil
    }

    private func finish() {
        cancel()
        audio.finishConversation()
        conversation = ""
        coach = nil
        options.memo = ""
        review = ""
        history = []
        draft = ""
        errorText = ""
    }
}
