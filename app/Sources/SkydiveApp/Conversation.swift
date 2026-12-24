import Foundation
import SkydiveClient
import SkydiveCore

enum ConversationRoute: String, CaseIterable, Identifiable {
    case turns, gemini, openAI
    var id: String { rawValue }
    var title: String {
        switch self {
        case .turns: return "连续对话 · 看屏"
        case .gemini: return "Gemini Live"
        case .openAI: return "OpenAI Realtime"
        }
    }
    var key: String? {
        switch self {
        case .turns: return nil
        case .gemini: return "GEMINI_API_KEY"
        case .openAI: return "OPENAI_API_KEY"
        }
    }
    var provider: String {
        self == .openAI ? "openai-realtime:gpt-realtime-2.1" : LiveProviders.appDefault
    }
}

/// Model answers run alongside the desktop task without owning its lifecycle.
/// A phrase begun during an operation may only ask a question.
final class VoiceConversation {
    enum Phase { case ready, hearing, waiting, working, playback }
    var detector = VoiceTurnDetector()
    var interruption = VoiceTurnDetector(interrupting: true)
    var interjected = false
    var canInterrupt = false
    var phase = Phase.ready
    var taskID: String?
    var deadline: TimeInterval = 0
    var resumeAfter: TimeInterval = 0
    var answered = false
    var restricted = false
    var answering = false
    var questionOnly = false
    func resumeWork() {
        let active = taskID
        reset()
        taskID = active
        phase = active == nil ? .ready : .working
    }
    func reset() {
        answering = false
        questionOnly = false
        phase = .ready
        detector = VoiceTurnDetector()
        interruption = VoiceTurnDetector(interrupting: true)
        interjected = false
        taskID = nil
        answered = false
        deadline = 0
        resumeAfter = 0
    }
}

extension AppState {
    var cloudLive: Bool { live && turns == nil }
    var conversationCaption: String {
        if let key = conversationRoute.key {
            if voiceKeptLocal || voiceStaysLocal { return "当前只在本机听写，可选「连续对话」。" }
            if !keyIsSaved(key) { return "还未配置 \(conversationRoute.title) 密钥，可改用「连续对话」。" }
            return "实时向 \(conversationRoute.title) 共享画面和麦克风，支持打断。"
        }
        if assistEnabled && canAssist {
            let engine = voiceEngine == .studio ? (studioChoice.profile.isEmpty ? "VoiceStudio" : "VoiceStudio 自选音色") : (voiceEngine == .openai && voiceOn ? "OpenAI" : "系统语音")
            return "\(provider) 按「\(mode.localizedTitle)」处理指令，\(engine) 朗读回答。操作中可插话提问。"
        }
        let destination = instantOnly ? "仅匹配快捷指令" : "交给 \(provider) 处理"
        return "停顿后自动提交，\(destination)。回答会朗读，播放时暂停听写。"
    }

    func selectConversation(_ route: ConversationRoute) {
        guard canChangeRoute, route != conversationRoute else { return }
        conversationRoute = route
        if route.key != nil {
            let desired = route.provider
            if liveProvider != desired {
                liveProvider = desired
                brainSettingsChanged()
            }
        }
        conversationProblem = nil
    }

