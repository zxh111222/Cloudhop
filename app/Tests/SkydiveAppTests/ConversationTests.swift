import AppKit
import AVFoundation
import Testing
@testable import SkydiveApp
@testable import SkydiveClient
@testable import SkydiveCore

private final class TurnMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var starts = 0, stops = 0
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
}

private final class TurnSpeaker: SpeechEngine {
    let name = "silent"
    var lines = [String]()
    var isSpeaking = false
    func speak(_ text: String) { lines.append(text); isSpeaking = true }
    func stop() { isSpeaking = false }
}

@Suite(.serialized) @MainActor struct ConversationTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let python = root.appendingPathComponent(".venv/bin/python").path
    let suite = "ai.skydive.conversation-tests." + UUID().uuidString
    private let mic = TurnMic()

    func setup() -> AppState {
        let store = UserDefaults(suiteName: suite)!
        store.set("DeepSeek", forKey: "provider")
        store.set("deepseek-flash", forKey: "model")
        store.set("dry-run", forKey: "mode")
        let state = AppState(store: store, mic: mic)
        state.applyBrainSettings = {}
        state.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
        state.startAudioWatch = { _ in { } }
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
        state.recordReadiness = { _ in }
        state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: false)))
        state.tasks = []
        return state
    }
    func cleanup() { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

    @Test func staleGrantsRefreshInPlaceWithoutReplayingBlockedSpeech() {
        let state = setup()
        defer { cleanup() }
        var report: [InputReadiness.Status] = []
        state.recordReadiness = { report.append($0) }
        var grants = InputReadiness.Permissions(screenRecording: false, accessibility: false, microphone: .notAsked)
        state.readPermissions = { grants }
        state.onboarded = true
        state.status = .connected
        state.session = ClientSession(config: SessionConfig())
        state.toggleConversation(true)
        #expect(state.permissionProblem?.id == "screen-recording")
        #expect(state.conversationProblem?.contains("录屏") == true)
        #expect(!state.shouldReconnectAfterPermissionCheck)
        for _ in 0..<10 { state.refreshPermissionState() }
        #expect(report.count == 1)
        grants.screenRecording = true
        state.refreshPermissionState()
        #expect(state.permissionProblem?.id == "accessibility")
        #expect(state.conversationProblem?.contains("辅助功能") == true)
        #expect(report.last?.problems == ["accessibility"])
        grants.accessibility = true
        state.refreshPermissionState()
        #expect(state.permissionProblem == nil && state.conversationProblem == nil)
        #expect(report.last?.problems == [])
        #expect(state.shouldReconnectAfterPermissionCheck)
        grants.microphone = .allowed
        state.refreshPermissionState()
        #expect(report.last?.microphone == .allowed)
        #expect(mic.starts == 0 && state.turns == nil && !state.turnsPending)
        #expect(!state.listening && !state.live && state.pendingText.isEmpty)
        state.voiceDraft = "尚未确认"
        #expect(!state.shouldReconnectAfterPermissionCheck)
        state.finishPermissionCheck()
        #expect(state.voiceDraft == "尚未确认")
        state.voiceDraft = nil
        state.live = true
        #expect(!state.shouldReconnectAfterPermissionCheck)
    }

    @Test func permissionRefreshKeepsOtherIssuesAndDoesNotAffectDrafts() {
        let state = setup()
        defer { cleanup() }
        state.onboarded = true
        state.draft = "下一页"
        state.readPermissions = { .init(screenRecording: false, accessibility: false, microphone: .denied) }
        state.ask(state.draft)
        #expect(state.answerIsProblem && state.permissionProblem?.id == "screen-recording")
        #expect(state.draft == "下一页" && state.pendingText.isEmpty)
        state.readPermissions = { .init(screenRecording: true, accessibility: false, microphone: .denied) }
        state.refreshPermissionState()
        #expect(state.permissionProblem?.id == "accessibility" && state.answer == state.permissionProblem?.full)
        state.showProblem("请先选中目标窗口")
        state.conversationProblem = "语音服务尚未连接"
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .denied) }
        state.refreshPermissionState()
        #expect(state.permissionProblem == nil)
        #expect(state.answer == "请先选中目标窗口" && state.conversationProblem == "语音服务尚未连接")
        #expect(state.draft == "下一页" && state.pendingText.isEmpty)
    }

    @Test func restoredMicrophoneClearsOnlyItsOwnMessage() {
        let state = setup()
        defer { cleanup() }
        state.onboarded = true
        state.status = .connected
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .restricted) }
        state.toggleConversation(true)
        #expect(state.conversationProblem?.contains("限制") == true)
        #expect(state.permissionAction == nil)
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
        state.refreshPermissionState()
        #expect(!state.shouldReconnectAfterPermissionCheck && state.permissionProblem == nil)
        #expect(state.conversationProblem == nil && mic.starts == 0)
        state.status = .unreachable("Drive requires Input Monitoring")
        #expect(state.shouldReconnectAfterPermissionCheck)
        state.status = .connecting
        #expect(!state.shouldReconnectAfterPermissionCheck)
    }

    @Test func missingRealtimeKeyNeverStartsTheMic() {
        let state = setup()
        defer { cleanup() }
        #expect(state.conversationRoute == .turns && state.panelAppearance == .ice)
        for route in [ConversationRoute.gemini, .openAI] {
            state.selectConversation(route)
            state.toggleConversation(true)
            #expect(!state.live && state.conversationProblem?.contains("密钥") == true)
        }
        #expect(mic.starts == 0)
    }

    @Test func noTurnStartsWhenPairingOrPermissionIsMissing() {
        let state = setup()
        defer { cleanup() }
        state.status = .connected
        state.session = ClientSession(config: SessionConfig())
        state.toggleConversation(true)
        #expect(state.conversationProblem != nil && !state.live)
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .denied) }
        state.toggleConversation(true)
        #expect(state.conversationProblem?.contains("麦克风") == true)
        #expect(mic.starts == 0)
    }

    @Test func permissionActionsAndConversationVoiceRespectCurrentChoices() {
        let state = setup()
        defer { cleanup() }
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .denied) }
        state.startListening()
        #expect(state.permissionAction?.pane == "Privacy_Microphone" && mic.starts == 0)
        state.readPermissions = { .init(screenRecording: false, accessibility: true, microphone: .allowed) }
        state.toggleConversation(true)
        #expect(state.permissionAction?.pane == "Privacy_ScreenCapture" && mic.starts == 0)
        state.readPermissions = { .init(screenRecording: true, accessibility: false, microphone: .allowed) }
        state.toggleConversation(true)
        #expect(state.permissionAction?.pane == "Privacy_Accessibility" && mic.starts == 0)
        state.voiceEngine = .openai
        state.replyMode = .manual
        #expect(state.conversationSpeechSettings.enabled && state.conversationSpeechSettings.engine == .system)
        #expect(!state.voiceOn && !state.speechSettings.enabled)
        state.voiceEngine = .studio
        #expect(state.conversationSpeechSettings.engine == .studio && !state.voiceOn)
    }

    @Test func driveRequiresExplicitConsentAndDisconnectsFromDryRun() {
        let state = setup()
        defer { cleanup() }
        state.selectMode(.drive)
        #expect(state.showDriveConsent && state.mode == .dryRun && !state.driveConsent)
        state.driveConsent = true
        state.selectMode(.drive)
        #expect(state.effectiveMode == .drive && !state.showDriveConsent)
        state.driveConsent = false
        #expect(state.mode == .background)
    }

    @Test func sharingLineExcludesUnselectedCloudLiveVendor() {
        let state = setup()
        defer { cleanup() }
        state.turns = VoiceConversation()
        state.live = true
        #expect(!state.cloudLive && !state.sharingSummary.contains("Google"))
        #expect(state.sharingSummary.contains("DeepSeek"))
        state.turns = nil
        #expect(state.cloudLive && state.sharingSummary.contains("Google"))
    }

    func waitFor(_ name: String, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(22)
        while !predicate(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        try #require(predicate(), "Timeout waiting for \(name)")
    }

    /// The optional fixture supplies only synthetic mono PCM and an isolated
    /// loopback server. The regular suite starts a local fake STT. Neither
    /// path touches the user's microphone, apps, screen, speakers or history.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: ConversationTests.python)))
    func handsFreeFromPCMToSpeechQueueOverPairedConnection() async throws {
        let state = setup()
        let brain = BrainProcess()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        brain.logURL = tmp.appendingPathComponent("brain.log")
        let outside = ProcessInfo.processInfo.environment["CLOUDHOP_TURN_FIXTURE"].map { URL(fileURLWithPath: $0) }
        let history = HistoryStore.enabled
        defer {
            state.session?.close()
            brain.stop()
            HistoryStore.enabled = history
            cleanup()
            try? FileManager.default.removeItem(at: tmp)
        }
        HistoryStore.enabled = false
        var cfg = SessionConfig()
        if let outside {
            let port = try Int(String(contentsOf: outside.appendingPathComponent("port"), encoding: .utf8)) ?? 0
            cfg.ownerToken = try String(contentsOf: outside.appendingPathComponent("ticket"), encoding: .utf8)
            cfg.brainURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/session"))
        } else {
            let port = SelfTest.freePort()
            brain.install = BrainLaunch.Install(python: Self.python, root: Self.root.path)
            brain.baseEnvironment = ProcessInfo.processInfo.environment.filter { !$0.key.hasSuffix("_API_KEY") }
            let result = brain.start(host: "127.0.0.1", port: port, providerSpec: "fake:demo",
                                     arguments: ["--stt", "fake:语音测试"], keys: [:])
            try #require(result == .started, "\(brain.logTail())")
            try await waitFor("startup") { BrainProcess.listening(host: "127.0.0.1", port: port) }
            cfg.brainURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/session"))
            cfg.ownerToken = try #require(brain.ownerToken(for: cfg.brainURL))
        }
        cfg.mode = .dryRun
        cfg.captureEnabled = false
        cfg.blankFrames = true
        cfg.inputTap = false
        cfg.flyToTargets = false
        cfg.sendsMicrophone = true
        let s = ClientSession(config: cfg)
        state.session = s
        state.wire(s)
        var clock = 0.0
        state.audioClock = { clock }
        s.start()
        try await waitFor("paired speech") { s.supportsVoiceTurns && state.status == .connected }
        try #require(s.capturer == nil && s.tap == nil)
        state.toggleConversation(true)
        try #require(state.live && state.turns != nil && mic.starts == 1, "\(state.conversationProblem ?? "missing turn")")
        let speaker = TurnSpeaker()
        s.speaker = speaker
        let chunk = Array(repeating: Int16(5200), count: 960).withUnsafeBytes { Data($0) }
        let gap = Data(count: 1920)
        let clip = try outside.map { try Data(contentsOf: $0.appendingPathComponent("ask.pcm")) }
        let rounds = clip == nil ? 2 : 1
        for round in 1...rounds {
            if let clip {
                for offset in stride(from: 0, to: clip.count, by: 1920) {
                    mic.onChunk?(clip.subdata(in: offset..<min(clip.count,offset+1920)))
                }
            } else {
                // A pause longer than the pre-roll used to crash the Mac app
                // when it tried to read Data at index zero after removeFirst.
                for _ in 0..<(round * 60) { mic.onChunk?(gap) }
                for _ in 0..<20 { mic.onChunk?(chunk) }
            }
            for _ in 0..<25 { mic.onChunk?(gap) }
            try await waitFor("reply \(round)") { speaker.lines.count >= round && state.turns?.phase == .playback }
            #expect(state.voiceHeard != nil, "Final user transcript received")
            if clip == nil {
                #expect(speaker.lines.last?.contains("听得到") == true)
            } else {
                let joined = speaker.lines.joined()
                #expect(joined.contains("19") || joined.contains("十九"))
                try joined.write(to: outside!.appendingPathComponent("reply.txt"), atomically: true, encoding: .utf8)
            }
            // Feeding the output back during playback must not trigger a turn.
            clock += 3
            for _ in 0..<18 { state.acceptConversationAudio(chunk, now: clock) }
            #expect(state.turns?.phase == .playback)
            speaker.isSpeaking = false
            clock += 1
            state.acceptConversationAudio(gap, now: clock)
            #expect(state.turns?.phase == .ready)
        }
        print("Synthetic PCM → authenticated service → transcript → speech queue: \(rounds) round(s).")
        let oldChunk = mic.onChunk
        state.toggleConversation(false)
        oldChunk?(chunk)
        await Task.yield()
        #expect(!state.live && state.turns == nil && mic.stops == 1 && !state.voiceOn)
        #expect(s.executor.postedCount == 0)
    }
}
