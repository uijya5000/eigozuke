#if os(iOS)
import AVFoundation
import Combine
import MediaPlayer
import UIKit
import CryptoKit

@MainActor
final class AudioEngine: NSObject, ObservableObject {
    @Published private(set) var index = 0
    @Published private(set) var elapsed = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var stage = 0
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var sampling = false
    @Published private(set) var recording = false
    @Published var errorMessage: String?
    @Published var rate = 1.0 {
        didSet {
            if playing || (sampling && !loading) { player.rate = Float(rate) }
            updateNowPlaying()
        }
    }
    @Published var repeatMode = 0 { didSet { setPlaybackLimit() } }
    @Published var shuffle = false {
        didSet { rebuildOrder(); setPlaybackLimit() }
    }
    @Published private(set) var downloads = 0
    private var order = [Int]()
    private var lastSaved = -1
    private var restoredOffset: Double?
    private var sampleRate: Double?
    private var remote: ((LessonAction) -> Void)?
    var reserved: Bool { remote != nil }

    func reserveForLesson(_ handler: @escaping (LessonAction) -> Void) {
        pause()
        endPlayback()
        remote = handler
        setRemoteControlsEnabled(true)
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = false
    }

    func releaseLesson() {
        guard reserved else { return }
        remote = nil
        setRemoteControlsEnabled(false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        library.clearConversation()
    }

    func speechData(_ text: String, voice: String?, ephemeral: Bool) async throws -> Data {
        try await library.speechData(text, voice: voice, ephemeral: ephemeral)
    }

    func saveOffline(_ tracks: [AudioTrack], regenerate: Bool) async throws {
        guard downloads == 0, !reserved else { throw AudioFailure.busy }
        if tracks == self.tracks { pause(); endPlayback(); deck = nil }
        downloads += 1
        defer { downloads -= 1 }
        try await library.saveOffline(tracks, regenerate: regenerate)
    }

    func hasOffline(_ tracks: [AudioTrack]) -> Bool { library.hasOffline(tracks) }
    func removeOffline(_ tracks: [AudioTrack], keeping: [AudioTrack] = []) {
        if tracks == self.tracks { pause(); endPlayback(); deck = nil }
        library.removeOffline(tracks, keeping: keeping)
    }

    private var positionKey: String? {
        guard tracks.indices.contains(index) else { return nil }
        let track = tracks[index]
        let text = track.japanese + "\n" + track.english + "\n" + (track.voice ?? "")
        return "offset." + SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func persistPosition() {
        guard !sampling, !reserved, duration > 0, let key = positionKey else { return }
        UserDefaults.standard.set(elapsed, forKey: key)
        lastSaved = Int(elapsed)
    }

    private func rebuildOrder() {
        order = Array(tracks.indices)
        if shuffle { order = [index] + order.filter { $0 != index }.shuffled() }
    }

    private func adjacent(_ direction: Int) -> Int {
        guard shuffle, let i = order.firstIndex(of: index) else { return index + direction }
        return order[(i + direction + order.count) % order.count]
    }

    var speech: (@MainActor (String, String?) async throws -> Data)? {
        get { library.speech }
        set { library.speech = newValue }
    }

    private let library = AudioLibrary()
    private var tracks: [AudioTrack] = []
    private var deck: AudioDeck?
    private var preparation: Task<Void, Never>?
    private var interrupted = false
    private let session = AVAudioSession.sharedInstance()
    private var player = AVPlayer()
    private var timer: Any?
    private var playbackState: NSKeyValueObservation?
    private var observations: [NSObjectProtocol] = []
    private var seekID: UUID?
    private var status: NSKeyValueObservation?
    private var commands: [(MPRemoteCommand, Any)] = []
    private var recorder: AVAudioRecorder?
    private var micRequest: UUID?
    private var cue: LessonCue? {
        guard tracks.indices.contains(index) else { return nil }
        return deck?.cues[index] ?? tracks[index].bundledCue
    }

    override init() {
        super.init()
        library.clearConversation()
        // Route changes and end-of-item notifications may arrive off the main queue.
        func observe(_ name: Notification.Name, object: AnyObject? = nil,
                     perform: @escaping @MainActor (AudioEngine, Notification) -> Void) {
            let observer = NotificationCenter.default.addObserver(
                forName: name, object: object, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated { if let self { perform(self, note) } }
            }
            observations.append(observer)
        }
        observe(AVPlayerItem.didPlayToEndTimeNotification) { $0.didFinish($1) }
        observe(AVPlayerItem.failedToPlayToEndTimeNotification) { $0.playbackFailed($1) }
        observe(AVAudioSession.interruptionNotification, object: session) { $0.interruption($1) }
        observe(AVAudioSession.routeChangeNotification, object: session) { $0.routeChanged($1) }
        observe(AVAudioSession.mediaServicesWereResetNotification) { engine, _ in engine.resetAudioServices() }
        observe(UIApplication.didEnterBackgroundNotification) { engine, _ in engine.persistPosition(); engine.cancelRecording() }
        observePlayer()
        installRemoteCommands()
    }

    private func observePlayer() {
        // The system extrapolates the lock-screen clock from its last timestamp.
        // Refresh when AVPlayer actually begins or stalls, even with no UI onscreen.
        playbackState = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, !self.sampling else { return }
                self.syncPosition()
                self.updateNowPlaying()
            }
        }
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
                                                queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncPosition() }
        }
    }

    private func resetAudioServices() {
        guard !reserved else { return }
        // After a media-server reset old player objects cannot be relied on.
        // Keep the selected phrase and wait for the user to explicitly resume.
        cancelRecording()
        endPlayback()
        deck = nil
        playbackState = nil
        if let timer { player.removeTimeObserver(timer) }
        player = AVPlayer()
        observePlayer()
    }

    deinit {
        preparation?.cancel()
        if let timer { player.removeTimeObserver(timer) }
        for (command, target) in commands { command.removeTarget(target) }
        recorder?.stop()
        recorder?.deleteRecording()
        for observer in observations { NotificationCenter.default.removeObserver(observer) }
    }

    func load(_ tracks: [AudioTrack], at index: Int = 0, restore: Bool = true) {
        guard !reserved else { return }
        stop()
        deck = nil
        self.tracks = tracks
        self.index = tracks.indices.contains(index) ? index : 0
        rebuildOrder()
        restoredOffset = restore ? positionKey.map { UserDefaults.standard.double(forKey: $0) } : nil
        setPosition(restoredOffset ?? 0)
        if duration > 0 { restoredOffset = nil }
    }

    func select(_ index: Int, autoplay: Bool) {
        guard !reserved, !tracks.isEmpty else { return }
        restoredOffset = nil
        let destination = (index % tracks.count + tracks.count) % tracks.count
        if player.currentItem != nil, !sampling {
            pause()
            self.index = destination
            setPosition(0)
            setPlaybackLimit()
            if autoplay {
                play()
            } else {
                seekPlayer()
                updateNowPlaying()
            }
        } else {
            endPlayback()
            self.index = destination
            setPosition(0)
            if autoplay { play() }
        }
    }

    func previous() { select(adjacent(-1), autoplay: playing || (loading && !sampling)) }
    func next() { select(adjacent(1), autoplay: playing || (loading && !sampling)) }

    func toggle() {
        if playing || (loading && !sampling) { pause() } else { play() }
    }

    func play() {
        guard !reserved, !tracks.isEmpty, !playing, !recording, downloads == 0, micRequest == nil else { return }
        interrupted = false
        if duration > 0 && elapsed >= duration {
            if repeatMode != 2 { index = (adjacent(1) + tracks.count) % tracks.count }
            setPosition(0)
        }
        if !sampling, player.currentItem != nil {
            do {
                try session.setActive(true)
                playing = true
                seekPlayer()
                player.playImmediately(atRate: Float(rate))
                updateNowPlaying()
            } catch {
                endPlayback()
                errorMessage = error.localizedDescription
            }
            return
        }
        if let deck {
            endPlayback()
            start(AVPlayerItem(asset: deck.asset))
            return
        }
        prepare(sample: false) { [library, tracks] in
            let deck = try await library.deck(for: tracks)
            try Task.checkCancellation()
            self.deck = deck
            self.setPosition(self.restoredOffset ?? self.elapsed)
            self.restoredOffset = nil
            return AVPlayerItem(asset: deck.asset)
        }
    }

    func pause() {
        guard !reserved else { return }
        syncPosition()
        persistPosition()
        interrupted = false
        if sampling || loading {
            endPlayback()
            return
        }
        player.pause()
        playing = false
        updateNowPlaying()
    }

    func stop() {
        guard !reserved else { return }
        if playing { syncPosition(); persistPosition() }
        cancelRecording()
        endPlayback()
        setPosition(0)
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, duration > 0, !sampling else { return }
        setPosition(seconds)
        persistPosition()
        if player.currentItem != nil { seekPlayer() }
        updateNowPlaying()
    }

    func playSample(_ track: AudioTrack, english: Bool) {
        prepare(sample: true) { [library] in try await library.sample(track, english: english) }
    }

    func playMeeting(id: String, part: String, text: String) {
        prepare(sample: true) { [library] in
            try await library.meeting(id: id, part: part, text: text)
        }
    }

    func speak(_ text: String, speed: Double? = nil) {
        prepare(sample: true) { [library] in try await library.speechItem(text, conversation: true) }
        sampleRate = speed
    }

    func finishConversation() {
        stop()
        library.clearConversation()
    }

    private func prepare(sample: Bool, create: @escaping @MainActor () async throws -> AVPlayerItem) {
        guard !reserved, !recording, micRequest == nil else { return }
        endPlayback()
        errorMessage = nil
        loading = true
        sampling = sample
        preparation = Task { [weak self] in
            do {
                let item = try await create()
                try Task.checkCancellation()
                self?.start(item)
            } catch {
                guard !Task.isCancelled else { return }
                self?.endPlayback()
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func start(_ item: AVPlayerItem) {
        loading = false
        preparation = nil
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            player.replaceCurrentItem(with: item)
            status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in self?.fail(item) }
            }
            if !sampling {
                playing = true
                setRemoteControlsEnabled(true)
                setPlaybackLimit()
                seekPlayer()
            }
            player.playImmediately(atRate: Float(sampleRate ?? rate))
            updateNowPlaying()
        } catch {
            endPlayback()
            errorMessage = error.localizedDescription
        }
    }

    private func seekPlayer() {
        guard let cue else { return }
        let position = CMTime(seconds: cue.start + elapsed, preferredTimescale: 24_000)
        let request = UUID()
        seekID = request
        player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekID == request else { return }
                self.seekID = nil
                self.syncPosition()
                self.updateNowPlaying()
            }
        }
    }

    private func setPlaybackLimit() {
        guard !sampling, let cue else { return }
        player.currentItem?.forwardPlaybackEndTime = repeatMode == 2 || shuffle
            ? CMTime(seconds: cue.end, preferredTimescale: 24_000) : .invalid
    }

    private func syncPosition() {
        let seconds = player.currentTime().seconds
        guard playing, seekID == nil, let deck, seconds.isFinite else { return }
        let newIndex = repeatMode == 2 || shuffle ? index : (deck.cues.lastIndex { $0.start <= seconds } ?? 0)
        let changed = newIndex != index
        if changed { index = newIndex }
        setPosition(seconds - deck.cues[index].start)
        if changed || Int(elapsed) != lastSaved { persistPosition() }
        if changed { updateNowPlaying() }
    }

    private func setPosition(_ seconds: Double) {
        guard let cue else {
            elapsed = 0
            duration = 0
            stage = 0
            return
        }
        if duration != cue.duration { duration = cue.duration }
        elapsed = min(duration, max(0, seconds))
        let step = elapsed < cue.gap ? 0 : elapsed < cue.answer ? 1 : elapsed < cue.repeatStart ? 2 : 3
        if stage != step { stage = step }
    }

    private func endPlayback() {
        guard !reserved else { return }
        sampleRate = nil
        preparation?.cancel()
        preparation = nil
        status = nil
        seekID = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
        sampling = false
        loading = false
        interrupted = false
        setRemoteControlsEnabled(false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if recorder == nil {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func didFinish(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem, item === player.currentItem else { return }
        if sampling { endPlayback(); return }
        guard playing else { return }
        // A previous end boundary can fire while a headphone skip is seeking away.
        if seekID != nil && elapsed == 0 { return }
        let shuffleNext = shuffle && index != order.last
        if repeatMode != 0 || shuffleNext {
            if repeatMode != 2 {
                if shuffle {
                    if !shuffleNext { rebuildOrder() }
                    index = adjacent(1)
                } else {
                    index = 0
                }
            }
            setPosition(0)
            setPlaybackLimit()
            seekPlayer()
            player.playImmediately(atRate: Float(rate))
            updateNowPlaying()
        } else {
            // A completed deck stays available for replay from the lock screen.
            player.pause()
            playing = false
            if !shuffle { index = tracks.count - 1 }
            setPosition(deck?.cues[index].duration ?? 0)
            updateNowPlaying()
        }
    }

    private func playbackFailed(_ note: Notification) {
        if let item = note.object as? AVPlayerItem { fail(item) }
    }

    private func fail(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        endPlayback()
        errorMessage = item.error?.localizedDescription ?? AudioFailure.missingAudio.localizedDescription
    }
}

private extension AudioEngine {
    func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func connect(_ command: MPRemoteCommand,
                     _ action: @escaping @MainActor (AudioEngine, MPRemoteCommandEvent) -> Void) {
            command.isEnabled = false
            let target = command.addTarget { [weak self] event in
                guard event.command.isEnabled else { return .noSuchContent }
                // Keep successive headset events in arrival order.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let remote = self.remote {
                        if command === center.togglePlayPauseCommand { remote(.toggle) }
                        if command === center.playCommand { remote(.resume) }
                        if command === center.pauseCommand { remote(.pause) }
                        if command === center.previousTrackCommand { remote(.previous) }
                        if command === center.nextTrackCommand { remote(.next) }
                        return
                    }
                    guard self.player.currentItem != nil, !self.sampling else { return }
                    action(self, event)
                }
                return .success
            }
            commands.append((command, target))
        }
        connect(center.playCommand) { engine, _ in engine.play() }
        connect(center.pauseCommand) { engine, _ in engine.pause() }
        connect(center.togglePlayPauseCommand) { engine, _ in engine.toggle() }
        connect(center.previousTrackCommand) { engine, _ in engine.previous() }
        connect(center.nextTrackCommand) { engine, _ in engine.next() }
        connect(center.changePlaybackPositionCommand) { engine, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent {
                engine.seek(to: event.positionTime)
            }
        }
    }

    func setRemoteControlsEnabled(_ enabled: Bool) {
        for (command, _) in commands { command.isEnabled = enabled }
    }

    func updateNowPlaying() {
        guard !sampling, player.currentItem != nil, tracks.indices.contains(index) else { return }
        let track = tracks[index]
        // Don't disclose user-generated meeting content on the lock screen.
        let title = track.bundledCue != nil ? track.japanese : "フレーズ \(index + 1)"
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "えいご漬け",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyPlaybackRate: playing && seekID == nil && player.timeControlStatus == .playing
                ? Double(player.rate) : 0.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: tracks.count
        ]
    }

    func interruption(_ note: Notification) {
        guard !reserved, let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
        switch AVAudioSession.InterruptionType(rawValue: type) {
        case .began:
            // A delayed suspension notification belongs to the previous session.
            // It can arrive just after a remote play command wakes the app.
            let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            if reason == AVAudioSession.InterruptionReason.appWasSuspended.rawValue { return }
            let resume = playing || interrupted
            pause()
            interrupted = resume
            cancelRecording()
        case .ended:
            let raw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let resume = interrupted && AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume)
            interrupted = false
            if resume { play() }
        default:
            break
        }
    }

    func routeChanged(_ note: Notification) {
        guard !reserved else { return }
        let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            pause()
            cancelRecording()
        }
    }
}

