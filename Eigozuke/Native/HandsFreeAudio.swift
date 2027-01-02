#if os(iOS)
import AVFoundation
import Foundation
import Speech

struct VoiceSample: Sendable {
    let audio: Data
    let reaction: Double
    let duration: Double
    let pauses: Int
}

/// Durations are measured on the input sample clock. A pause is a quiet gap
/// between voiced regions. Neither the final silence nor initial latency counts.
struct VoiceDetector {
    private(set) var elapsed = 0.0
    private(set) var onset: Double?
    private(set) var end = 0.0
    private(set) var pauses = 0
    private(set) var finished = false
    private var noise = -63.0
    private var rise = 0.0
    let silence: Double
    let limit: Double

    init(silence: Double = 0.9, limit: Double = 30) {
        self.silence = silence
        self.limit = limit
    }

    var duration: Double { max(0, end - (onset ?? 0)) }

    mutating func feed(decibels: Double, seconds: Double) {
        guard !finished, seconds.isFinite, seconds > 0, decibels.isFinite else { return }
        let previous = elapsed
        elapsed += seconds
        let threshold = max(-45, noise + 10)
        if decibels >= threshold {
            rise += seconds
            if onset == nil && rise >= 0.055 {
                onset = max(0, elapsed - rise)
            } else if onset != nil && previous - end >= 0.30 {
                pauses += 1
            }
            if onset != nil { end = elapsed }
        } else {
            rise = 0
            if onset == nil { noise += 0.05 * (max(-80, decibels) - noise) }
        }
        if let onset { finished = elapsed - end >= silence || elapsed - onset >= limit }
    }
}

private struct VoiceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Only invoked for a voiced answer. The scratch recording must be readable
/// while locked and is removed immediately after reading its finalized M4A.
enum AnswerEncoder {
    static func encode(_ frames: [Float], sampleRate: Double) async throws -> Data {
        try Task.checkCancellation()
        guard !frames.isEmpty, sampleRate.isFinite, (8_000...96_000).contains(sampleRate),
              frames.count <= Int(sampleRate * 32),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames.count)),
              let output = buffer.floatChannelData?[0] else { throw AudioFailure.recording }
        buffer.frameLength = AVAudioFrameCount(frames.count)
        frames.withUnsafeBufferPointer { source in
            if let ptr = source.baseAddress { output.update(from: ptr, count: frames.count) }
        }
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        // Closing the writer finalizes the MPEG-4 container before we read it.
        try autoreleasepool {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: min(64_000, Int(sampleRate * 2))
            ]
            let writer = try AVAudioFile(forWriting: url, settings: settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
            )
            try writer.write(from: buffer)
        }
        try Task.checkCancellation()
        let bytes = try Data(contentsOf: url)
        guard !bytes.isEmpty else { throw AudioFailure.recording }
        return bytes
    }
}

enum CommandEcho {
    // Speech recognition may render the same word in kana or English.
    static func matches(_ transcript: String, prompt: String) -> Bool {
        func key(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
                .replacingOccurrences(of: "ストップ", with: "stop")
                .replacingOccurrences(of: "リピート", with: "repeat")
                .replacingOccurrences(of: "ネクスト", with: "next")
                .replacingOccurrences(of: "とめて", with: "止めて")
        }
        let phrase = key(transcript)
        return !phrase.isEmpty && key(prompt).contains(phrase)
    }
}

/// One user-initiated voice session. The live input is for local commands.
/// Only listen(timeout:) can return audio for the user’s answer.
@MainActor
final class HandsFreeAudio: NSObject {
    var onCommand: ((String) -> Void)?
    var onInterruption: ((String) -> Void)?

    private let session = AVAudioSession.sharedInstance()
    private var engine: AVAudioEngine?
    private var ownership = false
    private var lifecycle = UUID()
    private var turn = UUID()
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Task<Void, Never>?
    private var lastInput = 0.0
    private var inputIDs: Set<String> = []
    private var outputIDs: Set<String> = []
    private var sampleRate = 0.0