    func toggleConversation(_ on: Bool) {
        conversationProblem = nil
        if !on {
            turnsPending = false
            wantsLive = false
            // The mic switch must not nack an active desktop operation.
            // A submitted voice command still awaiting a task is cancelled
            // explicitly. The red Stop control and Esc always stop both.
            let active = current != nil || turns?.taskID != nil
            let pendingAction = turns?.phase == .waiting && turns?.questionOnly != true && turns?.answering != true
            if turns != nil, answeringEnabled { configureAssist(cancel: true) }
            endLive(notify: true)
            if pendingAction && !active { session?.userStop() }
            return
        }
        guard !live, !chatBusy, !editingVoiceSample, !listening, !firstLook, current == nil, voiceDraft == nil else {
            conversationProblem = "请先结束当前任务、录音或听写预览。"
            return
        }
        if let key = conversationRoute.key {
            guard !voiceKeptLocal && !voiceStaysLocal, keyIsSaved(key) else {
                conversationProblem = conversationCaption
                return
            }
            if let problem = checkReadiness(for: .spoken) {
                conversationProblem = permissionHint(problem)
                return
            }
            setLive(true)
            return
        }
        guard !BrainLaunch.provider(named: provider).scripted else {
            conversationProblem = "演示模型不能对话，请先在设置中选择可用模型。"
            return
        }
        guard disclosureAccepted else {
            needsDisclosure = true
            showDisclosure()
            conversationProblem = "请先确认共享范围，再点开始。"
            return
        }
        guard !wantsVoiceReview else {
            conversationProblem = "VoiceStudio 听写已启用发送前预览。请用单次听写确认文字，或在「听写」中关闭预览后再开始。"
            return
        }
        guard autoStartBrain, BrainLaunch.localEndpoint(brainURL) != nil else {
            conversationProblem = "连续对话需要由云跃启动本机服务，当前连接只支持按住说话。"
            return
        }
        if let problem = checkReadiness(for: .spoken) {
            conversationProblem = permissionHint(problem)
            return
        }
        if status != .connected || session == nil {
            turnsPending = true
            let id = UUID()
            pendingConversationID = id
            if status != .connecting { connect() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, self.turnsPending, self.pendingConversationID == id else { return }
                self.turnsPending = false
                self.conversationProblem = "本机服务尚未就绪。请检查连接后重试。"
            }
            return
        }
        turnsPending = false
        guard let session, session.supportsVoiceTurns else {
            conversationProblem = "当前服务没有连续对话功能。请退出旧版后重新打开云跃。"
            return
        }
        session.resumeInput()
        if speechModel == BrainLaunch.Voice.studioModel,
           !session.permitsStudioInput(port: studioChoice.port, review: false) {
            conversationProblem = "VoiceStudio 听写服务未就绪。请先在「听写」里检查连接。"
            return
        }
        stopReading()
        speechNote = nil
        voiceHeard = nil
        let conversation = VoiceConversation()
        conversation.restricted = instantOnly
        turns = conversation
        session.setSpeech(conversationSpeechSettings, key: { KeychainStore.read(account: "OPENAI_API_KEY") })
        mic.deviceID = chosenMicrophone
        let controlled = mic as? EchoControlledInput
        controlled?.useEchoControl = answeringEnabled && allowInterruption
        beginAudioCapture(requiresLive: true)
        do { try mic.start() } catch {
            turns = nil
            endAudioCapture()
            speechChanged()
            conversationProblem = "麦克风启动失败。请检查系统权限和「听写」中的输入设备。"
            return
        }
        conversation.canInterrupt = answeringEnabled && allowInterruption && controlled?.echoControlActive == true
        live = true
        liveDetail = "正在听 · \(provider)"
        overlay.model.set(state: .listening)
        if effectiveMode == .drive { hideForDrive() }
    }

    var permissionAction: (title: String, pane: String)? {
        switch permissionProblem?.id {
        case "screen-recording": return ("屏幕录制", "Privacy_ScreenCapture")
        case "accessibility": return ("辅助功能", "Privacy_Accessibility")
        case "microphone" where readPermissions().microphone != .restricted:
            return ("麦克风", "Privacy_Microphone")
        default: return nil
        }
    }

    func permissionHint(_ problem: InputReadiness.Problem) -> String {
        switch problem.id {
        case "screen-recording": return "当前这份云跃还没有录屏权限。开关已打开时，请检查旧版授权。"
        case "accessibility": return "当前这份云跃还没有辅助功能权限，无法读取或操作控件。"
        case "microphone":
            return problem == InputReadiness.microphone(.restricted) ? "麦克风被系统限制，可先打字提问。" : "请在系统设置的「麦克风」允许 Cloudhop。"
        default: return problem.full
        }
    }

    var canInterruptReply: Bool {
        guard live, answeringEnabled, let t = turns else { return false }
        return (t.phase == .waiting && t.answering) || t.phase == .playback
    }

    func interruptReply(withSpeech: Bool = false) {
        guard canInterruptReply, let t = turns else { return }
        let wasPlaying = t.phase == .playback
        let onset = t.interruption
        if !wasPlaying { configureAssist(cancel: true) }
        stopReading()
        resetChatRequest()
        t.resumeWork()
        if withSpeech {
            t.questionOnly = true
            t.detector = onset
            t.phase = .hearing
            t.interjected = wasPlaying
        }
        label = .listening
        liveDetail = withSpeech ? "听到了 · 停顿后提交" : "正在听 · \(provider)"
        overlay.model.set(state: .listening)
    }

    var playbackCaption: String {
        turns?.canInterrupt == true ? "正在朗读 · 可直接插话" : "正在朗读 · 点打断继续"
    }

