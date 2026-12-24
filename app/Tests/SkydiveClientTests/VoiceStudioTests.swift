import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// URLProtocol fixtures exercise the same decoding and streaming path without
/// opening a socket. Each case has its own session so the suite can run in parallel.
private final class StudioFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        func reply(_ data: Data, _ type: String = "application/json", status: Int = 200) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        func json(_ value: String) { reply(Data(value.utf8)) }
        let port = url.port ?? 0
        guard url.host == "127.0.0.1", request.value(forHTTPHeaderField: "Authorization") == nil else {
            reply(Data(), status: 403)
            return
        }
        switch url.path {
        case "/.well-known/voicestudio-speech":
            if port == 3901 { json(#"{"protocol":"different","service":"VoiceStudio"}"#); return }
            if port == 3902 { reply(Data(), status: 401); return }
            if port == 3903 { reply(Data(), status: 302); return }
            if port == 3904 { json("not JSON"); return }
            json(#"{"protocol":"voicestudio.speech.v1","service":"VoiceStudio","endpoints":{"speech":"https://example.test/"}}"#)
        case "/engines/asr":
            if port == 3911 {
                json(#"{"active":"openai-compat-asr","backends":[{"id":"openai-compat-asr","available":true}]}"#)
            } else {
                json(#"{"active":"faster-whisper","backends":[{"id":"faster-whisper","available":true}]}"#)
            }
        case "/api/settings/engines/tts/mlx-audio/local-model":
            if port == 3913 { reply(Data(), status: 403); return }
            if port == 3914 {
                json(#"{"family":"tts","engine_id":"mlx-audio","validation":{"status":"unconfigured"}}"#)
                return
            }
            if port == 3915 {
                json(#"{"family":"tts","engine_id":"mlx-audio","model_name":"unused","environment_override":"SET","validation":{"status":"valid"}}"#)
                return
            }
            json(#"{"family":"tts","engine_id":"mlx-audio","path":"/private/example","model_name":"/somewhere/Qwen3-Base","validation":{"status":"valid"}}"#)
        case "/engines/tts":
            json("""
                {"active":"mlx-audio","active_model":"checkpoint-1","backends":[
                  {"id":"mlx-audio","display_name":"MLX Audio","available":true,"max_ref_seconds":10.0,"capabilities":{"modes":["clone"]}},
                  {"id":"mlx-audio","display_name":"duplicate"},
                  {"id":"sherpa-onnx","available":true,"supports_cloning":false,"preset_voices":["sweet","我的声音"]},
                  {"id":"missing","available":false},
                  {"id":"unroutable","available":true,"routing_status":"unavailable"},
                  {"id":"gated","available":true,"license_required":true,"license_accepted":false},
                  {"id":"omnivoice","available":true,"supports_cloning":true}
                ]}
                """)
        case "/v1/audio/voices":
            json("""
                {"voices":[{"type":"openai_alias","name":"Alloy","voice_id":"alloy"},
                           {"type":"profile","voice_id":"a11","name":"我的声音"},
                           {"type":"profile","voice_id":"a11","name":"still the first"},
                           {"type":"profile","id":"b22","name":"我的声音"}]}
                """)
        case "/profiles":
            json(#"{"id":"c33","name":"我的新声音","kind":"clone","ref_text":"not retained"}"#)
        case "/models/licenses/acceptance/k2-fsa/OmniVoice":
            json(#"{"repo_id":"k2-fsa/OmniVoice","required":true,"accepted":true}"#)
        case "/v1/audio/speech":
            if port == 3916 {
                reply(Data(#"{"error":{"code":"model_licence_required"},"detail":{"models":[{"repo_id":"k2-fsa/OmniVoice"}]}}"#.utf8), status: 403)
                return
            }
            if port == 3917 { reply(Data(), status: 429); return }
            if port == 3918 { reply(Data(), status: 503); return }
            if port == 3905 { reply(Data("bad wav".utf8), "audio/wav"); return }
            if port == 3906 { reply(Data(repeating: 0, count: 3), "audio/pcm"); return }
            if port == 3907 { reply(Data(), "audio/pcm"); return }
            if port == 3908 { reply(Data("service detail".utf8), status: 500); return }
            reply(Data(repeating: 17, count: 10_400), "audio/pcm;encoding=s16le;channels=1")
        default: reply(Data(), status: 404)
        }
    }
}

@Suite struct VoiceStudioTests {
    @Test func dictationProbeRecognisesOnlyAvailableLocalEngines() async throws {
        let engine = try await stub().dictationModel()
        #expect(engine == "faster-whisper")
        await #expect(throws: StudioError.transcription) { try await stub(3911).dictationModel() }
        await #expect(throws: StudioError.service) { try await stub(3901).dictationModel() }
    }

    private func stub(_ port: Int = 3900) -> VoiceStudio {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StudioFixture.self]
        return VoiceStudio(port: port, configuration: c)
    }

    @Test func disabledOrLocalEngineNeverLooksUpACloudKey() {
        var settings = SpeechSettings(enabled: false, engine: .studio)
        var reads = 0
        func key() -> String? { reads += 1; return "test-only" }
        #expect(Speech.make(settings, openAIKey: key) == nil)
        settings.enabled = true
        #expect(Speech.make(settings, openAIKey: key) is StudioSpeech)
        #expect(reads == 0)
    }

    @Test func portsAndRedirectsStayOnTheChosenLoopback() throws {
        for p in [0, -1, 65536, 80, 1023] {
            #expect(throws: StudioError.port) { try stub(p).request(.capabilities) }
        }
        let service = stub(4567)
        let request = try service.request(.profiles)
        #expect(request.url?.absoluteString == "http://127.0.0.1:4567/profiles")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let external = HTTPURLResponse(url: URL(string: "https://example.test")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        #expect(throws: StudioError.service) { try service.check(external, for: request, limit: 100) }
        let long = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                   headerFields: ["Content-Length": "1025", "Content-Type": "application/json"])!
        #expect(throws: StudioError.tooLarge) { try service.check(long, for: request, limit: 1024) }
    }

    @Test func modelPermissionDenialIsActionableAndRecheckedLocally() async throws {
        let api = stub()
        var library = try await api.catalog()
        library.active = "omnivoice"
        library.checkpoint = "k2-fsa/OmniVoice"
        #expect(await api.licenseAccepted(for: .init(), in: library, name: "OmniVoice") == true)
        #expect(await api.licenseAccepted(for: .init(), in: library, name: "MyLocalModel") == nil)
        for bad in ["../fail", "xx/..", "x/y/../a", "x/y\n", "/absolute/path", "x/oo?x=y", "x/y#tag"] {
            #expect(VoiceStudio.modelID(bad) == nil)
        }
        let privateError = Data(#"{"error":{"code":"model_licence_required"},"detail":{"models":[{"repo_id":"/absolute/private/speech"}]}}"#.utf8)
        #expect(VoiceStudio.refusal(privateError) == .license(nil))
        #expect(VoiceStudio.refusal(Data("private server response".utf8)) == .unauthorized)
        for (port, e): (Int,StudioError) in [(3916,.license("k2-fsa/OmniVoice")), (3917,.busy), (3918,.loadFailed)] {
            await #expect(throws: e) {
                try await stub(port).render("测试", choice: .init(port: port), rate: 0.5) { _ in
                    Issue.record("An error must not be played as speech")
                }
            }
        }
    }

    @Test func discoveryRequiresTheSpeechProtocol() async {
        for (port, expected): (Int, StudioError) in [(3901,.service),(3902,.unauthorized),(3903,.service),(3904,.invalidData)] {
            await #expect(throws: expected) { try await stub(port).catalog() }
        }
    }

    @Test func verifiedLocalCheckpointWinsOverTheEngineCatalogueAndDropsPrivatePaths() async throws {
        for (port, name): (Int, String?) in [(3900, "Qwen3-Base"), (3913, nil), (3914, "checkpoint-1"), (3915, nil)] {
            let api = stub(port)
            let library = try await api.catalog()
            let result = await api.checkpointName(for: StudioChoice(port: port), in: library)
            #expect(result == name)
            #expect(library.active == "mlx-audio")
        }
    }

    @Test func catalogueHandlesAliasesMissingProfilesAndModelRestrictions() async throws {
        let library = try await stub().catalog()
        #expect(library.models.count == 6)
        #expect(library.profiles.map(\.id) == ["a11", "b22"])
        #expect(library.checkpoint == "checkpoint-1")
        let active = try #require(library.selected(StudioChoice()))
        #expect(active.canClone && active.ready && active.max_ref_seconds == 10)
        try library.validate(StudioChoice(profile: "b22"))
        for unavailable in ["missing", "gated", "unroutable", "deleted"] {
            #expect(throws: StudioError.engine) { try library.validate(StudioChoice(model: unavailable)) }
        }
        #expect(throws: StudioError.noClone) { try library.validate(StudioChoice(model: "sherpa-onnx", profile: "a11")) }
        #expect(throws: StudioError.activateOmni) { try library.validate(StudioChoice(model: "omnivoice")) }
        #expect(throws: StudioError.missingProfile) { try library.validate(StudioChoice(profile: "deleted")) }
        try library.validate(StudioChoice(model: "sherpa-onnx"))
        try library.validate(StudioChoice(model: "sherpa-onnx", preset: "sweet"))
        #expect(throws: StudioError.missingPreset) { try library.validate(StudioChoice(preset: "sweet")) }
        #expect(throws: StudioError.ambiguousPreset) {
            try library.validate(StudioChoice(model: "sherpa-onnx", preset: "我的声音"))
        }
    }

    @Test func synthesisUsesTheProfileIDAndRawAudio() throws {
        let api = stub()
        let choice = StudioChoice(model: "mlx-audio", profile: "a11")
        let request = try api.speechRequest("你好！", choice: choice, rate: 0.5)
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(request.url?.absoluteString == "http://127.0.0.1:3900/v1/audio/speech")
        #expect(request.httpMethod == "POST")
        #expect(body["model"] as? String == "mlx-audio")
        #expect(body["voice"] as? String == "a11")
        #expect(body["input"] as? String == "你好！")
        #expect(body["response_format"] as? String == "pcm")
        #expect(body["speed"] as? Double == 1)
        #expect(body["stream_format"] as? String == "audio")
        #expect(throws: StudioError.port) { try api.speechRequest("x", choice: StudioChoice(port: 6666), rate: 0.5) }
        #expect(throws: StudioError.input) { try api.speechRequest("", choice: choice, rate: 0.5) }
        #expect(throws: StudioError.input) { try api.speechRequest("x", choice: choice, rate: .nan) }
    }

    @Test func gatedProfileUploadDoesNotLeakFilenamesOrAccountData() async throws {
        let wav = Data("RIFF1234WAVE".utf8) + Data(repeating: 10, count: 200)
        let api = stub()
        #expect(throws: StudioError.consent) {
            try api.profileRequest(name: "my recording", transcript: "", wav: wav, confirmedOwnVoice: false)
        }
        #expect(throws: StudioError.audio) {
            try api.profileRequest(name: "mine", transcript: "", wav: Data(), confirmedOwnVoice: true)
        }
        #expect(throws: StudioError.input) {
            try api.profileRequest(name: "abc\nbad", transcript: "", wav: wav, confirmedOwnVoice: true)
        }
        let request = try api.profileRequest(name: "我的新声音", transcript: "今天晴", wav: wav, confirmedOwnVoice: true)
        let contents = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(contents.contains("name=\"ref_audio\"; filename=\"voice.wav\""))
        #expect(contents.contains("name=\"ref_text\"\r\n\r\n今天晴"))
        #expect(contents.contains("name=\"kind\"\r\n\r\nclone"))
        #expect(!contents.contains("Users/") && !contents.contains("Authorization"))
        let profile = try await api.save(name: "我的新声音", transcript: "今天晴", wav: wav, confirmedOwnVoice: true)
        #expect(profile.id == "c33")
    }

    @Test func streamHasBoundedAlignedChunksAndRejectsBadResponses() async throws {
        var chunks: [Data] = []
        try await stub().render("你好", choice: StudioChoice(), rate: 0.5) { chunks.append($0) }
        #expect(chunks.map(\.count) == [4800, 4800, 800])
        for port in 3905...3908 {
            let error: StudioError = port == 3908 ? .synthesis : .invalidData
            await #expect(throws: error) {
                try await stub(port).render("x", choice: StudioChoice(port: port), rate: 0.5) { _ in
                    Issue.record("A broken response must never reach playback.")
                }
            }
        }
        #expect(StudioError.note(URLError(.timedOut)) == StudioError.timedOut.localizedDescription)
    }

    @MainActor @Test func interruptedQueueCannotPlayAfterStopAndCanStartAgain() async throws {
        let sink = FakeSink()
        let speaker = StudioSpeech(choice: StudioChoice(), rate: 0.5, service: stub(), sink: sink)
        speaker.speak("one")
        speaker.speak("two")
        speaker.stop()
        #expect(sink.chunks.isEmpty && sink.flushes == 1)
        speaker.speak("three")
        _ = try await sink.played.receive(3)
        #expect(sink.chunks.map(\.count) == [4800,4800,800])
        speaker.stop()
    }

    @MainActor @Test func interruptStudioOnFirstChunkAndResumeWithFreshAudio() async throws {
        let sink = FakeSink()
        let speaker = StudioSpeech(choice: StudioChoice(), rate: 0.5, service: stub(), sink: sink)
        defer { speaker.stop() }
        sink.onPlay = { [weak speaker] in speaker?.stop() }
        speaker.speak("interrupt this")
        _ = try await sink.played.next()
        #expect(sink.flushes == 1 && !speaker.isSpeaking)
        sink.onPlay = nil
        speaker.speak("fresh")
        _ = try await sink.played.receive(3)
        #expect(sink.chunks.map(\.count) == [4800, 4800, 4800, 800])
        #expect(sink.flushes == 1)
    }

    @MainActor @Test func spokenModeBindsToMessageOriginAndAvoidsDoubleReading() {
        let session = ClientSession(config: SessionConfig())
        let fake = FakeSpeech()
        session.speaker = fake
        session.allowSpeech = { $0 }
        session.handle(Envelope(type: EventType.say, ts: 0, data: ["text": .string("请保留为文字")]))
        session.handle(Envelope(type: EventType.say, ts: 1, data: ["text": .string("可以"), "reply_to_voice": .bool(true)]))
        session.speakReply("可以", spoken: true, card: true)
        session.speakReply("第二条", spoken: true, card: true)
        #expect(fake.spoken == ["可以", "第二条"])
        session.stopSpeaking()
        session.speakReply("第二条", spoken: true, card: false)
        #expect(fake.spoken.count == 3)
    }

    @Test func longRepliesAreSplitWithoutDroppingChineseText() {
        let text = String(repeating: "明天🌤️见。", count: 1_100) + String(repeating: "云", count: 8_000)
        let parts = StudioSpeech.parts(text)
        #expect(parts.joined() == text)
        #expect(parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.count <= 4096 })
        #expect(StudioSpeech.parts("  \n").isEmpty)
    }
}
