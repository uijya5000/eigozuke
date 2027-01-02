#if os(iOS)
import AVFoundation
import CryptoKit
import Foundation

struct AudioTrack: Equatable {
    let japanese: String
    let english: String
    let bundledIndex: Int?
    let voice: String?

    init(japanese: String, english: String, bundledIndex: Int? = nil, voice: String? = nil) {
        self.japanese = japanese
        self.english = english
        self.bundledIndex = bundledIndex
        self.voice = voice
    }

    var bundledCue: LessonCue? {
        guard let i = bundledIndex, Lessons.cues.indices.contains(i) else { return nil }
        return Lessons.cues[i]
    }
}

enum AudioFailure: LocalizedError {
    case missingAudio, missingSpeech, microphone, recording, busy

    var errorDescription: String? {
        switch self {
        case .busy: return "音声を作成中です。しばらくお待ちください。"
        case .missingAudio: return "音声ファイルを再生できません。"
        case .missingSpeech: return "読み上げには OpenAI の接続設定が必要です。"
        case .microphone: return "iPhoneの設定でマイクの使用を許可してください。"
        case .recording: return "録音できませんでした。マイクを確認してもう一度お試しください。"
        }
    }
}

struct AudioDeck {
    let asset: AVAsset
    let cues: [LessonCue]
}

private func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 24_000)
}

private struct Clip {
    let asset: AVURLAsset  // AVAssetTrack does not retain its source asset.
    let track: AVAssetTrack
    let range: CMTimeRange

    init(url: URL) async throws {
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioFailure.missingAudio
        }
        track = audio
        range = try await audio.load(.timeRange)
        guard range.duration.seconds.isFinite, range.duration.seconds > 0 else {
            throw AudioFailure.missingAudio
        }
    }

    func append(to target: AVMutableCompositionTrack, at position: inout CMTime,
                within slice: CMTimeRange? = nil) throws {
        let portion = slice ?? range
        try target.insertTimeRange(portion, of: track, at: position)
        position = CMTimeAdd(position, portion.duration)
    }
}

// The repository ships a continuous recording. A custom deck uses an equally
// continuous timeline, including the thinking gaps, so a locked phone never
// needs to wake a timer or start a network request between phrases.
@MainActor
final class AudioLibrary {
    var speech: (@MainActor (String, String?) async throws -> Data)?
    private var generating = Set<URL>()
    private var folder: URL { URL.applicationSupportDirectory.appending(path: "LessonAudio", directoryHint: .isDirectory) }
    private func fileURL(_ text: String, voice: String?, ephemeral: Bool = false) -> URL {
        let key = (voice ?? "coral") + "\n" + text
        let token = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return (ephemeral ? conversationFolder : folder).appending(path: token + ".mp3")
    }

    // Build 1 cached Coral by text alone. Preserve those recordings when
    // a user upgrades, without exposing them to another voice or conversation.
    func migrate(_ tracks: [AudioTrack], from legacy: URL) throws {
        let fs = FileManager.default
        guard fs.fileExists(atPath: legacy.path) else { return }
        var directory = folder
        try fs.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        for track in tracks where track.bundledCue == nil && (track.voice ?? "coral") == "coral" {
            for text in [track.japanese, track.english] {
                let key = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
                let old = legacy.appending(path: key + ".mp3")
                let destination = fileURL(text, voice: track.voice)
                guard fs.fileExists(atPath: old.path) else { continue }
                if fs.fileExists(atPath: destination.path) {
                    try fs.removeItem(at: old)
                } else {
                    try fs.moveItem(at: old, to: destination)
                }
            }
        }
    }

    func hasOffline(_ tracks: [AudioTrack]) -> Bool {
        !tracks.isEmpty && tracks.allSatisfy { track in
            track.bundledCue != nil || [track.japanese, track.english].allSatisfy {
                FileManager.default.fileExists(atPath: fileURL($0, voice: track.voice).path)
            }
        }
    }

