import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// Exercise the actual native wire client, Python service and task reports.
/// Blank frames only. No capture, keychain, cloud, input monitoring or input.
@Suite(.serialized) struct ShortcutEndToEndTests {
    @MainActor
    func waitFor(_ predicate: () -> Bool) async throws {
        let until = Date().addingTimeInterval(8)
        while !predicate(), Date() < until { try await Task.sleep(nanoseconds: 20_000_000) }
        try #require(predicate())
    }

    @MainActor @Test(.enabled(if: BrainProcessTests.hasVenv))
    func chineseShortcutAndUnrecognisedRequestUseTheNegotiatedWire() async throws {
        let harness = BrainProcessTests()
        let process = harness.repoBrain("zh-local")
        let port = harness.freePort()
        defer {
            process.stop()
            try? FileManager.default.removeItem(at: process.logURL)
        }
        let outcome = process.start(host: "127.0.0.1", port: port, providerSpec: "fake:demo", keys: [:])
        try #require(outcome == .started, "\(process.logTail())")
        try await waitFor { BrainProcess.listening(host: "127.0.0.1", port: port) }

        var cfg = SessionConfig()
        cfg.brainURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/session"))
        cfg.ownerToken = try #require(process.ownerToken(for: cfg.brainURL))
        cfg.mode = .dryRun
        cfg.assistantName = "团子"
        cfg.captureEnabled = false
        cfg.inputTap = false
        cfg.blankFrames = true
        cfg.sendsMicrophone = false
        cfg.flyToTargets = false
        let client = ClientSession(config: cfg)
        defer { client.close() }
        var lines: [String] = []
        var tasks: [TaskUpdated] = []
        var errors: [String] = []
        client.events.commandDone = { c, _ in lines.append(c.line) }
        client.events.task = { tasks.append($0) }
        client.events.error = { errors.append($0.code) }
        #expect(!client.sendInstantOnly("向下滚动"))
        client.start()
        try await waitFor { client.supportsInstantOnly }
        try #require(client.sendInstantOnly("帮我整理这周的文档"))
        try await waitFor { !errors.isEmpty }
        #expect(errors == ["instant_required"])
        #expect(lines.isEmpty && tasks.isEmpty)
        try #require(client.sendInstantOnly("团子，向下翻两页"))
        try await waitFor { tasks.contains { $0.state == "done" && $0.planner_usage != nil } }
        #expect(tasks.last?.planner_usage == PlannerUsage(route: "instant", turns: 0, input: 0, output: 0))
        #expect(lines.count == 1 && lines[0].hasPrefix("scroll "))
        #expect(client.executor.postedCount == 0)
        #expect(errors == ["instant_required"])
    }

    @MainActor @Test(.enabled(if: BrainProcessTests.hasVenv))
    func reviewNeverExecutesTheFirstTranscriptAndAcceptsAnEdit() async throws {
        let harness = BrainProcessTests()
        let process = harness.repoBrain("voice-review")
        let port = harness.freePort()
        defer {
            process.stop()
            try? FileManager.default.removeItem(at: process.logURL)
        }
        let outcome = process.start(host: "127.0.0.1", port: port, providerSpec: "fake:demo",
                                    arguments: ["--stt", "fake:阿姨"], keys: [:])
        try #require(outcome == .started, "\(process.logTail())")
        try await waitFor { BrainProcess.listening(host: "127.0.0.1", port: port) }
        var cfg = SessionConfig()
        cfg.brainURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/session"))
        cfg.ownerToken = try #require(process.ownerToken(for: cfg.brainURL))
        cfg.mode = .dryRun
        cfg.assistantName = "团子"
        cfg.voiceReview = true
        cfg.captureEnabled = false
        cfg.inputTap = false
        cfg.blankFrames = true
        cfg.sendsMicrophone = false
        cfg.flyToTargets = false
        let client = ClientSession(config: cfg)
        defer { client.close() }
        var lines: [String] = [], previews: [String] = [], live: [String] = [], errors: [String] = []
        var tasks: [TaskUpdated] = []
        client.events.commandDone = { c, _ in lines.append(c.line) }
        client.events.task = { tasks.append($0) }
        client.events.error = { errors.append($0.code) }
        client.events.liveTranscript = { live.append($0.text) }
        client.events.voicePreview = { previews.append($0) }
        #expect(!client.submitVoicePreview("向上滚动", instantOnly: true))
        client.start()
        try await waitFor { client.supportsVoiceReview }
        // A fake transcriber must never be mistaken for a verified Studio endpoint.
        #expect(!client.permitsStudioInput(port: 3900, review: true))
        client.beginTalk()
        let samples = (0..<4_800).map { i in Int16(2800 * sin(0.1 * Double(i))) }
        client.sendAudio(PCMChunker.littleEndian(samples), seq: 1)
        client.endAudio()
        try await waitFor { !previews.isEmpty || !errors.isEmpty }
        #expect(previews == ["阿姨"] && live.isEmpty)
        #expect(lines.isEmpty && tasks.isEmpty && errors.isEmpty)
        try #require(client.submitVoicePreview("团子，下一页", instantOnly: true))
        try await waitFor { tasks.contains { $0.state == "done" && $0.planner_usage != nil } }
        #expect(tasks.last?.planner_usage == PlannerUsage(route: "instant", turns: 0, input: 0, output: 0))
        #expect(lines.count == 1 && lines[0].hasPrefix("scroll "))
        #expect(client.executor.postedCount == 0 && previews.count == 1)
        client.userStop()
        #expect(!client.submitVoicePreview("下一页", instantOnly: false))
    }
}
