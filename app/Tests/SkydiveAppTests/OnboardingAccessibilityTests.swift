import AppKit
import SkydiveClient
import SkydiveCore
import SwiftUI
import Testing
@testable import SkydiveApp

// MARK: - Contrast (WCAG 2.1 AA)

@Test func onboardingTextMeetsAAContrastInLightAndDark() {
    #expect(abs(OB.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    for p in OB.textPairs {
        let light = OB.contrast(p.text.light, p.on.light)
        let dark = OB.contrast(p.text.dark, p.on.dark)
        #expect(light >= 4.5, "\(p.name), light: \(light)")
        #expect(dark >= 4.5, "\(p.name), dark: \(dark)")
    }
}

@Test func heroTextAndControlsStandOut() {
    // The welcome's words sit on the sky; every stop of it passes AA.
    for stop in OB.skyLight { #expect(OB.contrast(OB.heroInkHex.light, stop) >= 4.5) }
    for stop in OB.skyDark { #expect(OB.contrast(OB.heroInkHex.dark, stop) >= 4.5) }
    // Buttons and selected borders against the page: 3:1 for non-text (WCAG 1.4.11).
    #expect(OB.contrast(OB.actionHex.light, OB.surfaceHex.light) >= 3)
    #expect(OB.contrast(OB.actionHex.dark, OB.surfaceHex.dark) >= 3)
    #expect(OB.contrast(OB.okHex.light, OB.cardHex.light) >= 3)
    #expect(OB.contrast(OB.okHex.dark, OB.cardHex.dark) >= 3)
}

// MARK: - VoiceOver labels on every screen
//
// SwiftUI builds its AppKit accessibility tree only for a connected
// accessibility client, so a test process sees an empty tree. Instead every
// onboarding control sets its label and hint through `obControl` (and every
// heading or status through `obLabel`), which records what it set while the
// real view body runs. Each screen is rendered once and the record checked.

@MainActor
func onboardingState() -> AppState {
    KeychainStore.service = "ai.skydive.onboarding-tests"  // never the real keys
    let suite = "local.skydive.assistant.onboarding-tests"
    let store = UserDefaults(suiteName: suite)!  // never the real settings
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.chatgptSignIn = .chatgpt  // no `codex` process in tests
    s.agentAccounts = [.codex: .signedIn, .claude: .missing, .antigravity: .missing]  // no CLI runs in tests
    s.speechModel = ""
    s.provider = "OpenAI"
    s.model = "gpt-6-luna"
    s.captureMode = .screen
    s.voiceOn = true
    s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: false)))
    return s
}

/// Renders one screen and returns what it gave VoiceOver. Yields the main
/// actor first, so tests in other suites waiting on the main queue keep running.
@MainActor
func spoken(_ step: OnboardingStep, _ state: AppState) async -> [OBAccessibilityLog.Entry] {
    try? await Task.sleep(nanoseconds: 2_000_000)
    _ = NSApplication.shared
    OBAccessibilityLog.entries = []
    OBAccessibilityLog.recording = true
    defer { OBAccessibilityLog.recording = false }
    var install = SpeechInstall()  // no brain is asked in tests
    for m in LocalSpeechModel.all { install.status(line: "\(m.id) missing") }
    let r = ImageRenderer(content: OnboardingView(state: state, flow: .walked(to: step), previewGrants: [true, false, false],
                                                  speechPreview: install)
        .environment(\.onboardingStatic, true))
    r.scale = 0.25  // only the view bodies matter here, not the pixels
    let image = r.cgImage
    #expect(image != nil, "\(step.name): did not render")
    return OBAccessibilityLog.entries
}

/// What each screen must give VoiceOver, controls and text.
let expectedLabels: [OnboardingStep: [String]] = [
    .agent: ["第 1 步，共 3 步，模型", "从一句指令开始", "预演向下滚动", "本机已登录的账户", "使用 ChatGPT", "重新检测",
             "手动配置 API 或本地模型", "暂时没有密钥？使用演示模型", "跳过", "继续"],
    .share: ["第 1 步，共 3 步，模型，共享范围", "选择共享范围", "Cloudhop 会将屏幕",
             "共享范围: 整个屏幕", "共享范围: 仅一个应用", "上一步", "我已了解并同意"],
    .permissions: ["第 2 步，共 3 步，权限", "按需授权", ControlPermission.name() == "Accessibility" ? "辅助功能，" : ControlPermission.name(), "屏幕录制，",
                   "麦克风，", "上一步", "继续"],
    .voice: ["第 3 步，共 3 步，语音", "用语音下达指令", "在任意应用中说话", "语音转文字", "下载 Parakeet v3",
             "云端语音识别", "朗读回复", "朗读声音: 本机", "朗读声音: OpenAI",
             "试听回复", "跳过", "继续"],
    .practice: ["可以选择练习", "准备好了，先练习一下", "开始练习", "练习 · ", "在自己的屏幕上预演", "模式: 后台执行",
                "模式: 引导我操作", "连按两次 Escape 停止所有操作", "会先询问", "随时打开 Cloudhop",
                "登录时打开 Cloudhop", "记住最近的任务", "上一步", "完成"],
]

@MainActor
@Test func everyOnboardingScreenGivesVoiceOverLabelsAndHints() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let entries = await spoken(step, state)
        let labels = entries.map(\.label)
        #expect(entries.contains { $0.control }, "\(step.name): no controls")
        for want in expectedLabels[step] ?? [] {
            #expect(labels.contains { $0.contains(want) }, "\(step.name): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(step.name): an element with no label")
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(step.name): \"\(e.label)\" has no hint") }
        }
    }
}

@MainActor
@Test func skipIsNeverOfferedOnTheDisclosureOrPermissions() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let offersSkip = await spoken(step, state).contains { $0.control && $0.label == "跳过" }
        #expect(offersSkip == OnboardingFlow.walked(to: step).canSkip, "\(step.name)")
        if step == .share || step == .permissions { #expect(!offersSkip, "\(step.name) offers Skip") }
    }
}

@MainActor
@Test func theDisclosureShownIsTheDisclosureTextWordForWord() async {
    let state = onboardingState()
    let entries = await spoken(.share, state)
    #expect(entries.contains { $0.label == state.displayDisclosure })
}

@MainActor
@Test func theAgentPageOffersSignedInAccountsBeforeManualSetup() async {
    let state = onboardingState()
    var labels = await spoken(.agent, state).map(\.label)
    #expect(labels.contains("使用 ChatGPT") && labels.contains("手动配置 API 或本地模型"))
    // Folded while an account is signed in and no key is saved: no key field yet.
    #expect(!labels.contains("OpenAI API key"))
    // Nothing signed in: the manual setup is open, with the checked key field.
    state.agentAccounts = [.codex: .signedOut, .claude: .missing, .antigravity: .timedOut]
    labels = await spoken(.agent, state).map(\.label)
    #expect(!labels.contains("使用 ChatGPT"))
    #expect(labels.contains("未找到已登录的账户。可以使用 API 密钥、本地模型或演示模型。"))
    #expect(labels.contains("OpenAI API key") && labels.contains("验证并保存密钥"))
    // A Claude sign-in leads to an Anthropic key, never to the Claude plan.
    state.agentAccounts = [.codex: .missing, .claude: .signedIn, .antigravity: .missing]
    labels = await spoken(.agent, state).map(\.label)
    #expect(labels.contains("添加 Anthropic 密钥"))
    #expect(!labels.contains { $0.hasPrefix("使用 Claude") })
}
