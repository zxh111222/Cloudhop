import AVFoundation
import Testing
@testable import SkydiveClient

private final class SpeechSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: Int = 0
    private var peak: Float = 0
    private var done = false
    private var rate: Double = 0
    func take(_ buffer: AVAudioBuffer) {
        guard let b = buffer as? AVAudioPCMBuffer else { return }
        lock.withLock {
            let n = Int(b.frameLength)
            if n == 0 { done = true; return }
            rate = b.format.sampleRate
            samples += n
            if let values = b.floatChannelData?[0] {
                for i in 0..<n { peak = max(peak, abs(values[i])) }
            } else if let values = b.int16ChannelData?[0] {
                for i in 0..<n { peak = max(peak, abs(Float(values[i]) / 32768)) }
            }
        }
    }
    var finished: Bool { lock.withLock { done } }
    var measured: (Double, Float) { lock.withLock { (Double(samples) / max(1, rate), peak) } }
}

/// Off-line verification of an installed voice. Rendering into memory is
/// deliberately silent, leaves system volume alone and opens no audio input.
@Suite struct SystemVoiceRenderTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLOUDHOP_CHECK_SYSTEM_VOICE"] == "1"))
    func localMandarinVoiceProducesAudibleSamples() async throws {
        let engine = SystemSpeech()
        let utterance = try #require(engine.utterance("12加7等于19。"))
        let samples = SpeechSamples()
        engine.synth.write(utterance) { b in samples.take(b) }
        let deadline = Date().addingTimeInterval(18)
        while !samples.finished, Date() < deadline { try await Task.sleep(nanoseconds: 30_000_000) }
        let (seconds, peak) = samples.measured
        print("System speech: \(utterance.voice?.language ?? "default"), \(seconds) s, peak \(peak)")
        #expect(samples.finished && seconds > 0.5 && peak > 0.002)
        #expect(utterance.voice?.language.hasPrefix("zh") == true)
    }
}
