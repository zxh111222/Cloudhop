import SkydiveClient
import SkydiveCore
import SwiftUI

extension AppState {
    var modeSelection: Binding<InputMode> {
        Binding(get: { self.mode }, set: { self.selectMode($0) })
    }

    /// Describe what the running session may actually do. The demo provider
    /// forces preview, even with an existing drive preference.
    var nonActingNote: String? {
        guard !firstLook, forcedMode == nil else { return nil }
        switch effectiveMode {
        case .guide: return "指引只标出位置，点击和输入由你完成。"
        case .dryRun: return BrainLaunch.provider(named: provider).scripted
            ? "演示模型只做预演，无法操作电脑。" : "正在预演，不会点击或输入。"
        case .drive, .background: return nil
        }
    }

    func selectMode(_ next: InputMode) {
        guard canChangeRoute else { return }
        showDriveConsent = next == .drive && !driveConsent
        guard !showDriveConsent else { showConversation = false; return }
        if mode == next, status == .connected { return }
        mode = next
        if next == .drive && effectiveMode != .drive {
            showProblem("演示模型只能预演。请在「设置 → 模型」选择可用模型后再接管。")
        }
        if onboarded && disclosureAccepted && !quietSessions { connect() }
    }

    var availableTalkKey: Shortcut? {
        let alternative = SystemShortcuts.fallbackTalk
        guard companion.talk != alternative, companion.open != alternative, companion.stop != alternative,
              !SystemShortcuts.holds(alternative, symbolicHotKeys: Self.symbolicHotKeys, keyboardSources: Self.keyboardSources)
        else { return nil }
        return alternative
    }
}

struct DriveConsentRow: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("允许云跃操作键盘和鼠标？", systemImage: "cursorarrow")
                .font(T.label).foregroundStyle(P.ink)
            Text("接管会在前台点击和输入。移动鼠标可接回控制，连按两次 Esc 立即停止。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { state.showDriveConsent = false }.buttonStyle(.plain)
                Button("允许并切换到接管") {
                    state.driveConsent = true
                    state.selectMode(.drive)
                }.buttonStyle(PrimaryButton())
            }
        }.controlSize(.small)
    }
}

struct ConversationView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.live || state.turnsPending {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(P.canopy)
                    Text(state.turnsPending ? "正在连接…" : state.liveDetail ?? "正在听…")
                        .font(T.label).foregroundStyle(P.ink)
                    Spacer()
                    if state.canInterruptReply {
                        Button("打断") { state.interruptReply() }.buttonStyle(LinkButton(color: P.canopy))
                    }
                    Button(state.turnsPending ? "取消" : "结束会话") { state.toggleConversation(false) }
                        .buttonStyle(.plain).foregroundStyle(P.cutaway).font(T.label)
                }
                if let heard = state.voiceHeard {
                    Text("你说　" + heard).font(T.callout).lineLimit(3).foregroundStyle(P.ink2)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    Text("语音对话").font(T.label).foregroundStyle(P.ink)
                    Spacer()
                    Picker("会话方式", selection: Binding(get: { state.conversationRoute }, set: { state.selectConversation($0) })) {
                        ForEach(ConversationRoute.allCases) { route in Text(route.title).tag(route) }
                    }.labelsHidden().frame(width: 155).controlSize(.small)
                        .disabled(!state.canChangeRoute)
                    Button("开始") { state.toggleConversation(true) }
                        .buttonStyle(PrimaryButton())
                        .disabled(!state.canChangeRoute)
                        .accessibilityLabel("开始实时会话")
                }
                Text(state.conversationCaption)
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                if state.assistEnabled && state.canAssist && state.conversationRoute == .turns {
                    Toggle("说话打断朗读", isOn: $state.allowInterruption)
                        .toggleStyle(.switch).controlSize(.mini).font(T.callout)
                        .help("在支持回声消除的麦克风上，直接说下一句即可打断。也可点「打断」。")
                } else if state.conversationRoute != .turns {
                    Toggle("朗读实时回答", isOn: Binding(get: { state.voiceOn }, set: { state.replyMode = $0 ? .voice : .manual }))
                        .toggleStyle(.switch).controlSize(.mini).font(T.callout)
                        .help("开启后也会朗读单次语音提问的回答，云端服务可能单独计费")
                } else if state.instantOnly {
                    Button("关闭「仅快捷指令」，允许模型回答") { state.instantOnly = false }
                        .buttonStyle(LinkButton(color: P.canopy))
                } else {
                    Text("可说「语音测试」检查听写和朗读。").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if let problem = state.conversationProblem {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(problem).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !state.live {
                        if let issue = state.permissionProblem, problem == state.permissionHint(issue) {
                            Button("检查权限", action: state.openPermissionCheck).buttonStyle(LinkButton(color: P.canopy))
                        } else {
                            Button("打开设置") { openSettings() }.buttonStyle(LinkButton())
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(.small)
    }
}