    /// Called on the main queue after checking the capture generation.
    func acceptConversationAudio(_ data: Data, now: TimeInterval) {
        guard live, let t = turns, let session, status == .connected, !session.stopped else { return }
        if canInterruptReply, t.canInterrupt, t.phase == .waiting || session.speaker?.isSpeaking == true {
            if t.interruption.consume(data) == .speech {
                interruptReply(withSpeech: true)
                return
            }
        }
        switch t.phase {
        case .working:
            guard answeringEnabled, !chatBusy else { return }
            // Never transcribe the task's own spoken feedback or a pending confirmation.
            guard session.speaker?.isSpeaking != true else { t.detector = VoiceTurnDetector(); return }
        case .waiting:
            if now > t.deadline {
                toggleConversation(false)
                conversationProblem = "听写超时，会话已停止。请检查听写模型后重试。"
            }
            return
        case .playback:
            if session.speaker?.isSpeaking == true {
                t.resumeAfter = now + 0.42
                liveDetail = answeringEnabled ? playbackCaption : "正在朗读 · 按 Esc 打断"
                return
            }
            guard now >= t.resumeAfter else { return }
            t.resumeWork()
            liveDetail = t.taskID == nil ? "正在听 · \(provider)" : "正在操作 · 可以提问"
            overlay.model.set(state: .listening)
            return
        case .ready, .hearing: break
        }
        guard current == nil || answeringEnabled else { t.detector = VoiceTurnDetector(); return }
        if t.questionOnly && !answeringEnabled {
            t.resumeWork()
            return
        }
        switch t.detector.consume(data) {
        case .quiet:
            if t.phase == .hearing {
                t.resumeWork()
                liveDetail = t.taskID == nil ? "正在听 · \(provider)" : "正在操作 · 可以提问"
            }
        case .speech:
            if current != nil || t.taskID != nil { t.questionOnly = true }
            if t.phase == .ready || t.phase == .working {
                t.phase = .hearing
                liveDetail = "听到了 · 停顿后提交"
                conversationProblem = nil
            }
        case .tooLong:
            liveDetail = "这段太长，请分句说"
            t.resumeWork()
        case .utterance(let pcm):
            guard disclosureAccepted, session.supportsVoiceTurns, !wantsVoiceReview,
                  t.restricted == instantOnly, !editingVoiceSample else {
                toggleConversation(false)
                conversationProblem = "设置已改变，本句未提交。请重新开始会话。"
                return
            }
            if current != nil || t.taskID != nil { t.questionOnly = true }
            t.phase = .waiting
            t.deadline = now + 64
            liveDetail = "正在识别…"
            overlay.model.set(state: .thinking)
            session.beginTalk(instantOnly: t.restricted, answerOnly: t.questionOnly)
            // Preserve normal media frame sizes and speech fallback behavior.
            // Dropping idle pre-roll can leave Data with a non-zero startIndex.
            for offset in stride(from: pcm.startIndex, to: pcm.endIndex, by: 1920) {
                audioSeq &+= 1
                session.sendAudio(pcm.subdata(in: offset..<min(pcm.endIndex, offset + 1920)), seq: audioSeq)
            }
            // A pause has no deliberate pointer position like shortcut release.
            session.endAudio(usePointer: false, interjected: t.interjected)
        }
    }

    func finishConversationReply(_ text: String? = nil) {
        guard live, let t = turns else { return }
        if let text, !t.answered, session?.stopped == false {
            session?.speaker?.speak(text)
            t.answered = true
        }
        t.phase = .playback
        t.interruption = VoiceTurnDetector(interrupting: true)
        t.resumeAfter = audioClock() + 0.55
        liveDetail = t.answered ? (answeringEnabled ? playbackCaption : "正在朗读 · 按 Esc 打断") : "准备继续听…"
    }

    func conversationTask(_ task: TaskUpdated) {
        guard let t = turns, live else { return }
        if task.state == "active", t.phase == .waiting, task.startedByUser {
            t.phase = .working
            t.taskID = task.task_id
            liveDetail = answeringEnabled ? "正在操作 · 可以提问" : "正在处理…"
        }
        guard t.taskID == task.task_id, task.state != "active" else { return }
        t.taskID = nil
        if t.answering || t.phase == .hearing || (t.phase == .waiting && t.questionOnly) { return }
        if t.phase == .playback { return }
        t.questionOnly = false
        if task.state == "done" {
            finishConversationReply(effectiveMode == .dryRun ? "已完成预演，没有执行实际操作。" : "已完成。")
        } else { finishConversationReply("任务已停止。") }
    }
}
