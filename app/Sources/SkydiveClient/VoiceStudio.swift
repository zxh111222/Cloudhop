import Foundation

/// VoiceStudio stays a separate application. Only the port is configurable.
/// Reference recordings and speech never use the planner's network client.
public struct StudioChoice: Equatable, Sendable {
    public var port: Int
    public var model: String
    public var profile: String
    public var preset: String
    public init(port: Int = 3900, model: String = "", profile: String = "", preset: String = "") {
        self.preset = preset
        self.port = port
        self.model = model
        self.profile = profile
    }
}

public struct StudioModel: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var display_name: String?
    public var available: Bool?
    public var supports_cloning: Bool?
    public var routing_status: String?
    public var license_required: Bool?
    public var license_accepted: Bool?
    public var max_ref_seconds: Double?
    public var preset_voices: [String]?
    public var capabilities: Capabilities?
    public struct Capabilities: Decodable, Hashable, Sendable { var modes: [String]? }
    public var title: String { display_name ?? id }
    public var canClone: Bool { supports_cloning ?? (capabilities?.modes?.contains("clone") == true) }
    public var ready: Bool {
        available == true && routing_status != "unavailable" && (license_required != true || license_accepted == true)
    }
}

public struct StudioProfile: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct StudioCatalog: Equatable, Sendable {
    public var active: String
    public var checkpoint: String?
    public var models: [StudioModel]
    public var profiles: [StudioProfile]
    public func selected(_ choice: StudioChoice) -> StudioModel? {
        let key = choice.model.isEmpty ? active : choice.model
        return models.first { $0.id == key }
    }

    /// VoiceStudio maps 'omnivoice' to the active engine. Do not quietly
    /// substitute a different voice if the engine or profile disappeared.
    public func validate(_ choice: StudioChoice) throws {
        guard let selected = selected(choice), selected.ready else { throw StudioError.engine }
        if selected.id == "omnivoice", active != selected.id { throw StudioError.activateOmni }
        if !choice.preset.isEmpty {
            guard choice.profile.isEmpty, selected.preset_voices?.contains(choice.preset) == true else {
                throw StudioError.missingPreset
            }
            // VoiceStudio resolves a profile ID or name before a preset.
            guard !profiles.contains(where: {
                $0.id == choice.preset || $0.name.caseInsensitiveCompare(choice.preset) == .orderedSame
            }) else { throw StudioError.ambiguousPreset }
        }
        if !choice.profile.isEmpty {
            guard selected.canClone else { throw StudioError.noClone }
            guard profiles.contains(where: { $0.id == choice.profile }) else { throw StudioError.missingProfile }
        }
    }
}

