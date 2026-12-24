import AppKit
import AVFoundation
import Combine
import SkydiveClient
import SkydiveCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    /// A UUID the app assigns when it first sees the task. Older history.json
    /// records kept the brain's task id here; they still load.
    var id: String
    /// "<brain session>/<task id>": the brain numbers tasks from 1 in every
    /// session, so the raw task id is not unique. Nil in older records.
    var run: String?
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var usage: PlannerUsage?
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }

    /// Session progress reports deliveries, never drawings or planned lines.
    /// An accepted event is not evidence of a changed button or a finished task.
    var controlProgress: String {
        guard let last = steps.last else { return "正在处理" }
        if last.status == .waiting { return "等待确认" }
        if last.status == .failed || !last.ok { return last.text }
        if mode == "guide" { return "正在指引" }
        if mode == "dry-run" || last.via == "dry-run" { return "正在预演" }
        let clicks = steps.reduce(0) { $0 + $1.deliveredClicks }
        if clicks > 0 { return "已点击 \(clicks) 次 · 正在查看新画面" }
        if last.via == "ax-press" { return "已触发控件 · 正在查看新画面" }
        if last.via == "pid-events" || last.via == "project-keys" || last.via == "hid-events" {
            switch CommandParser.parse(last.line)?.command {
            case .press?: return "已发送快捷键"
            case .move? where last.via == "hid-events": return "光标已移动"
            case .click?, .double?: return "已发送后台点击"
            default: return "已发送操作"
            }
        }
        if last.via == "overlay" { return "正在标注位置" }
        if last.via == "virtual" { return "正在后台定位" }
        return "正在查看画面"
    }
}

/// A request waiting for the brain. A string literal is a typed request.
struct PendingText: Equatable, ExpressibleByStringLiteral {
    var text: String
    var replay = false
    var editor: PendingEditor?
    init(text: String, replay: Bool = false, editor: PendingEditor? = nil) {
        self.text = text
        self.replay = replay
        self.editor = editor
    }
    init(stringLiteral value: String) { self.init(text: value) }
}

/// History bookkeeping: brain events land on the record of their own run.
enum TaskBook {
    static func run(session: String?, task: String) -> String { "\(session ?? "")/\(task)" }

    /// Applies a task update; a task first seen gets a new record (fresh
    /// UUID, start time and mode) even when an older run had the same task id.
    static func update(_ t: TaskUpdated, session: String?, mode: String, in tasks: inout [TaskRecord], now: Date = Date()) {
        let key = run(session: session, task: t.task_id)
        if let i = tasks.firstIndex(where: { $0.run == key }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let report = t.planner_usage { tasks[i].usage = report }
            else if t.state == "active" { tasks[i].usage = nil }
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? now }
        } else {
            let ended: Date? = t.state == "done" || t.state == "stopped" ? now : nil
            tasks.insert(TaskRecord(id: UUID().uuidString, run: key, title: t.title, state: t.state, started: now, ended: ended,
                                    mode: mode, notes: t.notes ?? [], usage: t.planner_usage), at: 0)
        }
        tasks = retainingHistory(tasks, session: session)
    }

    /// Keep the newest 200 finished records and this session's unfinished
    /// runs. An unfinished record of an earlier session (the app or the brain
    /// quit mid-task) never finishes, so it counts toward the 200 like a
    /// finished one instead of staying forever.
    static func retainingHistory(_ tasks: [TaskRecord], session: String?) -> [TaskRecord] {
        let prefix = run(session: session, task: "")
        var kept = 0
        return tasks.filter { task in
            if task.state == "active" || task.state == "queued", task.run?.hasPrefix(prefix) ?? false { return true }
            kept += 1
            return kept <= 200
        }
    }

    /// The active task of this session (never a stale record from history).
    static func activeIndex(session: String?, in tasks: [TaskRecord]) -> Int? {
        let prefix = run(session: session, task: "")
        return tasks.firstIndex { $0.state == "active" && ($0.run?.hasPrefix(prefix) ?? false) }
    }

    /// Records a finished command as a step of the active task, matching
    /// command ids within that record only.
    static func record(_ step: Step, session: String?, in tasks: inout [TaskRecord]) {
        guard let i = activeIndex(session: session, in: tasks) else { return }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == step.id }) { tasks[i].steps[j] = step } else { tasks[i].steps.append(step) }
    }

    /// The step a clock report belongs to: command ids restart with each
    /// brain session, so only this session's records are searched.
    static func stepIndex(cmd: String, session: String?, in tasks: [TaskRecord]) -> (Int, Int)? {
        let prefix = run(session: session, task: "")
        for i in tasks.indices where tasks[i].run?.hasPrefix(prefix) ?? false {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == cmd }) { return (i, j) }
        }
        return nil
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// The brain uses Listening between tasks even when the client microphone is closed.
struct MenuBarActivity {
    let label: BuddyState
    let microphoneOpen: Bool

    var displayLabel: BuddyState {
        guard label == .idle || label == .listening else { return label }
        return microphoneOpen ? .listening : .idle
    }

