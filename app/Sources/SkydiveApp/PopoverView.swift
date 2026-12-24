import SkydiveClient
import SkydiveCore
import SwiftUI

/// Menu-bar popover: ask, pick a mode, watch the steps. Kept below the screen height even with a long task.
struct PopoverView: View {
    static let width: CGFloat = 456
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var dismissBar: () -> Void = {}
    /// The tallest the box may be on the screen it opens on
    /// (`CommandBox.maxHeight`); nil for previews and `--shot` renders.
    var maximumHeight: CGFloat?
    @Environment(\.accessibilityReduceTransparency) private var solidBackground
    @ViewState private var activityHeight: CGFloat = 0
    @ViewState private var readFullAnswer = false
    @ViewState private var expandedSteps: String?
    @FocusState var askFocused: Bool

    /// The controller for the popover or the floating window. AppKit places
    /// the popover from the view's size when the controller is attached, so
    /// the measured size is set first: a size that changed after placing
    /// pushed the box past the screen edge or under the menu bar (#854, #1007).
    func makeController() -> NSHostingController<PopoverView> {
        let host = NSHostingController(rootView: self)
        host.sizingOptions = [.preferredContentSize]
        host.view.setFrameSize(host.preferredContentSize)
        return host
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.voiceDraft != nil {
                reviewField.padding(.horizontal, 20).padding(.vertical, 16)
            } else {
                askField.padding(.leading, 20).padding(.trailing, 15)
            }
            hairline
            controls.padding(.leading, 20).padding(.trailing, 17).padding(.vertical, 8)
            if let note = state.brainNote, state.status != .connected {
                brainProblem(note).padding(.horizontal, 20).padding(.bottom, 12)
            }
            if let offer = state.modelOffer {
                modelOffer(offer).padding(.horizontal, 18).padding(.bottom, 12)
            }
            if let note = state.nonActingNote, !state.showDriveConsent, state.modelOffer == nil {
                HStack(spacing: 8) {
                    Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                    if state.canChangeRoute {
                        if BrainLaunch.provider(named: state.provider).scripted {
                            Button("选择模型", action: openSettings).buttonStyle(LinkButton(color: P.canopy))
                        } else {
                            Button("切换到接管") { state.selectMode(.drive) }.buttonStyle(LinkButton(color: P.canopy))
                        }
                    }
                }.padding(.horizontal, 20).padding(.bottom, 11)
            }
            if state.showDriveConsent {
                hairline
                DriveConsentRow(state: state).padding(.horizontal, 20).padding(.vertical, 13)
            }
            if state.showConversation || state.live || state.turnsPending || state.conversationProblem != nil {
                hairline
                ConversationView(state: state, openSettings: openSettings)
                    .padding(.horizontal, 20).padding(.vertical, 13)
            }
            if let reason = state.visibleScreenHold {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "lock.shield").foregroundStyle(P.canopy)
                    Text(reason.pauseMessage).font(T.callout).foregroundStyle(P.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if reason == .noAccess {
                        Button("检查权限", action: state.openPermissionCheck).buttonStyle(LinkButton(color: P.canopy))
                    }
                }.padding(.horizontal, 20).padding(.bottom, 10)
            }
            if state.listening || (state.turns != nil && (state.turns?.phase == .ready || state.turns?.phase == .hearing)) {
                HStack(spacing: 10) {
                    Image(systemName: "mic").foregroundStyle(P.canopy)
                    ProgressView(value: state.inputLevel).progressViewStyle(.linear).tint(P.canopy)
                        .accessibilityLabel("麦克风输入音量")
                }.padding(.horizontal, 20).padding(.bottom, 9)
            }
            if let note = state.speechNote {
                HStack(alignment: .top, spacing: 6) {
                    Text(note).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if state.voiceEngine == .studio && note.contains("VoiceStudio") && StudioLauncher.application != nil {
                        Button("打开 VoiceStudio") { _ = StudioLauncher.open() }.buttonStyle(LinkButton(color: P.canopy))
                    }
                    Button("关闭") { state.speechNote = nil }.buttonStyle(LinkButton())
                }.padding(.horizontal, 18).padding(.bottom, 10)
            }
            if let note = state.talkMovedNote ?? state.shortcutNote {
                shortcutNotice(note, dismissable: state.talkMovedNote != nil).padding(.horizontal, 14).padding(.top, 6)
            }
            if let note = state.updateNote {
                updateNotice(note).padding(.horizontal, 14).padding(.top, 6)
            }
            if maximumHeight != nil {
                // Its natural height until the screen runs out; then only the
                // answer, the steps and Recent scroll, and the controls stay.
                ScrollView {
                    activity.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { activityHeight = $0 }
                }
                .frame(idealHeight: activityHeight, maxHeight: activityHeight)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                activity
            }
            if state.expandedPanel {
                hairline
                footer.padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // A single native material, with a white tint and no nested input card.
            if solidBackground { P.surface }
            else {
                Rectangle().fill(.ultraThinMaterial)
                P.surface.opacity(0.81)
            }
        }
        .onAppear {
            if state.voiceDraft == nil && !state.live && !state.listening { askFocused = true }
        }
    }

    private var hairline: some View {
        Rectangle().fill(P.hairline).frame(height: 0.7).padding(.horizontal, 18)
    }

    private var activity: some View {
        VStack(spacing: 0) {
            if state.chatBusy {
                hairline
                HStack(alignment: .top, spacing: 8) {
                    if state.chatPreview.isEmpty { ProgressView().controlSize(.mini) }
                    Text(state.chatPreview.isEmpty ? "正在回答…" : state.chatPreview)
                        .font(T.body).foregroundStyle(P.ink).lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 20).padding(.vertical, 14)
            } else if let a = state.answer {
                hairline
                answerCard(a).padding(.horizontal, 20).padding(.vertical, 14)
            }
            if let t = state.current {
                hairline
                now(t).padding(.horizontal, 20).padding(.vertical, 12)
            }
            if state.expandedPanel {
                hairline
                VStack(spacing: 14) {
                    if state.current == nil && !state.live && state.voiceDraft == nil { suggestions }
                    mode.disabled(state.voiceDraft != nil)
                    PanelTransparency(state: state)
                }
                .padding(.horizontal, 17).padding(.vertical, 14)
                if !state.recent.isEmpty {
                    hairline
                    recent.padding(.horizontal, 18).padding(.vertical, 12)
                }
            } else if state.current == nil && state.answer == nil {
                // Keep the scroll view measurable even before the first answer.
                Color.clear.frame(height: 1).accessibilityHidden(true)
            }
        }
    }

    var statusText: (String, Color) {
        switch state.status {
        case .off: return ("未连接", P.ink3)
        case .connecting: return ("正在连接", P.hold)
        case .unreachable: return ("连接失败", P.cutaway)
        case .connected:
            let s = state.menuBarActivity.displayLabel
            return (s.statusName, s == .idle ? P.landed : s.dot)
        }
    }

    /// Why the brain is not there, in plain words, with a retry.
    func brainProblem(_ note: String) -> some View {
        let failed: Bool = { if case .unreachable = state.status { return true }; return false }()
        return HStack(alignment: .top, spacing: 8) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.cutaway)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if case .unreachable("Drive requires Input Monitoring") = state.status {
                Button("输入监控") { PermissionsModel.open("Privacy_ListenEvent") }.buttonStyle(LinkButton())
            } else if state.canRestoreLocalService {
                Button("启动内置服务") { state.selectLocalStartup(true) }.buttonStyle(LinkButton(color: P.canopy))
            } else if failed { Button("重试") { state.connect() }.buttonStyle(LinkButton()) }
        }
        .accessibilityElement(children: .combine)
    }

    /// The selected model cannot do real work (the Demo model, or no key):
    /// say so plainly and offer one click to a model that can.
    func modelOffer(_ offer: ModelChoice.Offer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.hold)
                Text(offer.displayNote(current: state.provider)).font(T.callout).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button(offer.displayTitle) { if !state.acceptModelOffer() { openSettings() } }.buttonStyle(PrimaryButton())
                if offer.provider != nil {
                    Button("其他模型") { openSettings() }.buttonStyle(LinkButton())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
        .onAppear { if state.chatgptSignIn == .unchecked { state.checkChatGPTPlan() } }
    }

    @ViewBuilder private var stateLine: some View {
        let suffix = state.voiceEngine == .openai && (state.turns == nil || state.voiceOn) ? " · 云端朗读" : ""
        let note = state.sharingSummary + suffix
        if state.status == .connected {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: state.captureMode == .app ? "lock.shield" : "display")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(state.current == nil && !state.live ? P.ink2 : P.canopy)
                    .accessibilityHidden(true)
                Text(state.sharingLine + suffix).font(.system(size: 11.5)).foregroundStyle(P.ink2).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(note)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(note)
        } else {
            HStack(spacing: 6) {
                Circle().fill(statusText.1).frame(width: 6, height: 6)
                Text(statusText.0).font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    private var extras: some View {
        Menu {
            Button { openSettings() } label: { Label("设置…", systemImage: "gearshape") }
            Button(action: state.openPermissionCheck) { Label("检查权限…", systemImage: "hand.raised") }
                .keyboardShortcut(",", modifiers: .command)
            Button { openHistory() } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }
            Button { toggleLivePane() } label: {
                Label(state.live ? "结束实时会话" : "实时会话…", systemImage: "waveform")
            }
            Divider()
            Menu {
                Picker("回复方式", selection: $state.replyMode) {
                    ForEach(ReplyMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.icon).tag(mode)
                    }
                }.pickerStyle(.inline).disabled(state.live && state.voiceEngine != .studio)
                Divider()
                Button("停止朗读") { state.stopReading() }
            } label: {
                Label("语音回复 · \(state.replyMode.rawValue)", systemImage: state.replyMode.icon)
            }
            Toggle(isOn: $state.instantOnly) { Label("仅快捷指令", systemImage: "bolt") }
                .disabled(state.live || state.listening || state.turnsPending || state.current != nil)
                .help("匹配键入或听写的快捷指令，未匹配时不会调用规划模型")
            Button { state.expandedPanel.toggle() } label: {
                Label(state.expandedPanel ? "收起面板" : "展开更多选项", systemImage: state.expandedPanel ? "chevron.up" : "slider.horizontal.3")
            }
            Divider()
            if state.assistEnabled && state.canAssist {
                Button("清除临时对话") { state.clearConversation() }
                    .disabled(state.live || state.chatBusy || state.listening)
            }
            Button { NSApp.terminate(nil) } label: { Label("退出 Cloudhop", systemImage: "power") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(P.ink2).frame(width: 25, height: 25).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("更多，设置、历史和声音").help("设置、历史、声音和更多选项")
    }

    var canSubmit: Bool {
        (state.current == nil || state.canAskWhileWorking) && !state.chatBusy && !state.live && !state.turnsPending && !state.listening && !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var reviewField: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Image(systemName: "waveform").font(.system(size: 14, weight: .medium)).foregroundStyle(P.canopy)
                Text("听写预览").font(T.headline).foregroundStyle(P.ink)
                Spacer()
                Text("可编辑，尚未发送").font(T.callout).foregroundStyle(P.ink2)
            }
            TextField("输入指令", text: Binding(get: { state.voiceDraft ?? "" }, set: {
                if state.voiceDraft != nil { state.voiceDraft = $0 }
            }), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 17)).foregroundStyle(P.ink)
            .lineLimit(1...5).accessibilityLabel("修改听写文字")
            HStack(spacing: 16) {
                Spacer()
                Button("取消") { state.voiceDraft = nil }.buttonStyle(.plain).foregroundStyle(P.ink2)
                Button(state.instantOnly ? "仅运行快捷指令" : "确认发送") { state.confirmVoiceDraft() }
                    .buttonStyle(.borderedProminent).tint(OB.action)
                    .disabled((state.voiceDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.controlSize(.regular)
        }
        .onExitCommand { state.voiceDraft = nil }
    }

    private var prompt: String {
        if state.listening { return "正在听…" }
        if state.live { return state.turns == nil ? "实时会话" : "连续对话" }
        if state.canAskWhileWorking { return "正在操作，可提问…" }
        if state.instantOnly { return "输入快捷指令…" }
        let name = state.assistantName
        switch state.effectiveMode {
        case .drive: return name.count < 9 ? "让\(name)操作电脑…" : "告诉我接下来做什么…"
        case .background: return "输入后台操作指令…"
        case .guide: return "希望我指给你看哪里？"
        case .dryRun: return "输入要预演的步骤…"
        }
    }

    var askField: some View {
        HStack(spacing: 13) {
            DropMark(size: 30, sky: false).frame(width: 26, height: 32)
            ZStack(alignment: .leading) {
                if state.draft.isEmpty {
                    Text(prompt).font(.system(size: 19, weight: .regular)).foregroundStyle(P.ink3)
                        .padding(.leading, 2).allowsHitTesting(false).lineLimit(1).accessibilityHidden(true)
                }
                TextField("", text: $state.draft)
                    .textFieldStyle(.plain).font(.system(size: 19, weight: .regular))
                    .foregroundStyle(P.ink).tint(P.canopy)
                    .focused($askFocused)
                    .disabled(state.live || state.listening || state.turnsPending)
                    .onSubmit { if canSubmit { state.ask(state.draft, restrictToInstant: state.instantOnly) } }
                    .accessibilityLabel("向\(state.assistantName)提问或输入指令")
                    .help("按回车提交，按住 \(state.companion.talk.display) 说话")
            }.frame(maxWidth: .infinity, minHeight: 40)
            if (state.current != nil && !canSubmit) || state.live || state.turnsPending || state.chatBusy, !state.listening {
                Button {
                    if state.chatBusy && state.current == nil && !state.live {
                        state.configureAssist(cancel: true)
                        state.resetChatRequest()
                    } else { state.stop() }
                } label: {
                    Image(systemName: "stop.fill").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(P.cutaway).frame(width: 34, height: 34)
                        .background(Circle().fill(P.cutaway.opacity(0.10)))
                }
                .buttonStyle(.plain).accessibilityLabel("停止任务").help("停止任务，或双按 Esc")
            } else if canSubmit {
                Button { state.ask(state.draft, restrictToInstant: state.instantOnly) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(Circle().fill(P.canopy))
                }
                .buttonStyle(.plain).accessibilityLabel("提交指令").help("按回车提交")
            } else {
                Button { state.listening ? state.stopListening() : state.startListening() } label: {
                    Image(systemName: state.listening ? "stop.fill" : "mic")
                        .font(.system(size: state.listening ? 13 : 17, weight: .semibold))
                        .foregroundStyle(state.listening ? Color.white : P.canopy)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(state.listening ? P.canopy : P.canopySoft))
                }
                .buttonStyle(.plain).disabled(state.live || state.editingVoiceSample)
                .accessibilityLabel(state.listening ? "停止听写" : "开始听写")
                .help("按住 \(state.companion.talk.display) 说话")
            }
        }
        .frame(height: 64)
        .contentShape(Rectangle())
        .onTapGesture { askFocused = true }
        .onExitCommand {
            if state.listening { state.stop() }
            else if state.showDriveConsent { state.showDriveConsent = false }
            else if state.showConversation && !state.live && !state.turnsPending {
                state.showConversation = false
                state.conversationProblem = nil
            } else if state.current == nil && !state.live && !state.turnsPending { dismissBar() }
        }
    }

    /// An example only fills the draft. It must never overwrite an unfinished request.
    var suggestions: some View {
        HStack(spacing: 7) {
            if state.draft.isEmpty {
                switch state.captureMode == .screen && state.mode != .guide ? state.contextualEditor : nil {
                case .blender:
                    suggestion("顶视图", "cube")
                    suggestion("聚焦选中物体", "scope")
                    suggestion("切换编辑模式", "square.and.pencil")
                case .jianying:
                    suggestion("上一帧", "backward.frame")
                    suggestion("下一帧", "forward.frame")
                    suggestion("分割片段", "scissors")
                case nil:
                    suggestion("向下滚动", "arrow.down")
                    suggestion("下一个标签页", "rectangle.on.rectangle")
                    suggestion("打开备忘录", "note.text")
                }
            } else {
                Image(systemName: "return").foregroundStyle(OB.accentText)
                Text(state.instantOnly ? "未匹配时停止，不调用规划模型" : "按回车提交，或点击右侧箭头").font(T.callout).foregroundStyle(P.ink2)
            }
            Spacer(minLength: 0)
        }.frame(height: 26)
    }

    func suggestion(_ text: String, _ icon: String) -> some View {
        Button {
            guard state.draft.isEmpty else { return }
            state.draft = text
            askFocused = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .medium))
                Text(text).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(OB.accentText)
            .padding(.horizontal, 9).frame(height: 26)
            .background(Capsule().fill(OB.cardOn))
        }
        .buttonStyle(.plain).help("填入指令，确认后再提交")
        .accessibilityLabel("填入指令，\(text)")
    }

    private func toggleLivePane() {
        if state.live || state.turnsPending { state.toggleConversation(false); return }
        state.showDriveConsent = false
        let alreadyOpen = state.showConversation || state.conversationProblem != nil
        state.conversationProblem = nil
        state.showConversation = !alreadyOpen
    }

    var controls: some View {
        HStack(spacing: 12) {
            stateLine
            Spacer(minLength: 1)
            if !state.instantOnly && !state.cloudLive && !BrainLaunch.provider(named: state.provider).scripted {
                Toggle("边聊", isOn: $state.assistEnabled)
                    .toggleStyle(.switch).controlSize(.mini).tint(P.canopy)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(state.assistEnabled ? P.canopy : P.ink2)
                    .fixedSize().accessibilityLabel("边操作边聊")
                    .help("边操作边聊。操作中插话只会提问，不会发出新动作。关闭不影响接管。")
                    .disabled(!state.canAssist || state.listening || state.turnsPending)
            }
            if state.instantOnly {
                Button { state.instantOnly = false } label: {
                    Image(systemName: "bolt.fill").font(.system(size: 12)).foregroundStyle(P.canopy)
                        .frame(width: 20, height: 25).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(state.live || state.listening || state.turnsPending || state.current != nil)
                    .accessibilityLabel("关闭仅快捷指令").help("关闭仅快捷指令，恢复模型回答")
            }
            if !state.live && !state.turnsPending {
                Button { toggleLivePane() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform").font(.system(size: 12, weight: .medium))
                        Text("语音").font(.system(size: 12, weight: .medium))
                    }.frame(height: 25).fixedSize().contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(state.showConversation ? P.canopy : P.ink2)
                    .accessibilityLabel("实时会话").help("连续对话或实时会话")
            }
            if state.expandedPanel {
                Button { state.expandedPanel = false } label: {
                    Image(systemName: "chevron.up").frame(width: 25, height: 25)
                }.buttonStyle(.plain).foregroundStyle(P.ink2).accessibilityLabel("收起面板")
            } else {
                Menu {
                    ForEach(InputMode.allCases, id: \.self) { m in
                        Button { state.selectMode(m) } label: {
                            Label(m.localizedTitle + " · " + m.note, systemImage: state.mode == m ? "checkmark" : m.icon)
                        }
                    }
                    Divider()
                    Toggle("仅快捷指令", isOn: $state.instantOnly)
                    Button("更多选项…") { state.expandedPanel = true }
                } label: {
                    Text(state.effectiveMode.localizedTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(state.effectiveMode == .drive ? P.canopy : P.ink2)
                }
                .disabled(!state.canChangeRoute)
                .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .help(state.effectiveMode.note).accessibilityLabel("执行模式，\(state.effectiveMode.localizedTitle)")
            }
            extras
        }
        .frame(minHeight: 24)
        .accessibilityElement(children: .contain)
    }

    /// Under the talk hint: the shortcut was changed for this Mac, or the
    /// chosen one is held by macOS or another app (also in Settings > Shortcuts).
    func shortcutNotice(_ note: String, dismissable: Bool) -> some View {
        let display = state.companion.talk.display
        let hint = dismissable ? "为避开系统输入法，按住 " + display + " 即可说话。"
            : note == SystemShortcuts.note(state.companion.talk) ? display + " 也会切换输入法，建议更换说话快捷键。"
            : note
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "keyboard").font(.system(size: 10)).foregroundStyle(P.hold)
            Text(hint).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if dismissable {
                Button("知道了") { state.talkMovedNote = nil }.buttonStyle(LinkButton())
            } else {
                if let key = state.availableTalkKey {
                    Button("改用 " + key.display) { state.companion.talk = key }.buttonStyle(LinkButton())
                } else { Button("修改") { openSettings() }.buttonStyle(LinkButton()) }
            }
        }
    }

    /// The opt-in daily check found a newer release: it only tells, the user downloads.
    func updateNotice(_ note: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.down.circle").font(.system(size: 10)).foregroundStyle(P.sky)
            Text(note).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("下载…") { state.openUpdate() }.buttonStyle(LinkButton())
            Button("稍后") { state.updateNote = nil }.buttonStyle(LinkButton())
        }
        .accessibilityElement(children: .contain)
    }

    var mode: some View {
        VStack(alignment: .leading, spacing: 7) {
            ModeSegments(mode: state.modeSelection, driveAllowed: state.driveConsent)
                .disabled(!state.canChangeRoute)
            Text(BrainLaunch.provider(named: state.provider).scripted && state.mode != .guide
                 ? "演示模型只展示计划，不执行实际操作。"
                 : state.mode.note).font(T.callout).foregroundStyle(P.ink2)
                .animation(Theme.Motion.snappy, value: state.mode)
        }
    }

    /// The latest answer in words: copy it, or type it into the field you were in.
    func answerCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(state.answerIsProblem ? "遇到问题" : state.assistantName)
                    .lineLimit(1).font(T.label).foregroundStyle(state.answerIsProblem ? P.cutaway : P.ink2)
                Spacer()
                Button { state.stopReading(); state.answer = nil; state.voiceHeard = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(P.ink2).accessibilityLabel("收起回复")
            }
            if !state.live, let heard = state.voiceHeard, !state.answerIsProblem {
                Text("你说　" + heard).font(T.callout).foregroundStyle(P.ink2).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let issue = state.permissionProblem, state.answerIsProblem, text == issue.full {
                Text(state.permissionHint(issue)).font(.system(size: 14)).foregroundStyle(P.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("检查权限", action: state.openPermissionCheck).buttonStyle(LinkButton(color: P.canopy))
            } else {
                responseText(text)
            }
            answerActions(text)
        }
    }

    @ViewBuilder func responseText(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).lineSpacing(5).foregroundStyle(P.ink)
            .lineLimit(readFullAnswer ? nil : 7).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: text) { _, _ in readFullAnswer = false }
        if text.count > 100 || text.filter({ $0 == "\n" }).count >= 6 {
            Button(readFullAnswer ? "折叠全文" : "展开全文") { readFullAnswer.toggle() }.buttonStyle(LinkButton())
        }
    }

    @ViewBuilder func answerActions(_ text: String) -> some View {
        HStack(spacing: 14) {
            if !state.answerIsProblem {
                answerAction("speaker.wave.2", "朗读") { state.playTestReply(text) }
                    .disabled(state.listening || state.editingVoiceSample)
                    .help(state.voiceEngine == .openai ? "发送这条回复给 OpenAI 朗读" : "用选定声音在本机朗读")
                answerAction("stop", "停止朗读") { state.stopReading() }
            }
            answerAction("doc.on.doc", "复制") { state.copyAnswer() }
            if !state.answerIsProblem {
                answerAction("text.insert", "插入") { state.insertAnswer() }
                    .help("按当前模式和安全设置，将回复插入先前的输入框。")
            } else {
                Button("复制诊断报告") { state.copyReport() }.buttonStyle(LinkButton()).help(DiagnosticReport.contents)
            }
            Spacer()
            if let note = state.answerNote { Text(note).font(T.caption).foregroundStyle(P.ink2) }
        }.padding(.top, 2)
    }

    private func answerAction(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .regular))
                .frame(width: 22, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(P.ink2).accessibilityLabel(title).help(title)
    }

    func activityLabel(_ t: TaskRecord) -> String {
        if let hold = state.visibleScreenHold { return hold.pauseMessage }
        if t.steps.isEmpty {
            if t.duration < 1 || state.instantOnly { return "正在处理" }
            if state.provider == ChatGPTPlan.providerName {
                return t.duration >= 12 ? "仍在等待 ChatGPT 响应" : "正在等待 ChatGPT"
            }
            return "正在等待模型响应"
        }
        return t.controlProgress
    }

    func now(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(activityLabel(t)).font(T.caption).foregroundStyle(P.ink2)
                    if t.mode == "drive" && t.steps.count > 3 {
                        Spacer()
                        Button(expandedSteps == t.id ? "收起步骤" : "全部步骤") {
                            expandedSteps = expandedSteps == t.id ? nil : t.id
                        }.buttonStyle(LinkButton())
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.title).font(T.headline).foregroundStyle(P.ink).lineLimit(1)
                        Spacer()
                        Text(elapsed(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                        Text("双按 Esc 停止").font(T.caption).foregroundStyle(P.ink2)
                    }
                    .padding(.bottom, 8)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(P.hairlineStrong).frame(width: 1).padding(.leading, 7.5).padding(.vertical, 8)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(t.steps.suffix(t.mode == "drive" && expandedSteps != t.id ? 3 : t.steps.count)) { s in
                                stepRow(s, time: ctx.date.timeIntervalSinceReferenceDate)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }
                }
                .animation(Theme.Motion.soft, value: t.steps)
            }
        }
    }

    func stepRow(_ s: Step, time: Double) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: s.status, time: time).background(Circle().fill(P.surface))
            Text(s.displayText).font(s.status == .active || s.status == .waiting ? T.headline : T.body)
                .foregroundStyle(s.status == .todo ? P.ink3 : P.ink).lineLimit(1)
            Spacer()
            if s.status == .waiting {
                Text("\(state.countdown) 秒").font(T.mono).foregroundStyle(P.hold)
            } else if s.totalMs > 0 {
                Text(String(format: "%.1f s", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(s.status.rawValue), \(String(format: "%.1f", s.totalMs / 1000)) seconds")
    }

    var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text: "最近任务", trailing: AnyView(Button("查看全部", action: openHistory).buttonStyle(LinkButton())))
            if state.recent.isEmpty {
                Text("完成的任务会显示在这里。").font(T.callout).foregroundStyle(P.ink2).frame(height: 26)
            }
            ForEach(state.recent) { t in
                HStack(spacing: 8) {
                    StepGlyph(status: t.landed ? .done : .failed)
                    Text(t.title).font(T.body).foregroundStyle(P.ink).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let u = t.usage, u.route == "instant" {
                        Label("本地解析", systemImage: "bolt.fill")
                            .font(T.caption).foregroundStyle(OB.accentText).labelStyle(.titleAndIcon)
                            .help("未调用规划模型。语音和安全检查可能单独产生费用。")
                    } else {
                        Text(formatDuration(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
                    }
                    Text(ago(t.started)).font(T.caption).foregroundStyle(P.ink3).frame(width: 34, alignment: .trailing)
                }
                .frame(height: 26)
                .accessibilityElement(children: .combine)
            }
        }
    }

    var footer: some View {
        HStack(spacing: 14) {
            Text("按住 \(state.companion.talk.display) 说话").font(T.caption).foregroundStyle(P.ink2)
            Spacer()
            Button("设置", action: openSettings).buttonStyle(LinkButton())
        }
    }

    func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    func ago(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 3600 { return "\(max(1, Int(s / 60))) 分" }
        if s < 86400 { return "\(Int(s / 3600)) 时" }
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f.string(from: d)
    }
}