public enum StudioError: Error, LocalizedError, Equatable {
    case port, unavailable, service, invalidData, unauthorized, tooLarge, engine, noClone, missingProfile, transcription
    case license(String?), busy, loadFailed
    case activateOmni, input, consent, audio, timedOut, synthesis, profile, missingPreset, ambiguousPreset
    public var errorDescription: String? {
        switch self {
        case .transcription: return "请在 VoiceStudio 选择可用的本机听写引擎。"
        case .port: return "请输入 1024 到 65535 之间的本机端口。"
        case .unavailable: return "未连接 VoiceStudio。请先在本机打开它，确认端口后重试。"
        case .service: return "未识别到本机 VoiceStudio 服务，请检查端口或升级 VoiceStudio。"
        case .invalidData: return "VoiceStudio 返回了无法使用的数据，请更新服务后重试。"
        case .unauthorized: return "VoiceStudio 未授予本机访问权限。请打开 VoiceStudio 检查本机接口设置，再点「刷新」。"
        case .license(let model):
            return "请到 VoiceStudio 的模型目录查看\(model.map { "「\($0)」" } ?? "所选模型")的许可。确认后返回，点「试听回复」。"
        case .busy: return "VoiceStudio 正在处理其他请求。请等当前合成结束后再试。"
        case .loadFailed: return "VoiceStudio 未能加载语音模型。请在模型目录确认文件已完整下载，再重试。"
        case .tooLarge: return "文件或响应太大。请选择 30 秒以内的录音。"
        case .engine: return "模型未就绪。请先在 VoiceStudio 的模型管理中安装并启用它。"
        case .noClone: return "该模型未提供声音克隆。请改选支持克隆的模型或使用默认声音。"
        case .missingPreset: return "该引擎没有这个预设声音。请刷新并选择当前模型的预设。"
        case .ambiguousPreset: return "预设与保存的声音重名，请先在 VoiceStudio 中修改档案名称。"
        case .missingProfile: return "找不到已选的声音。请刷新列表并重新选择。"
        case .activateOmni: return "请先在 VoiceStudio 内将 OmniVoice 设为当前引擎。"
        case .input: return "请输入有效的声音名称和对应的录音内容。"
        case .consent: return "请先确认这段声音是你自己的。"
        case .audio: return "请选择清晰的音频文件，时长 3 到 30 秒。"
        case .timedOut: return "VoiceStudio 响应超时。首次加载可能较慢，请检查模型状态。"
        case .synthesis: return "本机合成失败。请在 VoiceStudio 检查模型、语言与声音设置。"
        case .profile: return "未能确认声音已保存。请先刷新列表，再决定是否重试。"
        }
    }
    public static func note(_ error: Error) -> String {
        if let issue = error as? StudioError { return issue.localizedDescription }
        if (error as? URLError)?.code == .timedOut { return StudioError.timedOut.localizedDescription }
        return StudioError.unavailable.localizedDescription
    }
}

final class StudioLocalOnly: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

/// HTTP API used by VoiceStudio 0.6.2. Fixed paths only. No discovery-provided
/// URLs, user-supplied hosts, redirects, proxies, cookies or cached credentials.
public final class VoiceStudio: @unchecked Sendable {
    public let port: Int
    let session: URLSession
    static let sampleLimit = 12 * 1024 * 1024
    static let audioLimit = 32 * 1024 * 1024
    public convenience init(port: Int = 3900) { self.init(port: port, configuration: .ephemeral) }
    init(port: Int, configuration c: URLSessionConfiguration) {
        self.port = port
        c.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0,
            "ProxyAutoDiscoveryEnable": 0, "ExceptionsList": ["127.0.0.1"]
        ]
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: c, delegate: StudioLocalOnly(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    enum Route: String {
        case capabilities = "/.well-known/voicestudio-speech"
        case models = "/engines/tts"
        case dictation = "/engines/asr"
        case mlxFolder = "/api/settings/engines/tts/mlx-audio/local-model"
        case omniFolder = "/api/settings/engines/tts/omnivoice/local-model"
        case voices = "/v1/audio/voices"
        case profiles = "/profiles"
        case speech = "/v1/audio/speech"
    }
    func request(_ route: Route) throws -> URLRequest {
        guard (1024...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)\(route.rawValue)") else {
            throw StudioError.port
        }
        var r = URLRequest(url: url)
        r.timeoutInterval = route == .speech || route == .profiles ? 150 : 20
        r.setValue(route == .speech ? "audio/pcm" : "application/json", forHTTPHeaderField: "Accept")
        if route == .speech || route == .profiles { r.httpMethod = "POST" }
        return r
    }

