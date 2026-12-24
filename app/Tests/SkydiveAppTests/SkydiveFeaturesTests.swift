import Foundation
import SkydiveCore
import Testing
@testable import SkydiveApp

@Suite(.serialized) struct SkydiveFeaturesTests {
    @Test func usageSurvivesHistoryWithoutKeepingLiteralText() throws {
        let wire = #"{"task_id":"7","state":"stopped","title":"请帮我输入「本地样例」！","notes":["未输入本地样例"],"planner_usage":{"route":"instant","turns":0,"input_tokens":0,"output_tokens":0}}"#
        let update = try JSONDecoder().decode(TaskUpdated.self, from: Data(wire.utf8))
        var tasks = [TaskRecord]()
        TaskBook.update(update, session: "new", mode: "background", in: &tasks)
        let bytes = try #require(HistoryStore.encoded(tasks, session: "new"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("本地样例"))
        let saved = try #require(JSONDecoder().decode([TaskRecord].self, from: bytes).first)
        #expect(saved.titleIsRedacted && saved.title.contains("4 chars"))
        #expect(saved.usage == PlannerUsage(route: "instant", turns: 0, input: 0, output: 0))
    }

    @Test func olderClientsRemainUnmeteredAndStaleRunsStayHidden() throws {
        let wire = #"{"task_id":"1","state":"active","title":"Search"}"#
        let update = try JSONDecoder().decode(TaskUpdated.self, from: Data(wire.utf8))
        var tasks = [TaskRecord]()
        TaskBook.update(update, session: "one", mode: "background", in: &tasks)
        #expect(tasks.first?.usage == nil)
        #expect(TaskBook.activeIndex(session: "two", in: tasks) == nil)
        #expect(TaskBook.activeIndex(session: "one", in: tasks) == 0)
        TaskBook.update(update, session: "two", mode: "guide", in: &tasks)
        #expect(tasks.count == 2 && tasks[0].mode == "guide")
        #expect(TaskBook.activeIndex(session: "two", in: tasks) == 0)
    }

    @MainActor @Test func samplingAndPromptProfiles() {
        let s = onboardingState()
        #expect(s.compactPrompts)
        #expect(!s.fineTargets)
        #expect(AppState.imageProfile(fine: false).edge == 1280)
        #expect(AppState.imageProfile(fine: true).edge == 1920)
        #expect(AppState.imageProfile(fine: true).quality > AppState.imageProfile(fine: false).quality)
        #expect(AppState.captureFPS(s.speed) == 4)
        #expect(AppState.captureFPS(0) == 2)
        #expect(AppState.captureFPS(1) == 8)
        #expect(AppState.captureFPS(.nan) == 4)
        #expect(s.shownRecipients.allSatisfy { s.displayDisclosure.contains($0) })
        s.captureMode = .app
        s.privateApp = ""
        #expect(s.sharingSummary.contains("选择应用"))
        s.privateApp = "Notes"
        #expect(s.sharingSummary.contains("Notes"))
        #expect(s.shownRecipients.allSatisfy { s.sharingSummary.contains($0) })
    }

    @Test func focusIsAnOptionalHint() throws {
        let e = AXElementInfo(role: "AXButton", x: 0, y: 0, w: 2, h: 2)
        var focused = e
        focused.focused = true
        let bytes = try JSONEncoder().encode(focused)
        #expect(try JSONDecoder().decode(AXElementInfo.self, from: bytes).focused == true)
        let fallback = try JSONEncoder().encode(e)
        #expect(!String(decoding: fallback, as: UTF8.self).contains("focused"))
    }
    @Test func directInputDoesNotBecomeAPreference() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(directory: dir)
        store.record(task: "输入 [typed 3 chars: text]")
        store.record(task: "验证码只保存一分钟")
        store.record(task: "输入密码")
        #expect(store.contents.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        store.record(task: "整理我的日历")
        #expect(store.contents.tasks.map(\.text) == ["整理我的日历"])
    }

    @MainActor @Test func restrictedRequestCannotGoIntoReconnectQueue() {
        let s = onboardingState()
        s.instantOnly = true
        s.draft = "向下滚动"
        s.ask(s.draft, restrictToInstant: true)
        #expect(s.pendingText.isEmpty)
        #expect(s.draft == "向下滚动")
        #expect(s.session == nil)
    }

}