    func removeOffline(_ tracks: [AudioTrack], keeping: [AudioTrack]) {
        let protected = Set(keeping.filter { $0.bundledCue == nil }.flatMap { track in
            [track.japanese, track.english].map { fileURL($0, voice: track.voice) }
        })
        for track in tracks where track.bundledCue == nil {
            for text in [track.japanese, track.english] {
                let url = fileURL(text, voice: track.voice)
                if !protected.contains(url) { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    func saveOffline(_ tracks: [AudioTrack], regenerate: Bool) async throws {
        var saved = Set<URL>()
        for track in tracks where track.bundledCue == nil {
            for text in [track.japanese, track.english] {
                try Task.checkCancellation()
                guard saved.insert(fileURL(text, voice: track.voice)).inserted else { continue }
                _ = try await audioURL(text, voice: track.voice, regenerate: regenerate)
            }
        }
    }

    func speechData(_ text: String, voice: String?, ephemeral: Bool) async throws -> Data {
        let url = try await audioURL(text, voice: voice, conversation: ephemeral)
        return try Data(contentsOf: url)
    }

    func deck(for tracks: [AudioTrack]) async throws -> AudioDeck {
        if tracks.count == Lessons.cues.count,
           tracks.enumerated().allSatisfy({ $0.element.bundledIndex == $0.offset }) {
            let original = AVURLAsset(url: try bundled("lesson"))
            return AudioDeck(asset: original, cues: Lessons.cues)
        }
        let asset = AVMutableComposition()
        guard let output = asset.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw AudioFailure.missingAudio }
        var original: Clip?
        var cues: [LessonCue] = []
        var cursor = CMTime.zero
        func space(_ seconds: Double) {
            output.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: time(seconds)))
            cursor = CMTimeAdd(cursor, time(seconds))
        }
        for track in tracks {
            try Task.checkCancellation()
            let start = cursor.seconds
            if let cue = track.bundledCue {
                if original == nil { original = try await Clip(url: bundled("lesson")) }
                let slice = CMTimeRange(start: time(cue.start), end: time(cue.end))
                try original?.append(to: output, at: &cursor, within: slice)
                cues.append(LessonCue(start: start, end: cursor.seconds,
                                      gap: cue.gap, answer: cue.answer, repeatStart: cue.repeatStart))
            } else {
                let ja = try await voice(track.japanese, selected: track.voice)
                let en = try await voice(track.english, selected: track.voice)
                try Task.checkCancellation()
                try ja.append(to: output, at: &cursor)
                let gap = cursor.seconds - start
                space(3)
                try en.append(to: output, at: &cursor)
                space(0.6)
                let second = cursor.seconds - start
                try en.append(to: output, at: &cursor)
                cues.append(LessonCue(start: start, end: cursor.seconds,
                                      gap: gap, answer: gap + 3, repeatStart: second))
            }
        }
        return AudioDeck(asset: asset, cues: cues)
    }

    func sample(_ track: AudioTrack, english: Bool) async throws -> AVPlayerItem {
        guard let cue = track.bundledCue else {
            let url = try await audioURL(english ? track.english : track.japanese, voice: track.voice)
            return AVPlayerItem(url: url)
        }
        let clip = try await Clip(url: bundled("lesson"))
        let start = cue.start + (english ? cue.answer : 0)
        let end = cue.start + (english ? cue.repeatStart : cue.gap + 0.15)
        let asset = AVMutableComposition()
        guard let target = asset.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw AudioFailure.missingAudio }
        var cursor = CMTime.zero
        try clip.append(to: target, at: &cursor, within: CMTimeRange(start: time(start), end: time(end)))
        return AVPlayerItem(asset: asset)
    }

    func meeting(id: String, part: String, text: String) async throws -> AVPlayerItem {
        if let file = try? bundled("\(id)-\(part)") { return AVPlayerItem(url: file) }
        return try await speechItem(text)
    }

    private var conversationFolder: URL {
        URL.temporaryDirectory.appending(path: "EigozukeConversation", directoryHint: .isDirectory)
    }

    func clearConversation() {
        try? FileManager.default.removeItem(at: conversationFolder)
    }

    func speechItem(_ text: String, conversation: Bool = false) async throws -> AVPlayerItem {
        let url = try await audioURL(text, conversation: conversation)
        return AVPlayerItem(url: url)
    }

    private func bundled(_ name: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a") else {
            throw AudioFailure.missingAudio
        }
        return url
    }

    private func voice(_ text: String, selected: String?) async throws -> Clip {
        let url = try await audioURL(text, voice: selected)
        do {
            return try await Clip(url: url)
        } catch {
            if !Task.isCancelled { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    private func audioURL(_ text: String, voice: String? = nil, conversation: Bool = false,
                          regenerate: Bool = false) async throws -> URL {
        let file = fileURL(text, voice: voice, ephemeral: conversation)
        var folder = file.deletingLastPathComponent()
        if !regenerate && FileManager.default.fileExists(atPath: file.path) { return file }
        guard generating.insert(file).inserted else { throw AudioFailure.busy }
        defer { generating.remove(file) }
        guard let speech else { throw AudioFailure.missingSpeech }
        try Task.checkCancellation()
        let mp3 = try await speech(text, voice)
        try Task.checkCancellation()
        guard !mp3.isEmpty else { throw AudioFailure.missingAudio }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var exclusions = URLResourceValues()
        exclusions.isExcludedFromBackup = true
        try folder.setResourceValues(exclusions)
        // Validate before replacing an existing download.
        guard (try? AVAudioPlayer(data: mp3).duration) ?? 0 > 0 else { throw AudioFailure.missingAudio }
        try mp3.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return file
    }
}
#endif
