import AVFoundation
import XCTest
@testable import Eigozuke

final class VoiceTests: XCTestCase {
    private func feed(_ detector: inout VoiceDetector, _ decibels: Double, frames: Int) {
        for _ in 0..<frames { detector.feed(decibels: decibels, seconds: 0.02) }
    }

    func testBackgroundAndTransientDoNotStartAnAnswer() {
        var detector = VoiceDetector()
        feed(&detector, -54, frames: 300)
        feed(&detector, -6, frames: 2)
        feed(&detector, -63, frames: 55)
        detector.feed(decibels: .nan, seconds: 0.02)
        XCTAssertNil(detector.onset)
        XCTAssertEqual(detector.duration, 0)
        XCTAssertFalse(detector.finished)
    }

    func testLatencyInternalPausesAndEndSilenceAreMeasuredSeparately() throws {
        var detector = VoiceDetector()
        feed(&detector, -68, frames: 25)
        feed(&detector, -18, frames: 20)
        feed(&detector, -68, frames: 20)
        feed(&detector, -20, frames: 15)
        feed(&detector, -72, frames: 10)
        feed(&detector, -15, frames: 10)
        feed(&detector, -65, frames: 42)
        XCTAssertFalse(detector.finished)
        feed(&detector, -65, frames: 5)
        XCTAssertTrue(detector.finished)
        XCTAssertEqual(try XCTUnwrap(detector.onset), 0.5, accuracy: 0.001)
        XCTAssertEqual(detector.duration, 1.5, accuracy: 0.001)
        XCTAssertEqual(detector.pauses, 1)
        feed(&detector, -18, frames: 100)
        XCTAssertEqual(detector.duration, 1.5, accuracy: 0.001)
    }

    func testUtteranceHasAHardUpperBound() {
        var detector = VoiceDetector(limit: 2)
        feed(&detector, -20, frames: 300)
        XCTAssertTrue(detector.finished)
        XCTAssertEqual(detector.duration, 2, accuracy: 0.021)
    }

    func testEchoFilterAllowsUnrelatedCommandDuringPlayback() {
        XCTAssertTrue(CommandEcho.matches("ストップ", prompt: "Where is the bus stop?"))
        XCTAssertTrue(CommandEcho.matches("NEXT!", prompt: "What happens next?"))
        XCTAssertTrue(CommandEcho.matches("とめて", prompt: "止めてください。"))
        XCTAssertFalse(CommandEcho.matches("止めて", prompt: "What happens next?"))
        XCTAssertFalse(CommandEcho.matches("Stop!", prompt: "Good job."))
    }

    func testEncodedAnswerCanBeDecodedWithoutMicrophoneOrNetwork() async throws {
        let rate = 16_000.0
        let frames: [Float] = (0..<8_000).map { i in
            Float(sin(2.0 * Double.pi * 440.0 * Double(i) / rate) * 0.15)
        }
        let bytes = try await AnswerEncoder.encode(frames, sampleRate: rate)
        XCTAssertEqual(String(decoding: bytes.dropFirst(4).prefix(4), as: UTF8.self), "ftyp")
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, 0.5, accuracy: 0.1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        try file.read(into: buffer)
        XCTAssertGreaterThan(buffer.frameLength, 0)
    }

    func testEncoderRejectsEmptyOrInvalidData() async {
        for rate in [Double.nan, 0, 16_000] {
            do {
                _ = try await AnswerEncoder.encode(rate == 16_000 ? [] : [0], sampleRate: rate)
                XCTFail("Invalid input produced audio")
            } catch {
                XCTAssertTrue(error is AudioFailure)
            }
        }
    }

    @MainActor
    func testStoppedSessionCannotSpeakOrCapture() async {
        let engine = HandsFreeAudio()
        engine.interruptTurn()
        engine.stop()
        engine.stop()
        do {
            try await engine.speak("hello", rate: 1, mp3: nil)
            XCTFail("A stopped session must not start playback")
        } catch { XCTAssertTrue(error is CancellationError) }
        do {
            _ = try await engine.listen(timeout: 0.1)
            XCTFail("A stopped session must not capture audio")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
