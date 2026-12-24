import AppKit
import SkydiveClient
import SwiftUI

enum StudioLauncher {
    static let download = URL(string: "https://github.com/debpalash/VoiceStudio/releases/tag/v0.6.2")!
    static var application: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.voicestudio.desktop")
    }
    static func open() -> Bool {
        if let application { return NSWorkspace.shared.open(application) }
        // The optional installer is beside the portable build, never inside
        // Cloudhop. Opening it still leaves installation up to the user.
        let image = Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("VoiceStudio/VoiceStudio-0.6.2-mac-arm64.dmg")
        if FileManager.default.fileExists(atPath: image.path) { return NSWorkspace.shared.open(image) }
        return NSWorkspace.shared.open(download)
    }
}

struct StudioSettings: View {
    @ObservedObject var state: AppState
    @ViewState var catalog: StudioCatalog?
    @ViewState var checking = false
    @ViewState var note: String?
    @ViewState var editing = false
    @ViewState var port = ""
    @ViewState private var checkpoint: String?
    @ViewState private var resolvedEngine: String?
    @ViewState private var licenseAccepted: Bool?
    @ViewState var check: Task<Void, Never>?
    @ViewState var generation = UUID()
    var choice: StudioChoice { state.studioChoice }
    var selected: StudioModel? { catalog?.selected(choice) }
    var presets: [String] {
        var seen = Set<String>()
        return (selected?.preset_voices ?? []).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    var limit: Int { VoiceSample.limit(selected?.max_ref_seconds) }
    var canSave: Bool {
        var probe = choice
        probe.profile = ""
        probe.preset = ""
        guard let catalog, selected?.canClone == true, limit >= VoiceSample.minimum,
              !checking, !state.live, !state.listening, !state.firstLook, state.current == nil else { return false }
        do { try catalog.validate(probe); return true } catch { return false }
    }
    var issue: String? {
        guard let catalog else { return nil }
        do { try catalog.validate(choice); return nil } catch { return StudioError.note(error) }
    }
    func refresh() {
        check?.cancel()
        let id = UUID()
        generation = id
        checking = true
        checkpoint = nil
        resolvedEngine = nil
        licenseAccepted = nil
        state.speechNote = nil
        note = nil
        let service = VoiceStudio(port: choice.port)
        check = Task { @MainActor in
            defer { if id == generation { checking = false } }
            do {
                let result = try await service.catalog()
                guard !Task.isCancelled, id == generation else { return }
                catalog = result
            } catch {
                guard !Task.isCancelled, id == generation else { return }
                catalog = nil
                note = StudioError.note(error)
            }
        }
    }

    var body: some View {
        Section {
            HStack(spacing: 9) {
                Circle().fill(catalog == nil ? P.ink3 : P.landed).frame(width: 7, height: 7)
                Text(checking ? "正在连接" : catalog == nil ? "本机 VoiceStudio" : "已连接本机")
                    .font(T.body).lineLimit(1)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button(StudioLauncher.application != nil ? "打开应用" : "获取 VoiceStudio") {
                    if !StudioLauncher.open() { note = "请先在这台 Mac 安装并打开 VoiceStudio。" }
                }
                Button(catalog == nil ? "连接" : "刷新") { refresh() }.disabled(checking)
            }
            if let library = catalog {
                modelPicker(library)
                profilePicker(library)
            } else {
                Text("先在 VoiceStudio 启用语音模型，点「连接」读取模型和声音列表。仅使用本机端口 \(String(choice.port))。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let message = note ?? issue {
                Text(message).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
            }
            if let selected, selected.canClone == false {
                Text("当前模型只支持内置声音。要使用自己的录音，请选带「克隆」标记的模型。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button { editing = true } label: { Label("添加我的声音", systemImage: "waveform.badge.plus") }
                    .disabled(!canSave)
                Spacer()
                Text("仅限本人的录音").font(T.caption).foregroundStyle(P.ink2)
            }
            DisclosureGroup("连接与隐私") {
                HStack {
                    Text("127.0.0.1").font(T.mono)
                    TextField("3900", text: $port).textFieldStyle(.roundedBorder)
                        .labelsHidden().accessibilityLabel("本机端口").frame(width: 75)
                    Button("应用并刷新") {
                        guard let number = Int(port), (1024...65535).contains(number) else {
                            note = StudioError.port.localizedDescription
                            return
                        }
                        if number != choice.port {
                            // Never transfer a profile ID across services.
                            catalog = nil
                            state.studioChoice = StudioChoice(port: number)
                        }
                        refresh()
                    }.disabled(checking || state.live)
                }
                Text("朗读文字只交给本机 VoiceStudio。电脑模式按所选范围看屏。云端实时会话会共享画面和麦克风。语音模型、许可和声音档案由 VoiceStudio 管理。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { port = String(choice.port) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !checking, !editing, !state.live, !state.listening,
                  licenseAccepted == false || state.speechNote?.contains("VoiceStudio") == true else { return }
            refresh()
        }
        .onDisappear { check?.cancel() }
        .sheet(isPresented: $editing) {
            VoiceEnrollment(state: state, limit: limit) { profile in
                state.studioChoice = StudioChoice(port: choice.port, model: choice.model, profile: profile.id)
                refresh()
            }
        }
    }

    func modelPicker(_ library: StudioCatalog) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("语音模型", selection: $state.studioChoice.model) {
                Text("跟随 VoiceStudio · \(library.active)").tag("")
                if !choice.model.isEmpty, !library.models.contains(where: { $0.id == choice.model }) {
                    Text("未找到 · \(choice.model)").tag(choice.model)
                }
                ForEach(library.models) { model in
                    Text(model.title + (model.canClone ? " · 克隆" : "") + (model.ready ? "" : " · 未就绪"))
                        .tag(model.id).disabled(!model.ready)
                }
            }
            if let name = checkpoint, resolvedEngine == selected?.id, !checking {
                Text("模型版本  \(name)" + (licenseAccepted == true ? " · 许可已确认" : ""))
                    .font(T.caption).foregroundStyle(P.ink2).lineLimit(2).textSelection(.enabled)
                if licenseAccepted == false, state.speechNote == nil {
                    Text(StudioError.license(library.checkpoint).localizedDescription)
                        .font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: "\(generation.uuidString)-\(choice.port)-\(choice.model)-\(checking)") {
            guard !checking, let id = selected?.id else { return }
            let requested = choice
            let service = VoiceStudio(port: requested.port)
            let version = await service.checkpointName(for: requested, in: library)
            guard !Task.isCancelled, requested.port == choice.port, id == selected?.id else { return }
            licenseAccepted = nil
            let accepted = await service.licenseAccepted(for: requested, in: library, name: version)
            guard !Task.isCancelled, requested.port == choice.port, id == selected?.id else { return }
            licenseAccepted = accepted
            checkpoint = version
            resolvedEngine = id
        }
    }

    private enum Voice: Hashable {
        case standard, profile(String), preset(String)
    }
    private var selection: Binding<Voice> {
        Binding(get: {
            if !choice.profile.isEmpty { return .profile(choice.profile) }
            if !choice.preset.isEmpty { return .preset(choice.preset) }
            return .standard
        }, set: { picked in
            var next = StudioChoice(port: choice.port, model: choice.model)
            switch picked {
            case .profile(let id): next.profile = id
            case .preset(let id): next.preset = id
            case .standard: break
            }
            state.studioChoice = next
        })
    }

    func profilePicker(_ library: StudioCatalog) -> some View {
        let names = Dictionary(grouping: library.profiles, by: \.name)
        return Picker("朗读声音", selection: selection) {
            Text("模型默认").tag(Voice.standard)
            if !choice.profile.isEmpty, !library.profiles.contains(where: { $0.id == choice.profile }) {
                Text("已选声音不可用").tag(Voice.profile(choice.profile))
            }
            if !choice.preset.isEmpty, !presets.contains(choice.preset) {
                Text("已选预设不可用").tag(Voice.preset(choice.preset))
            }
            if !library.profiles.isEmpty {
                Section("声音档案") {
                    ForEach(library.profiles) { profile in
                        let duplicate = (names[profile.name]?.count ?? 0) > 1
                        Text(duplicate ? "\(profile.name) · \(profile.id.prefix(8))" : profile.name)
                            .tag(Voice.profile(profile.id)).disabled(selected?.canClone != true)
                    }
                }
            }
            if !presets.isEmpty {
                Section("模型预设") {
                    ForEach(presets, id: \.self) { preset in Text(preset).tag(Voice.preset(preset)) }
                }
            }
        }
    }
}
