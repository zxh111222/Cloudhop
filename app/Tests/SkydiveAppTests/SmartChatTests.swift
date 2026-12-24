import Foundation
import Testing
@testable import SkydiveApp
@testable import SkydiveClient
@testable import SkydiveCore

private final class ChatMic: EchoControlledInput {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var useEchoControl = false
    var echoControlActive = false
    var supportsEchoControl = true
    var starts = 0
    func start() throws {
        starts += 1
        echoControlActive = supportsEchoControl && useEchoControl
    }
    func stop() { echoControlActive = false }
}

private final class ChatSpeaker: SpeechEngine {
    let name = "silent"
    var lines: [String] = []
    var isSpeaking = false
    func speak(_ text: String) { lines.append(text); isSpeaking = true }
    func stop() { isSpeaking = false }
}

private final class ChatSink: PCMSink {
    var bytes = 0
    func play(_ pcm: Data) { bytes += pcm.count }
    func flush() {}
}

@Suite(.serialized) @MainActor struct SmartChatTests {
    nonisolated static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let python = root.appendingPathComponent(".venv/bin/python")
    private let mic = ChatMic()
    private let suite = "local.cloudhop.smartchat.tests." + UUID().uuidString
    private var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent(suite) }
    private let token = "test-chat-identity-" + String(repeating: "x", count: 40)
    private let speech = Array(repeating: Int16(5200), count: 960).withUnsafeBytes { Data($0) }
    private let gap = Data(count: 1920)

    private func setup() -> AppState {
        let store = UserDefaults(suiteName: suite)!
        store.set("DeepSeek", forKey: "provider")
        store.set("deepseek-flash", forKey: "model")
        store.register(defaults: ["assistEnabled": true, "mode": "dry-run"])
        let memory = MemoryStore(directory: directory.appendingPathComponent("memory"))
        let a = AppState(store: store, memory: memory, mic: mic)
        a.tasks = []
        a.applyBrainSettings = {}
        a.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
        a.startAudioWatch = { _ in {} }
        a.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
        a.recordReadiness = { _ in }
        a.consent = Disclosure.Consent(accepted: Set(a.recipients(includeLive: false)))
        a.onboarded = false
        a.audioClock = { 4 }
        return a
    }

    private func cleanup(_ state: AppState) {
        if state.live { state.toggleConversation(false) }
        state.session?.close()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    private func attach(_ a: AppState, isolated: Bool = false, acknowledgement: Bool = true) throws -> ClientSession {
        var config = SessionConfig()
        config.chatOnly = isolated
        config.mode = isolated ? .drive : .dryRun
        config.driveConsent = isolated
        config.sendsMicrophone = true
        config.captureEnabled = isolated
        config.blankFrames = isolated
        config.inputTap = isolated
        config.targetApp = isolated ? "Ignored" : nil
        config.ownerToken = token
        let s = ClientSession(config: config)
        a.session = s
        a.wire(s)
        s.opened()
        let proof = try #require(s.expectedBrainProof)
        s.handle(Envelope(type: EventType.sessionCreated, ts: 0, data: [
            "session": "test", "provider": "deepseek:deepseek-flash", "decider": "local",
            "voice_turns": true, "assist": .bool(!isolated && acknowledgement), "chat_only": .bool(isolated && acknowledgement), "owner_proof": .string(proof),
            "stt": "fake:test"
        ]))
        return s
    }

    private func line(_ s: ClientSession, _ text: String, agent: Bool = false, final: Bool = true, spoken: Bool = false) {
        s.handle(Envelope(type: EventType.liveTranscript, ts: 4, data: [
            "role": .string(agent ? "agent" : "user"), "text": .string(text), "final": .bool(final),
            "companion": true, "spoken": .bool(spoken)
        ]))
    }

    @Test func optionalAnswersNeverChangeModeOrActEvenOnCommandLikeModelOutput() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        try #require(a.status == .connected && a.answeringEnabled)
        var sent: [Envelope] = []
        s.connection.sentTap = { sent.append($0) }
        let original = a.mode
        a.ask("请问如何打开备忘录？")
        try #require(sent.last?.type == EventType.inputTextAppend)
        line(s, "请问如何打开备忘录？")
        line(s, "可以", agent: true, final: false)
        #expect(a.chatPreview == "可以" && a.answer == nil && a.chatBusy)
        line(s, "click 10 20", agent: true)
        #expect(a.answer == "click 10 20" && !a.chatBusy && a.chatPreview.isEmpty)
        #expect(s.executor.postedCount == 0)
        line(s, "说个故事")
        a.assistEnabled = false
        #expect(!a.answeringEnabled && !a.chatBusy && a.mode == original)
        #expect(!s.stopped && sent.last?.type == EventType.memorySet)
        line(s, "迟到的回答", agent: true)
        #expect(a.answer == "click 10 20")
        a.ask("打开备忘录")
        #expect(sent.last?.type == EventType.inputTextAppend && sent.last?.data["answer_only"] == nil)
        a.assistEnabled = true
        #expect(a.answeringEnabled && a.mode == original)
        #expect(sent.filter { $0.type == EventType.inputTextAppend }.count == 2)
    }

    @Test func isolationOnlyTransportRejectsDesktopEvents() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a, isolated: true)
        try #require(a.status == .connected && !s.supportsAssist)
        #expect(s.capturer == nil && s.tap == nil && s.stateTimer == nil)
        #expect(!s.config.captureEnabled && !s.config.inputTap && !s.config.blankFrames)
        #expect(s.config.mode == .dryRun && !s.config.driveConsent && s.config.targetApp == nil)
        #expect(!s.capabilities.contains("click.aim") && !s.capabilities.contains("pointer.exact"))
        var sent: [Envelope] = []
        s.connection.sentTap = { sent.append($0) }
        s.publishState(force: true)
        s.handle(Envelope(type: EventType.axQuery, ts: 1, data: ["query_id": "private"]))
        s.handle(Envelope(type: EventType.commands, ts: 2, data: [
            "cmds": [["cmd_id": "x", "line": "click 10 20", "mode": "drive"]]
        ]))
        #expect(!s.insertAnswer("text") && sent.isEmpty && s.executor.postedCount == 0)
        s.endAudio()
        let end = try #require(sent.last)
        #expect(end.type == EventType.inputAudioEnd && end.data == [:])
    }

    @Test func noHandshakeNeverFallsBackToAnActingSession() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a, isolated: true, acknowledgement: false)
        #expect(!s.brainVerified && s.stopped && s.capturer == nil)
        let initial = s.connection.sentEvents
        s.sendText("这句话不应送出")
        s.sendAudio(speech, seq: 1)
        #expect(s.connection.sentEvents == initial && s.connection.sentFrames == 0)
    }

    @Test func privateDialogueAndOnlyExplicitSafePreferences() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.companion.memoryEnabled = true
        a.memory.record(task: "打开一份私人工作记录")
        #expect(a.memory.preferenceContext().isEmpty)
        for line in ["随便聊聊", "记住我的密码是测试用的", "请记住我的验证码", "记住，身份证 123456", "你能记住这个吗？"] {
            self.line(s, line)
            self.line(s, "明白。", agent: true)
        }
        #expect(a.memory.contents.preferences.isEmpty && a.memory.contents.tasks.count == 1)
        line(s, "云跃，请记住，以后叫我小鱼。")
        line(s, "好的，小鱼。", agent: true)
        #expect(a.memoryContext.contains("小鱼") && !a.memory.preferenceContext().contains("工作记录"))
        #expect(a.memory.load().preferences.count == 1)
        a.clearConversation()
        #expect(a.answer == nil && a.memoryContext.contains("小鱼"))
        a.companion.memoryEnabled = false
        line(s, "记住，给我讲解得详细一点")
        line(s, "好。", agent: true)
        #expect(a.memoryContext.isEmpty && a.memory.load().preferences.count == 1)
        a.clearMemory()
        #expect(a.memory.load().isEmpty)
    }

    @Test func voiceChoiceAndScopeSurviveRelaunch() {
        let a = setup()
        defer { cleanup(a) }
        a.mode = .background
        a.assistEnabled = true
        #expect(a.assistEnabled && !a.live && mic.starts == 0)
        a.onboarded = false
        a.voiceEngine = .studio
        a.studioChoice = StudioChoice(port: 3900, model: "mlx-audio", profile: "personal-fixture")
        let b = setup()
        #expect(b.assistEnabled && b.mode == .background && b.conversationSpeechSettings.engine == .studio)
        #expect(b.conversationSpeechSettings.studio == a.studioChoice)
        b.assistEnabled = false
        let c = setup()
        #expect(!c.assistEnabled && c.mode == .background)
    }

    @Test func echoControlledInterruptionPreservesSpeechAndNeverActs() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.toggleConversation(true)
        try #require(a.live && a.turns?.canInterrupt == true)
        let speaker = ChatSpeaker()
        s.speaker = speaker
        var sent: [Envelope] = []
        s.connection.sentTap = { sent.append($0) }
        func feed(_ data: Data, _ count: Int) {
            for _ in 0..<count { a.acceptConversationAudio(data, now: 4) }
        }
        feed(gap, 80) // Long pause before the first question drops pre-roll.
        feed(speech, 12)
        feed(gap, 20)
        line(s, "第一个问题", spoken: true)
        #expect(a.chatBusy && a.turns?.phase == .waiting)
        line(s, "前一轮的回答。", agent: true, spoken: true)
        #expect(speaker.isSpeaking && a.canInterruptReply && a.turns?.phase == .playback)
        feed(speech, 2)
        feed(gap, 6)
        #expect(speaker.isSpeaking)
        feed(speech, 7)
        #expect(!speaker.isSpeaking && a.live && a.turns?.phase == .hearing)
        feed(speech, 9)
        feed(gap, 20)
        #expect(sent.filter { $0.type == EventType.inputAudioEnd }.count == 2)
        #expect(sent.last?.data == ["interjected": true, "answer_only": true])
        line(s, "第二个问题", spoken: true)
        a.interruptReply()
        #expect(!a.chatBusy && a.live && a.turns?.phase == .ready)
        line(s, "太迟了", agent: true, spoken: true)
        #expect(!sent.contains { $0.type == EventType.inputNack })
        #expect(speaker.lines == ["前一轮的回答。"])
        #expect(s.executor.postedCount == 0)
        feed(speech, 11)
        feed(gap, 22)
        line(s, "接上次", spoken: true)
        line(s, "接着聊。", agent: true, spoken: true)
        #expect(speaker.lines == ["前一轮的回答。", "接着聊。"])
    }

    @Test func unavailableEchoControlFallsBackToButton() throws {
        let a = setup()
        defer { cleanup(a) }
        mic.supportsEchoControl = false
        let s = try attach(a)
        a.toggleConversation(true)
        let speaker = ChatSpeaker()
        s.speaker = speaker
        a.turns?.phase = .waiting
        s.say("这段不能被当作用户输入。", spoken: true)
        for _ in 0..<20 { a.acceptConversationAudio(speech, now: 4) }
        #expect(a.canInterruptReply && speaker.isSpeaking && s.connection.sentFrames == 0)
        a.interruptReply()
        #expect(!speaker.isSpeaking && a.turns?.phase == .ready && a.live)
    }
}

