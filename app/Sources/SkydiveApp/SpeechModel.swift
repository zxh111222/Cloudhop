import Foundation
import SkydiveClient
import SkydiveCore
import SwiftUI

/// The on-device speech models: asks the brain's `speech-model` command to
/// check, download or remove them, one at a time, and follows its output.
/// The states live in `SpeechInstall` (SkydiveCore), which is tested.
/// Used by Settings > Voice and by the Voice step of onboarding.
final class SpeechModels: ObservableObject {
    @Published private(set) var flow = SpeechInstall()
    @Published var available = true
    @Published var needsRuntime = false  // this brain has no local-stt extra: nothing to download into
    @Published private(set) var removing: String?  // the model being removed
    @Published private(set) var removalErrors: [String: String] = [:]  // why the last remove failed, by model
    private var process: Process?
    /// The brain's command line for `speech-model ...`; a fake tool in tests.
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }

    init(preview: SpeechInstall? = nil) {
        if let preview { flow = preview }
    }

    func state(_ id: String) -> SpeechModelState { flow.state(id) }
    /// The model being downloaded or removed.
    var working: String? { flow.working ?? removing }

    func refresh() {
        needsRuntime = false
        run(["status"]) { [weak self] line in
            if line == "unavailable" { self?.available = false }
            if line == "needs-runtime" { self?.needsRuntime = true }
            if LocalSpeechModel.status(line: line) != nil { self?.available = true; self?.flow.status(line: line) }
        } end: { _ in }
    }

    /// Downloads one model (only when the user picked it); `done` gets it once ready.
    func install(_ id: String, then done: @escaping () -> Void) {
        guard process == nil, flow.begin(id) else { return }
        removalErrors[id] = nil
        run(["install", id]) { [weak self] line in
            self?.flow.install(line: line)
        } end: { [weak self] _ in
            if self?.flow.ended() == id { done() }
        }
    }

    func remove(_ id: String) {
        guard process == nil, working == nil else { return }
        removing = id
        removalErrors[id] = nil
        var output: [String] = []
        run(["remove", id]) { output.append($0) } end: { [weak self] ok in
            self?.removing = nil
            if let why = SpeechModelState.removalError(succeeded: ok, output: output) {
                // Files may remain: show why, and re-read what is really on disk.
                self?.removalErrors[id] = why
                self?.refresh()
            } else {
                self?.flow.removed(id)
            }
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        removing = nil
        flow.cancel()
    }

    /// Runs the tool off the main thread; `line` and `end` come on it, and
    /// not at all once cancelled.
    private func run(_ action: [String], line: @escaping (String) -> Void, end: @escaping (Bool) -> Void) {
        guard process == nil else { return }
        guard let cmd = try? tool(["speech-model"] + action) else {
            available = false
            return end(false)
        }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        process = p
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in if self?.process === p { f() } }
        }
        DispatchQueue.global().async {
            var ok = false
            if (try? p.run()) != nil {
                var buffer = Data()
                while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                    buffer.append(d)
                    while let nl = buffer.firstIndex(of: 10) {
                        let text = String(decoding: buffer[..<nl], as: UTF8.self)
                        buffer.removeSubrange(...nl)
                        onMain { line(text) }
                    }
                }
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            }
            onMain { [weak self] in
                self?.process = nil
                end(ok)
            }
        }
    }
}

/// Settings > Voice: who turns speech into text.
struct SpeechRecognitionSection: View {
    @ObservedObject var state: AppState
    @StateObject private var models = SpeechModels()
    private let whisperServer = "cloudhop-whisper-server"
    var source: Binding<String> {
        Binding(get: {
            state.speechModel.isEmpty && state.voiceLocal ? whisperServer : state.speechModel
        }, set: { next in
            if next == whisperServer || next.isEmpty {
                let local = next == whisperServer
                if state.speechModel.isEmpty {
                    if state.voiceLocal != local { state.setVoiceLocal(local) }
                } else {
                    state.voiceLocal = local
                    state.speechModel = ""  // Apply both flags in a single restart.
                }
            } else { state.speechModel = next }
        })
    }

