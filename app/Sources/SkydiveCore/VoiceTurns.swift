import Foundation

/// End-of-utterance detection for the app's 24 kHz mono PCM16 input.
/// Only a short pre-roll is retained while idle. A long utterance is
/// discarded whole: splitting "don't click" into two actions is unsafe.
public struct VoiceTurnDetector {
    public enum Output: Equatable {
        case quiet, speech, utterance(Data), tooLong
    }
    private var pre = Data()
    private var speech = Data()
    private var startSamples = 0
    private var quietSamples = 0
    private var voicedSamples = 0
    private var floor = 0.0025
    private var discarding = false
    private static let rate = 24_000
    private let interrupting: Bool

    public init(interrupting: Bool = false) { self.interrupting = interrupting }

    public mutating func consume(_ data: Data) -> Output {
        let n = data.count / 2
        guard n > 0, n <= Self.rate, data.count == n * 2 else { return .quiet }
        let rms = data.withUnsafeBytes { raw -> Double in
            var sum = 0.0
            for i in 0..<n {
                let x = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
                sum += x * x
            }
            return (sum / Double(n)).squareRoot()
        }
        // Over a speaker require a longer, stronger onset. Retain the start
        // of the phrase locally so barge-in never cuts off its first word.
        let threshold = max(interrupting ? 0.018 : 0.007, min(0.065, floor * 3.3))
        let voiced = rms >= (speech.isEmpty ? threshold : threshold * 0.62)
        if discarding {
            quietSamples = voiced ? 0 : quietSamples + n
            if quietSamples >= Self.rate * 3 / 4 { self = Self() }
            return .quiet
        }
        if speech.isEmpty {
            pre.append(data)
            if pre.count > Self.rate { pre.removeFirst(pre.count - Self.rate) } // 500 ms
            if !voiced { floor += (rms - floor) * 0.06 }
            startSamples = voiced ? startSamples + n : max(0, startSamples - n * 2)
            guard startSamples >= Self.rate * (interrupting ? 22 : 10) / 100 else { return .quiet }
            speech = pre
            pre = Data()
            voicedSamples = startSamples
            startSamples = 0
            return .speech
        }
        speech.append(data)
        if voiced {
            voicedSamples += n
            quietSamples = 0
        } else {
            quietSamples += n
        }
        if speech.count >= Self.rate * 2 * 30 {
            self = Self()
            discarding = true
            return .tooLong
        }
        guard quietSamples >= Self.rate * 68 / 100 else { return .speech }
        let utterance = speech
        let valid = voicedSamples >= Self.rate * 16 / 100
        speech = Data()
        quietSamples = 0
        voicedSamples = 0
        return valid ? .utterance(utterance) : .quiet
    }
}