extension SmartChatTests {
    private func waitFor(_ name: String, _ predicate: () -> Bool) async throws {
        let end = Date().addingTimeInterval(12)
        while !predicate(), Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        try #require(predicate(), "Timeout waiting for \(name)")
    }

    /// No account, system speaker, microphone, capture API or input driver.
    /// Runs the shipping websocket, model HTTP adapter and VoiceStudio client.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: SmartChatTests.python.path)))
    func pairedChatFromTypingToSpokenFollowUpAndPersonalVoice() async throws {
        struct Ports: Decodable { let ws: Int; let http: Int; let token: String }
        let state = setup()
        let process = Process()
        defer {
            state.session?.close()
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            cleanup(state)
        }
        let fs = FileManager.default
        try fs.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        process.executableURL = Self.python
        process.arguments = ["-B", Self.root.appendingPathComponent("tests/chat_loopback.py").path, directory.path]
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": directory.path, "DEEPSEEK_API_KEY": "fixture",
            "PYTHONPATH": Self.root.appendingPathComponent("src").path, "PYTHONUTF8": "1",
        ]
        process.currentDirectoryURL = directory
        try process.run()
        let ready = directory.appendingPathComponent("ready.json")
        try await waitFor("offline fixture") { fs.fileExists(atPath: ready.path) || !process.isRunning }
        let ports = try JSONDecoder().decode(Ports.self, from: Data(contentsOf: ready))
        state.assistEnabled = true
        state.replyMode = .manual
        state.voiceEngine = .studio
        state.studioChoice = StudioChoice(port: ports.http, model: "mlx-audio", profile: "personal-fixture")
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.captureEnabled = false
        cfg.inputTap = false
        cfg.ownerToken = ports.token
        cfg.brainURL = try #require(URL(string: "ws://127.0.0.1:\(ports.ws)/v1/session"))
        cfg.sendsMicrophone = true
        let s = ClientSession(config: cfg)
        state.session = s
        state.wire(s)
        var events: [String] = []
        s.connection.sentTap = { events.append($0.type) }
        s.start()
        try await waitFor("paired chat") { state.status == .connected && s.supportsVoiceTurns }
        try #require(state.answeringEnabled && s.capturer == nil && s.tap == nil && s.brainVerified)
        state.ask("我的小猫叫团子，今年三岁。")
        try await waitFor("first reply") { state.answer != nil }
        try #require(state.answer == "我记得团子了。", "\(state.answer ?? "no answer")")
        #expect(s.connection.sentFrames == 0)
        state.toggleConversation(true)
        try #require(state.live && mic.starts == 1)
        let settings = state.conversationSpeechSettings
        try #require(settings.engine == .studio)
        let sink = ChatSink()
        let speaker = StudioSpeech(choice: settings.studio, rate: 0.5, sink: sink)
        speaker.onError = { note in Issue.record("VoiceStudio failure: \(note)") }
        s.speaker = speaker
        for _ in 0..<55 { mic.onChunk?(gap) }
        for _ in 0..<15 { mic.onChunk?(speech) }
        for _ in 0..<21 { mic.onChunk?(gap) }
        try await waitFor("follow-up") { state.turns?.phase == .playback }
        try #require(state.answer == "团子三岁了。" && state.voiceHeard == "它几岁了")
        try await waitFor("silent VoiceStudio response") { sink.bytes == 4800 && !speaker.isSpeaking }
        #expect(events.filter { $0 == EventType.inputAudioEnd }.count == 1)
        state.toggleConversation(false)
        #expect(!state.live && state.answeringEnabled && state.current == nil && s.executor.postedCount == 0)
        state.clearConversation()
        state.ask("换个话题")
        try await waitFor("new chat") { state.answer != nil }
        #expect(state.answer == "好，你想聊什么？")
        #expect(s.capturer == nil && s.tap == nil && s.executor.postedCount == 0)
    }
}

