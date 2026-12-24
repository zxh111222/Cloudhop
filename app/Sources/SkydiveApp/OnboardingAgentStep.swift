import SkydiveClient
import SkydiveCore
import SwiftUI

/// Where a pasted key is: not checked yet, being checked, or the answer.
enum KeyCheckPhase: Equatable {
    case idle, checking
    case done(KeyCheck.Verdict)
}

/// Step 1, Agent: accounts already signed in on this Mac first ("Use
/// ChatGPT"), then 手动配置 API 或本地模型 (a key into the login Keychain,
/// checked before it is saved, or Ollama on this Mac), then the 演示模型.
extension OnboardingView {
    static let manualProviders: [(value: String, title: String)] = [
        ("OpenAI", "OpenAI"), ("Anthropic", "Anthropic"), ("Gemini", "Gemini"),
        ("OpenRouter", "OpenRouter"), ("DeepSeek", "DeepSeek"), ("Local", "Ollama"),
    ]

    var chosen: BrainLaunch.Provider { BrainLaunch.provider(named: state.provider) }
    var hasKey: Bool { chosen.keyAccount.map { state.keyIsSaved($0) } ?? true }

    var checkingAccounts: Bool { state.agentAccounts.isEmpty || state.agentAccounts.values.contains(.checking) }
    var signedInCLIs: [AgentCLI] { AgentAccounts.signedIn(state.agentAccounts) }

    /// Open when nothing is signed in, or when a manual provider is already
    /// set up (its key saved, or Ollama). A first run on the default provider
    /// with no key and a signed-in account keeps it folded: the account comes first.
    var showManual: Bool {
        let manual = Self.manualProviders.contains { $0.value == state.provider }
        return manualOpen ?? (signedInCLIs.isEmpty && !checkingAccounts || manual && hasKey)
    }

    /// Who receives data with this provider, from the same rule as the
    /// disclosure (Live off, as it is during setup).
    func dataLine(_ provider: String) -> String {
        let model = provider == state.provider ? state.model : ModelChoice.preselectedModel(provider: provider)
        let r = Disclosure.recipients(provider: provider, model: model, liveProvider: nil,
                                      openAIKey: state.keyIsSaved("OPENAI_API_KEY"),
                                      localBaseURL: state.localBaseURL, voiceLocal: state.voiceStaysLocal)
        return r.isEmpty ? "数据留在本机" : "数据将发送给 \(Disclosure.list(r))"
    }

    func pick(_ name: String) {
        let before = state.provider
        state.chooseModel(name)  // restarts a running brain (Run onboarding again)
        if state.provider != before {
            keyDraft = KeychainDraft()
            keyCheck = .idle
        }
    }

    /// Under the 演示模型. Not "nothing leaves this Mac": with a saved key,
    /// speech to text and the safety check still go to that company.
    static let demoLine = "演示模型在本机运行，只展示计划和目标位置，不执行实际操作。"

    var firstLookLine: String? {
        switch state.firstLookState {
        case .idle: return nil
        case .running: return "正在本机解析指令…"
        case .done:
            let time = state.firstLookMS.map { " · \($0) ms" } ?? ""
            return "已识别为向下滚动 · 0 个规划 token\(time) · 没有实际滚动"
        case .failed(let why): return why
        }
    }