    var isActive: Bool {
        microphoneOpen || label == .thinking || label == .working || label == .waiting
    }
}

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    /// Where settings persist. `--self-test` swaps in a throwaway suite before
    /// `shared` is first touched, so a test never changes the user's settings.
    /// Only the app's entry points set it. Tests pass their own store to
    /// `init(store:)` instead: tests run in parallel, and one that swapped this
    /// global changed the settings another test's AppState read.
    static var store = UserDefaults.standard
    /// Where task memory lives; `--self-test` points it at its own folder.
    static var memoryDirectory = MemoryStore.defaultDirectory
    static let shared = AppState(memory: MemoryStore(directory: memoryDirectory))

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, let active = session {
                active.close()
                session = nil
                status = .off
                cancelFirstLook("Stopped: the mode changed.")
                // Live sends no request that would reconnect: without a new
                // session its open mic would stream to nothing.
                if live { connect() }
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String {
        didSet {
            defaults.set(provider, forKey: "provider")
            if !pickingFirstModel { providerPickedForMe = false }  // the user chose: never picked again
        }
    }
    @Published var model: String {
        didSet {
            defaults.set(model, forKey: "model")
            if !pickingFirstModel { providerPickedForMe = false }  // a typed model is kept at the next launch too
        }
    }
    /// The provider came from `ModelChoice.firstWorking`, not from the user,
    /// so a better one found later (a Codex sign-in, a pulled Ollama model)
    /// may replace it. Any choice the user makes clears it.
    var providerPickedForMe: Bool {
        get { defaults.object(forKey: "providerPickedForMe") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "providerPickedForMe") }
    }
    var pickingFirstModel = false
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Cloudhop asks only before quitting an app or closing a window
    /// or tab. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    @Published var countdown: Int {
        didSet {
            let clamped = min(10, max(1, countdown))
            if clamped != countdown {
                countdown = clamped
                return
            }
            defaults.set(countdown, forKey: "countdown")
            session?.confirmCountdown = Double(countdown)
        }
    }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    @Published var compactPrompts: Bool {
        didSet {
            defaults.set(compactPrompts, forKey: "compactPrompts")
            if compactPrompts != oldValue { brainSettingsChanged() }
        }
    }
    @Published var fineTargets: Bool {
        didSet {
            defaults.set(fineTargets, forKey: "fineTargets")
            captureChanged(fineTargets != oldValue)
        }
    }
    static func imageProfile(fine: Bool) -> (edge: Int, quality: Double) {
        fine ? (1920, 0.88) : (1280, 0.80)
    }
    @Published var speed: Double {
        didSet {
            defaults.set(speed, forKey: "speed")
            captureChanged(Self.captureFPS(speed) != Self.captureFPS(oldValue))
        }
    }
    static func captureFPS(_ preference: Double) -> Double {
        preference < 0.25 ? 2 : preference > 0.75 ? 8 : 4
    }
    @Published var letModelSeeSkydive: Bool {
        didSet {
            defaults.set(letModelSeeSkydive, forKey: "seeSkydive")
            captureChanged(oldValue != letModelSeeSkydive)
        }
    }
    /// Settings > Privacy: black out password manager windows in every frame (on by default).
    @Published var hidePasswordManagers: Bool {
        didSet {
            defaults.set(hidePasswordManagers, forKey: "hidePasswordManagers")
            captureChanged(oldValue != hidePasswordManagers)
        }
    }
    /// Drawings (Settings > General): the model may draw on screen, sees its
    /// own drawings in the frames (on by default, so it can check them), and
    /// the companion glides at this speed.
    @Published var drawingOn: Bool {
        didSet { defaults.set(drawingOn, forKey: "drawingOn"); overlay.drawing.store.setPaused(!drawingOn) }
    }
    @Published var drawingsVisible: Bool {
        didSet {
            defaults.set(drawingsVisible, forKey: "drawingsVisible")
            overlay.drawing.setVisibleToModel(drawingsVisible)
            captureChanged(oldValue != drawingsVisible)
        }
    }
    @Published var cursorSpeed: Theme.Buddy.Speed {
        didSet { defaults.set(cursorSpeed.rawValue, forKey: "cursorSpeed"); Theme.Buddy.speed = cursorSpeed }
    }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Cloudhop
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Live was asked for, but its company is not accepted yet: the
    /// disclosure names it, and accepting turns Live on.
    @Published var wantsLive = false
    /// Who receives data right now (with the Live model while Live is on or asked for).
    var shownRecipients: [String] { recipients(includeLive: cloudLive || wantsLive) }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// Settings > Startup: check GitHub for a signed newer release once a day.
    /// Off by default: until it is on, or the user clicks "Check for Updates...",
    /// Cloudhop makes no update request. It only tells; it never downloads by itself.
    @Published var updateDaily: Bool { didSet { defaults.set(updateDaily, forKey: "updateDailyCheck") } }
    /// Set by the update controller: one line in the popover when the daily check found a release.
    @Published var updateNote: String?
    /// Told after each brain start (updates: two failures in a row offer the previous version).
    var brainHealth: (Bool) -> Void = { _ in }
    /// The popover's "Download…" on the update note (set by the app delegate).
    var openUpdate: () -> Void = {}
    /// "Voice stays on this Mac": speech-to-text on a local Whisper server (README: Voice that stays on your Mac).
    @Published var voiceLocal: Bool { didSet { defaults.set(voiceLocal, forKey: "voiceLocal") } }
    /// Spoken language, ISO 639-1 ("" = detect).
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceEngine: SpeechSettings.Engine { didSet { defaults.set(voiceEngine.rawValue, forKey: "voiceEngine"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }

    @Published var voiceQuestionsOnly: Bool {
        didSet { defaults.set(voiceQuestionsOnly, forKey: "voiceQuestionsOnly") }
    }
    @Published var studioChoice: StudioChoice {
        didSet {
            guard oldValue != studioChoice else { return }
            defaults.set(studioChoice.port, forKey: "studioPort")
            defaults.set(studioChoice.model, forKey: "studioModel")
            defaults.set(studioChoice.profile, forKey: "studioProfile")
            defaults.set(studioChoice.preset, forKey: "studioPreset")
            if voiceEngine == .studio { speechChanged() }
            if oldValue.port != studioChoice.port && speechModel == BrainLaunch.Voice.studioModel {
                brainSettingsChanged()
            }
        }
    }
    @Published var assistantName: String
    @Published var panelAppearance: PanelAppearance {
        didSet { defaults.set(panelAppearance.rawValue, forKey: "panelAppearance") }
    }
    @Published var panelOpacity: Double {
        didSet { defaults.set(Self.validOpacity(panelOpacity), forKey: "panelOpacity") }
    }
    @Published var expandedPanel = false
    @Published var contextualEditor: ProjectEditor?
    @Published var editingVoiceSample = false
    @Published var speechNote: String?
    @Published var permissionProblem: InputReadiness.Problem?
    @Published private(set) var screenHold: SecureFieldMask.Hold?
    var visibleScreenHold: SecureFieldMask.Hold? {
        guard status == .connected, let screenHold else { return nil }
        if screenHold == .noAccess {
            if permissionProblem != nil { return nil }
            if permissionSnapshot?.accessibility == true { return .focusedUnknown }
        }
        return screenHold
    }
    @Published private(set) var permissionSnapshot: InputReadiness.Permissions?
    private var blockedInput: InputReadiness.Input?
    private var desktopGrantChanged = false
    var openPermissionCheck: () -> Void = {}
    var testVoice: SpeechEngine?
    var liveInterrupted = false

    /// Opens onboarding again (Settings > General). Set by the app delegate.
    var runOnboarding: () -> Void = {}

    /// Shortcuts, microphone and memory (one JSON value in UserDefaults).
    @Published var companion: CompanionSettings {
        didSet {
            companion.save(to: defaults)
            if companion.talk != oldValue.talk || companion.stop != oldValue.stop || companion.open != oldValue.open {
                shortcutsChanged?()
            }
            if companion.memoryEnabled != oldValue.memoryEnabled {
                if !companion.memoryEnabled && session?.supportsAssist == true {
                    resetChatRequest()
                    configureAssist(clear: true)
                } else { sendMemory() }
            }
        }
    }
    /// Set by the app delegate: re-register the global shortcuts.
    var shortcutsChanged: (() -> Void)?
    /// A shortcut another app or macOS already holds, in plain words.
    @Published var shortcutNote: String?
    /// Why the open shortcut does not work on this Mac (set when shortcuts
    /// are registered); nil when it works. Settings and onboarding show it.
    @Published var openShortcutNote: String?
    /// The open shortcut, only when it works on this Mac.
    var workingOpenShortcut: Shortcut? { openShortcutNote == nil ? companion.open : nil }
    /// Set on the launch where a saved ⌃Space was changed to ⌃⇧Space.
    @Published var talkMovedNote: String?
    /// The latest answer Cloudhop gave in words (Copy / Insert).
    @Published var answer: String?
    @Published var answerNote: String?
    /// The card holds what went wrong (an error, a lost connection), not an
    /// answer: it says so and offers no Insert.
    @Published var answerIsProblem = false
    /// Tries the brain again by itself after the connection drops.
    let reconnectPolicy = ReconnectPolicy()
    /// The try in progress after a drop; 0 when connected or not recovering.
    private(set) var reconnectAttempt = 0
    private var interruptedDesktopTask = false
    private var reconnectError: String?
    private var inputPeak: Double = 0
    @Published private(set) var inputLevel: Double = 0
    private var lastLevelUpdate: TimeInterval = 0

    var noTranscriptHint: String {
        if inputPeak < 0.05 {
            return "没有检测到清晰的声音。请在「设置 → 听写」选择麦克风，确认音量条有变化。"
        }
        return "收到了声音，未识别出文字。请说完整一句，或在「设置 → 听写」指定识别语言。"
    }

    func clearPreviousError() {
        guard answerIsProblem else { return }
        answer = nil
        answerNote = nil
        answerIsProblem = false
    }

    private var reconnectWork: DispatchWorkItem?
    let memory: MemoryStore
    let loginItem: LaunchAtLogin
    let microphones: AudioInputListing
    var pasteboard: PasteboardWriting = SystemPasteboard()

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var instantOnly: Bool { didSet { defaults.set(instantOnly, forKey: "instantOnly"); assistChanged() } }
    @Published var assistEnabled = false {
        didSet { defaults.set(assistEnabled, forKey: "assistEnabled"); assistChanged() }
    }
    @Published var allowInterruption = true { didSet { defaults.set(allowInterruption, forKey: "allowInterruption") } }
    @Published var chatBusy = false
    @Published var chatPreview = ""
    var pendingChatText: String?
    enum RestrictedDraft {
        case keyboard(String)
        case dictation(String)
    }
    var lastRestrictedDraft: RestrictedDraft?
    @Published var voiceDraft: String?
    var openVoiceReview: () -> Void = {}
    @Published var reviewStudioVoice: Bool {
        didSet {
            guard reviewStudioVoice != oldValue else { return }
            defaults.set(reviewStudioVoice, forKey: "reviewStudioVoice")
            if speechModel == BrainLaunch.Voice.studioModel && session != nil { connect() }
        }
    }
    var wantsVoiceReview: Bool { speechModel == BrainLaunch.Voice.studioModel && reviewStudioVoice }
    @Published var listening = false
    @Published var live = false
    @Published var liveDetail: String?
    @Published var conversationRoute: ConversationRoute = .turns {
        didSet { defaults.set(conversationRoute.rawValue, forKey: "conversationRoute") }
    }
    @Published var conversationProblem: String?
    @Published var turnsPending = false
    @Published var voiceHeard: String?
    @Published var showConversation = false
    @Published var showDriveConsent = false
    var pendingConversationID = UUID()
    var turns: VoiceConversation?
    var hideForDrive: () -> Void = {}
    /// The model that transcribes on this Mac (LocalSpeechModel id); "" = in the cloud.
    @Published var speechModel: String {
        didSet {
            guard speechModel != oldValue else { return }
            defaults.set(speechModel, forKey: "speechModel")
            if !speechModel.isEmpty && live { endLive(notify: true) }
            brainSettingsChanged()
        }
    }
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// "Use my ChatGPT plan": is the user's Codex CLI there and signed in (category only).
    @Published var chatgptSignIn: ChatGPTPlan.SignIn = .unchecked
    /// Onboarding's "Signed in on this Mac": each agent CLI's own status check (category only).
    @Published var agentAccounts: [AgentCLI: AgentAccount] = [:]
    /// The onboarding page a first run left off on (`OnboardingStep.key`), so a
    /// relaunch (macOS asks to quit and reopen after Screen Recording) resumes there.
    var onboardingResumeStep: String? {
        get { defaults.string(forKey: "onboardingStep") }
        set { defaults.set(newValue, forKey: "onboardingStep") }
    }
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle
    /// The first look (onboarding's agent page): running now. While it is,
    /// sessions capture nothing and the brain runs the Demo model with no key.
    var firstLook = false
    /// What the first look did, for the agent page.
    @Published var firstLookState: DemoState = .idle
    /// Milliseconds from the button to the task's end, shown on the agent page.
    @Published var firstLookMS: Int?
    var firstLookTaskID: String?
    var firstLookStarted: TimeInterval?

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults: UserDefaults
    let overlay = OverlayController()
    let brain = BrainProcess()
    /// Keychain read for the brain we start; `--self-test` reads nothing.
    var brainKeys: ([String]) -> [String: String] = { KeychainStore.keys(for: $0) }
    /// The account names saved in the Keychain (no values); `--self-test` lists none.
    var savedKeyAccounts: () -> [String] = { KeychainStore.accounts() }
    /// Is a key saved for this account (existence only); `--shot` answers without the Keychain.
    var keyIsSaved: (String) -> Bool = { AppState.keyPresence.has($0) }
    /// Remembered for a few seconds: the popover's model card asks on every redraw.
    static let keyPresence = KeyPresence(lookup: { KeychainStore.has(account: $0) })
    /// This app's own grants, read without prompting; replaced in tests.
    var readPermissions: () -> InputReadiness.Permissions = { PermissionsModel.current }
    /// Models Ollama has pulled on this Mac (loopback only, no proxy); replaced in tests.
    lazy var listOllamaModels: (@escaping ([String]) -> Void) -> Void = { [unowned self] done in
        AppState.pulledOllamaModels(baseURL: self.localBaseURL, done: done)
    }
    /// `codex login status` into `chatgptSignIn`; replaced in tests (no process runs).
    lazy var checkCodexSignIn: (@escaping () -> Void) -> Void = { [unowned self] done in
        self.checkChatGPTPlan(then: done)
    }
    /// "Sign in with ChatGPT": where `codex login` stands.
    @Published var chatgptSigningIn: ChatGPTPlan.SignInProgress = .idle
    var cancelChatGPTSignIn: (() -> Void)?
    /// Runs `codex login`; replaced in tests (no process, no browser). Calls
    /// `page` with a sign-in link it printed and `done(exit code, timed out)`
    /// on the main queue; returns a cancel action.
    lazy var runCodexLogin: (CodexLaunch, @escaping (URL) -> Void, @escaping (Int32?, Bool) -> Void) -> () -> Void
        = { launch, page, done in AppState.codexLogin(launch, page: page, done: done) }
    /// Where `codex` is and what it runs with; nil when it is not installed. Replaced in tests.
    lazy var findCodex: () -> CodexLaunch? = { AppState.codexLaunch() }
    /// Restart our brain so its Codex app-server reads a new sign-in; replaced in tests.
    lazy var restartBrainForNewSignIn: () -> Void = { [unowned self] in
        DispatchQueue.global().async { [self] in
            brain.stop()
            DispatchQueue.main.async { self.connect() }  // connect() still waits for the disclosure
        }
    }
    /// Only the real app delegate installs a disk writer. A test process, render
    /// or self-test must never report its own TCC grants as those of Cloudhop.
    var recordReadiness: (InputReadiness.Status) -> Void = { _ in }
    /// `--self-test` sessions: no screen capture (plain gray frames instead),
    /// no input tap, no Drop flight and no voice, so its dry run asks for no
    /// permission, records nothing, draws nothing on screen and stays silent.
    var quietSessions = false
    var pendingText: [PendingText] = []
    var forcedMode: InputMode?
    var session: ClientSession? {
        didSet { if oldValue !== session, screenHold != nil { screenHold = nil } }
    }
    let mic: any MicrophoneStreaming
    var audioSeq: UInt32 = 0
    /// Monotonic clock for the microphone arrival watchdog; replaced in tests.
    var audioClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Runs repeated audio arrival checks while capture is active; returns a
    /// cancel function. Replaced in tests so no timer runs.
    var startAudioWatch: (@escaping () -> Void) -> () -> Void = { tick in
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in tick() }
        return { timer.invalidate() }
    }
    private var audioWatch = MicrophoneAudioWatch()
    private let audioWatchLock = NSLock()
    private var stopAudioWatch: (() -> Void)?
    private var audioGeneration = 0
    private var audioWarningShowing = false
    static let noAudioWarning = "No microphone audio"
    var confirmStarted: [String: Date] = [:]
    /// The brain session task and command ids belong to (set on connect).
    var brainSession: String?

    /// `store`: where settings persist (default: `AppState.store`, read once here).
    init(store: UserDefaults = AppState.store, memory: MemoryStore = MemoryStore(),
         loginItem: LaunchAtLogin = LaunchAtLogin(), microphones: AudioInputListing = CoreAudioInputs(),
         mic: any MicrophoneStreaming = MicStreamer()) {
        self.defaults = store
        self.memory = memory
        self.loginItem = loginItem
        self.microphones = microphones
        self.mic = mic
        let d = store
        // Not ⌃Space on a Mac where macOS switches the input source on it: the
        // default, and a saved ⌃Space once (the popover says so). Sample and
        // self-test settings keep the plain default.
        var talkMoved = false
        if d === UserDefaults.standard {
            let loaded = CompanionSettings.load(from: d, symbolicHotKeys: AppState.symbolicHotKeys,
                                                keyboardSources: AppState.keyboardSources)
            companion = loaded.settings
            talkMoved = loaded.moved
        } else {
            companion = CompanionSettings.load(from: d)
        }
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .background
        brainURL = d.string(forKey: "brainURL") ?? Cloudhop.defaultBrainURL
        if let saved = d.string(forKey: "provider") {
            provider = saved
            model = d.string(forKey: "model") ?? BrainLaunch.provider(named: saved).defaultModel
        } else if Self.existingInstall(d) {
            // An install from before the first-model pick saved the provider
            // only when it changed: its implicit choice was OpenAI. Keep it
            // (and save it), so the consent it gave names the same company.
            let kept = d.string(forKey: "model") ?? "gpt-6-luna"
            provider = "OpenAI"
            model = kept
            d.set("OpenAI", forKey: "provider")
            d.set(kept, forKey: "model")
        } else {
            // Never chosen: the first model that works with what is already on
            // this Mac (saved keys now; the Codex and Ollama checks refine it
            // in pickFirstModel). Nothing is sent before the disclosure names
            // this provider's company.
            let first = ModelChoice.firstWorking(keySaved: { AppState.keyPresence.has($0) }, chatgpt: .unchecked,
                                                 ollamaModels: [])
            provider = first.provider
            model = first.model
            // didSet does not run in init: save the pick, or the next launch
            // would see an existing install and fall back to OpenAI.
            d.set(first.provider, forKey: "provider")
            d.set(first.model, forKey: "model")
            d.set(true, forKey: "providerPickedForMe")
        }
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        let storedCountdown = d.object(forKey: "countdown") as? Int ?? 3
        countdown = min(10, max(1, storedCountdown))
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        instantOnly = d.bool(forKey: "instantOnly")
        assistEnabled = d.object(forKey: "assistEnabled") as? Bool ?? d.bool(forKey: "chatDefaultOffered")
        allowInterruption = d.object(forKey: "allowInterruption") as? Bool ?? true
        compactPrompts = d.object(forKey: "compactPrompts") as? Bool ?? true
        fineTargets = d.bool(forKey: "fineTargets")
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeSkydive = d.bool(forKey: "seeSkydive")
        hidePasswordManagers = d.object(forKey: "hidePasswordManagers") as? Bool ?? true
        drawingOn = d.object(forKey: "drawingOn") as? Bool ?? true
        drawingsVisible = d.object(forKey: "drawingsVisible") as? Bool ?? true
        cursorSpeed = Theme.Buddy.Speed(rawValue: d.string(forKey: "cursorSpeed") ?? "") ?? .normal
        onboarded = d.bool(forKey: "onboarded")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        reviewStudioVoice = d.object(forKey: "reviewStudioVoice") as? Bool ?? true
        let stt = d.string(forKey: "speechModel")
        speechModel = stt == BrainLaunch.Voice.studioModel ? BrainLaunch.Voice.studioModel : LocalSpeechModel.named(stt)?.id ?? ""
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        conversationRoute = ConversationRoute(rawValue: d.string(forKey: "conversationRoute") ?? "")
            ?? (d.string(forKey: "liveProvider") == nil ? .turns
                : (LiveProviders.forApp(d.string(forKey: "liveProvider")).lowercased().contains("openai")
                    || d.string(forKey: "liveProvider")?.hasPrefix("realtime:") == true ? .openAI : .gemini))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        updateDaily = d.bool(forKey: "updateDailyCheck")  // off unless turned on
        voiceLocal = d.bool(forKey: "voiceLocal")
        voiceLanguage = d.string(forKey: "voiceLanguage") ?? ""
        // Answers are written on screen; speaking them is opt-in (off until turned on).
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? false
        voiceEngine = SpeechSettings.Engine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system  // cloud is opt-in
        voiceName = d.string(forKey: "voiceName") ?? ""
        assistantName = AssistantIdentity.valid(d.string(forKey: "assistantName") ?? "") ?? AssistantIdentity.initial
        panelAppearance = PanelAppearance(rawValue: d.string(forKey: "panelAppearance") ?? "") ?? .ice
        panelOpacity = Self.validOpacity(d.object(forKey: "panelOpacity") as? Double ?? 1)
        voiceQuestionsOnly = d.bool(forKey: "voiceQuestionsOnly")
        studioChoice = StudioChoice(port: d.object(forKey: "studioPort") as? Int ?? 3900,
                                    model: d.string(forKey: "studioModel") ?? "",
                                    profile: d.string(forKey: "studioProfile") ?? "",
                                    preset: d.string(forKey: "studioPreset") ?? "")
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        tasks = HistoryStore.load()
        // Before the set existed a plain flag was stored. An old `true`
        // counts as accepted for the current recipients (Live off): turning
        // Live on, or a new company, asks again.
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients(includeLive: false) })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
        if talkMoved { talkMovedNote = SystemShortcuts.movedNote() }
        Theme.Buddy.speed = cursorSpeed  // didSet does not run in init
        overlay.drawing.setVisibleToModel(drawingsVisible)
        if !drawingOn { overlay.drawing.store.setPaused(true) }
    }

    /// macOS's own shortcut table and enabled keyboards (read-only preferences).
    static var symbolicHotKeys: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
    static var keyboardSources: Int {
        SystemShortcuts.keyboardSources(
            UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }

    var providerSpec: String { BrainLaunch.spec(provider: provider, model: model) }

    /// Voice flags for the brain we start (a brain someone else runs keeps its own).
    /// The voice is set to stay on this Mac: the Whisper server or a speech
    /// model downloaded in Settings > Voice. Live, which streams the mic, stays off.
    var voiceKeptLocal: Bool { voiceLocal || !speechModel.isEmpty }
    var brainArguments: [String] {
        BrainLaunch.Voice(local: voiceLocal, language: voiceLanguage, model: speechModel, studioPort: studioChoice.port).serveArguments
            + ["--prompt-mode", compactPrompts ? "compact" : "full"]
    }

    /// What the connected brain says about its speech-to-text
    /// (`session.created.voice_local`); nil before it says so or for an older brain.
    @Published var brainReportsVoiceLocal: Bool?
    /// The planner, safety check and speech-to-text the connected brain
    /// reported (`session.created`; speech-to-text only when it leaves the
    /// Mac). A brain the app did not start can use other companies than the
    /// settings say, so the disclosure names these too (public #1250).
    @Published var brainReportsSpecs: [String] = []

    /// True only when the connected brain reported that the voice stays on
    /// this Mac: what the disclosure says, and what drops the Live model's
    /// company from the recipients. The setting alone never counts.
    var voiceStaysLocal: Bool { BrainLaunch.Voice.staysLocal(brainReported: brainReportsVoiceLocal) }

    /// "Voice stays on this Mac" turned on or off: Live streams the microphone
    /// to its model, so turning it on ends Live; then restart our brain.
    func setVoiceLocal(_ on: Bool) {
        voiceLocal = on
        if on && live { endLive(notify: true) }
        brainSettingsChanged()
    }

    // MARK: - What leaves the Mac

    /// Who receives data: the model's company, the Live model's (only while
    /// Live is on), OpenAI when its key is saved (speech-to-text and the
    /// safety check), and whoever the connected brain reported it uses.
    func recipients(includeLive: Bool) -> [String] {
        Disclosure.recipients(provider: provider, model: model, liveProvider: includeLive ? LiveProviders.forApp(liveProvider) : nil,
                              openAIKey: KeychainStore.has(account: "OPENAI_API_KEY"), localBaseURL: localBaseURL,
                              voiceLocal: voiceStaysLocal, decider: deciderSpec,
                              brainSpecs: brainReportsSpecs,
                              baseURL: { self.brainBaseURL(vendor: $0) })
    }

    /// Where the Local (Ollama) model runs, as the brain will read it.
    var localBaseURL: String? { brainBaseURL(vendor: "ollama") }

    /// What the connected brain says its safety checker is
    /// (`session.created.decider`); nil before it says so.
    @Published var brainReportsDecider: String?

    /// The safety checker: what the connected brain reported, else what the
    /// brain the app starts will read (environment, then its config file).
    var deciderSpec: String? {
        if let reported = brainReportsDecider { return reported }
        return Disclosure.deciderSpec(env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    var brainConfigText: String? {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/skydive/config.toml")
        return try? String(contentsOf: config, encoding: .utf8)
    }

    /// A vendor's custom base URL as the brain will read it (environment, then
    /// its config file); nil for the company's own API. The onboarding key
    /// check sends the key there, as the brain will.
    func brainBaseURL(vendor: String) -> String? {
        Disclosure.baseURL(vendor: vendor, env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    /// Who receives per-app notes (the planner only), named like the disclosure.
    var notesRecipient: String? {
        Disclosure.notesRecipient(provider: provider, model: model,
                                  localBaseURL: brainBaseURL(vendor: BrainLaunch.provider(named: provider).vendor))
    }

    var disclosureText: String {
        Disclosure.firstRun(recipients: shownRecipients, voiceLocal: voiceStaysLocal, memoryOn: companion.memoryEnabled)
    }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }

    var menuBarActivity: MenuBarActivity {
        MenuBarActivity(label: status == .connected ? label : .idle, microphoneOpen: listening || live)
    }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: cloudLive),
                             active: menuBarActivity.isActive, voiceLocal: voiceStaysLocal)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Cloudhop.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        let liveWanted = wantsLive
        consent.accept(shownRecipients)
        needsDisclosure = false
        wantsLive = false
        if liveWanted {
            setLive(true)  // connects too when needed
        } else if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: cloudLive),
                                active: menuBarActivity.isActive)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { keyIsSaved($0) } ?? false)
    }

    /// Checks this app's own permissions for a request, records what it found
    /// for `skydive-client doctor`, and returns the problem that stops the request.
    /// `--self-test` sessions use gray frames and ask for nothing, so nothing stops them.
    func checkReadiness(for input: InputReadiness.Input) -> InputReadiness.Problem? {
        let permissions = currentPermissions()
        recordStatus(permissions)
        return updatePermissionIssue(for: input, using: permissions)
    }

    /// Recheck the app's own grants after returning from System Settings.
    /// Never replay a blocked request, start the microphone or change modes.
    func refreshPermissionState(force: Bool = false) {
        let now = currentPermissions()
        guard force || now != permissionSnapshot else { return }
        recordStatus(now)
        if let input = blockedInput { _ = updatePermissionIssue(for: input, using: now) }
    }

    private func updatePermissionIssue(for input: InputReadiness.Input,
                                       using permissions: InputReadiness.Permissions) -> InputReadiness.Problem? {
        let issue = quietSessions ? nil : InputReadiness.blocking(permissions, for: input)
        blockedInput = issue == nil ? nil : input
        guard permissionProblem != issue else { return issue }
        if let old = permissionProblem {
            if answerIsProblem && answer == old.full {
                answer = issue?.full
                answerIsProblem = issue != nil
            }
            if conversationProblem == permissionHint(old) {
                conversationProblem = issue.map { permissionHint($0) }
            }
        }
        permissionProblem = issue
        return issue
    }

    /// Only a user leaving the permission check may resume a previously idle connection.
    /// Never discard a voice draft or allow a pending request to run on a new connection.
    var shouldReconnectAfterPermissionCheck: Bool {
        guard onboarded, !quietSessions, !firstLook, current == nil, !editingVoiceSample, !listening,
              !live, !turnsPending, voiceDraft == nil, pendingText.isEmpty, status != .connecting,
              let grants = permissionSnapshot, grants.screenRecordingWorks, grants.accessibility else { return false }
        return status == .off || status == .unreachable("Drive requires Input Monitoring") || desktopGrantChanged
    }

    func finishPermissionCheck() {
        refreshPermissionState(force: true)
        if shouldReconnectAfterPermissionCheck { connect() }
    }

    /// The grants macOS reports, plus whether this session's capture just
    /// delivered a real frame: the Screen Recording preflight can say no
    /// while capture works, and a frame is the better evidence.
    func currentPermissions(now: Date = Date()) -> InputReadiness.Permissions {
        var p = readPermissions()
        p.screenFramesSeen = InputReadiness.framesSeen(lastFrame: session?.lastScreenFrameAt, now: now)
        return p
    }

    /// Writes the status file `skydive-client doctor` reads (no keys, no text).
    func recordStatus(_ permissions: InputReadiness.Permissions? = nil) {
        let checked = permissions ?? currentPermissions()
        if let before = permissionSnapshot, (!before.screenRecordingWorks || !before.accessibility),
           checked.screenRecordingWorks && checked.accessibility {
            // A connected session may still have a failed screen stream or a missing stop-key tap.
            desktopGrantChanged = true
        }
        if permissionSnapshot != checked { permissionSnapshot = checked }
        let account = BrainLaunch.provider(named: provider).keyAccount
        let key = account.map { keyIsSaved($0) ? "saved" : "missing" } ?? "not-needed"
        recordReadiness(InputReadiness.Status(checkedAt: Date(), appPath: Bundle.main.bundlePath,
                                              permissions: checked, provider: provider,
                                              modelKey: key, talkShortcutProblem: shortcutNote))
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(p.name) needs a key. Paste it in Settings > Models."
    }

    var current: TaskRecord? {
        TaskBook.activeIndex(session: brainSession, in: tasks).map { tasks[$0] }
    }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    var localServicePort: Int? {
        guard let u = BrainLaunch.sessionURL(brainURL), u.scheme == "ws", u.path == "/v1/session",
              u.user == nil, u.password == nil, u.query == nil, u.port != nil else { return nil }
        return BrainLaunch.localEndpoint(u.absoluteString)?.port
    }

    var canRestoreLocalService: Bool {
        guard !autoStartBrain, localServicePort != nil, canChangeRoute else { return false }
        if case .unreachable = status { return true }
        return status == .off
    }

    /// A manual endpoint is an explicit choice. Only switch back to the
    /// bundled service after a click. Never replay a failed task or start a mic.
    func selectLocalStartup(_ enabled: Bool) {
        guard enabled != autoStartBrain, canChangeRoute, localServicePort != nil else { return }
        connectionAttempt = UUID()
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectAttempt = 0
        autoStartBrain = enabled
        session?.close()
        session = nil
        brainReportsSpecs = []
        brainReportsDecider = nil
        brainReportsVoiceLocal = nil
        resetChatRequest()
        status = .off
        if enabled {
            brainNote = nil
            connect()
        } else {
            if brainIsRunning() { stopOwnBrain() }
            brainNote = "已切换到手动连接。请先启动自己的服务，再点「连接」。"
        }
    }

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        if listening { cancelListening() }
        if turns != nil { endLive(notify: false) }
        voiceDraft = nil
        lastRestrictedDraft = nil
        reconnectWork?.cancel()  // a connect now replaces a scheduled retry
        reconnectWork = nil
        let attempt = UUID()
        connectionAttempt = attempt
        session?.close()
        session = nil
        brainReportsVoiceLocal = nil  // the next brain says for itself
        brainReportsSpecs = []
        brainReportsDecider = nil
        // Nothing is captured or sent before the user accepted the disclosure.
        // The first look is the one exception: it captures nothing, its brain
        // runs the Demo model with no keys on this Mac (OnboardingFlow.firstLookAllowed).
        guard disclosureAccepted || firstLook else {
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard let url = BrainLaunch.sessionURL(brainURL) else {
            let why = "Enter a valid ws:// or wss:// address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            endLiveWithoutSession()
            return
        }
        if firstLook, !OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: url.absoluteString,
                                                       sessionOpen: false) {
            status = .off
            failPending("The first look needs Cloudhop to start its own brain on this Mac (Settings > Brain).")
            return
        }
        status = .connecting
        guard autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = "正在连接指定的服务…"
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "正在启动本机服务…"
        ensureBrain(url.absoluteString) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            if case .failed = outcome { self.brainHealth(false) } else if outcome == .started { self.brainHealth(true) }
            switch outcome {
            case .started:
                self.brainNote = self.brain.movedNote  // nil unless another program held the port
                self.openSession(at: url)
            case .alreadyRunning where !self.brain.running:
                // Something this app did not start holds the brain's port: it
                // could be another user's process or a sandboxed app, so it
                // gets no session. A brain the user runs
                // on purpose works with "Start the brain automatically" off.
                let why = BrainLaunch.foreignListenerNote(url: url.absoluteString)
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
            case .alreadyRunning:
                self.brainNote = nil
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
                if self.reconnectAttempt > 0 { self.recover(after: why) }  // a retry that failed: the next one
            }
        }
    }

    /// A native Keychain dialog may be waiting behind the command box.
    /// Never suggest that a model request has started during this read.
    private func keyReadProgress(_ attempt: UUID, waiting: Bool) {
        guard connectionAttempt == attempt, status == .connecting else { return }
        let message = "正在读取钥匙串。若 macOS 弹出提示，请核对请求方为 Cloudhop 后选择「允许」。"
        if waiting {
            brainNote = message
        } else if brainNote == message {
            brainNote = "正在启动本机服务…"
        }
    }

    /// Starts the brain we own (or finds one running), then calls `done` on
    /// the main queue; replaced in tests so no real brain starts.
    lazy var ensureBrain: (String, @escaping (BrainProcess.Outcome) -> Void) -> Void = { [unowned self] url, done in
        let accounts = self.brainAccounts
        let read = self.brainKeys
        let attempt = self.connectionAttempt
        self.brain.ensure(brainURL: url, providerSpec: self.brainProviderSpec, arguments: self.brainArguments, requireOwned: true,
                          keys: { [weak self] in
                              guard !accounts.isEmpty else { return [:] }
                              let notice = DispatchWorkItem { [weak self] in self?.keyReadProgress(attempt, waiting: true) }
                              DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: notice)
                              defer {
                                  notice.cancel()
                                  DispatchQueue.main.async { [weak self] in self?.keyReadProgress(attempt, waiting: false) }
                              }
                              return read(accounts)
                          }, done: done)
    }

    /// No session can open (the brain did not start, for example after a
    /// mode change reconnected Live): Live turns off and closes the mic
    /// instead of showing Listening with audio going nowhere.
    private func endLiveWithoutSession() {
        if turnsPending {
            turnsPending = false
            conversationProblem = "本机服务未启动，麦克风未开启。请检查连接后再试。"
        }
        guard live else { return }
        endLive(notify: false)
        overlay.model.showError("No brain to talk to: Live is off")
    }

    var replacingOpenSession = false

    func detachForProviderChange() {
        replacingOpenSession = session != nil || status == .connecting
        connectionAttempt = UUID()
        reconnectWork?.cancel()
        reconnectWork = nil
        let old = session
        session = nil
        old?.close()
        status = .off
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        // Before the consent (a brain left from the first look), never connect:
        // connect() would ask for the disclosure, and accepting it would start
        // a capturing session before the permissions page. Stop the brain; the
        // first connect after the consent starts it with the chosen model.
        if !disclosureAccepted && !firstLook {
            if brainIsRunning() { stopOwnBrain() }
            return
        }
        switch BrainLaunch.settingsChange(brainRunning: brainIsRunning(), sessionOpen: session != nil || replacingOpenSession) {
        case .nothing:
            return
        case .reconnect:
            connect()  // re-apply the effective mode (Demo = dry run)
        case .restart:
            // Deliberately replacing the local service is not an unexpected
            // disconnect. Detach the old session before its socket closes.
            connectionAttempt = UUID()
            let attempt = connectionAttempt
            reconnectWork?.cancel()
            reconnectWork = nil
            reconnectAttempt = 0
            if listening { cancelListening() }
            if live { endLive(notify: true) }
            session?.close()
            session = nil
            status = .connecting
            brainNote = "正在应用模型设置…"
            DispatchQueue.global().async { [self] in
                brain.stop()
                DispatchQueue.main.async {
                    guard self.connectionAttempt == attempt else { return }
                    self.connect()
                }
            }
        }
    }

    /// Is the brain this app started running; replaced in tests.
    lazy var brainIsRunning: () -> Bool = { [unowned self] in self.brain.running }
    /// Stops the brain this app started, off the main thread; replaced in tests.
    lazy var stopOwnBrain: () -> Void = { [unowned self] in
        DispatchQueue.global().async { self.brain.stop() }
    }

    /// Applies a provider or model change; replaced in tests to count calls.
    lazy var applyBrainSettings: () -> Void = { [unowned self] in self.brainSettingsChanged() }

    /// Onboarding's model cards. On Run onboarding again while connected, the
    /// running brain and session switch to the new model at once, so frames
    /// never keep going to the old company while the menu bar names the new
    /// one; on a first run nothing is connected yet and nothing else happens.
    /// ChatGPT plan restarts through `setUseChatGPTPlan`.
    func chooseModel(_ name: String) {
        providerPickedForMe = false  // the user chose, even the card the app had picked
        if name == ChatGPTPlan.providerName { setUseChatGPTPlan(true); return }
        guard provider != name else { return }
        if name == "Demo" {
            useDemoModel()
        } else {
            provider = name
            model = ModelChoice.preselectedModel(provider: name)
        }
        applyBrainSettings()
    }

    func failPending(_ why: String) {
        pendingText.removeAll()
        if firstLook {
            firstLookState = .failed(why)
            endFirstLook()
            return
        }
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        session = nil
        var cfg = SessionConfig()
        if let own = brain.ownerConnection(for: url) {
            // Only the brain this app started, at the address it bound.
            cfg.brainURL = own.url
            cfg.ownerToken = own.token
        } else if autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil {
            // Auto-start on and a local address, but no brain of ours to prove
            // itself (it exited, or never started): never fall back to a
            // session without the proof.
            let why = BrainLaunch.ownBrainMissingNote
            brainNote = why
            status = .unreachable(why)
            failPending(why)
            endLiveWithoutSession()
            if reconnectAttempt > 0 { recover(after: why) }
            return
        } else {
            cfg.brainURL = url
        }
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        cfg.captureMode = captureMode
        cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
        cfg.confirmations = confirmRisky
        cfg.confirmCountdown = Double(countdown)
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.maxFPS = Self.captureFPS(speed)
        let profile = Self.imageProfile(fine: fineTargets)
        cfg.capture.maxEdge = profile.edge
        cfg.capture.jpegQuality = profile.quality
        cfg.capture.includeOwnWindows = letModelSeeSkydive
        cfg.capture.hidePasswordManagers = hidePasswordManagers
        overlay.setVisibleToCapture(letModelSeeSkydive)
        cfg.drawingsVisible = drawingsVisible
        overlay.drawing.setVisibleToModel(drawingsVisible)
        cfg.assistantName = firstLook || quietSessions ? nil : assistantName
        cfg.voiceReview = wantsVoiceReview && !firstLook && !quietSessions
        cfg.speakLive = liveVoice
        cfg.speech = speechSettings
        // Read only when the cloud voice is picked; it stays in this process.
        cfg.speechKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        // Push to talk's last path: Apple's speech, on this Mac only.
        cfg.onDeviceSpeech = AppleOnDeviceSpeech()
        cfg.speechLocale = SpeechFallback.locale(voiceLanguage: voiceLanguage)
        if quietSessions || firstLook {
            cfg = Self.withoutCapture(cfg, drawOnScreen: !quietSessions)
        }
        desktopGrantChanged = false
        let s = ClientSession(config: cfg, overlay: overlay)
        wire(s)
        status = .connecting
        session = s
        s.start()
    }

    /// What the app does with a session's events. Separate from opening it,
    /// so tests can drive a session that never connects anywhere.
    var editorBehindPanel: (() -> NSRunningApplication?)?

    func wire(_ s: ClientSession) {
        s.editorBehindPanel = editorBehindPanel
        var hasReportedFirstFrame = false
        s.events.frame = { [weak self, weak s] _ in
            guard let self, let s, self.session === s, !hasReportedFirstFrame,
                  !self.quietSessions, !self.firstLook, s.lastScreenFrameAt != nil else { return }
            hasReportedFirstFrame = true
            self.recordStatus()
        }
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            if s.config.ownerToken == nil && !self.firstLook && !self.quietSessions {
                self.brainNote = self.externalBrainNote
            }
            self.brainSession = created.session
            self.brainReportsVoiceLocal = created.voice_local
            self.brainReportsDecider = created.decider
            // An older brain reports its planner and checker but not `stt`:
            // its speech-to-text is named as unknown unless the voice stays here.
            let reportsJobs = created.provider != nil || created.decider != nil
            let stt = created.voice_local == true
                ? nil : created.stt ?? (reportsJobs ? Disclosure.unknownSpeechSpec : nil)
            self.brainReportsSpecs = [created.provider, created.decider, stt].compactMap { $0 }
            // The brain sends screen, text or audio to a company the user
            // has not accepted (a hand-started brain with a key in its shell,
            // or a safety checker set outside the config file the app reads):
            // close before anything is sent, and ask with that company named.
            // Queued requests wait for the answer.
            guard self.disclosureAccepted else {
                s.close()
                self.session = nil
                self.status = .off
                if self.live { self.endLive(notify: false) }
                self.needsDisclosure = true
                self.showDisclosure()
                return
            }
            self.rememberedTaskIDs.removeAll()
            if !self.firstLook { self.sendMemory() }  // before any queued request, so its plan gets it
            let queued = self.pendingText
            self.pendingText.removeAll()
            for request in queued {
                if !request.replay && !self.firstLook && (s.config.mode == .drive || s.config.mode == .background) &&
                    !PendingEditor.unchanged(request.editor, .current(behindPanel: self.editorBehindPanel)) {
                    if self.draft.isEmpty { self.draft = request.text }
                    self.showProblem("连接期间项目窗口发生变化。请回到原项目再发送。")
                    continue
                }
                s.sendText(request.text, replay: request.replay)
            }
            if self.reconnectAttempt > 0 {  // back after a drop: say so
                self.reconnectAttempt = 0
                if self.answer == self.reconnectError { self.clearPreviousError() }
                self.reconnectError = nil
                let notice = CompanionNotice.reconnected
                self.overlay.model.set(state: .done, text: notice.short)
                if self.interruptedDesktopTask {
                    self.showAnswer("连接已恢复。断线前的任务已停止，请先核对进度，再决定是否继续。")
                }
                self.interruptedDesktopTask = false
            }
            if self.turnsPending {
                self.turnsPending = false
                self.toggleConversation(true)
                return
            }
            // A reconnect keeps Live on, unless the voice now stays on this Mac.
            if self.cloudLive && !self.voiceKeptLocal && !self.voiceStaysLocal {
                s.startLive(provider: LiveProviders.forApp(self.liveProvider))
            } else if self.live {
                self.endLive(notify: false)
            }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            // Only a connection that was up, or a retry, recovers by itself:
            // a session refused before it opened (Drive without Input
            // Monitoring) would only fail again.
            self.resetChatRequest()
            self.voiceDraft = nil
            self.lastRestrictedDraft = nil
            let lost = self.status == .connected || self.reconnectAttempt > 0
            if self.status == .connected, let index = TaskBook.activeIndex(session: self.brainSession, in: self.tasks) {
                self.interruptedDesktopTask = true
                self.tasks[index].state = "stopped"
                self.tasks[index].ended = Date()
                self.tasks[index].notes.append("连接断开，任务已停止。")
                if !self.quietSessions { HistoryStore.save(self.tasks, session: self.brainSession) }
            }
            self.status = .unreachable(why)
            if why == "Drive requires Input Monitoring" {
                self.brainNote = "接管需要监听停止键。请在「输入监控」中允许 Cloudhop，再重新打开。"
            } else if !self.autoStartBrain, let port = self.localServicePort {
                self.brainNote = "未连上本机端口 \(port) 的服务。自动启动已关闭，可改用云跃内置服务。"
            } else if s.config.ownerToken == nil {
                self.brainNote = "未连上指定的服务，请检查地址和服务状态。已保存的密钥不会发送给外部服务。"
            } else {
                self.brainNote = "本机服务连接已断开。请重试，或在「设置 → 模型」检查本机服务。"
            }
            if self.listening {
                self.cancelListening()
                self.speechNote = "连接中断，已停止录音。本次听写没有提交。"
            }
            if self.turnsPending || self.live {
                self.turnsPending = false
                self.conversationProblem = "服务连接已中断。请检查本机服务和权限后重新开始。"
            }
            self.failPending(why)
            if self.live { self.endLive(notify: false) }
            if lost { self.recover(after: why) }
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if !l.on && self.cloudLive {
                self.endLive(notify: false)
                let reason = l.error?.lowercased() ?? ""
                if reason.contains("key") || reason.contains("401") {
                    self.conversationProblem = "实时模型无法验证密钥。请在「模型」中检查密钥，或改用连续对话。"
                } else if reason.contains("quota") || reason.contains("429") {
                    self.conversationProblem = "实时模型额度不足或请求过多。请稍后重试，或改用连续对话。"
                } else if l.error != nil {
                    self.conversationProblem = "实时模型连接失败。请检查网络、模型权限和额度，或改用连续对话。"
                }
            }
        }
        wireChat(s)
        wireSpeech(s)
        s.events.say = { [weak self, weak s] text in
            guard let self, let s, self.session === s else { return }
            self.demoSaid = text
            self.showAnswer(text)
            if let t = self.turns, !t.answering {
                t.answered = true
                if t.phase == .waiting { self.finishConversationReply() }
            }
        }
        s.events.label = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.label = BuddyState(label: l.label)
        }
        // The companion shows the brain's resting Listening only while the
        // mic is open; the stall stop (`checkMicrophoneAudio`) closes it too.
        s.microphoneOpen = { [weak self] in self.map { $0.listening || $0.live } ?? false }
        s.events.task = { [weak self, weak s] t in
            guard let self, let s, self.session === s else { return }
            self.taskUpdated(t)
        }
        s.events.commandDone = { [weak self] c, out in
            if c.line.hasPrefix("type ") { self?.insertFinished(ok: out.ok, dryRun: c.mode == InputMode.dryRun.rawValue) }
            self?.commandDone(c, out)
        }
        s.events.userInterrupted = { [weak self, weak s] emergency in
            guard let self, let s, self.session === s else { return }
            self.resetChatRequest()
            if emergency {
                self.cancelListening()
                self.turnsPending = false
                if self.live { self.endLive(notify: false) }
            } else if self.mode == .drive || self.mode == .dryRun {
                if self.turns?.phase == .working || self.turns?.phase == .waiting {
                    self.finishConversationReply()
                }
                self.showProblem("已检测到你在使用键鼠，任务已停止。请重新发送，或切换到「后台」继续使用鼠标。")
            }
        }
        s.events.screenHold = { [weak self, weak s] reason in
            guard let self, let s, self.session === s, !s.stopped else { return }
            let recheck = self.screenHold == .noAccess || reason == .noAccess || self.permissionProblem != nil
            self.screenHold = reason
            if recheck { self.refreshPermissionState() }
        }
        s.events.error = { [weak self, weak s] e in
            guard self?.session === s else { return }
            if let self, e.code == "companion" || e.code == "chat_echo" {
                self.resetChatRequest()
                self.turns?.resumeWork()
                if e.code == "companion" { self.conversationProblem = e.message }
                if self.live { self.liveDetail = self.current == nil ? "正在听" : "正在操作 · 可以提问" }
                return
            }
            if let self, let t = self.turns, t.phase == .waiting || t.phase == .working {
                self.finishConversationReply()
                if e.code == "audio" && e.message == "No speech heard" {
                    self.conversationProblem = self.noTranscriptHint
                    return
                }
            }
            if e.code == "instant_required" {
                guard let self, let s, self.session === s else { return }
                // A miss restores only the original input. A pending keyboard
                // request must survive a rejected voice shortcut unchanged.
                switch self.lastRestrictedDraft {
                case .keyboard(let last) where self.draft.isEmpty: self.draft = last
                case .dictation(let last) where self.voiceDraft == nil && self.wantsVoiceReview:
                    self.voiceDraft = last
                    self.openVoiceReview()
                default: break
                }
                self.lastRestrictedDraft = nil
                self.showProblem(e.message)
                return
            }
            if e.code == "insert" || e.code == "bad_event" { self?.insertFinished(ok: false, dryRun: false) }
            // The overlay shows the short line (ClientSession); when that
            // line could not say it all, the card has the whole reason.
            let n = CompanionNotice.error(code: e.code, message: e.message)
            if ["audio", "audio_empty", "audio_busy"].contains(e.code) {
                // Keep the last answer visible when a recording was too short.
                switch e.code {
                case "audio_empty": self?.speechNote = "没有收到声音。按住说话，或点麦克风开始，再点一次提交。"
                case "audio_busy": self?.speechNote = "正在识别上一句，请稍后再说。"
                default: self?.speechNote = e.message == "No speech heard" ? self?.noTranscriptHint : n.full
                }
                if n.full == n.short { return }
            }
            if n.full != n.short || self?.turns != nil { self?.showProblem(n.full) }
        }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("Cloudhop: %@", $0) }
    }

    /// `replay`: History's "Replay in Dry-run". The title may have been written
    /// by the model or the Live model, so the brain starts it as a model task
    /// (origin "model") and it never becomes a remembered task or preference.
    func ask(_ text: String, replay: Bool = false, restrictToInstant: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if current != nil && !replay {
            guard canAskWhileWorking, !restrictToInstant, !instantOnly, disclosureAccepted, status == .connected else { return }
            session?.sendText(t, answerOnly: true)
            draft = ""
            return
        }
        stopReading()
        clearPreviousError()
        speechNote = nil
        conversationProblem = nil
        voiceHeard = nil
        // Name a missing permission now, instead of sending a request no frame can follow.
        if let problem = checkReadiness(for: .typed) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return  // the draft stays, so the request can be sent again once it is fixed
        }
        if restrictToInstant {
            guard !replay, let session, status == .connected, disclosureAccepted,
                  session.sendInstantOnly(t) else {
                showProblem("仅快捷需要支持此功能的已连接服务。指令未发送，请检查连接。")
                return
            }
            lastRestrictedDraft = .keyboard(t)
        } else if let session, status == .connected, disclosureAccepted {
            session.sendText(t, replay: replay)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            let editor = replay ? nil : PendingEditor.current(behindPanel: editorBehindPanel)
            pendingText.append(PendingText(text: t, replay: replay, editor: editor))
            if status != .connecting { connect() }
        }
        draft = ""
        if effectiveMode == .drive { hideForDrive() }
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Onboarding's "Use the Demo model": the scripted model, no key, no network.
    func useDemoModel() {
        provider = "Demo"
        model = BrainLaunch.provider(named: "Demo").defaultModel
    }

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo() {
        if let missing = missingKey {
            demo = .failed(missing + " Or go back and pick the Demo model.")
            return
        }
        demo = .running
        demoInstant = false
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// The first value moment, before any key: an instant command in a dry
    /// run. The brain matches "scroll down" before any model call, so it
    /// works with no model key and makes no network call.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    func runInstantDemo() {
        demo = .running
        demoInstant = true
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    // MARK: - First look (agent page, before the disclosure)

    /// Offered when the app can start its own brain on this Mac and nothing is connected.
    var firstLookAvailable: Bool {
        OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: brainURL, sessionOpen: session != nil)
    }

    /// Keychain accounts read for the brain we start: none during the first look.
    var brainAccounts: [String] { firstLook ? [] : keyAccountsForBrain }

    /// The model spec the brain we start gets: the Demo model during the first look.
    var brainProviderSpec: String {
        firstLook ? BrainLaunch.spec(provider: OnboardingFlow.firstLookProvider, model: "") : providerSpec
    }

    /// A session that captures nothing: plain gray frames, no input tap, no
    /// voice and no Keychain read. `drawOnScreen`: the companion may still
    /// show where it would act (the first look); the self-test draws nothing.
    static func withoutCapture(_ base: SessionConfig, drawOnScreen: Bool) -> SessionConfig {
        var cfg = base
        cfg.captureEnabled = false
        cfg.blankFrames = true
        cfg.inputTap = false
        cfg.flyToTargets = drawOnScreen && base.flyToTargets
        cfg.speakLive = false
        cfg.speech = nil  // silent: no spoken `say`, no Keychain read for a cloud voice
        cfg.speechKey = { nil }
        cfg.onDeviceSpeech = nil
        return cfg
    }

    /// "See it work first": "scroll down" as a dry run, before any key,
    /// consent or permission. The brain matches it before any model call.
    func runFirstLook(chinese: Bool = false) {
        guard firstLookAvailable, !firstLook else { return }
        firstLook = true
        firstLookState = .running
        firstLookMS = nil
        firstLookTaskID = nil
        firstLookStarted = audioClock()
        forcedMode = .dryRun
        pendingText = [PendingText(text: chinese ? "向下滚动" : Self.instantDemoText)]
        connect()
    }

    /// Closes the first look's session, and stops its brain while the consent
    /// is not given. After the consent the next connect restarts the brain
    /// with the chosen model and its keys (BrainProcess.ensure restarts on a
    /// new model spec or new keys).
    func endFirstLook() {
        firstLook = false
        forcedMode = nil
        pendingText.removeAll()
        session?.close()
        session = nil
        status = .off
        // No Demo brain stays behind before the consent; after it, the next
        // connect restarts the brain with the chosen model anyway.
        if !disclosureAccepted && brainIsRunning() { stopOwnBrain() }
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        if firstLook {
            if firstLookTaskID == nil { firstLookTaskID = t.task_id }
            guard t.task_id == firstLookTaskID, t.state == "done" || t.state == "stopped" else { return }
            firstLookMS = firstLookStarted.map { Int(((audioClock() - $0) * 1000).rounded()) }
            firstLookState = t.state == "done" ? .done(planned: 0, said: "")
                : .failed(t.notes?.last ?? "The first look stopped before it finished.")
            endFirstLook()
            return
        }
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let key = TaskBook.run(session: brainSession, task: t.task_id)
        let planned = tasks.first { $0.run == key }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        connect()
    }

    func stop() {
        resetChatRequest()
        cancelListening()
        lastRestrictedDraft = nil
        voiceDraft = nil
        turnsPending = false
        if live { endLive(notify: true) }
        stopPreview()
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        session?.userStop()
        cancelFirstLook("Stopped before it finished.")
    }

    /// Ends a first look that did not finish (Stop, a mode change).
    func cancelFirstLook(_ why: String) {
        guard firstLook else { return }
        firstLookState = .failed(why)
        endFirstLook()
    }

    // MARK: - Microphone audio arrival

    /// Starts the watchdog for one capture run and wires the mic callbacks to
    /// that run's generation, so a late callback from an earlier run is ignored.
    func beginAudioCapture(requiresLive: Bool) {
        let handsFree = requiresLive && turns != nil
        clearPreviousError()
        inputLevel = 0
        inputPeak = 0
        lastLevelUpdate = 0
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        let gen = audioGeneration
        audioWatch.start(now: audioClock())
        audioWatchLock.unlock()
        mic.onLevel = { [weak self] lv in
            DispatchQueue.main.async {
                guard let self, self.audioGeneration == gen else { return }
                let level = lv.isFinite ? max(0, min(lv, 1)) : 0
                self.overlay.model.setMicLevel(level)
                self.inputPeak = max(self.inputPeak, level)
                let now = self.audioClock()
                if now - self.lastLevelUpdate > 0.08 || self.lastLevelUpdate == 0 {
                    self.inputLevel = level
                    self.lastLevelUpdate = now
                }
            }
        }
        mic.onChunk = { [weak self] c in
            guard let self else { return }
            self.audioWatchLock.lock()
            let current = self.audioGeneration
            self.audioWatchLock.unlock()
            guard current == gen else { return }
            if handsFree {
                self.noteAudio(gen, at: self.audioClock())
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.audioGeneration == gen else { return }
                    self.acceptConversationAudio(c, now: self.audioClock())
                }
                return
            }
            if requiresLive && !self.live { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
            self.noteAudio(gen, at: self.audioClock())
        }
        stopAudioWatch?()
        stopAudioWatch = startAudioWatch { [weak self] in self?.checkMicrophoneAudio() }
    }

    func endAudioCapture() {
        inputLevel = 0
        stopAudioWatch?()
        stopAudioWatch = nil
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        audioWatch.stop()
        audioWatchLock.unlock()
    }

    private func noteAudio(_ gen: Int, at t: TimeInterval) {
        audioWatchLock.lock()
        let recovered = gen == audioGeneration ? audioWatch.pcm(now: t) : false
        audioWatchLock.unlock()
        guard recovered else { return }
        if Thread.isMainThread {
            clearAudioWarning()
        } else {
            DispatchQueue.main.async { [weak self] in self?.clearAudioWarning() }
        }
    }

    /// The pill may show the warning, or Idle once the overlay's 4 s error
    /// reset ran, or Listening: in any of these the mic is the news.
    /// Never over a pending confirmation (leaving Waiting answers it no) or
    /// the agent's own Thinking or Working.
    private var pillShowsMicState: Bool {
        let m = overlay.model
        return m.state == .idle || m.state == .listening || (m.state == .error && m.labelText == Self.noAudioWarning)
    }

    private func clearAudioWarning() {
        guard audioWarningShowing else { return }
        audioWarningShowing = false
        if listening || live, pillShowsMicState {
            overlay.model.set(state: .listening)
        }
    }

    /// No PCM for this long (the warning came at `MicrophoneAudioWatch`'s
    /// 2 s, then 10 s more): the capture is stopped, with a clear message.
    static let micStopAfter: TimeInterval = MicrophoneAudioWatch.defaultTimeout + 10
    static let liveMicStopped = "Microphone stopped: Live is off"
    static let talkMicStopped = "Microphone stopped: no sound"

    /// Called while capture is active: warns once no PCM arrived for the
    /// watchdog's timeout, keeps the warning on the pill while the stall goes
    /// on (the overlay clears errors after 4 s), and after `micStopAfter`
    /// without PCM stops: Live ends, push to talk stops listening. Quiet
    /// audio still delivers PCM, so it stays healthy.
    func checkMicrophoneAudio() {
        guard listening || live else { return }
        let now = audioClock()
        audioWatchLock.lock()
        let stalled = audioWatch.check(now: now)
        let stalledFor = audioWatch.stalledFor(now: now)
        audioWatchLock.unlock()
        if let stalledFor, stalledFor >= Self.micStopAfter {
            if live {
                endLive(notify: true)
                overlay.model.showError(Self.liveMicStopped)
            } else {
                cancelListening()
                session?.userStop()
                speechNote = "麦克风没有声音，已取消本次听写。请检查输入设备。"
                overlay.model.showError(Self.talkMicStopped)
            }
            return
        }
        // The first warning too waits for a free pill: over Waiting it would
        // answer the pending confirmation no. Once the pill is free, the next
        // check shows it (audioWarningShowing is set either way).
        if stalled { audioWarningShowing = true }
        if audioWarningShowing, stalledFor != nil, pillShowsMicState, overlay.model.labelText != Self.noAudioWarning {
            overlay.model.showError(Self.noAudioWarning)
        }
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    func setLive(_ on: Bool) {
        if on == live { return }
        if !on { wantsLive = false; endLive(notify: true); return }
        guard !editingVoiceSample else { return }
        stopReading()
        liveInterrupted = false
        // Live streams the mic to its model: refused while the voice stays on
        // this Mac (the brain refuses it too), before asking for any consent.
        if voiceKeptLocal || voiceStaysLocal {
            wantsLive = false
            if speechModel == BrainLaunch.Voice.studioModel {
                notify(CompanionNotice(short: "已使用本机听写", full: "实时会话需要向实时模型发送麦克风音频。已选 VoiceStudio 本机听写，请使用按住说话。"), state: .error)
            } else {
                notify(.liveRefused(model: LocalSpeechModel.named(speechModel), whisperServer: voiceLocal), state: .error)
            }
            return
        }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients(includeLive: true)) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            return
        }
        if listening { stopListening() }
        mic.deviceID = chosenMicrophone
        beginAudioCapture(requiresLive: true)
        do { try mic.start() } catch {
            endAudioCapture()
            speechNote = "麦克风无法启动，请检查系统麦克风权限和输入设备。"
            overlay.model.showError("麦克风不可用")
            return
        }
        live = true
        liveDetail = "正在连接实时模型…"
        if let session, status == .connected { session.startLive(provider: LiveProviders.forApp(liveProvider)) } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
    }

    func endLive(notify: Bool) {
        guard live else { return }
        resetChatRequest()
        let wasTurns = turns != nil
        live = false
        turns = nil
        voiceHeard = nil
        stopReading()
        liveDetail = nil
        mic.stop()
        endAudioCapture()
        if wasTurns { speechChanged() }
        else if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    /// Push to talk: hold ⌃Space. In Live mode the mic is already open.
    func startListening() {
        stopReading()  // the talk shortcut silences Cloudhop at once
        guard !listening, !live, !turnsPending, !editingVoiceSample else { return }
        if current != nil && (!canAskWhileWorking || wantsVoiceReview) {
            speechNote = wantsVoiceReview ? "操作中请用文字提问，或在任务结束后使用听写预览。" : "任务进行中，开启「边聊」后可以提问。"
            return
        }
        guard voiceDraft == nil else { openVoiceReview(); return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        // A denied microphone records silence: say so instead of showing Listening.
        if let problem = checkReadiness(for: .spoken) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return
        }
        guard session != nil && status == .connected else {
            if status != .connecting { connect() }
            let note = "服务还没连上，麦克风未开启。连接后请再按一次说话键。"
            speechNote = note
            overlay.model.showError("连接后请再说一次")
            return
        }
        speechNote = nil
        session?.resumeInput()
        if speechModel == BrainLaunch.Voice.studioModel {
            guard session?.permitsStudioInput(port: studioChoice.port, review: wantsVoiceReview) == true else {
                let why = "请连接由 Cloudhop 启动的本机服务并核对听写设置"
                speechNote = why
                overlay.model.showError(why)
                return
            }
            speechNote = nil
        }
        mic.deviceID = chosenMicrophone
        if instantOnly && !wantsVoiceReview && session?.supportsVoiceTurns != true {
            speechNote = "仅快捷听写需要新版服务连接完成。请稍后重试。"
            return
        }
        voiceHeard = nil
        session?.beginTalk(instantOnly: instantOnly && !wantsVoiceReview, answerOnly: current != nil && answeringEnabled)
        beginAudioCapture(requiresLive: false)
        do {
            try mic.start()
            listening = true
            overlay.model.set(state: .listening)
        } catch {
            endAudioCapture()
            speechNote = "麦克风无法启动，请检查系统麦克风权限和输入设备。"
            overlay.model.showError("麦克风不可用")
        }
    }

    /// Invalidate late callbacks first. A cancel must never send input.audio.end.
    /// The session is being closed, has disconnected, or receives a stop nack.
    func cancelListening() {
        guard listening, !live else { return }
        endAudioCapture()
        listening = false
        mic.stop()
        overlay.model.setMicLevel(0)
        if overlay.model.state == .listening { overlay.model.set(state: .idle) }
    }

    func stopListening() {
        guard listening, !live else { return }
        mic.stop()
        endAudioCapture()
        listening = false
        if effectiveMode == .drive && !wantsVoiceReview { hideForDrive() }
        session?.endAudio()
        overlay.model.set(state: .thinking)
    }

    // MARK: - Companion: microphone, answer, memory

    /// The saved microphone when it is connected; nil = system default.
    var chosenMicrophone: UInt32? {
        guard companion.microphoneUID != nil else { return nil }
        return MicrophoneChoice.resolve(uid: companion.microphoneUID, in: microphones.inputDevices())?.id
    }

    func showAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, forcedMode == nil else { return }  // the first-run dry run shows its own result
        answer = t
        answerNote = nil
        answerIsProblem = false
    }

    /// What went wrong, in full, in the answer card ("What happened").
    func showProblem(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        answer = t
        answerNote = nil
        answerIsProblem = true
    }

    /// The companion says it in a few words (40 characters at most), the
    /// bubble next to it and the card say it in full.
    func notify(_ n: CompanionNotice, state: BuddyState) {
        overlay.model.set(state: state, text: n.short)
        overlay.model.say(n.full)
        showProblem(n.full)
    }

    /// The connection dropped: say so, and try again by itself on the
    /// policy's schedule. After the last try it says it gave up, and the
    /// next request (or Settings) tries again.
    func recover(after why: String) {
        guard disclosureAccepted else {
            reconnectAttempt = 0
            return
        }
        reconnectAttempt += 1
        guard let delay = reconnectPolicy.delay(before: reconnectAttempt) else {
            reconnectAttempt = 0
            notify(.gaveUp(reason: why, tries: reconnectPolicy.tries), state: .error)
            return
        }
        let notice = CompanionNotice.reconnecting(reason: why, attempt: reconnectAttempt, of: reconnectPolicy.tries)
        reconnectError = notice.full
        notify(notice, state: .error)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.reconnectAttempt > 0 else { return }
            self.connect()
        }
        reconnectWork = work
        scheduleReconnect(delay, work)
    }

    /// Runs a retry after its delay; replaced in tests so it runs at once.
    lazy var scheduleReconnect: (Double, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func copyAnswer() {
        guard let answer else { return }
        answerNote = AnswerActions.copy(answer, to: pasteboard) ? "Copied" : "Could not copy"
    }

    /// Type the answer into the focused field of the app the user was in.
    /// The brain runs it as a `type` command through the safety gate, in the
    /// current mode (Dry run only shows it). The popover closes first so
    /// focus goes back to that app.
    func insertAnswer(after delay: TimeInterval = 0.35) {
        guard let answer else { return }
        guard let session, status == .connected else {
            answerNote = "Not connected to the brain."
            return
        }
        NSApp.deactivate()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.session === session else { return }
            self.insertPending = session.insertAnswer(answer)
            self.answerNote = self.insertPending ? "Inserting" : "Nothing to insert"
        }
    }

    /// An Insert waits for its `type` command or for the brain's error.
    var insertPending = false

    func insertFinished(ok: Bool, dryRun: Bool) {
        guard insertPending else { return }
        insertPending = false
        answerNote = !ok ? "Insert did not run" : dryRun ? "Dry run: planned, nothing typed" : "Inserted"
    }

    /// Task ids of this session already in memory (ids restart per brain session).
    var rememberedTaskIDs = Set<String>()

    func remember(task: String) {
        memory.record(task: task)
        sendMemory()
    }

    /// The planner context for the brain: the memory when on, else "".
    var memoryContext: String { companion.memoryEnabled ? memory.context() : "" }

    func sendMemory() {
        guard status == .connected else { return }
        if session?.supportsAssist == true { configureAssist() }
        else { session?.setMemory(memoryContext) }
    }

    func clearMemory() {
        try? memory.clear()
        if session?.supportsAssist == true {
            resetChatRequest()
            configureAssist(clear: true)
        } else { sendMemory() }
        objectWillChange.send()
    }

    // MARK: - Task bookkeeping

    func taskUpdated(_ t: TaskUpdated) {
        conversationTask(t)
        if t.state == "active" {
            if t.startedByUser && current == nil { clearPreviousError(); speechNote = nil }
            lastRestrictedDraft = nil
        }
        TaskBook.update(t, session: brainSession, mode: effectiveMode.rawValue, in: &tasks)
        // Task ids restart with each brain session; this set is cleared on connect.
        if !t.title.contains("[typed "), TaskRecord.chineseLiteral(t.title) == nil,
           MemoryPolicy.remembers(t, memoryOn: companion.memoryEnabled, firstRun: forcedMode != nil),
           rememberedTaskIDs.insert(t.task_id).inserted {
            remember(task: t.title)
        }
        HistoryStore.save(tasks, session: brainSession)
        demoProgress(t)
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        let text = out.ok ? Step.words(for: c.line) : Step.failure(for: c.line, error: out.error)
        var s = Step(id: c.cmd_id, line: c.line, text: text, status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        TaskBook.record(s, session: brainSession, in: &tasks)
    }

    func clock(_ c: ClockReport) {
        guard let (i, j) = TaskBook.stepIndex(cmd: c.cmd_id, session: brainSession, in: tasks) else { return }
        tasks[i].steps[j].see = c.obs
        tasks[i].steps[j].send = c.net
        tasks[i].steps[j].think = c.inf
        tasks[i].steps[j].act = c.disp
        tasks[i].steps[j].app = c.app
        tasks[i].steps[j].check = c.fb
        HistoryStore.save(tasks, session: brainSession)
    }
}

