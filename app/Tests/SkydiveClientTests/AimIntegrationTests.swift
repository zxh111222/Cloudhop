import AppKit
import ApplicationServices
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// Only the exact, freshly started test process can receive an AXPress.
/// Run via scripts/test_aim.sh on a Mac with AX already permitted.
@Suite(.serialized) struct AimIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CLOUDHOP_AIM_FIXTURE"] != nil))
    func neighboringButtonsAreCheckedAgainAtDispatch() async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["CLOUDHOP_AIM_FIXTURE"])
        let dir = URL(fileURLWithPath: fixture).deletingLastPathComponent()
        try #require(AXIsProcessTrusted(), "Test runner needs existing AX permission. No permission was requested.")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: fixture)
        process.arguments = [dir.path]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let pid = process.processIdentifier
        let identity = try #require(ProcessIdentity.of(pid))
        func read(_ name: String) async throws -> Data {
            for _ in 0..<125 {
                if let data = try? Data(contentsOf: dir.appendingPathComponent(name)) { return data }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            throw CocoaError(.fileReadNoSuchFile)
        }
        let positions = try JSONDecoder().decode([[Double]].self, from: await read("frames"))
        try #require(positions.count == 4)
        let m = Displays.mapping(for: Displays.main)
        try await Task.sleep(nanoseconds: 180_000_000)
        for (index, otherIndex, label) in [(1, 2, "保存"), (2, 1, "不保存")] {
            let r = positions[otherIndex]
            let p = CGPoint(x: otherIndex == 2 ? r[0] + 4 : r[0] + r[2] - 4, y: r[1] + r[3] * 0.5)
            let px = try #require(m.toShot(p.x, p.y))
            let json: [String: Any] = ["frame_seq": 21, "x": px.x, "y": px.y, "label": label]
            let q = try JSONDecoder().decode(AimQuery.self, from: JSONSerialization.data(withJSONObject: json))
            let start = ProcessInfo.processInfo.systemUptime
            let result = AimProbe.resolve(q, m, identity)
            guard case .matched(let lock) = result else {
                Issue.record("The test button could not be resolved: \(result)")
                return
            }
            let t = (ProcessInfo.processInfo.systemUptime - start) * 1000
            try #require(lock.verify())
            let expected = positions[index]
            let rect = CGRect(x: expected[0], y: expected[1], width: expected[2], height: expected[3])
            try #require(rect.contains(lock.point))
            let root = AXNode.application(pid: pid)
            let node = try #require(AimProbe.control(root, at: lock.point, pid: pid))
            try #require(node.pid == pid && process.isRunning && node.title == label)
            try #require(ProcessIdentity.of(pid) == identity)
            let executor = Executor(mode: .background, poster: RecordingPoster())
            let out = try #require(executor.axClick(node, planned: [], cursor: lock.point))
            try #require(out.ok && out.via == "ax-press")
            let selected = try await read("selected")
            try #require(String(data: selected, encoding: .utf8) == label)
            try FileManager.default.removeItem(at: dir.appendingPathComponent("selected"))
            print("Fixture AXPress selected \(label), corrected from neighbor in \(String(format: "%.1f", t)) ms")
            if index == 2 {
                try Data().write(to: dir.appendingPathComponent("move"))
                _ = try await read("moved")
                #expect(!lock.verify())
                print("Moving the fixture invalidated the original click.")
            }
        }
    }
}
