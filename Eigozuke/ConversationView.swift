import SwiftUI

struct ConversationView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @AppStorage("speakReplies") private var speakReplies = true
    @State private var level = Level.standard
    @State private var topic = ""
    @State private var kind = 0
    @State private var scene = "カフェで注文"
    @State private var conversation = ""
    @State private var history: [AIMessage] = []
    @State private var draft = ""
    @State private var request: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var errorText = ""
    @State private var confirmEnd = false
    @FocusState private var typing: Bool

    private var scenario: String { kind == 0 ? scene : topic.trimmed }
    private var title: String {
        switch kind {
        case 1: return "テーマで英会話"
        case 2: return "会議の練習"
        default: return scene
        }
    }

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
            Button("会話を終了", role: .destructive, action: finish)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("今日は何を話しますか？").font(.title2.bold())
            Picker("話題", selection: $kind) {
                Text("日常英会話").tag(0)
                Text("テーマ指定").tag(1)
                Text("会議メモ").tag(2)
            }.pickerStyle(.segmented)
            if kind == 0 {
                HStack {
                    Text("場面").font(.headline)
                    Spacer()
                    Picker("場面", selection: $scene) {
                        ForEach(["カフェで注文", "ホテルにチェックイン", "週末の予定", "買い物・返品", "初対面の雑談"],
                                id: \.self) { name in Text(name).tag(name) }
                    }.labelsHidden()
                }
            } else {
                TextField(kind == 1 ? "例　次の旅行の計画" : "個人名・機密を除いた会議メモ",
                          text: $topic, axis: .vertical)
                    .lineLimit(3...7).padding(14).background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
            }
            Text("難易度").font(.headline)
            LevelPicker(level: $level)
            Divider()
            Toggle("AIの返答を読み上げる", isOn: $speakReplies)
                .font(.subheadline)
            Text("話題と直近の会話、録音した音声をOpenAIに送ります。返答はAI生成音声です。会話履歴は終了時に消えます。")
                .supportText()
            if study.client == nil {
                Button { study.sheet = .settings } label: {
                    Label("AIサーバーを設定", systemImage: "gearshape")
                }.buttonStyle(ActionStyle())
            } else {
                Button(action: begin) {
                    Label("会話を始める", systemImage: "waveform")
                }.buttonStyle(ActionStyle()).disabled(scenario.isEmpty)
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
                            Button("もう一度送信", action: send).disabled(request != nil || audio.recording)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: history.count) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: typing) { _, focused in
                    if focused { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            if !history.isEmpty {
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
                Button { audio.speak(line.content) } label: {
                    Image(systemName: "speaker.wave.2.fill").frame(width: 40, height: 44)
                }.accessibilityLabel("返答を聞く").disabled(audio.recording)
                Spacer(minLength: 0)
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("英語で返信", text: $draft, axis: .vertical)
                    .focused($typing).lineLimit(1...4)
                    .textInputAutocapitalization(.sentences)
                    .padding(12).background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
                    .disabled(audio.recording)
                Button(action: send) {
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
        let context = (kind == 2 ? "会議のロールプレイ\n" : "") + scenario
        guard context.unicodeScalars.count <= 6000 else {
            study.notice = "話題は6000文字以内にしてください。"
            return
        }
        conversation = context
        send()
    }

    private func send() {
        guard request == nil, let client = study.client else { return }
        let text = draft.trimmed
        guard history.isEmpty || !text.isEmpty else { return }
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
                let line = try await client.chat(scenario: conversation, level: level.rawValue, history: outgoing)
                try Task.checkCancellation()
                if !text.isEmpty {
                    study.data.stats.startDayIfNeeded()
                    study.data.stats.turns += 1
                }
                draft = ""
                history = outgoing + [AIMessage(role: "assistant", content: line)]
                if speakReplies { audio.speak(line) }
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
        history = []
        draft = ""
        errorText = ""
    }
}
