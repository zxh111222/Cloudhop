import AppKit
import SkydiveClient
import SkydiveCore
import SwiftUI

/// `SkydiveApp --shot NAME`: render one window with sample data so the
/// design can be checked against the mock. No brain, no microphone, no prompts.
enum Shots {
    static var keep: [AnyObject] = []
    static let suite = "local.skydive.assistant.shots"

    /// Sample settings go to a throwaway suite. They used to go to the user's
    /// own settings: a shot of the dry-run page left the real install on the
    /// Demo model, which plans and never acts.
    static func isolateSettings(store given: UserDefaults? = nil) {
        guard let store = given ?? UserDefaults(suiteName: suite) else { exit(2) }
        if given == nil { store.removePersistentDomain(forName: suite) }
        AppState.store = store
        HistoryStore.enabled = false
    }

    static func run(name: String, argv: [String]) {
        KeychainStore.service = suite
        isolateSettings()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let i = argv.firstIndex(of: "--theme"), i + 1 < argv.count {
            app.appearance = NSAppearance(named: argv[i + 1] == "dark" ? .darkAqua : .aqua)
        }
        let state = sample()
        let w: NSWindow
        switch name {
        case "popover", "popover-idle", "popover-demo", "popover-empty", "popover-expanded", "popover-answer", "popover-long", "popover-review",
             "popover-conversation", "popover-handsfree", "popover-drive", "popover-typing", "popover-listening",
             "popover-blender", "popover-jianying", "popover-chat", "popover-chat-on", "popover-chat-off", "popover-chat-minimal", "popover-chat-guide":
            if name == "popover-blender" || name == "popover-jianying" {
                state.label = .idle
                state.tasks.removeAll()
                state.provider = "DeepSeek"
                state.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
                state.mode = .background
                state.captureMode = .screen
                state.expandedPanel = true
                state.contextualEditor = name == "popover-blender" ? .blender : .jianying
            }
            if name.hasPrefix("popover-chat") {
                state.label = .idle
                state.tasks.removeAll()
                state.provider = "DeepSeek"
                state.model = "deepseek-flash"
                state.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
                state.conversationRoute = .turns
                state.assistEnabled = name != "popover-chat-off"
                state.mode = name == "popover-chat-guide" ? .guide : .drive
                state.driveConsent = true
                state.showConversation = name == "popover-chat" || name == "popover-chat-on"
                state.voiceEngine = .studio
                state.studioChoice = StudioChoice(model: "mlx-audio", profile: "example")
                if name == "popover-chat-on" {
                    state.turns = VoiceConversation()
                    state.turns?.phase = .playback
                    state.turns?.canInterrupt = true
                    state.live = true
                    state.liveDetail = "正在朗读 · 可直接插话"
                    state.voiceHeard = "它今年几岁了？"
                    state.showAnswer("团子今年三岁。你刚才说，今天是它的生日。")
                }
            }
            if ["popover-conversation", "popover-handsfree", "popover-drive", "popover-typing", "popover-listening"].contains(name) {
                state.label = .idle
                state.tasks.removeAll()
                state.provider = "DeepSeek"
                state.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
                state.showConversation = ["popover-conversation", "popover-handsfree"].contains(name)
                if name == "popover-drive" { state.showDriveConsent = true }
                if name == "popover-typing" { state.draft = "帮我整理这周的会议纪要" }
                if name == "popover-listening" { state.listening = true }
                if name == "popover-handsfree" {
                    state.turns = VoiceConversation()
                    state.live = true
                    state.liveDetail = "正在听 · DeepSeek"
                    state.voiceHeard = "语音测试"
                    state.showAnswer("听得到，我收到了你的语音。")
                }
            }
            if name == "popover-review" {
                state.assistantName = "团子"
                state.label = .idle
                state.tasks = []
                state.brainReportsVoiceLocal = true
                state.voiceDraft = "团子，请把这一页整理成三条要点。"
            }
            if ["popover-expanded", "popover-answer", "popover-long"].contains(name) {
                state.label = .idle
                state.tasks.removeAll { $0.state == "active" }
                state.expandedPanel = name == "popover-expanded"
                if name != "popover-expanded" {
                    state.assistantName = name == "popover-long" ? "Cloudhop the sky jumper" : "团子"
                    state.showAnswer(name == "popover-long"
                        ? String(repeating: "按住快捷键和我说话，我也可以用你喜欢的声音读出答案。", count: 10)
                        : "已找到这周的三份会议纪要。要我按日期整理成一张表吗？")
                }
            }
            if name == "popover-idle" || name == "popover-empty" {
                state.provider = "DeepSeek"
                state.model = "deepseek-flash"
                state.keyIsSaved = { $0 == "DEEPSEEK_API_KEY" }
                state.label = .idle
                state.tasks.removeAll { name == "popover-empty" || $0.state == "active" }
            }
            if name == "popover-demo" {  // the Demo model with a Codex CLI signed in
                state.provider = "Demo"
                state.model = "demo"
                state.status = .off
                state.tasks = []
                state.chatgptSignIn = .chatgpt
                state.keyIsSaved = { _ in false }
            }
            let host = NSHostingView(rootView: PopoverView(state: state)
                .background(P.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.popover, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.popover, style: .continuous).strokeBorder(P.hairline, lineWidth: 0.5)))
            let size = host.fittingSize
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = host
        case "permissions", "permissions-ready":
            state.recordReadiness = { _ in }
            let granted = name == "permissions-ready"
            state.readPermissions = { .init(screenRecording: granted, accessibility: granted,
                                             microphone: granted ? .allowed : .notAsked) }
            w = AppWindows.make("permissions", state: state)
        case "settings":
            state.tasks = []
            state.label = .idle
            w = AppWindows.make(name, state: state)
        case "settings-dictation":
            state.tasks = []
            state.label = .idle
            state.voiceLanguage = "zh"
            state.speechModel = BrainLaunch.Voice.studioModel
            w = AppWindows.make("settings", state: state)
            w.contentViewController = NSHostingController(rootView: SettingsView(state: state, pane: .voice))
        case "settings-studio", "settings-voice":
            state.tasks = []
            state.label = .idle
            state.voiceEngine = name == "settings-studio" ? .studio : .system
            state.replyMode = .voice
            w = AppWindows.make("settings", state: state)
            w.contentViewController = NSHostingController(rootView: SettingsView(state: state, pane: .replies))
        case "voice-enroll":
            state.tasks = []
            w = NSWindow(contentViewController: NSHostingController(rootView: VoiceEnrollment(state: state, limit: 20)))
        case _ where name == "onboarding" || name.hasPrefix("onboarding-"):
            // onboarding (agent), onboarding-share, -permissions, -voice, -practice (old names still work)
            let step = OnboardingRender.step(named: String(name.dropFirst("onboarding".count).drop { $0 == "-" }))
            w = AppWindows.make("onboarding", state: state)
            w.contentViewController = NSHostingController(rootView: OnboardingView(state: state, flow: .walked(to: step)))
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        default:
            w = AppWindows.make(name, state: state)
        }
        // Render only our own view hierarchy. Never reads the desktop or asks for capture access.
        if let i = argv.firstIndex(of: "--output-png"), i + 1 < argv.count {
            keep.append(w)
            guard let view = w.contentView else { exit(2) }
            w.displayIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                view.layoutSubtreeIfNeeded()
                let bounds = view.bounds
                guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { exit(2) }
                view.cacheDisplay(in: bounds, to: rep)
                guard let data = rep.representation(using: .png, properties: [:]) else { exit(2) }
                do {
                    try data.write(to: URL(fileURLWithPath: argv[i + 1]), options: .atomic)
                    exit(0)
                } catch { print(error); exit(2) }
            }
            app.run()
            return
        }
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.center()
        w.orderFrontRegardless()
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let mainH = CGDisplayBounds(CGMainDisplayID()).height
            let f = w.frame
            let s = String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, mainH - f.maxY, f.width, f.height)
            // Window id for `screencapture -l` (captures only this window).
            if let i = argv.firstIndex(of: "--frame-file"), i + 1 < argv.count {
                try? String(w.windowNumber).write(toFile: argv[i + 1], atomically: true, encoding: .utf8)
            }
            print("window \(w.windowNumber) \(s)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(0) }
        app.run()
    }

    /// Sample tasks shaped like the design mock. Never saved to disk.
    static func sample() -> AppState {
        let s = AppState.shared
        s.keyIsSaved = { _ in true }  // the sample has a working model: no Keychain read, no offer
        s.chatgptSignIn = .missing  // and the Codex CLI is never run for a shot
        s.provider = "OpenAI"
        s.keyIsSaved = { $0 == "OPENAI_API_KEY" }
        s.brainSession = "example"
        s.status = .connected
        s.label = .waiting
        s.mode = .background
        let now = Date()
        func step(_ id: String, _ line: String, _ text: String, _ st: Step.Status, _ c: [Double], waited: Double? = nil) -> Step {
            var x = Step(id: id, line: line, text: text, status: st)
            if c.count == 6 { (x.see, x.send, x.think, x.act, x.app, x.check) = (c[0], c[1], c[2], c[3], c[4], c[5]) }
            x.waitedMs = waited
            return x
        }
        var current = TaskRecord(id: "9", run: "example/9", title: "在通讯录中查找 Jev", state: "active", started: now.addingTimeInterval(-6), mode: "background")
        current.steps = [
            step("c1", "say \"search for Jev\"", "收到查找联系人的指令", .done, [120, 60, 520, 40, 80, 80]),
            step("c2", "click 712 116", "点击搜索框", .done, [90, 40, 610, 60, 210, 130]),
            step("c3", "type \"Jev\"", "输入 Jev", .done, [80, 40, 430, 90, 120, 80]),
            step("c4", "click 852 116", "点击搜索", .waiting, []),
            step("c5", "done \"Check the results\"", "查看搜索结果", .todo, []),
        ]
        var t1 = TaskRecord(id: "8", title: "在通讯录中查找 Jev", state: "done", started: now.addingTimeInterval(-600), ended: now.addingTimeInterval(-591.6), mode: "background",
                            notes: ["已在通讯录中搜索 Jev，找到一位联系人 Jev Lindqvist。"])
        t1.steps = [
            step("a1", "click 712 116", "点击搜索框", .done, [90, 40, 610, 120, 180, 100]),
            step("a2", "type \"Jev\"", "填入联系人姓名", .done, [80, 40, 430, 90, 120, 80]),
            step("a3", "click 852 116", "点击搜索", .done, [90, 40, 410, 3260, 120, 100], waited: 3000),
            step("a4", "check \"Results for Jev\"", "确认有一条结果", .done, [60, 30, 300, 0, 0, 70]),
        ]
        var t2 = TaskRecord(id: "7", title: "打开备忘录", state: "done", started: now.addingTimeInterval(-7200), ended: now.addingTimeInterval(-7186), mode: "background")
        let t3 = TaskRecord(id: "6", title: "查找邮件里的电子发票", state: "done", started: now.addingTimeInterval(-14400), ended: now.addingTimeInterval(-14378), mode: "dry-run")
        let t4 = TaskRecord(id: "5", title: "安排周四下午三点的会议", state: "stopped", started: now.addingTimeInterval(-90000), ended: now.addingTimeInterval(-89991), mode: "background")
        t1.usage = PlannerUsage(route: "planner", turns: 2, input: 1378, output: 62)
        t2.usage = PlannerUsage(route: "instant", turns: 0, input: 0, output: 0)
        t2.ended = t2.started.addingTimeInterval(0.19)
        s.tasks = [current, t1, t2, t3, t4]
        return s
    }
}

struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
