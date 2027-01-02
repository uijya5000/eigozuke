import SwiftUI

struct ReflexView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @EnvironmentObject private var immersion: Immersion
    @AppStorage("drillAudio") private var readExamples = true

    var body: some View {
        let i = min(audio.index, study.deck.phrases.count - 1)
        let track = study.deck.tracks[i]
        ScrollView {
            VStack(spacing: 16) {
                DeckBar()
                Button {
                    immersion.openReflex()
                } label: {
                    Label("ハンズフリーで反射練習", systemImage: "waveform")
                }.buttonStyle(ActionStyle()).disabled(audio.recording)
                Text("発話までの時間・回答時間・途中の無音はハンズフリーで記録します。発音や流暢さの点数は推測しません。")
                    .supportText()
                VStack(spacing: 0) {
                    PhraseCover(index: i)
                    ExerciseView(phrase: study.deck.phrases[i],
                                 promptAudio: { audio.playSample(track, english: false) },
                                 exampleAudio: { audio.playSample(track, english: true) },
                                 next: { advance(from: i) }, deck: study.deck)
                        .id("\(study.deck.id)/\(i)")
                }.panel()
                HStack {
                    Button { audio.select(i - 1, autoplay: false) } label: {
                        Label("前の問題", systemImage: "chevron.left")
                    }
                    Spacer()
                    Text("反射練習").foregroundStyle(Color.detail)
                    Spacer()
                    Button { audio.select(i + 1, autoplay: false) } label: {
                        HStack { Text("スキップ"); Image(systemName: "chevron.right") }
                    }
                }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    .disabled(audio.recording)
                Toggle("判定後のお手本と次の問題を読み上げる", isOn: $readExamples)
                    .font(.subheadline)
            }.padding(16).frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }

    private func advance(from index: Int) {
        let deck = study.deck
        let due = study.data.reviewIndices(in: deck).first { $0 != index }
        let next = due ?? (index + 1) % deck.phrases.count
        audio.select(next, autoplay: false)
        if readExamples && (audio.hasOffline(deck.tracks) || study.client?.consentGranted == true) {
            audio.playSample(deck.tracks[next], english: false)
        }
    }
}