extension SmartChatTests {
    @Test func switchingProvidersKeepsVoiceAndModelIDsButNeverReplaysHistory() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.voiceEngine = .studio
        a.studioChoice = StudioChoice(model: "mlx-audio", profile: "personal-fixture")
        let studio = a.studioChoice
        var changes = 0
        a.applyBrainSettings = {
            if changes == 0 { #expect(a.replacingOpenSession) }
            changes += 1
        }
        line(s, "不要把这句话交给其他模型")
        a.switchProvider("Anthropic")
        #expect(changes == 0 && a.session === s && a.provider == "DeepSeek")
        line(s, "可以。", agent: true)
        a.switchProvider("Anthropic", model: "claude-example")
        #expect(changes == 1 && a.session == nil && a.answer == nil && a.pendingText.isEmpty)
        #expect(!a.replacingOpenSession)
        #expect(a.assistEnabled && a.providerSpec == "anthropic:claude-example")
        for p in BrainLaunch.providers where !p.scripted {
            a.switchProvider(p.name)
            #expect(a.assistEnabled && a.providerSpec.hasPrefix(p.vendor + ":"))
            #expect(a.studioChoice == studio && a.conversationSpeechSettings.engine == .studio)
            #expect(!a.live && mic.starts == 0)
        }
        a.switchProvider("Anthropic")
        #expect(a.model == "claude-example")
        a.switchProvider("Demo")
        #expect(!a.canAssist && a.mode == .dryRun && a.provider == "Demo")
    }

