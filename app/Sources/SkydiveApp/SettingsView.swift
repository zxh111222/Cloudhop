import SkydiveClient
import SkydiveCore
import SwiftUI

enum PanelAppearance: String, Identifiable, CaseIterable {
    case ice = "冰白", midnight = "深色", system = "跟随系统"
    var id: String { rawValue }
    var appearance: NSAppearance? {
        if self == .system { return nil }
        return NSAppearance(named: self == .ice ? .aqua : .darkAqua)
    }
}

/// Settings: 700 x 520, sidebar + grouped forms.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "常规", replies = "声音", voice = "听写", models = "模型", safety = "安全", shortcuts = "快捷键", privacy = "隐私", about = "关于"
        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .general: return ("gearshape", .gray)
            case .replies: return ("waveform", OB.action)
            case .voice: return ("mic", P.canopy)
            case .models: return ("cpu", P.sky)
            case .safety: return ("shield", P.hold)
            case .shortcuts: return ("command", .gray)
            case .privacy: return ("lock", P.landed)
            case .about: return ("info", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    @ViewState var pane: Pane? = .general
    @StateObject var appNotes = AppNotesModel()
    @ViewState var reportNote: String?
    @ViewState var noteApp = ""
    @ViewState var noteText = ""
    /// The app whose notes Remove is about to delete (asks first).
    @ViewState var removeNotesApp: String?

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue).font(T.body)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 14, weight: .regular))
                        .symbolVariant(.none)
                        .foregroundStyle(pane == p ? P.canopy : P.ink2).frame(width: 20, height: 22)
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(156)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: general
                case .models: models
                case .safety: safety
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .replies: ReplySettings(state: state)
                case .voice: voice
                case .about: about
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(P.surface)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .general).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 704, height: 552)
    }

    var general: some View {
        Form {
            Section {
                AssistantNameField(state: state)
                Picker("外观", selection: $state.panelAppearance) {
                    ForEach(PanelAppearance.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                PanelTransparency(state: state)
            }
            Section(header: FormHeader("操作方式")) {
                LabeledContent("执行模式") {
                    ModeSegments(mode: state.modeSelection, driveAllowed: state.driveConsent).frame(width: 320)
                }
                if state.showDriveConsent { DriveConsentRow(state: state) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("画面采样").accessibilityHidden(true)
                        Spacer()
                        Text("省电").font(T.caption).foregroundStyle(P.ink3)
                        Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 150)
                            .accessibilityLabel("画面采样")
                        Text("快速").font(T.caption).foregroundStyle(P.ink3)
                    }
                    Text("常规采样每秒 \(Int(AppState.captureFPS(state.speed))) 帧。接管点击后按需补一帧，省电档除外。快速档会增加耗电。").font(T.callout).foregroundStyle(P.ink2)
                }
                .disabled(state.current != nil || state.live || state.listening)
                Toggle(isOn: $state.fineTargets) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("精细画面")
                        Text("小图标密集时开启。截图长边上限从 1280 提到 1920 像素，可能增加图像用量。")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                .disabled(state.current != nil || state.live || state.listening)
                Toggle(isOn: $state.compactPrompts) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("精简模型上下文")
                        Text("缩短规划提示，优先保留与任务有关的控件。安全检查始终使用完整数据。仅对内置服务生效。")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                .disabled(state.current != nil || state.live || state.listening || !state.autoStartBrain)
                Toggle("显示悬浮助手", isOn: $state.showBuddy)
                Toggle("空闲时跟随鼠标", isOn: $state.followCursor)
            }
            Section(header: FormHeader("屏幕标注")) {
                Toggle(isOn: $state.drawingOn) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("允许在屏幕上标注")
                        Text("可绘制方框、箭头、编号和文字。按 Esc 清除全部，单击移除一项。")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Toggle(isOn: $state.drawingsVisible) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("允许模型查看自己的标注")
                        Text("开启后，模型能在截图里检查标注位置。单应用模式始终隐藏标注。")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                Picker("指针动画速度", selection: $state.cursorSpeed) {
                    Text("慢速").tag(Theme.Buddy.Speed.slow)
                    Text("标准").tag(Theme.Buddy.Speed.normal)
                    Text("快速").tag(Theme.Buddy.Speed.fast)
                }
                .pickerStyle(.segmented)
            }
            startupSection
            safetySection
            brainSection
            Section(header: FormHeader("初始设置")) {
                LabeledContent("引导") {
                    Button("重新运行设置向导") { state.runOnboarding() }
                        .accessibilityHint("从头打开设置向导，保留已有设置和授权。")
                }
            }
        }
    }

    var safetySection: some View {
        Section(header: FormHeader("安全")) {
            Toggle(isOn: $state.confirmRisky) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发送、删除、付款或输入密码前询问")
                    Text("关闭后，仅在退出应用、关闭窗口或标签页之前询问。").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Stepper(value: $state.countdown, in: 1...10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text("确认倒计时"); Spacer(); Text("\(state.countdown) s").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2) }
                    Text("等待确认的时长。超时未确认将取消操作。").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Toggle(isOn: $state.driveConsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许接管模式")
                    Text("接管模式使用真实键鼠。连按两次 Esc 可停止。").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("紧急停止") { Text("连按两次 Esc，始终有效").foregroundStyle(P.ink2) }
            VStack(alignment: .leading, spacing: 4) {
                Picker("接管灵敏度", selection: $state.pointerTolerance) {
                    ForEach(PointerTolerance.allCases, id: \.self) { Text($0.displayTitle).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(state.pointerTolerance.displayNote + " 适用于接管和预演模式。").font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    @ViewState private var pendingModel: String?

    private func applyModel() {
        guard let pendingModel, state.canChangeRoute else { return }
        self.pendingModel = nil
        state.switchProvider(state.provider, model: pendingModel)
    }

    var brainSection: some View {
        Section(header: FormHeader("本地服务")) {
            LabeledContent("本地服务") {
                HStack(spacing: 8) {
                    statusDot
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                    if state.canRestoreLocalService {
                        Button("启动内置服务") { state.selectLocalStartup(true) }
                    } else if case .unreachable = state.status { Button("重试") { state.connect() } }
                    else if state.status == .off { Button("连接") { state.connect() } }
                }
            }
            if let note = state.brainNote {
                Text(note).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
            }
            Toggle(isOn: Binding(get: { state.autoStartBrain }, set: state.selectLocalStartup)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动启动本机服务（推荐）")
                    Text(state.localServicePort == nil ? "自定义地址需自行运行服务。云跃不会向它发送密钥。" : "使用已保存的模型和密钥。如果端口被占用，自动选择空闲端口。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }.disabled(!state.canChangeRoute || state.localServicePort == nil)
            LabeledContent("服务商与模型") {
                HStack {
                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                        pendingModel = nil
                        state.switchProvider(name)
                    })) {
                        ForEach(BrainLaunch.providers, id: \.name) {
                            Text($0.name == "Local" ? "Ollama" : $0.name).tag($0.name)
                        }
                    }.labelsHidden().frame(width: 110)
                    TextField("模型 ID", text: Binding(get: { pendingModel ?? state.model }, set: { pendingModel = $0 }))
                        .font(T.mono).textFieldStyle(.roundedBorder).frame(width: 144).onSubmit(applyModel)
                    if pendingModel != nil { Button("应用", action: applyModel) }
                }
                .disabled(!state.canChangeRoute)
                .onChange(of: state.provider) { _, _ in pendingModel = nil }
            }
            if !state.canChangeRoute {
                Text("请先结束当前请求或会话，再切换模型。").font(T.callout).foregroundStyle(P.ink2)
            } else if ["LM Studio", "vLLM"].contains(state.provider) {
                Text(BrainLaunch.provider(named: state.provider).keyHint + " 边聊可用文本模型，看屏需要支持图像。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            } else if state.assistEnabled {
                Text("边操作边聊使用这里的模型。声音可单独设置，切换模型将清除临时对话。")
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            ModelPicksNote(provider: state.provider, model: state.model)
            ChatGPTPlanRow(state: state)
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return ("已连接", P.landed)
            case .connecting: return ("连接中", P.hold)
            case .unreachable: return ("连接失败", P.cutaway)
            case .off: return ("未连接", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    @ViewState var keyDraft = KeychainDraft()
    @ViewState var keyAccount = "OPENAI_API_KEY"

    var models: some View {
        Form {
            brainSection
            Section(header: FormHeader("API 密钥")) {
                Picker("密钥", selection: $keyAccount) {
                    ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
                }
                .onAppear { if let key = BrainLaunch.provider(named: state.provider).keyAccount { keyAccount = key } }
                .onChange(of: state.provider) { _, next in
                    if let key = BrainLaunch.provider(named: next).keyAccount { keyAccount = key }
                }
                .onChange(of: keyAccount) { _, _ in
                    keyDraft = KeychainDraft()
                }
                if state.keyIsSaved(keyAccount) && !keyDraft.replacing {
                    LabeledContent("已保存在钥匙串") {
                        Button("更换") { keyDraft.beginReplacement() }
                    }
                } else {
                    HStack {
                        SecureField("粘贴密钥", text: $keyDraft.value)
                        Button("保存") {
                            if keyDraft.save(using: { KeychainStore.save($0, account: keyAccount) }) {
                                state.keySaved(account: keyAccount)
                            }
                        }.disabled(!keyDraft.canSave)
                    }
                }
                if keyDraft.saveFailed { Text("无法保存到钥匙串，请重试。").foregroundStyle(.red) }
                Text("密钥保存在登录钥匙串，仅通过进程环境交给本机启动的服务。你自行启动的服务使用自己的环境。保存密钥或更换模型将重启内置服务。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var safety: some View { Form { safetySection } }

    var privacy: some View {
        Form {
            Section(header: FormHeader("系统权限")) {
                PermissionRows(state: state)
            }
            Section(header: FormHeader("共享范围和接收方")) {
                Picker("共享范围", selection: $state.captureMode) {
                    Text("整个屏幕").tag(CaptureMode.screen)
                    Text("仅一个应用").tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker("共享应用", selection: $state.privateApp) {
                        Text("选择应用").tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
                Text(state.sharingSummary).font(T.callout).foregroundStyle(P.ink2)
                Text(state.captureMode == .screen
                     ? "全屏模式可能包含当前显示器上的所有可见窗口，请留意敏感信息。"
                     : "只共享和操作所选应用，其他窗口会被遮挡。")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.memoryEnabled {
                    Text(state.shownRecipients.isEmpty ? "记忆仅保存在本机。" : "请求将携带最近任务和偏好摘要。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                if appNotes.answer.enabled, !appNotes.answer.apps.isEmpty {
                    Text(state.notesRecipient.map { "仅在使用指定应用时，将提示发送给 \($0)。" } ?? "提示只在本机处理。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            Section(header: FormHeader("模型可见内容")) {
                Toggle("让模型看到 Cloudhop 界面", isOn: $state.letModelSeeSkydive)
                Text("关闭时，截图隐藏悬浮助手、提示和指令面板。").font(T.callout).foregroundStyle(P.ink2)
                Toggle("遮挡密码管理器", isOn: $state.hidePasswordManagers)
                Text("遮挡 1Password、Bitwarden、KeePassXC、Dashlane、LastPass、Proton Pass、钥匙串访问、密码和密码提示窗口。浏览器扩展弹窗不在遮挡范围内。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            memorySection
            appNotesSection
        }
    }

    /// Running apps for the Private mode picker, keeping the saved one listed.
    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader("按键")) {
                LabeledContent("按住说话") {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                }
                LabeledContent("打开指令面板") {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                if let note = state.openShortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                LabeledContent("停止所有操作") { Keycap(text: "Esc Esc") }
                LabeledContent("额外停止快捷键") {
                    ShortcutRecorder(current: state.companion.stop, others: [state.companion.talk, state.companion.open],
                                     clearable: true) { s in
                        state.companion.stop = s
                    }
                }
                LabeledContent("确认 / 取消") { HStack { Keycap(text: "Return"); Keycap(text: "Esc") } }
                if let note = state.shortcutNote { Text(note).font(T.callout).foregroundStyle(P.cutaway) }
                Text("连按两次 Esc 始终有效。系统已占用的快捷键（例如聚焦搜索、截屏和切换应用）不可选。")
                    .font(T.callout).foregroundStyle(P.ink2)
                if state.companion.talk != .defaultTalk {
                    Button("恢复 ⌃Space") { state.companion.talk = .defaultTalk }.buttonStyle(LinkButton())
                }
            }
        }
    }

    @ViewState var microphoneList: [AudioInputDevice] = []

    var voice: some View {
        Form {
            SpeechRecognitionSection(state: state)
            Section(header: FormHeader("麦克风")) {
                Picker("麦克风", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                        set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("系统默认").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let uid = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: uid, in: microphoneList) == nil {
                        Text("未连接，使用系统默认").tag(uid)
                    }
                }
                Text("按住说话时开启麦克风，实时会话期间保持开启。设备断开后自动切换为系统默认。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    @ViewState var launchAtLogin = false
    @ViewState var launchNote: String?

    var startupSection: some View {
        Section(header: FormHeader("启动与更新")) {
            Toggle("登录时打开 Cloudhop", isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                launchNote = state.loginItem.note
            }))
            if let launchNote { Text(launchNote).font(T.callout).foregroundStyle(P.ink2) }
            Toggle(isOn: $state.updateDaily) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("每天检查更新")
                    Text("仅在配置签名更新源后生效。发现新版本会先通知你，确认后再下载。本地版默认无更新源。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
        }
    }

    @ViewState var memoryContents = MemoryStore.Contents()

    var memorySection: some View {
        Section(header: FormHeader("记忆")) {
            Toggle(isOn: $state.companion.memoryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("记住最近的任务和偏好")
                    Text("边操作边聊只保留本次对话上下文。说「记住，回答简短些」可保存偏好。偏好会随提问提供给模型，电脑模式还会提供最近任务。保存在 ~/.skydive/memory.json。")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if memoryContents.isEmpty {
                Text("还没有保存记忆。").font(T.callout).foregroundStyle(P.ink3)
            } else {
                ForEach(memoryContents.preferences) { e in
                    LabeledContent("偏好") { Text(e.text).font(T.callout).lineLimit(2).textSelection(.enabled) }
                }
                ForEach(memoryContents.tasks) { e in
                    LabeledContent("任务") { Text(e.text).font(T.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                }
            }
            Button("清空记忆") {
                state.clearMemory()
                memoryContents = state.memory.load()
            }
            .disabled(memoryContents.isEmpty)
        }
        .onAppear { memoryContents = state.memory.load() }
    }

    /// Per-app notes (#143): the brain keeps them and sends an app's notes
    /// only while that app is the one Cloudhop works in or the one in front.
    var appNotesSection: some View {
        Section(header: FormHeader("应用专属提示")) {
            Text("仅在指定应用位于前台或作为当前目标时附带提示，例如邮件签名格式。提示不会关闭安全确认。")
                .font(T.callout).foregroundStyle(P.ink2)
            Text(state.notesRecipient.map { "仅在使用指定应用时，将提示发送给 \($0)。" } ?? "提示只在本机处理。").font(T.callout).foregroundStyle(P.ink2)
            if !appNotes.answer.enabled {
                Text("服务已关闭应用提示（app_notes = false），不会发送。")
                    .font(T.callout).foregroundStyle(P.ink3)
            }
            ForEach(appNotes.answer.appNames, id: \.self) { app in
                LabeledContent(app) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            // Keyed by position, never by the text: two equal notes
                            // would make SwiftUI log a fault that quotes them.
                            ForEach(Array((appNotes.answer.apps[app] ?? []).enumerated()), id: \.offset) { _, line in
                                Text(line).font(T.callout).lineLimit(2).textSelection(.enabled)
                            }
                        }
                        Button("移除") { removeNotesApp = app }
                            .disabled(appNotes.working)
                    }
                }
            }
            Picker("应用", selection: $noteApp) {
                Text("选择正在运行的应用").tag("")
                ForEach(appNotes.choices, id: \.self) { Text($0).tag($0) }
            }
            TextField("提示", text: $noteText, prompt: Text("单行，最多 200 个字符"))
            Button("添加提示") {
                appNotes.add(app: noteApp, note: noteText) { ok in if ok { noteText = "" } }
            }
            .disabled(appNotes.working || noteApp.isEmpty || noteText.trimmingCharacters(in: .whitespaces).isEmpty)
            if let why = appNotes.error { Text(why).font(T.callout).foregroundStyle(.red) }
        }
        .confirmationDialog(
            "移除「\(removeNotesApp ?? "此应用")」的所有提示？",
            isPresented: Binding(get: { removeNotesApp != nil }, set: { if !$0 { removeNotesApp = nil } }),
            titleVisibility: .visible
        ) {
            Button("移除所有提示", role: .destructive) {
                if let app = removeNotesApp { appNotes.remove(app: app) }
                removeNotesApp = nil
            }
            Button("取消", role: .cancel) { removeNotesApp = nil }
        } message: {
            Text("这会永久删除该应用的所有提示，无法撤销。")
        }
        .onAppear {
            appNotes.refreshChoices()
            appNotes.refresh()
        }
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    DropMark(size: 36)
                    VStack(alignment: .leading) {
                        Text("Cloudhop").font(T.title)
                        Text("版本 \(Cloudhop.version) · MIT 开源 · 基于 Freefall").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            Section(header: FormHeader("诊断与反馈")) {
                HStack {
                    Button("复制诊断报告") { reportNote = state.pasteboard.write(state.diagnosticReport()) ? "已复制" : "复制失败" }
                    if let reportNote { Text(reportNote).font(T.caption).foregroundStyle(P.ink2) }
                }
                Text(DiagnosticReport.contents).font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }
}
