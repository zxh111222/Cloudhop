import AppKit
import SkydiveClient
import SwiftUI
import UniformTypeIdentifiers

struct VoiceEnrollment: View {
    @ObservedObject var state: AppState
    let limit: Int
    var saved: (StudioProfile) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @StateObject private var take = VoiceTake()
    @ViewState private var label = "我的声音"
    @ViewState private var transcript = ""
    @ViewState private var submitting = false
    @ViewState private var saveTask: Task<Void, Never>?

    var prompt: String {
        limit >= 8 ? "早上好，窗外有一朵小小的云。等风来了，我们一起出发吧。" : "你好，今天的天空真蓝。"
    }
    var valid: Bool {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= 60 && transcript.count <= 1500 && take.consent && take.sample != nil
            && !take.recording && !take.preparing && !submitting && !state.listening && !state.live
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                DropMark(size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("添加我的声音").font(T.title)
                    Text("录制或导入 3–\(limit) 秒独白，尽量避开背景音。").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            recording
            VStack(alignment: .leading, spacing: 8) {
                TextField("给声音起个名字", text: $label).textFieldStyle(.roundedBorder).accessibilityLabel("声音名称")
                HStack {
                    Text("录音原文（可选）").font(T.body)
                    Spacer()
                    Button("填入示例原文") { transcript = prompt }.buttonStyle(.borderless)
                }
                TextField("留空时由 VoiceStudio 尝试转写", text: $transcript, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder).accessibilityLabel("录音原文")
                Text("录音只保留在内存中。确认保存后，VoiceStudio 会在本机存储录音和文字，可在它的声音库中删除。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                Toggle("这是我本人的声音，我同意保存到本机 VoiceStudio。", isOn: $take.consent)
                    .toggleStyle(.checkbox).disabled(take.sample == nil)
            }.disabled(submitting)
            if let note = take.note { Text(note).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(submitting)
                Spacer()
                if submitting { ProgressView().controlSize(.small) }
                Button(submitting ? "正在保存…" : "保存并使用") { save() }
                    .buttonStyle(.borderedProminent).disabled(!valid)
            }
        }
        .foregroundStyle(P.ink)
        .tint(OB.action)
        .padding(24).frame(width: 470)
        .background(P.surface)
        .interactiveDismissDisabled(submitting)
        .onAppear {
            state.editingVoiceSample = true
            state.stopReading()
        }
        .onDisappear {
            saveTask?.cancel()
            take.discard()
            state.editingVoiceSample = false
        }
    }

    var recording: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("可以这样读").font(T.caption).foregroundStyle(OB.accentText)
            Text(prompt).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    if take.recording { take.finish() }
                    else {
                        guard !state.live, !state.listening else { return }
                        transcript = ""
                        Task { await take.begin(device: state.chosenMicrophone, limit: limit) }
                    }
                } label: {
                    Label(take.recording ? "结束录音" : take.sample == nil ? "开始录音" : "重新录音",
                          systemImage: take.recording ? "stop.fill" : "mic.fill")
                }
                .disabled(take.preparing || state.live || state.listening)
                if !take.recording {
                    Button("导入文件") { choose() }.disabled(take.preparing)
                    if take.sample != nil {
                        Button { take.preview() } label: { Image(systemName: "play.fill") }.accessibilityLabel("试听录音")
                        Button { take.stopPreview() } label: { Image(systemName: "stop.fill") }.accessibilityLabel("停止试听")
                    }
                }
                Spacer()
                if take.preparing { ProgressView().controlSize(.small) }
                Text(String(format: "%.1f / %d 秒", take.seconds, limit)).font(T.mono).foregroundStyle(P.ink2)
            }
            ProgressView(value: take.seconds, total: Double(limit))
                .accessibilityLabel("录音时长")
        }
        .disabled(submitting)
        .padding(15)
        .background(RoundedRectangle(cornerRadius: 16).fill(OB.cardOn))
    }

    func choose() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = false
        open.canChooseDirectories = false
        open.allowedContentTypes = [.audio]
        open.prompt = "选择录音"
        guard open.runModal() == .OK, let url = open.url else { return }
        transcript = ""
        Task { await take.load(url, limit: limit) }
    }

    func save() {
        guard valid, let audio = take.sample else { return }
        let name = label
        take.stopPreview()
        take.note = nil
        let port = state.studioChoice.port
        let text = transcript
        let consent = take.consent
        submitting = true
        saveTask = Task { @MainActor in
            do {
                let profile = try await VoiceStudio(port: port).save(name: name, transcript: text, wav: audio.wav,
                                                                     confirmedOwnVoice: consent)
                guard !Task.isCancelled else { return }
                submitting = false
                if port == state.studioChoice.port { saved(profile) }
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                submitting = false
                take.note = StudioError.note(error)
            }
        }
    }
}