    @Test func selfHostedDestinationsAreNamedBeforeConnecting() {
        for (name, vendor) in [("LM Studio", "lmstudio"), ("vLLM", "vllm")] {
            let local = Disclosure.recipients(provider: name, liveProvider: nil, openAIKey: false,
                                              baseURL: { _ in "http://127.0.0.1:1234/v1" })
            #expect(local.isEmpty)
            let outside = Disclosure.recipients(provider: name, liveProvider: nil, openAIKey: false,
                                                baseURL: { $0 == vendor ? "https://models.example/v1" : nil })
            #expect(outside == ["the \(name) server at models.example"])
            #expect(Disclosure.notesRecipient(provider: name, model: "test",
                                              localBaseURL: "https://models.example/v1") == outside.first)
        }
    }

    @Test func oneShotSpokenStopIsNeverStuckInBusyState() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.chatBusy = true
        s.handle(Envelope(type: EventType.liveTranscript, ts: 4,
                          data: ["role": "user", "text": "停止", "final": true, "stopped": true]))
        #expect(!a.live && !a.chatBusy && a.voiceHeard == nil)
    }
}

extension SmartChatTests {
    @Test func repeatedLongPausesDeliverEveryUtteranceExactlyOnce() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.toggleConversation(true)
        let speaker = ChatSpeaker()
        s.speaker = speaker
        var submissions = 0
        s.connection.sentTap = { if $0.type == EventType.inputAudioEnd { submissions += 1 } }
        var now = 0.0
        a.audioClock = { now }
        for turn in 1...100 {
            let before = s.connection.sentFrames
            func feed(_ data: Data, count: Int) {
                for _ in 0..<count {
                    now += 0.04
                    a.acceptConversationAudio(data, now: now)
                }
            }
            feed(gap, count: (turn * 37) % 250)
            feed(speech, count: 15)
            feed(gap, count: 19)
            try #require(a.turns?.phase == .waiting && submissions == turn)
            #expect(s.connection.sentFrames - before >= 32)
            s.say("第\(turn)轮。", spoken: true)
            #expect(speaker.lines.count == turn)
            speaker.stop()
            feed(gap, count: 16)
            try #require(a.turns?.phase == .ready && !a.chatBusy && a.live)
        }
        #expect(s.executor.postedCount == 0 && submissions == 100)
    }
}
extension SmartChatTests {
    @Test func aQuestionBegunWhileWorkingIsNotAnActionIfTheTaskEndsBeforeThePause() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.toggleConversation(true)
        try #require(a.live && a.answeringEnabled)
        let speaker = ChatSpeaker()
        s.speaker = speaker
        var sent = [Envelope]()
        s.connection.sentTap = { sent.append($0) }
        a.turns?.phase = .waiting
        a.conversationTask(TaskUpdated(taskID: "1", state: "active", title: "测试", origin: "user"))
        for _ in 0..<12 { a.acceptConversationAudio(speech, now: 4) }
        #expect(a.turns?.questionOnly == true && a.turns?.phase == .hearing)
        a.conversationTask(TaskUpdated(taskID: "1", state: "done", title: "测试", origin: "user"))
        for _ in 0..<22 { a.acceptConversationAudio(gap, now: 5) }
        #expect(sent.filter { $0.type == EventType.inputAudioEnd }.count == 1)
        #expect(sent.last?.data == ["answer_only": true])
        #expect(speaker.lines.isEmpty)
        line(s, "任务到哪一步了", spoken: true)
        line(s, "已停止。", agent: true, spoken: true)
        #expect(speaker.lines == ["已停止。"] && s.executor.postedCount == 0)
    }

    @Test func turningOffAnswersAndClosingMicDoNotCancelTheActiveDesktopJob() throws {
        let a = setup()
        defer { cleanup(a) }
        let s = try attach(a)
        a.toggleConversation(true)
        var sent = [Envelope]()
        s.connection.sentTap = { sent.append($0) }
        a.turns?.phase = .waiting
        a.conversationTask(TaskUpdated(taskID: "7", state: "active", title: "测试", origin: "user"))
        for _ in 0..<12 { a.acceptConversationAudio(speech, now: 4) }
        a.assistEnabled = false
        #expect(a.turns?.phase == .working && a.turns?.taskID == "7")
        for _ in 0..<22 { a.acceptConversationAudio(gap, now: 5) }
        a.toggleConversation(false)
        #expect(!s.stopped && !a.live)
        #expect(!sent.contains { [EventType.inputAudioEnd, EventType.inputNack].contains($0.type) })
    }
}
