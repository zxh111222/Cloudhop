import SkydiveClient
import SwiftUI

struct AssistantNameField: View {
    @ObservedObject var state: AppState
    @ViewState var draft = ""
    var name: String? { AssistantIdentity.valid(draft) }
    func apply() {
        if state.nameAssistant(draft) { draft = state.assistantName }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text("助手名字")
                Spacer(minLength: 12)
                TextField("云跃", text: $draft).labelsHidden()
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 190)
                    .accessibilityLabel("助手名字")
                    .onSubmit { apply() }
                Button("保存") { apply() }
                    .disabled(name == nil || state.identityBusy || name == state.assistantName)
            }
            if name == nil {
                Text("限 1–24 个字符，至少含一个文字或字母，可带数字、空格、短横线和下划线。")
                    .font(T.callout).foregroundStyle(P.cutaway)
            } else {
                Text(state.identityBusy ? "当前会话忙碌，结束后可更名。" : "名字会随提问发送给模型。按住 \(state.companion.talk.display) 就能说「\(state.assistantName)，下一页」。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { draft = state.assistantName }
        .onChange(of: state.assistantName) { _, name in draft = name }
    }
}

struct PanelTransparency: View {
    @ObservedObject var state: AppState
    var body: some View {
        HStack(spacing: 10) {
            Text("面板透明度").accessibilityHidden(true)
            Spacer(minLength: 0)
            Slider(value: Binding(get: { 1 - AppState.validOpacity(state.panelOpacity) },
                                  set: { state.panelOpacity = AppState.validOpacity(1 - $0) }), in: 0...0.45, step: 0.05)
                .frame(maxWidth: 150)
                .accessibilityLabel("面板透明度")
                .accessibilityValue(percent)
            Text(percent).font(T.mono).foregroundStyle(P.ink2).frame(width: 38, alignment: .trailing)
            Button { state.panelOpacity = 1 } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless).disabled(state.panelOpacity == 1)
                .accessibilityLabel("恢复不透明").help("恢复不透明")
        }
    }
    var percent: String { "\(Int(((1 - AppState.validOpacity(state.panelOpacity)) * 100).rounded()))%" }
}

struct ReplySettings: View {
    @ObservedObject var state: AppState
    var body: some View {
        Form {
            Section {
                Picker("回复方式", selection: $state.replyMode) {
                    ForEach(ReplyMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                .pickerStyle(.segmented)
                .disabled(state.live && state.voiceEngine != .studio)
                Text(state.live && state.voiceEngine != .studio ? "实时模型的发声方式在连接时确定。结束实时会话后可调整。" : "保留文字回答。按 Esc 或按住说话键可停止朗读。")
                    .font(T.callout).foregroundStyle(P.ink2)
                Picker("声音来源", selection: $state.voiceEngine) {
                    Text("Mac 系统").tag(SpeechSettings.Engine.system)
                    Text("VoiceStudio · 本机").tag(SpeechSettings.Engine.studio)
                    Text("OpenAI · 云端").tag(SpeechSettings.Engine.openai)
                }
                .disabled(state.live)
                .onChange(of: state.voiceEngine) { _, _ in state.voiceName = "" }
                if state.voiceEngine != .studio {
                    Picker("声音", selection: $state.voiceName) {
                        Text("默认").tag("")
                        if state.voiceEngine == .system {
                            ForEach(SystemSpeech.voices, id: \.id) { v in Text(v.name).tag(v.id) }
                        } else {
                            ForEach(SpeechSettings.cloudVoices, id: \.self) { Text($0.capitalized).tag($0) }
                        }
                    }
                    Text(state.voiceEngine == .system ? "系统声音在本机合成。实时会话使用实时模型自带的声音。"
                         : (state.keyIsSaved("OPENAI_API_KEY") ? "每次朗读会把回答文字发送给 OpenAI。实时会话由实时模型发声。"
                            : "未找到 OpenAI 密钥，将使用系统声音。可在「模型」中添加密钥。"))
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if state.voiceEngine == .studio { StudioSettings(state: state) }
            Section {
                HStack(spacing: 10) {
                    Text("语速").accessibilityHidden(true)
                    Spacer()
                    Text("慢").font(T.callout).foregroundStyle(P.ink2)
                    Slider(value: $state.voiceRate, in: 0...1, step: 0.05).frame(width: 155)
                        .accessibilityLabel("朗读速度")
                    Text("快").font(T.callout).foregroundStyle(P.ink2)
                    Button("还原") { state.voiceRate = 0.5 }.disabled(state.voiceRate == 0.5)
                }
                HStack {
                    Button { state.playTestReply() } label: { Label("试听回复", systemImage: "play.fill") }
                        .disabled(state.live || state.listening || state.editingVoiceSample)
                        .accessibilityHint("只朗读一段示例，无需麦克风。")
                    Button("停止") { state.stopReading() }
                    Spacer()
                    if state.live { Text("请结束实时会话后更换声源。").font(T.caption) }
                }
                if let note = state.speechNote {
                    Text(note).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear { state.stopPreview() }
    }
}
