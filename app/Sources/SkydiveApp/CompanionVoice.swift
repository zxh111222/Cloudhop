import Foundation
import SkydiveClient
import SkydiveCore

enum ReplyMode: String, CaseIterable, Identifiable {
    case manual = "点按朗读"
    case voice = "仅语音提问"
    case automatic = "全部朗读"
    var id: Self { self }
    var icon: String {
        switch self {
        case .manual: return "speaker"
        case .voice: return "waveform"
        case .automatic: return "speaker.wave.2.fill"
        }
    }
}

enum AssistantIdentity {
    static let initial = "云跃"
    static func valid(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ")).precomposedStringWithCanonicalMapping
        var letter = false
        guard (1...24).contains(name.unicodeScalars.count) else { return nil }
        for c in name.unicodeScalars {
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                letter = true
            case .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark:
                break
            default:
                if c != " " && c != "-" && c != "_" { return nil }
            }
        }
        return letter ? name : nil
    }
}

extension AppState {
    static func validOpacity(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0.55, value)) : 1
    }
    var identityBusy: Bool { current != nil || live || listening || firstLook || voiceDraft != nil || status == .connecting }

    func confirmVoiceDraft() {
        guard let text = voiceDraft?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, !listening, !live else { return }
        if let problem = checkReadiness(for: .typed) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return
        }
        guard let session, status == .connected, disclosureAccepted, wantsVoiceReview,
              session.permitsStudioInput(port: studioChoice.port, review: true),
              session.submitVoicePreview(text, instantOnly: instantOnly) else {
            speechNote = "连接已变化，语音未发送。请取消后重新听写。"
            return
        }
        if instantOnly { lastRestrictedDraft = .dictation(text) }
        if effectiveMode == .drive { hideForDrive() }
        voiceDraft = nil
        speechNote = nil
    }
    @discardableResult
    func nameAssistant(_ raw: String) -> Bool {
        guard !identityBusy, let newName = AssistantIdentity.valid(raw) else { return false }
        guard newName != assistantName else { return true }
        assistantName = newName
        defaults.set(newName, forKey: "assistantName")
        // The running planner reads the name once in session.create.
        if session != nil { connect() }
        return true
    }

    var replyMode: ReplyMode {
        get { voiceOn ? (voiceQuestionsOnly ? .voice : .automatic) : .manual }
        set {
            if voiceQuestionsOnly != (newValue == .voice) { voiceQuestionsOnly = newValue == .voice }
            if voiceOn != (newValue != .manual) { voiceOn = newValue != .manual }
            else { stopReading() }
        }
    }

    var mayReadAutomatically: Bool {
        voiceOn && !quietSessions && !firstLook && !editingVoiceSample && !listening
    }
    // A personal VoiceStudio voice is rendered here from the completed text.
    // In this mode no remote voice is played, even during a live conversation.
    var liveVoice: Bool { voiceOn && voiceEngine != .studio && !quietSessions && !firstLook }

    var speechSettings: SpeechSettings {
        var result = SpeechSettings(enabled: voiceOn, engine: voiceEngine,
                                    voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate)
        result.studio = studioChoice
        return result
    }

    /// Starting a conversation enables replies for this session alone.
    /// Never turn on a paid speech service implicitly.
    var conversationSpeechSettings: SpeechSettings {
        var settings = speechSettings
        if !settings.enabled && settings.engine == .openai { settings.engine = .system; settings.voice = nil }
        settings.enabled = true
        return settings
    }

    func speechChanged() {
        stopPreview()
        speechNote = nil
        session?.speakLive = liveVoice
        let selected = turns == nil ? speechSettings : conversationSpeechSettings
        session?.setSpeech(quietSessions || firstLook ? nil : selected,
                           key: { KeychainStore.read(account: "OPENAI_API_KEY") })
    }

    // The cloud preview is generic. It never submits the assistant name.
    static let testReplyText = "你好，今天想一起做点什么？"
    func playTestReply(_ text: String? = nil) {
        guard !editingVoiceSample, !listening, !quietSessions, !firstLook else { return }
        stopReading()
        speechNote = nil
        var s = speechSettings
        s.enabled = true
        testVoice = Speech.make(s, openAIKey: { KeychainStore.read(account: "OPENAI_API_KEY") })
        (testVoice as? StudioSpeech)?.onError = { [weak self] note in self?.speechNote = note }
        // A cloud preview uses a fixed, anonymous sample. The user's chosen
        // name goes to the planner as a session setting, never as a test.
        let example = s.engine == .openai ? Self.testReplyText : "你好，我是\(assistantName)。今天想一起做点什么？"
        testVoice?.speak(text ?? example)
    }

    func stopPreview() {
        testVoice?.stop()
        testVoice = nil
    }

    func stopReading() {
        stopPreview()
        session?.stopSpeaking()
    }

    func wireSpeech(_ s: ClientSession) {
        s.events.cancelVoicePreview = { [weak self, weak s] in
            guard let self, let s, self.session === s else { return }
            self.voiceDraft = nil
            self.lastRestrictedDraft = nil
        }
        s.events.voicePreview = { [weak self, weak s] text in
            guard let self, let s, self.session === s, !self.live, self.wantsVoiceReview,
                  self.voiceDraft == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.voiceDraft = text
            self.openVoiceReview()
        }
        s.allowSpeech = { [weak self, weak s] spoken in
            guard let self, self.session === s else { return false }
            if let t = self.turns { return spoken && self.live && (t.phase == .waiting || t.phase == .working) }
            guard self.mayReadAutomatically, !self.live else { return false }
            return !self.voiceQuestionsOnly || spoken
        }
        s.events.speechProblem = { [weak self, weak s] note in
            guard let self, self.session === s else { return }
            self.speechNote = note
        }
        s.events.speechStopped = { [weak self, weak s] in
            guard let self, self.session === s else { return }
            self.stopPreview()
        }
        s.events.guide = { [weak self, weak s] mark in
            guard let self, self.session === s, mark.kind == "answer", let text = mark.label else { return }
            self.showAnswer(text)
            self.turns?.answered = true
        }
        s.events.liveTranscript = { [weak self, weak s] line in
            guard let self, let s, self.session === s, line.final == true else { return }
            if line.role == "user" {
                if line.stopped == true {
                    self.voiceHeard = nil
                    self.resetChatRequest()
                    if self.live { self.endLive(notify: false) }
                } else if !s.stopped {
                    self.speechNote = nil
                    self.conversationProblem = nil
                    self.voiceHeard = String(line.text.prefix(300))
                    if self.turns != nil { self.liveDetail = "已听到 · 正在处理…" }
                }
                return
            }
            guard self.cloudLive, line.role == "agent" else { return }
            self.showAnswer(line.text)
            guard !self.liveInterrupted, !s.stopped, self.mayReadAutomatically, self.voiceEngine == .studio else { return }
            s.speaker?.speak(line.text)
        }
        s.events.liveActivity = { [weak self, weak s] event in
            guard let self, self.session === s, self.live else { return }
            if event.interrupted == true || (event.who == "user" && event.active) {
                self.stopReading()
            }
            if event.who == "user" { self.liveInterrupted = event.active }
        }
    }
}