    var body: some View {
        Section(header: FormHeader("识别服务")) {
            Picker("听写来源", selection: source) {
                Text("默认服务").tag("")
                Text("本机 Whisper 服务").tag(whisperServer)
                Text("VoiceStudio · 本机").tag(BrainLaunch.Voice.studioModel)
                ForEach(LocalSpeechModel.all.filter { models.state($0.id) == .ready || $0.id == state.speechModel }) {
                    Text($0.name + " · 本机").tag($0.id)
                }
            }
            .disabled(state.identityBusy)
            if state.speechModel == BrainLaunch.Voice.studioModel {
                StudioDictationCheck(port: state.studioChoice.port).id(state.studioChoice.port)
                Toggle("发送前预览听写文字", isOn: $state.reviewStudioVoice)
                    .disabled(state.identityBusy)
                Text(state.reviewStudioVoice
                     ? "可以修正识别错误。听到「停止」会立即停止。"
                     : "识别后直接提交。请确认合成语音已停止，并留意短句误识别。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Picker("识别语言", selection: Binding(get: { state.voiceLanguage }, set: { code in
                state.voiceLanguage = code
                state.brainSettingsChanged()
            })) {
                ForEach(BrainLaunch.Voice.languages, id: \.code) { code, name in
                    Text(code.isEmpty ? "自动检测" : Locale(identifier: "zh_CN").localizedString(forLanguageCode: code) ?? name).tag(code)
                }
            }.disabled(state.identityBusy)
            Text(note).font(T.callout).foregroundStyle(P.ink2)
        }
        .onAppear { models.refresh() }
        DisclosureGroup("管理内置听写模型") {
            if models.available {
                if models.needsRuntime {
                    Text("当前服务缺少本地识别组件。可安装 Cloudhop.dmg，或使用 Python 3.12、3.13 从源码构建。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                ForEach(LocalSpeechModel.all) { row($0) }
            } else {
                Text("本机识别需要 Python 3.12 或 3.13。可使用自带运行环境的 Cloudhop.dmg。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    func row(_ m: LocalSpeechModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(m.name)
                Text(m.size).font(T.caption).foregroundStyle(P.ink3)
                Spacer()
                switch models.state(m.id) {
                case .checking, .unavailable: ProgressView().controlSize(.small)
                case .missing, .failed:
                    Button("下载") { models.install(m.id) { state.speechModel = m.id } }
                        .disabled(models.working != nil || models.needsRuntime)
                case .downloading(let p):
                    ProgressView(value: p).frame(width: 110)
                    Text("\(Int(p * 100)) %").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    Button("取消") { models.cancel() }
                case .ready:
                    if state.speechModel == m.id { Text("使用中").font(T.caption).foregroundStyle(P.landed) }
                    Button("移除") {
                        if state.speechModel == m.id { state.speechModel = "" }
                        models.remove(m.id)
                    }
                    .disabled(models.working != nil)
                }
            }
            Text(m.displayNote).font(T.callout).foregroundStyle(P.ink2)
            if case .failed(let why) = models.state(m.id) { Text(why).font(T.callout).foregroundStyle(.red) }
            if let why = models.removalErrors[m.id] { Text(why).font(T.callout).foregroundStyle(.red) }
        }
    }

    var note: String {
        if state.speechModel == BrainLaunch.Voice.studioModel && !state.autoStartBrain {
            return "VoiceStudio 听写须由 Cloudhop 启动本机服务。请在「模型」中开启自动启动本地服务。"
        }
        if !state.autoStartBrain { return "使用外部服务时，听写方式取决于该服务的配置。请先确认它报告的共享范围。" }
        if state.speechModel == BrainLaunch.Voice.studioModel {
            return "仅限本机听写，识别后的文字交给所选模型。实时会话关闭。可在「声音」中更改端口。"
        }
        if state.voiceLocal && state.speechModel.isEmpty {
            return "请先启动 Whisper 服务（\(BrainLaunch.Voice.localURL)）。识别后的文字会交给所选模型，实时会话关闭。"
        }
        return state.speechModel.isEmpty
            ? "录音可能发送给已同意的云端服务。也可选择 VoiceStudio 或下载本机模型。"
            : "按住说话时在本机识别，识别后的文字会交给所选模型。实时会话关闭。"
    }
}


private struct StudioDictationCheck: View {
    let port: Int
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var active: String?
    @ViewState private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(active ?? "本机端口 \(String(port))").font(T.callout)
                    .foregroundStyle(active == nil ? P.ink2 : P.landed).lineLimit(1)
                Spacer()
                if task != nil { ProgressView().controlSize(.mini) }
                Button(StudioLauncher.application == nil ? "获取 VoiceStudio" : "打开应用") {
                    if !StudioLauncher.open() { problem = "请先安装 VoiceStudio。" }
                }
                Button("检查连接") {
                    active = nil
                    problem = nil
                    task = Task { @MainActor in
                        defer { task = nil }
                        do {
                            let name = try await VoiceStudio(port: port).dictationModel()
                            if !Task.isCancelled { active = name }
                        } catch {
                            if !Task.isCancelled { problem = StudioError.note(error) }
                        }
                    }
                }.disabled(task != nil).help("只读取服务和引擎信息，不录音")
            }
            if let problem {
                Text(problem).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { task?.cancel() }
    }
}
