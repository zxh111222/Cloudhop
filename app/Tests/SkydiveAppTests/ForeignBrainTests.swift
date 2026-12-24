import Foundation
import Testing
@testable import SkydiveApp
@testable import SkydiveClient
@testable import SkydiveCore

/// With "Start the brain automatically" on, a program the app did not start
/// that holds the brain's port gets no session: it could be another user's
/// process or a sandboxed app.
@MainActor
@Test func aListenerTheAppDidNotStartGetsNoSession() {
    let state = onboardingState()
    state.autoStartBrain = true
    state.brainURL = "ws://127.0.0.1:8765/v1/session"
    state.ensureBrain = { _, done in done(.alreadyRunning) }
    state.connect()
    let why = BrainLaunch.foreignListenerNote(url: "ws://127.0.0.1:8765/v1/session")
    #expect(state.session == nil)
    #expect(state.status == .unreachable(why))
    #expect(state.brainNote == why)
}

/// Auto-start on and a local address, but the brain the app started is not
/// running (it exited, or ensure reported it started and it died): no
/// session without the owner proof.
@MainActor
@Test func noSessionWithoutTheOwnBrainsToken() {
    let state = onboardingState()
    state.autoStartBrain = true
    state.brainURL = "ws://localhost:8765/v1/session"
    state.ensureBrain = { _, done in done(.started) }
    state.connect()
    #expect(state.session == nil)
    #expect(state.status == .unreachable(BrainLaunch.ownBrainMissingNote))
}
@MainActor
@Test func failedManualLoopbackHasARepairActionAndNeverClaimsConnectionOrReplaysInput() {
    let state = onboardingState()
    state.autoStartBrain = false
    state.brainURL = Cloudhop.defaultBrainURL
    let session = ClientSession(config: SessionConfig())
    state.session = session
    state.wire(session)
    state.status = .connecting
    state.draft = "未提交的内容"
    session.events.disconnected("connection refused")
    #expect(state.canRestoreLocalService && state.brainNote?.contains("8765") == true)
    #expect(state.brainNote?.contains("已连接") == false)
    var starts = 0
    state.ensureBrain = { _, done in starts += 1; done(.failed("test ended")) }
    state.selectLocalStartup(true)
    #expect(starts == 1 && state.autoStartBrain && !state.canRestoreLocalService)
    #expect(!state.live && !state.listening && state.pendingText.isEmpty && state.draft == "未提交的内容")
    #expect(state.session == nil && state.status == .unreachable("test ended"))
}

@MainActor
@Test func remoteAndCustomEndpointsNeverOfferToStartAnUnrelatedLocalService() {
    let state = onboardingState()
    state.autoStartBrain = false
    state.status = .unreachable("test")
    for url in ["wss://server.example/v1/session", "ws://127.0.0.1:2301/other", "ws://localhost:123/v1/session?custom=1"] {
        state.brainURL = url
        #expect(!state.canRestoreLocalService)
        state.selectLocalStartup(true)
        #expect(!state.autoStartBrain)
    }
}

@MainActor
@Test func modeWarningDescribesActualControlAndConsentIsStillRequired() {
    let state = onboardingState()
    state.onboarded = false
    state.tasks = []
    state.driveConsent = false
    state.mode = .guide
    #expect(state.nonActingNote?.contains("指引") == true)
    state.selectMode(.drive)
    #expect(state.showDriveConsent && state.mode == .guide)
    state.driveConsent = true
    state.selectMode(.drive)
    #expect(state.nonActingNote == nil && state.effectiveMode == .drive)
    state.provider = "Demo"
    #expect(state.effectiveMode == .dryRun && state.nonActingNote?.contains("演示模型") == true)
    #expect(Step.failure(for: "move 120 100", error: "stale_target") == "移动失败 · 目标或画面已变化")
    #expect(!Step.failure(for: "type \"private\"", error: "private").contains("private"))
}