extension AudioEngine: AVAudioRecorderDelegate {
    func startRecording() async throws {
        guard !reserved, !recording, micRequest == nil else { throw AudioFailure.busy }
        endPlayback()
        let request = UUID()
        micRequest = request
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard request == micRequest else { throw CancellationError() }
        micRequest = nil
        try Task.checkCancellation()
        guard allowed else { throw AudioFailure.microphone }
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            let capture = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000
            ])
            capture.delegate = self
            guard capture.record(forDuration: 120) else { throw AudioFailure.recording }
            recorder = capture
            recording = true
        } catch {
            try? FileManager.default.removeItem(at: url)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func finishRecording() throws -> Data {
        guard let capture = recorder else { throw AudioFailure.recording }
        recorder = nil
        recording = false
        capture.stop()
        defer {
            capture.deleteRecording()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        let bytes = try Data(contentsOf: capture.url)
        guard !bytes.isEmpty else { throw AudioFailure.recording }
        return bytes
    }

    func cancelRecording() {
        micRequest = nil
        guard let capture = recorder else { return }
        recorder = nil
        recording = false
        capture.stop()
        capture.deleteRecording()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, recorder === self.recorder else { return }
            self.cancelRecording()
            self.errorMessage = flag
                ? "録音は2分以内で止めてください。録音データは送信されていません。"
                : AudioFailure.recording.localizedDescription
        }
    }
}
#endif