extension Step {
    var deliveredClicks: Int {
        guard status == .done, ok, via == "hid-events" else { return 0 }
        switch CommandParser.parse(line)?.command {
        case .click(_, _, _, let count)?: return count
        case .double?: return 2
        case .pressElement?: return 1
        default: return 0
        }
    }

    var displayText: String {
        guard status == .done, ok else { return text }
        if via == "dry-run" { return "预演 · 未发送输入" }
        if via == "ax-press" { return "已触发控件" }
        if deliveredClicks > 0 { return deliveredClicks == 1 ? "已点击" : "已点击 \(deliveredClicks) 次" }
        switch CommandParser.parse(line)?.command {
        case .inspect?: return "已放大查看目标"
        case .move?: return via == "hid-events" ? "已移动鼠标" : "已定位"
        case .click?, .double?: return via == "pid-events" ? "已发送后台点击" : text
        case .press(let keys)?: return "已按下 " + keys.joined(separator: "+")
        case .scroll?: return "已滚动"
        case .drag?: return "已拖动"
        case .wait?: return "已等待"
        case .open(let app)?: return "已打开 \(app)"
        case .note?: return "已记录观察结果"
        case .pointAt?, .pointElement?: return "已标出位置"
        default: return text
        }
    }

    /// What history.json keeps of this step: a typed value only as its length
    /// ("Typed 12 chars"), never the text. The step on screen keeps the words
    /// until the app quits. Older files lose their typed text on the next save.
    /// The text this step typed, nil for any other step.
    var typedText: String? {
        switch CommandParser.parse(line)?.command {
        case .type(let t)?, .typeElement(_, let t)?: return t
        default: return nil
        }
    }

