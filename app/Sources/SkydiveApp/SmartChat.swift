import Foundation
import SkydiveClient
import SkydiveCore

extension AppState {
    var canAssist: Bool {
        !firstLook && forcedMode == nil && !instantOnly && !cloudLive &&
            autoStartBrain && BrainLaunch.localEndpoint(brainURL) != nil &&
            !BrainLaunch.provider(named: provider).scripted
    }

    var answeringEnabled: Bool { assistEnabled && canAssist && session?.assistEnabled == true }

    var canAskWhileWorking: Bool { answeringEnabled && current != nil && !chatBusy }

    var canChangeRoute: Bool {
        current == nil && !chatBusy && !listening && !live && !turnsPending && !editingVoiceSample &&
            pendingText.isEmpty && voiceDraft == nil && !firstLook && forcedMode == nil
    }

    /// Keep a separate model ID per provider. Never replay a previous
    /// conversation or an unsent request to another service.
    func switchProvider(_ name: String, model requested: String? = nil) {
        guard canChangeRoute, let next = BrainLaunch.providers.first(where: { $0.name == name }) else { return }
        var selections = defaults.dictionary(forKey: "modelIDsByProvider") as? [String: String] ?? [:]
        if !model.isEmpty { selections[provider] = model }
        let value = (requested ?? selections[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 256, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            showProblem("模型标识太长或含有换行，请重新输入。")
            return
        }
        let selection = value.isEmpty ? ModelChoice.preselectedModel(provider: name) : value
        guard provider != name || selection != model else { return }
        selections[name] = selection
        defaults.set(selections, forKey: "modelIDsByProvider")
        stopReading()
        resetChatRequest()
        answer = nil
        voiceHeard = nil
        // Detach first, but remember that a replacement connection is
        // needed even with a manual server or a still-starting local one.
        detachForProviderChange()
        defer { replacingOpenSession = false }
        brainReportsSpecs = []
        brainReportsDecider = nil
        brainReportsVoiceLocal = nil
        if next.scripted { mode = .dryRun }
        provider = name
        model = selection
        applyBrainSettings()
    }

    func resetChatRequest() {
        if chatBusy { chatBusy = false }
        if !chatPreview.isEmpty { chatPreview = "" }
        pendingChatText = nil
    }

    func configureAssist(clear: Bool = false, cancel: Bool = false) {
        guard let session, status == .connected, session.supportsAssist else { return }
        session.configureAssist(enabled: assistEnabled && canAssist, memory: memoryContext,
                                preferences: companion.memoryEnabled ? memory.preferenceContext() : "",
                                clear: clear, cancel: cancel)
    }

    func assistChanged() {
        if !assistEnabled || !canAssist {
            if chatBusy || turns?.answering == true || turns?.questionOnly == true {
                stopReading()
                turns?.resumeWork()
                if live { liveDetail = current == nil ? "正在听" : "正在操作" }
            }
            resetChatRequest()
        }
        configureAssist()
    }

    func wireChat(_ s: ClientSession) {
        s.onCompanion = { [weak self, weak s] line in
            guard let self, let s, self.session === s, self.answeringEnabled else { return }
            if line.role == "user" {
                self.resetChatRequest()
                self.chatBusy = true
                self.pendingChatText = line.text
                if let t = self.turns {
                    t.answering = true
                    t.answered = false
                    self.liveDetail = self.current == nil ? "正在回答…" : "继续操作 · 正在回答…"
                }
                return
            }
            guard self.chatBusy, line.role == "agent" else { return }
            if line.final != true {
                self.chatPreview = String(line.text.prefix(6000))
                return
            }
            self.showAnswer(line.text)
            if self.companion.memoryEnabled, let text = self.pendingChatText {
                do {
                    if try self.memory.saveChatPreference(text, name: self.assistantName) {
                        self.sendMemory()
                        self.answerNote = "偏好已存到本机"
                    }
                } catch { self.answerNote = "未能保存偏好" }
            }
            self.resetChatRequest()
            if self.turns != nil {
                self.finishConversationReply(line.text)
            } else if s.allowSpeech(line.spoken == true) {
                s.speaker?.speak(line.text)
            }
        }
    }

    func clearConversation() {
        guard !chatBusy, !live, !listening else { return }
        stopReading()
        resetChatRequest()
        answer = nil
        answerIsProblem = false
        answerNote = nil
        voiceHeard = nil
        configureAssist(clear: true)
    }
}
