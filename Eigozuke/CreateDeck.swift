import SwiftUI
import AVFoundation
import Combine

struct CreateDeck: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @State private var memoMode = false
    @State private var topic = ""
    @State private var notes = ""
    @State private var focus = "言いたかった表現"
    @State private var count = 5
    @State private var level = Level.standard
    @State private var style = "daily"
    @State private var voice = "coral"
    @State private var errorText = ""
    @State private var progress: Task<Void, Never>?
    @State private var confirm = false
    @State private var memo = false
    @State private var news = false
    @State private var settings = false
    private let focuses = ["言いたかった表現", "概要を要約", "海外担当者への説明", "想定問答", "ロールプレイ", "重要語"]

    private var input: String { memoMode ? notes.trimmed : topic.trimmed }
    private var valid: Bool {
        !input.isEmpty && input.unicodeScalars.count <= (memoMode ? 6000 : 120)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { news = true } label: {
                        Label("最新ニュースから作る", systemImage: "newspaper")
                    }
                }
                Section {
                    Picker("題材", selection: $memoMode) {
                        Text("テーマ").tag(false)
                        Text("会議メモ").tag(true)
                    }.pickerStyle(.segmented)
                    if memoMode {
                        memoFields
                    } else {
                        TextField("例　海外出張でのあいさつ", text: $topic)
                    }
                    if !input.isEmpty && !valid {
                        Text(memoMode ? "メモは6000文字以内にしてください。" : "テーマは120文字以内にしてください。")
                            .foregroundStyle(.red).font(.footnote)
                    }
                } footer: {
                    if memoMode {
                        Text("必要な範囲だけを貼り付け、個人名や社外秘の内容を除いてください。メモは公開検索に使いません。")
                    }
                }
                Section("練習の設定") {
                    LevelPicker(level: $level)
                    Picker("表現", selection: $style) {
                        Text("日常英語").tag("daily")
                        Text("ビジネス英語").tag("business")
                    }
                    Picker("フレーズ数", selection: $count) {
                        ForEach([3, 5, 10], id: \.self) { n in Text("\(n) 問").tag(n) }
                    }
                    VoicePicker(voice: $voice)
                }
                Section {
                    if !errorText.isEmpty { Text(errorText).font(.footnote).foregroundStyle(.red) }
                    if let client = study.client, client.consentGranted {
                        Button { confirm = true } label: {
                            if progress != nil {
                                ProgressView("作成中…")
                            } else {
                                Label("送信内容を確認", systemImage: "sparkles")
                            }
                        }.disabled(!valid)
                    } else {
                        Button("AIの接続と送信先を設定") { settings = true }
                    }
                } footer: {
                    Text("選択した題材だけを作問に使います。教材は端末に保存し、音声の初回作成時に日英文をOpenAIへ送ります。")
                }
            }
            .onChange(of: memoMode) { _, value in style = value ? "business" : "daily" }
            .disabled(progress != nil)
            .navigationTitle("お題を作る").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { progress?.cancel(); dismiss() }
                }
            }
            .sheet(isPresented: $memo) { MemoRecorder(notes: $notes) }
            .sheet(isPresented: $settings) { SettingsView() }
            .sheet(isPresented: $news) { NewsView() }
            .sheet(isPresented: $confirm) { confirmation }
        }
        .onDisappear { progress?.cancel() }
    }

    @ViewBuilder private var memoFields: some View {
        TextField("議事録・メモを入力または貼り付け", text: $notes, axis: .vertical)
            .lineLimit(3...10).autocorrectionDisabled()
        HStack {
            Button { memo = true } label: {
                Label("音声メモを追加", systemImage: "mic")
            }
            .disabled(audio.reserved)
            Spacer()
            if !notes.isEmpty {
                Button("消去", role: .destructive) { notes = "" }
            }
        }.buttonStyle(.borderless)
        Picker("教材にしたい内容", selection: $focus) {
            ForEach(focuses, id: \.self) { Text($0).tag($0) }
        }
    }

    private var confirmation: some View {
        NavigationStack {
            List {
                Section("送信先") {
                    Text(study.client?.providerName ?? "未設定")
                    Text("\(level.label) ・ \(style == "daily" ? "日常" : "ビジネス") ・ \(count) 問")
                    if memoMode { Text(focus) }
                }
                Section(memoMode ? "送信するメモ全文" : "送信するテーマ") {
                    Text(input).textSelection(.enabled)
                }
                Button("送信して教材を作成") {
                    confirm = false
                    create()
                }
                .disabled(progress != nil || !valid)
            }
            .navigationTitle("送信内容").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("編集する") { confirm = false } } }
        }
    }

    private func create() {
        guard let client = study.client, client.consentGranted, progress == nil, valid else { return }
        errorText = ""
        progress = Task { @MainActor in
            defer { progress = nil }
            do {
                let result = try await client.generate(
                    topic: memoMode ? "" : input, notes: memoMode ? input : "",
                    level: level.rawValue, count: count, style: style,
                    focus: memoMode ? focus : ""
                )
                try Task.checkCancellation()
                var deck = Deck(id: UUID().uuidString, title: result.title, phrases: result.phrases)
                deck.voice = voice
                deck.category = memoMode ? "会議メモ" : input
                deck.summary = result.summary
                study.data.custom.insert(deck, at: 0)
                study.select(deck.id, audio: audio)
                dismiss()
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}

private struct MemoRecorder: View {
    @Binding var notes: String
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var consent = false
    @State private var recording: Data?
    @State private var player: AVAudioPlayer?
    @State private var work: Task<Void, Never>?
    @State private var message = ""
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("参加者全員から録音と文字起こしの許可を得ました", isOn: $consent)
                        .disabled(audio.recording || work != nil)
                } footer: {
                    Text("最大2分です。内容を確認して送信を押すまで録音は端末内に留まります。画面を閉じると未送信の録音は破棄されます。")
                }
                Section {
                    if work != nil {
                        ProgressView()
                        Button("取り消す") { discard() }
                    } else if audio.recording {
                        Label("録音中", systemImage: "record.circle").foregroundStyle(.red)
                        Button("録音を停止") {
                            do { recording = try audio.finishRecording() }
                            catch { message = error.localizedDescription }
                        }
                        Button("破棄", role: .destructive) { discard() }
                    } else if let recording {
                        Button("録音を聞いて確認") { listen(to: recording) }
                        if player != nil { Button("再生を停止") { stopListening() } }
                        Button("OpenAIで文字起こし") {
                            stopListening()
                            confirm = true
                        }.disabled(!consent)
                        Button("録音を破棄", role: .destructive) { discard() }
                    } else if study.client?.consentGranted == true {
                        Button("録音を開始") { start() }.disabled(!consent || audio.reserved)
                    } else {
                        Text("お題作成画面からAIの接続と送信先を設定してください。").supportText()
                    }
                    if !message.isEmpty { Text(message).supportText() }
                }
            }
            .navigationTitle("音声メモ").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .confirmationDialog("この録音をOpenAIに送信しますか？", isPresented: $confirm,
                                titleVisibility: .visible) {
                Button("送信して文字起こし") { transcribe() }
            } message: {
                Text("文字起こしの後、作問の前に文章を編集できます。機密情報を含む録音は送信しないでください。")
            }
            .onChange(of: phase) { _, value in if value == .background { discard() } }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: DispatchQueue.main)) { note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { stopListening() }
            }
            .onDisappear { discard() }
        }
    }

    private func listen(to data: Data) {
        do {
            stopListening()
            let preview = try AVAudioPlayer(data: data)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            player = preview
            guard preview.play() else { throw AudioFailure.missingAudio }
        } catch {
            stopListening()
            message = error.localizedDescription
        }
    }

    private func stopListening() {
        guard let player else { return }
        player.stop()
        self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func discard() {
        work?.cancel()
        stopListening()
        audio.cancelRecording()
        recording = nil
    }

    private func start() {
        guard consent, work == nil else { return }
        message = ""
        work = Task { @MainActor in
            defer { work = nil }
            do { try await audio.startRecording() }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }

    private func transcribe() {
        guard consent, let recording, work == nil, let client = study.client else { return }
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let reply = try await client.transcribe(recording)
                try Task.checkCancellation()
                notes += (notes.isEmpty ? "" : "\n") + reply
                self.recording = nil
                dismiss()
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