    var persisted: Step {
        let n: Int, prefix: String
        switch CommandParser.parse(line)?.command {
        case .type(let t)?: (n, prefix) = (t.unicodeScalars.count, "type")
        case .typeElement(let el, let t)?: (n, prefix) = (t.unicodeScalars.count, "type #\(el)")
        default: return self
        }
        var s = self
        let chars = n == 1 ? "char" : "chars"
        s.line = "\(prefix) [typed \(n) \(chars)]"
        s.text = ok ? "Typed \(n) \(chars)" : "输入失败 · \(n) 个字符"
        return s
    }

    /// Never persist provider text, AX data or typed contents as a reason.
    static func failure(for line: String, error: String?) -> String {
        let verb = CommandParser.parse(line)?.command?.verb ?? ""
        let name = ["move": "移动", "drag": "拖动", "click": "点击", "double": "双击",
                    "press": "按键", "type": "输入", "scroll": "滚动", "open": "打开应用"][verb] ?? "操作"
        let why: String
        switch error {
        case "stale_target": why = "目标或画面已变化"
        case "pointer_interrupted": why = "光标未停在目标处"
        case "no_target_app", "no_target": why = "未找到目标应用"
        case "mode_unavailable": why = "当前模式不支持"
        case "no permission to post events (Accessibility)": why = "需要辅助功能权限"
        default: why = "请核对目标窗口与权限"
        }
        return "\(name)失败 · \(why)"
    }

    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return "Pressed"
        case .typeElement(_, let t): return "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .draw(let d): return DrawWords.done(d)
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

enum HistoryStore {
    /// Off for `--self-test`: its dry run never reads or joins the user's history.
    static var enabled = true
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Skydive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard enabled, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord], session: String?) {
        guard enabled else { return }
        if let d = encoded(t, session: session) { try? d.write(to: url, options: .atomic) }
    }
    /// The file's bytes: the kept records, each typed value only as its length.
    static func encoded(_ t: [TaskRecord], session: String?) -> Data? {
        try? JSONEncoder().encode(TaskBook.retainingHistory(t, session: session).map(\.persisted))
    }
}