    /// Only a fixed, non-executing command is available before consent.
    var firstLookSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(copy.title).font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(OB.heroInk).accessibilityAddTraits(.isHeader).obLabel(copy.title)
            Text(firstLookLine ?? copy.subtitle)
                .font(.system(.body, weight: .medium)).foregroundStyle(OB.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: 368, alignment: .leading)
            if state.firstLookAvailable || state.firstLookState != .idle {
                Button { state.runFirstLook(chinese: true) } label: {
                    Label(state.firstLookState == .idle ? "预演「向下滚动」" : "再次预演", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(OBPrimaryButton())
                .disabled(state.firstLook || !state.firstLookAvailable)
                .obControl("预演向下滚动", hint: "无需模型、密钥或权限，不截屏、不联网、不执行操作。")
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        .background(SkyBanner())
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder var agentStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            firstLookSection
            signedInSection
            manualSection
            if state.provider == "Demo" {
                HStack(spacing: 10) {
                    OBStatusTag(on: true, onText: "演示模型")
                    Text(Self.demoLine).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Button("暂时没有密钥？使用演示模型") { pick("Demo") }
                    .buttonStyle(OBTextButton(accent: true))
                    .obControl("暂时没有密钥？使用演示模型", hint: "无需密钥，预览操作计划")
            }
        }
        // Ask each agent CLI whether it is signed in, once, when this page shows.
        .onAppear { if state.agentAccounts.isEmpty && !isStatic { state.checkAgentAccounts() } }
    }

    // MARK: 本机已登录的账户

    @ViewBuilder var signedInSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本机已登录的账户").font(.system(.headline)).foregroundStyle(OB.ink)
                    .obLabel("本机已登录的账户").accessibilityAddTraits(.isHeader)
                Spacer()
                Button("重新检测") { state.checkAgentAccounts() }
                    .buttonStyle(OBTextButton(accent: true))
                    .disabled(checkingAccounts && !state.agentAccounts.isEmpty)
                    .obControl("重新检测", hint: "检查 Codex、Claude 和 Antigravity 的登录状态")
            }
            if checkingAccounts {
                HStack(spacing: 8) {
                    if isStatic { Image(systemName: "hourglass").foregroundStyle(OB.ink2) } else { ProgressView().controlSize(.small) }
                    Text("正在检测本机登录状态…").font(.callout).foregroundStyle(OB.ink2)
                }
                .obLabel("正在检测本机登录状态…")
            } else if signedInCLIs.isEmpty {
                Text("未找到已登录的账户。可以使用 API 密钥、本地模型或演示模型。")
                    .font(.callout).foregroundStyle(OB.ink2)
                    .obLabel("未找到已登录的账户。可以使用 API 密钥、本地模型或演示模型。")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(signedInCLIs.enumerated()), id: \.element) { i, cli in
                        if i > 0 { Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 58) }
                        accountRow(cli)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1))
            }
            if !checkingAccounts, [.signedOut, .apiKeyOnly].contains(state.agentAccounts[.codex]) || state.chatgptSigningIn != .idle {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已检测到 Codex。登录后可使用 ChatGPT 订阅，无需 API 密钥。")
                        .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    ChatGPTSignInControls(state: state)
                }
            }
            Text("只通过命令行工具检查登录状态，不读取登录文件。")
                .font(.caption).foregroundStyle(OB.ink2)
        }
    }

    func accountIcon(_ cli: AgentCLI) -> String {
        switch cli {
        case .codex: return "bubble.left.and.text.bubble.right.fill"
        case .claude: return "asterisk"
        case .antigravity: return "triangle.fill"
        }
    }

    func accountRow(_ cli: AgentCLI) -> some View {
        let selected: Bool = {
            switch cli.route {
            case .provider(let name): return state.provider == name
            case .manual: return false
            }
        }()
        return HStack(spacing: 12) {
            Image(systemName: accountIcon(cli)).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(selected ? OB.actionText : OB.ink)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(selected ? OB.action : OB.surface))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(cli.accountName).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    Text("已登录").font(.callout).foregroundStyle(OB.ink2)
                }
                Text(cli.accountDetail).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                if case .provider(let name) = cli.route {
                    Text(dataLine(name)).font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if selected {
                Label("已选择", systemImage: "checkmark.circle.fill")
                    .font(.system(.callout, weight: .semibold)).foregroundStyle(OB.accentText).labelStyle(.titleAndIcon)
                    .obLabel("\(cli.accountName) 已选择")
            } else {
                Button(cli.actionLabel) { use(cli) }
                    .buttonStyle(OBSecondaryButton())
                    .obControl(cli.actionLabel, hint: cli.accountDetail)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    func use(_ cli: AgentCLI) {
        switch cli.route {
        case .provider(let name): pick(name)
        case .manual(let name):
            pick(name)
            withAnimation(pageAnimation) { manualOpen = true }
        }
    }

    // MARK: 手动配置 API 或本地模型

    @ViewBuilder var manualSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(pageAnimation) { manualOpen = !showManual } } label: {
                Label("手动配置 API 或本地模型", systemImage: showManual ? "chevron.down" : "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(OBTextButton())
            .obControl("手动配置 API 或本地模型", hint: "密钥保存在钥匙串中，也可以选择本机模型",
                       value: showManual ? "展开" : "收起")
            if showManual {
                VStack(alignment: .leading, spacing: 10) {
                    OBSegments(label: "服务商", options: Self.manualProviders,
                               selection: Binding(get: { state.provider }, set: { pick($0) }))
                    if Self.manualProviders.contains(where: { $0.value == state.provider }) {
                        if state.provider == "Local" {
                            Text(BrainLaunch.localPullHint(model: state.model))
                                .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                        } else {
                            keyRow
                        }
                        modelRow
                        ModelPicksNote(provider: state.provider, model: state.model)
                        Text(dataLine(state.provider)).font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink)
                    }
                    if !state.chatgptSignIn.usable, state.chatgptSignIn != .unchecked, state.chatgptSignIn != .missing {
                        Label("ChatGPT 订阅 · \(state.chatgptSignIn.summary)", systemImage: "info.circle")
                            .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            }
        }
    }

    @ViewBuilder var keyRow: some View {
        if let account = chosen.keyAccount {
            HStack(spacing: 10) {
                if hasKey && !keyDraft.replacing {
                    OBStatusTag(on: true, onText: keyCheck == .done(.notVerified) ? "密钥已保存，尚未验证" : "密钥已存入钥匙串")
                    Button("更换") { keyDraft.beginReplacement(); keyCheck = .idle }.buttonStyle(OBTextButton(accent: true))
                        .obControl("更换密钥", hint: "粘贴新的 \(chosen.name) 密钥")
                } else {
                    Group {
                        if isStatic {
                            OBFieldLook(text: "粘贴 \(chosen.name) API 密钥", placeholder: true)
                        } else {
                            SecureField("粘贴 \(chosen.name) API 密钥", text: $keyDraft.value)
                                .textFieldStyle(.roundedBorder).font(.body)
                                .onSubmit(checkAndSaveKey)
                        }
                    }
                    .obControl("\(chosen.name) API key", hint: "按回车向 \(chosen.name) 验证，并保存到登录钥匙串。")
                    Button(keyCheck == .checking ? "检查中" : "验证并保存", action: checkAndSaveKey)
                        .buttonStyle(OBSecondaryButton())
                        .disabled(!keyDraft.canSave || keyCheck == .checking)
                        .obControl("验证并保存密钥", hint: "向 \(chosen.name) 验证，不发送截图。通过后将密钥存入登录钥匙串。")
                }
            }
            if case .done(let verdict) = keyCheck {
                HStack(spacing: 10) {
                    Label(verdict.displayMessage, systemImage: verdict.saves ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(verdict.saves ? OB.ok : OB.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .obLabel(verdict.displayMessage)
                    if (verdict == .unreachable || verdict == .refused) && keyDraft.canSave {
                        Button("跳过验证并保存") {
                            saveKey()
                            if hasKey { keyCheck = .done(.notVerified) }
                        }
                        .buttonStyle(OBTextButton(accent: true))
                            .obControl("跳过验证并保存", hint: "不发送验证请求，直接保存在钥匙串。")
                    }
                }
            }
            if keyDraft.saveFailed {
                Label("无法保存到钥匙串，请重试。", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(OB.ink)
            }
            Text("从 \(chosen.keyHint) 获取。密钥以 \(account) 存入登录钥匙串。")
                .font(.callout).foregroundStyle(OB.ink2)
        }
    }

    var modelRow: some View {
        HStack(spacing: 10) {
            Text("模型").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
            Group {
                if isStatic {
                    OBFieldLook(text: state.model, mono: true).frame(width: 220)
                } else {
                    TextField("模型", text: $state.model).font(.system(.body, design: .monospaced))
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                        .onSubmit { state.applyBrainSettings() }  // as in Settings: a running brain picks it up
                }
            }
            .obControl("模型名称", hint: "\(chosen.name) 的模型 ID，可使用默认值。")
        }
    }

    /// Asks the provider whether the key works (one free request, no
    /// screenshot), then saves it. A refused key is not saved; with no answer
    /// the user may save it anyway.
    func checkAndSaveKey() {
        guard chosen.keyAccount != nil, keyDraft.canSave, keyCheck != .checking else { return }
        let provider = chosen.name, key = keyDraft.value
        keyCheck = .checking
        Task { @MainActor in
            // Where the brain will send this key: a custom base URL (a gateway) when one is set.
            let base = KeyCheck.vendor(provider: provider).flatMap { state.brainBaseURL(vendor: $0) }
            let cleartext = ProcessInfo.processInfo.environment["SKYDIVE_ALLOW_CLEARTEXT_BASE_URL"] == "1"
            let verdict = await KeyCheck.check(provider: provider, key: key, baseURL: base, allowCleartext: cleartext,
                                               send: Self.send)
            guard state.provider == provider, keyDraft.value == key else { return }  // changed meanwhile
            keyCheck = .done(verdict)
            if verdict.saves { saveKey() }
        }
    }

    func saveKey() {
        guard let account = chosen.keyAccount else { return }
        if keyDraft.save(using: { KeychainStore.save($0, account: account) }) {
            state.keySaved(account: account)
        }
    }

    /// The key check's network: an ephemeral session (no cookies, no cache).
    static func send(_ request: URLRequest) async -> Int? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }
}
