import AppKit
import AVFoundation
import SkydiveClient
import SkydiveCore
import Testing
@testable import SkydiveApp

private final class SampleMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var starts = 0, stops = 0
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
}

private final class QuietSpeaker: SpeechEngine {
    let name = "silent"
    var lines: [String] = []
    var stops = 0
    func speak(_ text: String) { lines.append(text) }
    func stop() { stops += 1 }
}

@Suite(.serialized) @MainActor struct CloudhopTests {
    let suite = "local.skydive.cloudhop-tests." + UUID().uuidString
    func makeState() -> AppState {
        let store = UserDefaults(suiteName: suite)!
        let state = AppState(store: store)
        state.tasks = []
        state.keyIsSaved = { _ in false }
        state.applyBrainSettings = {}
        state.showDisclosure = {}
        return state
    }
    func removeSuite() { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    func testSignal(seconds: Int) -> Data {
        let samples = (0..<(24_000 * seconds)).map { i in Int16(2500 * sin(Double(i) * 0.1)) }
        return samples.withUnsafeBytes { Data($0) }
    }

    @Test func onlyPlainNamesCanBeSavedAndChangesWaitForIdle() {
        let state = makeState()
        defer { removeSuite() }
        #expect(state.assistantName == "云跃" && state.replyMode == .manual)
        for invalid in ["", "  ", "12", String(repeating: "云", count: 25), "a\nb", "x\"y", "a:b", "a\u{202E}b"] {
            #expect(!state.nameAssistant(invalid))
        }
        for name in ["Little Cloud", "团子", "Zoë", "飞鱼-2", "小满"] {
            #expect(state.nameAssistant(" " + name + " "))
            #expect(state.assistantName == name)
        }
        state.listening = true
        #expect(!state.nameAssistant("改变"))
        state.listening = false
        #expect(makeState().assistantName == "小满")
    }

    @Test func savesPreferencesAndNoSampleMetadata() {
        let state = makeState()
        defer { removeSuite() }
        state.replyMode = .voice
        state.voiceEngine = .studio
        state.studioChoice = StudioChoice(port: 4321, model: "mlx-audio", profile: "abc123")
        state.panelOpacity = 0.8
        let restored = makeState()
        #expect(restored.replyMode == .voice)
        #expect(restored.voiceEngine == .studio)
        #expect(restored.studioChoice == state.studioChoice)
        #expect(restored.speechSettings.studio == restored.studioChoice)
        #expect(restored.panelOpacity == 0.8)
        #expect(!restored.liveVoice)
        let all = state.defaults.persistentDomain(forName: suite) ?? [:]
        #expect(Set(all.keys.filter { $0.hasPrefix("studio") }).isSubset(of: ["studioPort","studioModel","studioProfile","studioPreset"]))
        restored.panelOpacity = 0.01
        #expect(makeState().panelOpacity == 0.55)
        #expect(AppState.validOpacity(.nan) == 1)
    }

    @Test func commandBoxOpacityNeverDimsConfirmationOrRecording() {
        _ = NSApplication.shared
        let state = makeState()
        defer { removeSuite() }
        let model = state.overlay.model
        model.presentationOpacity = 0.65
        #expect(model.companionOpacity == 0.65)
        model.state = .error
        #expect(model.companionOpacity == 1)
        model.state = .listening
        #expect(model.companionOpacity == 1)
        model.state = .idle
        model.presentationOpacity = -1
        #expect(model.companionOpacity == 0.55)
    }

    @Test func localDictationIsIndependentOfRepliesAndRefusesLive() {
        let state = makeState()
        defer { removeSuite() }
        state.studioChoice = StudioChoice(port: 4100)
        state.voiceLanguage = "zh"
        state.voiceEngine = .system
        state.speechModel = BrainLaunch.Voice.studioModel
        #expect(state.brainArguments.starts(with: ["--stt", "voicestudio:4100", "--stt-language", "zh"]))
        #expect(state.voiceKeptLocal && !state.voiceStaysLocal)
        #expect(makeState().speechModel == BrainLaunch.Voice.studioModel)
        state.setLive(true)
        #expect(!state.live && !state.listening && state.answerIsProblem)
        #expect(state.answer?.contains("VoiceStudio") == true)
        #expect(BrainLaunch.Voice(model: "voicestudio", studioPort: 80).serveArguments == ["--stt", "off"])
    }

    @Test func reviewIsSeparateFromUnfinishedTextAndDismissesOnEscapeOrReconnect() {
        let state = makeState()
        defer { removeSuite() }
        state.speechModel = BrainLaunch.Voice.studioModel
        #expect(state.wantsVoiceReview)
        state.draft = "写到一半"
        let client = ClientSession(config: SessionConfig())
        state.session = client
        state.wireSpeech(client)
        var shown = 0
        state.openVoiceReview = { shown += 1 }
        client.events.voicePreview("下一页")
        #expect(shown == 1 && state.voiceDraft == "下一页")
        state.voiceDraft = "下一张"
        client.events.voicePreview("迟到的内容")
        #expect(state.voiceDraft == "下一张" && state.draft == "写到一半")
        state.startListening()
        #expect(!state.listening && shown == 2)
        client.events.cancelVoicePreview()
        #expect(state.voiceDraft == nil && state.draft == "写到一半")
        state.session = nil
        client.events.voicePreview("旧连接")
        #expect(state.voiceDraft == nil)
        state.reviewStudioVoice = false
        #expect(!makeState().wantsVoiceReview)
    }

    @Test func rejectedVoiceShortcutPreservesBothDraftsAndNeverResurrectsAfterStop() {
        let state = makeState()
        defer { removeSuite() }
        state.speechModel = BrainLaunch.Voice.studioModel
        let client = ClientSession(config: SessionConfig())
        state.session = client
        state.wire(client)
        state.draft = "键盘草稿"
        var shown = 0
        state.openVoiceReview = { shown += 1 }
        let error = ErrorEvent(code: "instant_required", message: "未匹配快捷指令")
        state.lastRestrictedDraft = .dictation("再来一点")
        client.events.error(error)
        #expect(shown == 1)
        #expect(state.voiceDraft == "再来一点" && state.draft == "键盘草稿")
        state.lastRestrictedDraft = .dictation("被取消的语音")
        client.events.cancelVoicePreview()
        client.events.error(error)
        #expect(state.voiceDraft == nil && shown == 1)
        #expect(state.draft == "键盘草稿")
    }

    @Test func replyModeSuppressesEchoesAndRespectsQuietSessions() {
        let state = makeState()
        defer { removeSuite() }
        let client = ClientSession(config: SessionConfig())
        state.session = client
        state.wireSpeech(client)
        #expect(!client.allowSpeech(true))
        state.replyMode = .voice
        #expect(client.allowSpeech(true) && !client.allowSpeech(false))
        state.replyMode = .automatic
        #expect(client.allowSpeech(true) && client.allowSpeech(false))
        state.listening = true
        #expect(!client.allowSpeech(true))
        state.listening = false
        state.editingVoiceSample = true
        state.startListening()
        state.setLive(true)
        #expect(!state.listening && !state.live && !client.allowSpeech(true))
        state.editingVoiceSample = false
        state.quietSessions = true
        state.voiceEngine = .studio
        #expect(client.speaker == nil && !client.allowSpeech(true))
        state.playTestReply()
        #expect(state.testVoice == nil)
    }

    @Test func studioLiveReadsFinalAnswersAndInterruptsOnUserSpeech() throws {
        let state = makeState()
        defer { removeSuite() }
        let s = ClientSession(config: SessionConfig())
        state.session = s
        state.wireSpeech(s)
        state.voiceEngine = .studio
        state.replyMode = .voice
        state.live = true
        let player = QuietSpeaker()
        s.speaker = player
        func event(_ json: String) throws {
            s.events.liveTranscript(try JSONDecoder().decode(LiveTranscript.self, from: Data(json.utf8)))
        }
        try event(#"{"role":"agent","text":"你好","final":false}"#)
        try event(#"{"role":"user","text":"我的话","final":true}"#)
        #expect(player.lines.isEmpty && state.answer == nil)
        try event(#"{"role":"agent","text":"你好，见到你很高兴。","final":true}"#)
        #expect(player.lines == ["你好，见到你很高兴。"] && state.answer == player.lines.first)
        let activity = try JSONDecoder().decode(LiveActivity.self, from: Data(#"{"who":"user","active":true}"#.utf8))
        s.events.liveActivity(activity)
        #expect(player.stops > 0)
        try event(#"{"role":"agent","text":"晚到的回答","final":true}"#)
        #expect(player.lines.count == 1)
        state.live = false
        s.events.guide(GuideMark(kind: "answer", label: "指引里的文字"))
        #expect(state.answer == "指引里的文字")
        s.events.speechProblem("无法朗读")
        #expect(state.answer == "指引里的文字" && state.speechNote == "无法朗读")
    }

    @Test func microphoneIsOptInBoundedAndNotReusedByLaterCalls() async throws {
        let mic = SampleMic()
        let take = VoiceTake(mic: mic, authorize: { true })
        #expect(mic.starts == 0 && !take.recording && take.sample == nil && !take.consent)
        await take.begin(device: 42, limit: 3)
        #expect(mic.starts == 1 && mic.deviceID == 42 && take.recording)
        let delayed = mic.onChunk
        mic.onChunk?(testSignal(seconds: 4))
        for _ in 0..<50 where take.recording { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!take.recording && mic.stops == 1)
        #expect(take.sample?.seconds == 3)
        #expect(take.sample?.wav.count == 144_044)
        take.consent = true
        take.discard()
        delayed?(testSignal(seconds: 3))
        try await Task.sleep(for: .milliseconds(5))
        #expect(!take.consent && take.sample == nil && take.seconds == 0)
        let refused = VoiceTake(mic: mic, authorize: { false })
        await refused.begin(device: nil, limit: 10)
        #expect(mic.starts == 1 && refused.note != nil && !refused.recording)
    }

    @Test func shortOrSilentTakesCannotBeSaved() throws {
        #expect(throws: StudioError.audio) { try VoiceSample(pcm: Data(count: 240_000)) }
        #expect(throws: StudioError.audio) { try VoiceSample(pcm: testSignal(seconds: 2)) }
        #expect(throws: StudioError.audio) { try VoiceSample(pcm: testSignal(seconds: 5), limit: 4) }
        #expect(VoiceSample.limit(90) == 30 && VoiceSample.limit(8.9) == 8 && VoiceSample.limit(nil) == 30)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Cloudhop-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let valid = try VoiceSample(pcm: testSignal(seconds: 4))
        try valid.wav.write(to: file)
        let sample = try VoiceSample.load(file)
        #expect(abs(sample.seconds - 4) < 0.01)
        #expect(sample.wav.starts(with: "RIFF".utf8))
        #expect(!sample.wav.contains(Data(file.lastPathComponent.utf8)))
        #expect(throws: StudioError.audio) { try VoiceSample.load(file, limit: 3) }
    }
}