extension TaskRecord {
    /// What history.json keeps of this record: its steps' typed text as
    /// lengths, the values those steps typed scrubbed from its notes (a done
    /// summary may quote one), and a request that was itself typing (the
    /// instant `type hello world`) as `type [typed 11 chars]`. Any other
    /// title stays as asked: Replay runs it again.
    var persisted: TaskRecord {
        let typed = steps.compactMap(\.typedText)
        var r = self
        r.steps = steps.map(\.persisted)
        r.notes = notes.map { Self.scrub($0, values: typed) }
        if let value = Self.chineseLiteral(title) {
            // Even a denied or interrupted command must not store the payload.
            r.title = "输入 " + Self.length(value)
            r.notes = r.notes.map { $0.replacingOccurrences(of: value, with: Self.length(value)) }
        } else if let value = Self.typedRequest(title), typed.contains(value) {
            r.title = "\(title.split(separator: " ", maxSplits: 1)[0]) \(Self.length(value))"
        }
        return r
    }

    /// A title saved as a length: Replay has nothing to run.
    var titleIsRedacted: Bool { title.contains("[typed ") }

    static func length(_ v: String) -> String {
        let n = v.unicodeScalars.count
        return "[typed \(n) \(n == 1 ? "char" : "chars")]"
    }

    static func chineseLiteral(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["请帮我", "请你", "帮我", "请", "請幫我", "請"] where s.hasPrefix(prefix) {
            s = s.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            break
        }
        guard s.hasPrefix("输入") || s.hasPrefix("键入") || s.hasPrefix("輸入") else { return nil }
        s = s.dropFirst(2).trimmingCharacters(in: .whitespaces)
        while let c = s.last, "。！! ".contains(c) { s.removeLast() }
        guard s.count > 2, let first = s.first, let last = s.last,
              ["“”", "「」", "\"\""].contains(String([first, last])) else { return nil }
        return String(s.dropFirst().dropLast())
    }

