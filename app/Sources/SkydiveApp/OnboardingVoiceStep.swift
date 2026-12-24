import SkydiveClient
import SkydiveCore
import SwiftUI

/// Step 3, Voice: the talk shortcut, then speech to text. The on-device
/// models are the installer from Settings > Voice (`SpeechModels`): size,
/// installed state, the recommended default, download progress and Cancel.
/// Nothing downloads until the user picks a model, and nothing is bundled in
/// the DMG; every file is checked against its SHA-256 by the brain before it
/// counts. Continuing with no model is fine: speech then goes to the cloud,
/// or the user types instead.
extension OnboardingView {
    @ViewBuilder var voiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("按住").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                if state.companion.talk == .defaultTalk {
                    OBKeycap(text: "⌃ control")
                    Text("+").font(.title3).foregroundStyle(OB.ink2)
                    OBKeycap(text: "space")
                } else {
                    OBKeycap(text: state.companion.talk.display)
                }
                Text("在任意应用中说话").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
            }
            .accessibilityElement(children: .ignore)
            .obLabel("按住 \(state.companion.talk.words) 在任意应用中说话，可在快捷键设置中修改。")

            speechModelList

            OBSwitch(title: "朗读回复", detail: "默认关闭。开启后，除显示文字外还会朗读回复。",
                     isOn: $state.voiceOn, hint: "切换朗读功能，始终显示文字。")
            if state.voiceOn {
                HStack(spacing: 12) {
                    OBSegments(label: "朗读声音", options: [(SpeechSettings.Engine.system, "本机"), (.studio, "VoiceStudio"), (.openai, "OpenAI")],
                               selection: Binding(get: { state.voiceEngine }, set: { e in
                                   state.voiceEngine = e
                                   state.voiceName = ""
                               }))
                    Button { state.playTestReply() } label: {
                        Label("试听回复", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("试听回复", hint: "用选定的声音朗读示例，无需麦克风。")
                }
                Text(voiceNote).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { if !isStatic { speech.refresh() } }
    }

    var voiceNote: String {
        if state.voiceEngine == .system { return "本机朗读，不发送文字。" }
        if state.voiceEngine == .studio { return "先打开本机 VoiceStudio。完成引导后，在「设置 → 声音」选择模型和自己的声音。" }
        return state.keyIsSaved("OPENAI_API_KEY")
            ? "每次朗读都会将回复文字发送给 OpenAI。" : "需要 OpenAI 密钥。设置前使用本机朗读。"
    }

    // MARK: 语音转文字

    @ViewBuilder var speechModelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("语音转文字").font(.system(.headline)).foregroundStyle(OB.ink)
                .obLabel("语音转文字").accessibilityAddTraits(.isHeader)
            if !speech.available {
                Text("本地识别需要 Python 3.12 或 3.13。可使用云端，或稍后在语音设置中配置。")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            } else if speech.needsRuntime {
                Text("当前服务没有本地语音组件，可使用云端或安装 Cloudhop.dmg 版本。")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(LocalSpeechModel.all.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14) }
                    speechRow(m)
                }
                Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14)
                cloudRow
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1))
            Text(speechNote).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var speechNote: String {
        state.speechModel.isEmpty
            ? "点击下载才会安装模型。也可以稍后在「设置 → 听写」选择 VoiceStudio。"
            : "录音只在本机处理，实时会话将关闭。识别后的文字仍会发送给所选模型。"
    }

    func speechRow(_ m: LocalSpeechModel) -> some View {
        let s = speech.state(m.id)
        let inUse = state.speechModel == m.id && s == .ready
        return HStack(spacing: 12) {
            Image(systemName: inUse ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(inUse ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(m.name).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    Text(m.id == "whisper:small" ? "中文推荐 · \(m.size)" : m.size).font(.callout).foregroundStyle(OB.ink2)
                }
                if case .downloading(let p) = s {
                    HStack(spacing: 8) {
                        OBProgressBar(value: p).frame(width: 180)
                        Text("正在下载 \(Int(p * 100))%").font(.callout.monospacedDigit()).foregroundStyle(OB.ink2)
                    }
                } else if case .failed(let why) = s {
                    Text(why).font(.callout).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(m.displayNote).font(.callout).foregroundStyle(OB.ink2).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            speechAction(m, s, inUse: inUse)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder func speechAction(_ m: LocalSpeechModel, _ s: SpeechModelState, inUse: Bool) -> some View {
        switch s {
        case .checking, .unavailable:
            if speech.available && !speech.needsRuntime && !isStatic { ProgressView().controlSize(.small) }
        case .missing, .failed:
            Button(s == .missing ? "下载" : "重试") { download(m) }
                .buttonStyle(OBSecondaryButton())
                .disabled(speech.working != nil || speech.needsRuntime || !speech.available)
                .obControl("下载 \(m.name)", hint: "从 Hugging Face 下载 \(m.size)，校验完成后在本机识别语音。")
        case .downloading:
            Button("取消") { speech.cancel() }
                .buttonStyle(OBSecondaryButton())
                .obControl("取消下载", hint: "停止 \(m.name) 下载，不保存未完成的文件。")
        case .ready:
            if inUse {
                OBStatusTag(on: true, onText: "使用中").obLabel("\(m.name)，使用中")
            } else {
                Button("使用") { state.speechModel = m.id }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("使用 \(m.name)", hint: "已安装，在本机识别语音。")
            }
        }
    }

    func download(_ m: LocalSpeechModel) {
        speech.install(m.id) { [state] in state.speechModel = m.id }
    }

    var cloudRow: some View {
        let on = state.speechModel.isEmpty && !state.voiceLocal
        return HStack(spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : "cloud")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(on ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("云端").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                Text("无需下载。语音将随请求发送给你同意的服务商。")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if on {
                OBStatusTag(on: true, onText: "使用中").obLabel("云端语音识别，使用中")
            } else {
                Button("使用") { if state.speechModel.isEmpty { state.setVoiceLocal(false) } else { state.voiceLocal = false; state.speechModel = "" } }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("使用云端语音识别", hint: "将语音随请求发送给服务商。")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// A thin progress bar drawn in SwiftUI (so it also renders to PNG).
struct OBProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(OB.line)
                Capsule().fill(OB.action).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}