/// Both practice modes use the same edit-before-submitting voice and text flow.
struct ExerciseView: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @AppStorage("gradeAI") private var gradeAI = false
    @AppStorage("drillAudio") private var readExamples = true
    @State private var answer = ""
    @State private var grade: AIGrade?
    @State private var revealed = false
    @State private var hintVisible = false
    @State private var grading: Task<Void, Never>?
    @FocusState private var typing: Bool

    let phrase: Phrase
    var meeting: Meeting? = nil
    var periodic: Bool = false
    let promptAudio: () -> Void
    let exampleAudio: () -> Void
    let next: () -> Void
    var solved: (String) -> Void = { _ in }
    var deck: Deck? = nil

    var body: some View {
        VStack(spacing: 18) {
            if let meeting {
                Text(meeting.topic).font(.subheadline.bold()).foregroundStyle(Color.brand)
                Text(meeting.prompt).font(.title3.bold())
            } else {
                Text("英語でどう言う？").font(.subheadline.bold()).foregroundStyle(Color.brand)
            }
            Text(phrase.japanese).font(.title2.bold())
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(action: promptAudio) {
                Label(meeting == nil ? "日本語を聞く" : "もう一度聞く", systemImage: "speaker.wave.2.fill")
                    .font(.subheadline.bold())
            }.disabled(audio.recording)
            Divider()
            if revealed || grade != nil {
                feedback
            } else {
                form
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .onDisappear { grading?.cancel() }
    }

    private var form: some View {
        VStack(spacing: 14) {
            VoiceInput(text: $answer)
            TextField("英語で回答する", text: $answer, axis: .vertical)
                .lineLimit(1...5).focused($typing).textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable).autocorrectionDisabled()
                .padding(14).background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
                .disabled(grading != nil || audio.recording)
            if grading == nil {
                Button("判定する", action: submit)
                    .buttonStyle(ActionStyle())
                    .disabled(answer.trimmed.isEmpty || audio.recording)
            } else {
                ProgressView("判定中…")
            }
            if let meeting, hintVisible {
                Text(meeting.hint).supportText()
            }
            HStack(spacing: 24) {
                if meeting != nil && !hintVisible {
                    Button("ヒント") { hintVisible = true }
                }
                Button("お手本を見る") {
                    typing = false
                    revealed = true
                }
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 40).disabled(audio.recording)
        }.disabled(grading != nil)
    }

    private var feedback: some View {
        VStack(spacing: 13) {
            if let grade {
                Label(grade.correct ? "正解です！" : "もう一度挑戦しましょう",
                      systemImage: grade.correct ? "checkmark.circle.fill" : "arrow.clockwise.circle.fill")
                    .font(.headline).foregroundStyle(grade.correct ? Color.teal : Color.brand)
                Text(answer.trimmed).font(.subheadline).foregroundStyle(Color.detail)
                Text(grade.feedback).font(.subheadline)
                if let correction = grade.correction, !correction.isEmpty {
                    Label(correction, systemImage: "pencil").font(.subheadline)
                }
            }
            Text("お手本").supportText()
            Text(phrase.english).font(.title3.bold()).foregroundStyle(Color.brand)
            Button(action: exampleAudio) {
                Label("お手本を聞く", systemImage: "speaker.wave.2.fill")
                    .font(.subheadline.bold())
            }
            Text(phrase.point).supportText()
            PhraseDetails(phrase: phrase, deck: deck)
            if let alternative = phrase.alternatives.first {
                Text("別の言い方　\(alternative)").supportText()
            }
            HStack {
                Button("もう一度") {
                    grade = nil
                    revealed = false
                    answer = ""
                    promptAudio()
                }.buttonStyle(ActionStyle(primary: periodic))
                if !periodic {
                    Button("次の問題", action: next).buttonStyle(ActionStyle())
                }
            }
        }.multilineTextAlignment(.center)
    }

    private func submit() {
        typing = false
        let text = answer.trimmed
        guard !text.isEmpty, grading == nil else { return }
        if phrase.matches(text) {
            finish(AIGrade(correct: true, feedback: "自然な表現です。"))
        } else if gradeAI, let client = study.client, client.consentGranted {
            grading = Task { @MainActor in
                defer { grading = nil }
                do {
                    let verdict = try await client.grade(phrase: phrase, answer: text)
                    try Task.checkCancellation()
                    finish(verdict)
                } catch {
                    if !Task.isCancelled { study.notice = error.localizedDescription }
                }
            }
        } else {
            finish(AIGrade(correct: false, feedback: "登録した表現と一致しませんでした。お手本と比べてみましょう。"))
        }
    }

    private func finish(_ result: AIGrade) {
        grade = result
        study.record(correct: result.correct, periodic: periodic, phrase: phrase)
        if readExamples && !periodic &&
            (meeting != nil || deck.map { audio.hasOffline($0.tracks) } == true || study.client?.consentGranted == true) {
            exampleAudio()
        }
        if result.correct { solved(result.feedback) }
    }
}

struct VoiceInput: View {
    @EnvironmentObject private var study: Study
    @EnvironmentObject private var audio: AudioEngine
    @Binding var text: String
    @State private var operation: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 7) {
            if operation != nil {
                HStack {
                    ProgressView()
                    Button("キャンセル") { operation?.cancel(); audio.cancelRecording() }
                }.frame(minHeight: 50)
            } else if audio.recording {
                HStack {
                    Button("破棄") { audio.cancelRecording() }
                        .frame(minWidth: 50)
                    Button(action: record) {
                        Label("停止して文字起こし", systemImage: "stop.circle.fill")
                    }.buttonStyle(ActionStyle())
                }
            } else {
                Button(action: record) {
                    Label("マイクで答える", systemImage: "mic.fill")
                }.buttonStyle(ActionStyle(primary: false))
            }
            if study.client?.consentGranted != true {
                Button("音声入力にはAI接続の設定が必要です") { study.sheet = .settings }
                    .font(.caption)
            } else {
                Text("停止時に音声をOpenAIへ送信します。").supportText()
            }
        }.onDisappear {
            operation?.cancel()
            audio.cancelRecording()
        }
    }

    private func record() {
        guard let client = study.client, client.consentGranted else {
            study.sheet = .settings
            return
        }
        guard operation == nil else { return }
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                if audio.recording {
                    let before = text
                    let bytes = try audio.finishRecording()
                    let transcript = try await client.transcribe(bytes)
                    try Task.checkCancellation()
                    if text == before {
                        text = transcript
                    } else {
                        study.notice = "入力した回答を残しました。文字起こしの結果は「" + transcript + "」です。"
                    }
                } else {
                    try await audio.startRecording()
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { study.notice = error.localizedDescription }
            }
        }
    }
}
