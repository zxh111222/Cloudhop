import AVFoundation
import Foundation
import SkydiveClient

/// One bounded in-memory take. Export only the PCM samples, without the
/// original file's metadata, filename, tags, location or cover artwork.
struct VoiceSample: Sendable {
    static let bytesPerSecond = 48_000
    static let maximum = 30
    static let minimum = 3
    let wav: Data
    let seconds: Double

    static func limit(_ engineLimit: Double?) -> Int {
        guard let n = engineLimit, n.isFinite, n > 0 else { return maximum }
        return Int(min(n, Double(maximum)))
    }

    init(pcm: Data, limit: Int = Self.maximum) throws {
        let n = pcm.count
        guard n.isMultiple(of: 2), n >= Self.minimum * Self.bytesPerSecond,
              n <= min(limit, Self.maximum) * Self.bytesPerSecond else { throw StudioError.audio }
        // Reject a lying duration or a completely silent microphone.
        let audible = pcm.withUnsafeBytes { bytes in
            var count = 0
            for offset in stride(from: 0, to: n, by: 2) {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                if sample.magnitude > 100 { count += 1 }
                if count >= 960 { return true }
            }
            return false
        }
        guard audible else { throw StudioError.audio }
        var result = Data(capacity: 44 + n)
        func ascii(_ s: String) { result.append(contentsOf: s.utf8) }
        func number<I: FixedWidthInteger>(_ i: I) { withUnsafeBytes(of: i.littleEndian) { result.append(contentsOf: $0) } }
        ascii("RIFF")
        number(UInt32(36 + n))
        ascii("WAVEfmt ")
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(24_000))
        number(UInt32(Self.bytesPerSecond))
        number(UInt16(2))
        number(UInt16(16))
        ascii("data")
        number(UInt32(n))
        result.append(pcm)
        wav = result
        seconds = Double(n) / Double(Self.bytesPerSecond)
    }

    static func load(_ url: URL, limit: Int = Self.maximum) throws -> VoiceSample {
        guard url.isFileURL, (Self.minimum...Self.maximum).contains(limit) else { throw StudioError.audio }
        let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size <= 32 * 1024 * 1024 else {
            throw StudioError.tooLarge
        }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let duration = Double(file.length) / format.sampleRate
        guard (8_000...192_000).contains(format.sampleRate), (1...2).contains(format.channelCount),
              (Double(Self.minimum)...Double(limit)).contains(duration),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)),
              let converter = PCMConverter(from: format) else { throw StudioError.audio }
        try file.read(into: input)
        var pcm = converter.convert(input).withUnsafeBytes { Data($0) }
        // A resampler holds a few samples back at end-of-stream.
        let floor = Self.minimum * Self.bytesPerSecond
        if pcm.count < floor, floor - pcm.count < 256 { pcm.append(Data(count: floor - pcm.count)) }
        if pcm.count > limit * Self.bytesPerSecond { pcm = pcm.prefix(limit * Self.bytesPerSecond) }
        return try Self(pcm: pcm, limit: limit)
    }
}

/// This microphone has no connection to the planner or live audio channel.
/// A generation makes late permission grants and delayed audio taps harmless.
@MainActor final class VoiceTake: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var preparing = false
    @Published private(set) var seconds = 0.0
    @Published private(set) var sample: VoiceSample?
    @Published var note: String?
    @Published var consent = false

    private let mic: any MicrophoneStreaming
    private let authorize: () async -> Bool
    private var ticket = UUID()
    private var timer: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var pcm = Data()
    private var limit = VoiceSample.maximum

    init(mic: any MicrophoneStreaming = MicStreamer(),
         authorize: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }) {
        self.mic = mic
        self.authorize = authorize
    }
    func begin(device: UInt32?, limit: Int) async {
        guard !recording, !preparing, (VoiceSample.minimum...VoiceSample.maximum).contains(limit) else { return }
        discard()
        let id = ticket
        preparing = true
        let granted = await authorize()
        guard id == ticket else { return }
        preparing = false
        guard granted else {
            note = "请在「系统设置 → 隐私与安全性 → 麦克风」允许 Cloudhop，或直接导入录音。"
            return
        }
        self.limit = limit
        mic.deviceID = device
        mic.onChunk = { [weak self] chunk in
            DispatchQueue.main.async { self?.receive(chunk, ticket: id) }
        }
        recording = true
        do { try mic.start() }
        catch {
            discard()
            note = "麦克风启动失败，请检查设备或导入录音。"
            return
        }
        // Stop even if a disconnected device sends no PCM.
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit + 1) * 1_000_000_000)
            guard !Task.isCancelled, let self, self.ticket == id else { return }
            self.finish()
        }
    }

    private func receive(_ chunk: Data, ticket id: UUID) {
        guard recording, ticket == id else { return }
        let capacity = limit * VoiceSample.bytesPerSecond
        pcm.append(chunk.prefix(capacity - pcm.count))
        seconds = Double(pcm.count) / Double(VoiceSample.bytesPerSecond)
        if pcm.count >= capacity { finish() }
    }

    func finish() {
        guard recording else { return }
        stopCapture()
        defer { pcm = Data() }
        do { sample = try VoiceSample(pcm: pcm, limit: limit) }
        catch { note = "录音太短或声音太轻，请在安静的环境里说满 3 秒。" }
    }

    func load(_ url: URL, limit: Int) async {
        discard()
        let id = ticket
        preparing = true
        let read = Task.detached(priority: .userInitiated) { try VoiceSample.load(url, limit: limit) }
        let result = await read.result
        guard ticket == id else { return }
        preparing = false
        switch result {
        case .success(let clip): sample = clip; seconds = clip.seconds
        case .failure: note = "请选择 3–\(limit) 秒清晰录音，文件需小于 32 MB，支持 WAV、M4A 和 MP3 等格式。"
        }
    }

    func preview() {
        guard let sample else { return }
        player?.stop()
        do {
            player = try AVAudioPlayer(data: sample.wav)
            if player?.play() != true { note = "无法播放，请检查声音输出。" }
        } catch { note = "无法播放这段录音。" }
    }

    func stopPreview() {
        player?.stop()
        player = nil
    }

    private func stopCapture() {
        ticket = UUID()
        timer?.cancel()
        timer = nil
        if recording { mic.stop() }
        mic.onChunk = nil
        recording = false
        preparing = false
    }

    func discard() {
        stopCapture()
        stopPreview()
        pcm = Data()
        seconds = 0
        sample = nil
        consent = false
        note = nil
    }
}