    // Only public model IDs can appear in a status request or a message.
    // Never echo raw server text, filenames, a profile ID or a local path.
    static func modelID(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 150, !value.contains(".."),
              let m = value.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$"#,
                                  options: .regularExpression), m == value.startIndex..<value.endIndex else { return nil }
        return value
    }

    static func refusal(_ data: Data) -> StudioError {
        guard data.count <= 32_768,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unauthorized }
        let detail = json["detail"] as? [String: Any]
        let error = json["error"] as? [String: Any]
        let code = (detail?["code"] ?? error?["code"]) as? String
        guard code == "model_licence_required" || code == "model_license_required" else { return .unauthorized }
        let models = detail?["models"] as? [[String: Any]]
        return .license(modelID(models?.first?["repo_id"] as? String))
    }

    /// Optional status for the selected catalogue checkpoint. A local folder
    /// override must never be mistaken for a public model or sent as a path.
    public func licenseAccepted(for choice: StudioChoice, in catalog: StudioCatalog, name: String?) async -> Bool? {
        guard choice.port == port, let engine = catalog.selected(choice), engine.id == catalog.active,
              let repo = Self.modelID(catalog.checkpoint), name == repo.split(separator: "/").last.map(String.init)
        else { return nil }
        struct Status: Decodable { let repo_id: String; let required: Bool; let accepted: Bool }
        do {
            try await verifyService()
            var r = try request(.models)
            r.url = URL(string: "http://127.0.0.1:\(port)/models/licenses/acceptance/\(repo)")
            let info: Status = try await read(r)
            return info.repo_id == repo && info.required ? info.accepted : nil
        } catch { return nil }
    }

    func check(_ response: URLResponse, for r: URLRequest, limit: Int) throws {
        guard let h = response as? HTTPURLResponse, h.url == r.url else { throw StudioError.service }
        switch h.statusCode {
        case 200...299: break
        case 401, 403: throw StudioError.unauthorized
        case 429: throw StudioError.busy
        case 503 where r.url?.path == Route.speech.rawValue: throw StudioError.loadFailed
        case 300...399, 404: throw StudioError.service
        default: throw r.url?.path == Route.profiles.rawValue ? StudioError.profile : StudioError.synthesis
        }
        guard h.expectedContentLength <= limit else { throw StudioError.tooLarge }
        if r.url?.path == Route.speech.rawValue {
            guard h.mimeType == "audio/pcm" else { throw StudioError.invalidData }
        } else if h.mimeType != "application/json" { throw StudioError.service }
    }

    private func read<T: Decodable>(_ request: URLRequest) async throws -> T {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 4 * 1024 * 1024
        try check(response, for: request, limit: limit)
        var data = Data()
        for try await b in bytes {
            guard data.count < limit else { throw StudioError.tooLarge }
            data.append(b)
        }
        try Task.checkCancellation()
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw StudioError.invalidData }
    }

    private struct Info: Decodable { var `protocol`: String; var service: String }
    private struct Engines: Decodable { var active: String; var active_model: String?; var backends: [StudioModel] }
    private struct Voices: Decodable {
        struct Voice: Decodable {
            var id: String?
            var voice_id: String?
            var name: String
            var type: String
        }
        var voices: [Voice]
    }
    func verifyService() async throws {
        let info: Info = try await read(request(.capabilities))
        guard info.protocol == "voicestudio.speech.v1", info.service == "VoiceStudio" else {
            throw StudioError.service
        }
    }
    /// Checks the service and engine metadata only. This never opens the
    /// microphone, uploads an audio sample or starts downloading a model.
    public func dictationModel() async throws -> String {
        try await verifyService()
        struct Response: Decodable {
            struct Engine: Decodable {
                var id: String
                var available: Bool?
                var routing_status: String?
            }
            var active: String
            var backends: [Engine]
        }
        let result: Response = try await read(request(.dictation))
        // Kept in sync with StudioTranscription.local_engines (server checks
        // independently at upload time, including after an engine switch).
        let allowed: Set<String> = [
            "whisperx", "faster-whisper", "mlx-whisper", "pytorch-whisper", "nemo-parakeet",
            "parakeet-mlx", "moonshine", "funasr", "sherpa-onnx-asr", "cohere-transcribe",
            "faster-whisper-isolated", "whisper-cpp"
        ]
        guard allowed.contains(result.active), result.backends.contains(where: {
            $0.id == result.active && $0.available == true && $0.routing_status != "unavailable"
        }) else { throw StudioError.transcription }
        return result.active
    }

    public func catalog() async throws -> StudioCatalog {
        try await verifyService()
        async let models: Engines = read(request(.models))
        async let voices: Voices = read(request(.voices))
        let (engines, library) = try await (models, voices)
        var ids = Set<String>()
        let profiles: [StudioProfile] = library.voices.compactMap { item in
            guard item.type == "profile", let id = item.voice_id ?? item.id, !id.isEmpty, id.count <= 128,
                  ids.insert(id).inserted else { return nil }
            return StudioProfile(id: id, name: String(item.name.prefix(80)))
        }
        var seen = Set<String>()
        let unique = engines.backends.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        return StudioCatalog(active: engines.active, checkpoint: engines.active_model, models: unique, profiles: profiles)
    }

    /// Only the visible model picker needs this lookup. In VoiceStudio 0.6.2
    /// active_model can still say Kokoro while MLX uses a local Qwen folder.
    /// Avoid showing that catalogue default if the override cannot be checked.
    public func checkpointName(for choice: StudioChoice, in catalog: StudioCatalog) async -> String? {
        guard choice.port == port, let engine = catalog.selected(choice), engine.ready else { return nil }
        struct Selection: Decodable {
            struct Validation: Decodable { var status: String }
            var family: String
            var engine_id: String
            var model_name: String?
            var validation: Validation
            var environment_override: String?
        }
        func display(_ value: String?) -> String? {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            let title = raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last
            return title.map { String($0.prefix(100)) }
        }
        let listed = engine.id == catalog.active ? display(catalog.checkpoint) : nil
        let route: Route
        switch engine.id {
        case "mlx-audio": route = .mlxFolder
        case "omnivoice": route = .omniFolder
        default: return listed
        }
        do {
            try await verifyService()
            let s: Selection = try await read(request(route))
            guard s.family == "tts", s.engine_id == engine.id, s.environment_override == nil else { return nil }
            switch s.validation.status {
            case "unconfigured": return listed
            case "valid": return display(s.model_name)
            default: return nil
            }
        } catch { return nil }  // An optional settings read never prevents playback.
    }

    /// The caller transcodes the selected sample, stripping original path, metadata and container.
    func profileRequest(name: String, transcript: String, wav: Data, confirmedOwnVoice: Bool) throws -> URLRequest {
        guard confirmedOwnVoice else { throw StudioError.consent }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 60, text.count <= 1500,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw StudioError.input }
        guard wav.count <= Self.sampleLimit else { throw StudioError.tooLarge }
        guard wav.count > 44, wav.starts(with: "RIFF".utf8), wav.dropFirst(8).prefix(4).elementsEqual("WAVE".utf8) else {
            throw StudioError.audio
        }
        let boundary = "cloudhop-" + UUID().uuidString
        var body = Data()
        func append(_ line: String) { body.append(contentsOf: line.utf8) }
        for (field, value) in [("name", title), ("kind", "clone"), ("ref_text", text), ("language", "Auto")] {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\n\r\n\(value)\r\n")
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"ref_audio\"; filename=\"voice.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        append("\r\n--\(boundary)--\r\n")
        var r = try request(.profiles)
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        return r
    }

    public func save(name: String, transcript: String, wav: Data, confirmedOwnVoice: Bool) async throws -> StudioProfile {
        let upload = try profileRequest(name: name, transcript: transcript, wav: wav, confirmedOwnVoice: confirmedOwnVoice)
        try await verifyService()
        try Task.checkCancellation()
        let voice: StudioProfile = try await read(upload)
        guard !voice.id.isEmpty, voice.id.count <= 128 else { throw StudioError.profile }
        return voice
    }

    func speechRequest(_ text: String, choice: StudioChoice, rate: Double) throws -> URLRequest {
        guard choice.port == port else { throw StudioError.port }
        guard !text.isEmpty, text.unicodeScalars.count <= 4096, rate.isFinite else { throw StudioError.input }
        var r = try request(.speech)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let speed = pow(2, (min(1, max(0, rate)) - 0.5) * 2)
        let body: [String: Any] = [
            "model": choice.model.isEmpty ? "tts-1" : choice.model,
            "voice": choice.profile.isEmpty ? (choice.preset.isEmpty ? "default" : choice.preset) : choice.profile,
            "input": text, "response_format": "pcm", "stream_format": "audio",
            "speed": (speed * 100).rounded() / 100
        ]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    func render(_ text: String, choice: StudioChoice, rate: Double, play: (Data) async throws -> Void) async throws {
        let library = try await catalog()
        try library.validate(choice)
        try Task.checkCancellation()
        let r = try speechRequest(text, choice: choice, rate: rate)
        let (bytes, response) = try await session.bytes(for: r)
        if let h = response as? HTTPURLResponse, h.url == r.url, h.statusCode == 403,
           h.mimeType == "application/json", h.expectedContentLength <= 32_768 {
            var data = Data()
            for try await b in bytes {
                guard data.count < 32_768 else { throw StudioError.unauthorized }
                data.append(b)
            }
            throw Self.refusal(data)
        }
        try check(response, for: r, limit: Self.audioLimit)
        var chunk = Data(), total = 0
        chunk.reserveCapacity(4800)
        for try await b in bytes {
            total += 1
            guard total <= Self.audioLimit else { throw StudioError.tooLarge }
            chunk.append(b)
            if chunk.count == 4800 {
                try Task.checkCancellation()
                try await play(chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        guard total > 0, total.isMultiple(of: 2) else { throw StudioError.invalidData }
        if !chunk.isEmpty { try await play(chunk) }
    }
}

/// One serial queue per player. Stopping an old request also invalidates
/// audio already en route to the main actor. Never fall back to a cloud voice.
public final class StudioSpeech: SpeechEngine, @unchecked Sendable {
    public let name = "voicestudio"
    public var onError: ((String) -> Void)?
    private let choice: StudioChoice
    private let rate: Double
    private let service: VoiceStudio
    private let sink: PCMSink
    // Serialise each play with stop, even when the sink interrupts us inline.
    private let lock = NSRecursiveLock()
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var generation = 0
    public var isSpeaking: Bool {
        lock.withLock { worker != nil || !queue.isEmpty } || sink.isPlaying
    }

    public init(choice: StudioChoice, rate: Double, service: VoiceStudio? = nil, sink: PCMSink = VoicePlayer()) {
        self.choice = choice
        self.rate = rate
        self.service = service ?? VoiceStudio(port: choice.port)
        self.sink = sink
    }
    static func parts(_ text: String) -> [String] {
        var result: [String] = [], current = "", size = 0
        for scalar in text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            current.unicodeScalars.append(scalar)
            size += 1
            if size == 3500 || (size >= 320 && "。！？!?\n".unicodeScalars.contains(scalar)) {
                result.append(current)
                current = ""
                size = 0
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
    public func speak(_ text: String) {
        let pieces = Self.parts(text)
        guard !pieces.isEmpty else { return }
        lock.withLock {
            queue.append(contentsOf: pieces)
            if worker == nil {
                let version = generation
                worker = Task { [weak self] in await self?.drain(version) }
            }
        }
    }
    private func next(_ v: Int) -> String? {
        lock.withLock {
            guard generation == v else { return nil }
            if queue.isEmpty { worker = nil; return nil }
            return queue.removeFirst()
        }
    }
    private func drain(_ v: Int) async {
        while let text = next(v) {
            do {
                try await service.render(text, choice: choice, rate: rate) { data in
                    try await MainActor.run {
                        try self.lock.withLock {
                            guard !Task.isCancelled, v == self.generation else { throw CancellationError() }
                            self.sink.play(data)
                        }
                    }
                }
            } catch {
                let note = StudioError.note(error)
                await MainActor.run {
                    guard self.interrupt(ifCurrent: v) else { return }
                    self.onError?(note)
                }
                return
            }
        }
    }
    public func stop() { _ = interrupt(ifCurrent: nil) }

    // An old request can fail after a new line has already started.
    private func interrupt(ifCurrent version: Int?) -> Bool {
        var old: Task<Void, Never>?
        let stopped = lock.withLock {
            if let version, version != generation { return false }
            generation += 1
            queue.removeAll()
            old = worker
            worker = nil
            sink.flush()
            return true
        }
        old?.cancel()
        return stopped
    }
}