    /// `type X` / `write X` (X quoted or not): X, else nil.
    static func typedRequest(_ title: String) -> String? {
        let parts = title.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, ["type", "write"].contains(parts[0].lowercased()) else { return nil }
        var rest = String(parts[1])
        if let f = rest.first, let l = rest.last, rest.count >= 2, "\"'“‘".contains(f), "\"'”’".contains(l) {
            rest = String(rest.dropFirst().dropLast())
        }
        return rest.isEmpty ? nil : rest
    }

    /// `s` with each value (3 characters or more, longest first) as its length.
    static func scrub(_ s: String, values: [String]) -> String {
        values.filter { $0.unicodeScalars.count >= 3 }.sorted { $0.count > $1.count }
            .reduce(s) { $0.replacingOccurrences(of: $1, with: length($1)) }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    // Microphone state lives in MicrophonePermission (SkydiveClient/Audio.swift).
    private var timer: Timer?

    func poll() {
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
    /// This app's grants as `InputReadiness` reads them (no prompt).
    static var current: InputReadiness.Permissions {
        let mic: InputReadiness.Microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        return InputReadiness.Permissions(screenRecording: CGPreflightScreenCaptureAccess(),
                                          accessibility: AXIsProcessTrusted(), microphone: mic)
    }
    /// Accessibility, Screen Recording and Microphone are all allowed (no prompt).
    static var allGranted: Bool {
        AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