    private var recognition: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var commandDeadline: Task<Void, Never>?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var commandID = UUID()
    private var commandGate = VoiceDetector(silence: 0.36, limit: 5)
    private var commandHead: [Float] = []
    private var commandPrompt = ""
    private var candidate = ""
    private var commandFailures = 0

    private var answerGate = VoiceDetector()
    private var answerFrames: [Float] = []
    private var capturing = false
    private var player: AVAudioPlayer?
    private var synthesizer: AVSpeechSynthesizer?
    private var speakingText = ""
    private var outputFailed = false

    func start() async throws {
        try Task.checkCancellation()
        stop()
        let token = lifecycle
        guard await AVAudioApplication.requestRecordPermission() else { throw AudioFailure.microphone }
        try Task.checkCancellation()
        guard lifecycle == token else { throw CancellationError() }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard lifecycle == token else { throw CancellationError() }
        guard status == .authorized else {
            throw VoiceError("音声操作には、設定で音声認識を許可してください。")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw VoiceError("日本語の端末内音声認識を利用できません。設定と日本語の音声データを確認してください。")
        }
        do {
            let privateRoute = session.currentRoute.outputs.contains {
                [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
            }
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            ownership = true
            let audio = AVAudioEngine()
            try audio.inputNode.setVoiceProcessingEnabled(true)
            let format = audio.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0,
                  format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
                throw VoiceError("マイクの入力形式を確認してください。")
            }
            sampleRate = format.sampleRate
            recognition = recognizer
            commandFailures = 0
            audio.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format,
                                       block: inputTap(lifecycle: token))
            engine = audio
            audio.prepare()
            try audio.start()
            let route = session.currentRoute
            inputIDs = Set(route.inputs.map(\.uid))
            outputIDs = Set(route.outputs.map(\.uid))
            guard !inputIDs.isEmpty, !outputIDs.isEmpty, !(privateRoute && isSpeaker) else {
                throw VoiceError("イヤホンの接続を確認してから再開してください。")
            }
            lastInput = ProcessInfo.processInfo.systemUptime
            observeSession(token)
            try Task.checkCancellation()
        } catch {
            stop()
            throw error
        }
    }

    func interruptTurn() {
        turn = UUID()
        capturing = false
        answerFrames = []
        answerGate = VoiceDetector()
        player?.stop()
        player = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        speakingText = ""
        outputFailed = false
    }

    func stop() {
        lifecycle = UUID()
        watchdog?.cancel()
        watchdog = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        interruptTurn()
        clearCommand()
        recognition = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        if ownership {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            ownership = false
        }
    }

    private var isSpeaker: Bool {
        session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    }

    private var sameRoute: Bool {
        let route = session.currentRoute
        return inputIDs == Set(route.inputs.map(\.uid)) && outputIDs == Set(route.outputs.map(\.uid))
    }

    private func halt(_ message: String) {
        guard engine != nil else { return }
        stop()
        onInterruption?(message)
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == turn, let engine else { throw CancellationError() }
        guard engine.isRunning, sameRoute else {
            halt("音声の接続が変わりました。接続先を確認して再開してください。")
            throw CancellationError()
        }
    }

    private func observeSession(_ token: UUID) {
        func watch(_ name: Notification.Name, perform: @escaping @MainActor (HandsFreeAudio, Notification) -> Void) {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, token == self.lifecycle else { return }
                    perform(self, note)
                }
            }
            observers.append(observer)
        }
        watch(AVAudioSession.interruptionNotification) { owner, note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue {
                owner.halt("音声が割り込まれました。再開するには学習を開始してください。")
            }
        }
        watch(AVAudioSession.routeChangeNotification) { owner, note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue || !owner.sameRoute {
                owner.halt("マイクまたは音声の出力先が変わったため停止しました。")
            }
        }
        watch(AVAudioSession.mediaServicesWereLostNotification) { owner, _ in
            owner.halt("オーディオが利用できなくなりました。")
        }
        watch(AVAudioSession.mediaServicesWereResetNotification) { owner, _ in
            owner.halt("オーディオがリセットされました。")
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.lifecycle == token else { return }
                if self.engine?.isRunning != true || ProcessInfo.processInfo.systemUptime - self.lastInput > 3 {
                    self.halt("マイクからの入力が中断しました。")
                    return
                }
            }
        }
    }

    // The audio render callback must never assume MainActor isolation, touch
    // SwiftUI, call the recognizer or retain AVAudioEngine's reusable buffer.
    private nonisolated func inputTap(lifecycle token: UUID) -> AVAudioNodeTapBlock {
        { [weak self] buffer, _ in
            guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let frames = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lifecycle == token, self.engine != nil else { return }
                self.receive(frames)
            }
        }
    }

    private func receive(_ frames: [Float]) {
        lastInput = ProcessInfo.processInfo.systemUptime
        let step = max(1, Int(sampleRate / 50))
        for i in stride(from: 0, to: frames.count, by: step) {
            guard engine != nil else { return }
            let block = frames[i..<min(i + step, frames.count)]
            let power = block.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(block.count)
            let level = 10 * log10(max(power, 1e-10))
            let length = Double(block.count) / sampleRate
            if capturing && !answerGate.finished {
                answerGate.feed(decibels: level, seconds: length)
                answerFrames.append(contentsOf: block)
                if answerGate.onset == nil { trim(&answerFrames) }
            }
            feedCommand(block, level: level, length: length)
        }
    }

    private func trim(_ samples: inout [Float]) {
        let extra = samples.count - Int(sampleRate * 0.3)
        if extra > 0 { samples.removeFirst(extra) }
    }

    // End each short recognition request at a speech boundary. A long wait
    // without speech has no active recognition request or remote connection.
    private func feedCommand(_ block: ArraySlice<Float>, level: Double, length: Double) {
        let wasQuiet = commandGate.onset == nil
        if wasQuiet {
            commandHead.append(contentsOf: block)
            trim(&commandHead)
        }
        commandGate.feed(decibels: level, seconds: length)
        guard commandGate.onset != nil else { return }
        if wasQuiet {
            beginCommand()
            appendCommand(commandHead[...])
            commandHead.removeAll(keepingCapacity: true)
        } else {
            appendCommand(block)
        }
        if commandGate.finished {
            request?.endAudio()
            request = nil
            commandGate = VoiceDetector(silence: 0.36, limit: 5)
            if recognitionTask == nil {
                deliverCommand()
            } else {
                // Some local models return a partial transcript long before
                // the final callback. Do not leave Stop waiting on that callback.
                let id = commandID
                commandDeadline = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    guard let self, self.commandID == id, !self.candidate.isEmpty else { return }
                    self.deliverCommand()
                }
            }
        }
    }

    private func clearCommand() {
        commandID = UUID()
        commandDeadline?.cancel()
        commandDeadline = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        candidate = ""
        commandPrompt = ""
        commandHead = []
        commandGate = VoiceDetector(silence: 0.36, limit: 5)
    }

    private func beginCommand() {
        guard let recognition else { return }
        commandID = UUID()
        commandDeadline?.cancel()
        commandDeadline = nil
        recognitionTask?.cancel()
        candidate = ""
        commandPrompt = speakingText
        let input = SFSpeechAudioBufferRecognitionRequest()
        input.requiresOnDeviceRecognition = true
        input.shouldReportPartialResults = true
        input.taskHint = .confirmation
        input.contextualStrings = [
            "止めて", "終了", "一時停止", "再開", "もう一度", "ゆっくり話して",
            "ヒント", "答えを教えて", "次の問題", "Stop", "Repeat", "Next"
        ]
        request = input
        recognitionTask = recognition.recognitionTask(with: input, resultHandler: resultHandler(commandID))
    }

    private func appendCommand(_ frames: ArraySlice<Float>) {
        guard let request,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames.count)
        frames.withUnsafeBufferPointer { source in
            if let ptr = source.baseAddress { channel.update(from: ptr, count: frames.count) }
        }
        request.append(buffer)
    }

    private nonisolated func resultHandler(_ id: UUID) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let terminal = result?.isFinal == true || error != nil
            let failed = error != nil && (error as NSError?)?.code != 1110  // no speech
            DispatchQueue.main.async { [weak self] in
                guard let self, self.commandID == id else { return }
                if let text { self.candidate = text }
                guard terminal else { return }
                self.recognitionTask = nil
                self.commandFailures = failed ? self.commandFailures + 1 : 0
                if self.commandFailures >= 3 {
                    self.halt("端末内の音声操作を利用できないため停止しました。")
                } else if self.request == nil {
                    self.deliverCommand()
                }
            }
        }
    }

    private func deliverCommand() {
        let text = candidate
        commandID = UUID()
        commandDeadline?.cancel()
        commandDeadline = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        candidate = ""
        guard !text.isEmpty, !CommandEcho.matches(text, prompt: commandPrompt) else { return }
        onCommand?(text)
    }

    func listen(timeout: TimeInterval) async throws -> VoiceSample? {
        try Task.checkCancellation()
        interruptTurn()
        let token = turn
        try check(token)
        guard timeout.isFinite, timeout > 0 else { return nil }
        capturing = true
        defer {
            if turn == token {
                capturing = false
                answerFrames = []
            }
        }
        let started = ProcessInfo.processInfo.systemUptime
        while !answerGate.finished {
            try check(token)
            if answerGate.onset == nil && ProcessInfo.processInfo.systemUptime - started >= timeout { return nil }
            try await Task.sleep(for: .milliseconds(40))
        }
        try check(token)
        capturing = false
        guard let onset = answerGate.onset, answerGate.duration >= 0.12 else { return nil }
        // Let a local command such as "Stop" cancel this turn before the
        // controller receives a recording. Never wait indefinitely for Speech.
        let until = ProcessInfo.processInfo.systemUptime + 0.45
        while recognitionTask != nil && ProcessInfo.processInfo.systemUptime < until {
            try await Task.sleep(for: .milliseconds(30))
            try check(token)
        }
        if !candidate.isEmpty && request == nil { deliverCommand() }
        try check(token)
        let gate = answerGate
        let bytes = try await AnswerEncoder.encode(answerFrames, sampleRate: sampleRate)
        try check(token)
        return VoiceSample(audio: bytes, reaction: onset, duration: gate.duration, pauses: gate.pauses)
    }

    func speak(_ text: String, rate: Double, mp3: Data?) async throws {
        try Task.checkCancellation()
        interruptTurn()
        let token = turn
        try check(token)
        let speed = Float(rate.isFinite ? min(1.5, max(0.5, rate)) : 1)
        speakingText = text
        defer { if token == turn { interruptTurn() } }
        if let mp3 {
            let output = try AVAudioPlayer(data: mp3)
            output.delegate = self
            output.enableRate = true
            output.rate = speed
            player = output
            guard output.play() else { throw AudioFailure.missingAudio }
        } else {
            let speech = AVSpeechSynthesizer()
            speech.usesApplicationAudioSession = true
            speech.delegate = self
            let utterance = AVSpeechUtterance(string: text)
            let japanese = text.unicodeScalars.contains { (0x3040...0x9fff).contains($0.value) }
            utterance.voice = AVSpeechSynthesisVoice(language: japanese ? "ja-JP" : "en-US")
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * speed
            synthesizer = speech
            speech.speak(utterance)
        }
        let began = ProcessInfo.processInfo.systemUptime
        while player != nil || synthesizer != nil {
            try await Task.sleep(for: .milliseconds(40))
            try check(token)
            guard ProcessInfo.processInfo.systemUptime - began < 120 else { throw AudioFailure.missingAudio }
        }
        if outputFailed { throw AudioFailure.missingAudio }
        // Continue accepting commands while the last speaker echo decays.
        try await Task.sleep(for: .milliseconds(200))
        try check(token)
    }
}

extension HandsFreeAudio: AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.outputFailed = !flag
            self.player = nil
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.synthesizer === synthesizer else { return }
            self.synthesizer = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.synthesizer === synthesizer else { return }
            self.outputFailed = true
            self.synthesizer = nil
        }
    }
}
#endif
