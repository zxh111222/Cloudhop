import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

@Suite struct NamedButtonTests {
    let map = Mapping(shotW: 640, shotH: 480, display:
        DisplayGeometry(id: 11, x: 0, y: 0, widthPt: 640, heightPt: 480, scale: 2))
    let window = ButtonWindow(process: ProcessIdentity(pid: 29, startSec: 10, startUsec: 0), number: 55)

    @Test func uniqueEnabledVisibleButtonsOnly() {
        let area = CGRect(x: 100, y: 180, width: 80, height: 44)
        func usable(_ text: String = "保存", _ role: String = "AXButton", enabled: Bool = true, frame: CGRect? = nil) -> Bool {
            NamedButtons.usable(.init(role: role, name: text, bounds: frame ?? area, enabled: enabled),
                                label: "保存", in: map.bounds)
        }
        #expect(usable())
        #expect(!usable("不保存"))
        #expect(!usable("保存", "AXLink"))
        #expect(!usable(enabled: false))
        #expect(!usable(frame: area.offsetBy(dx: -110, dy: 0)))
        #expect(!usable(frame: .zero))
    }

    @Test func scopedReceiptMustAdvanceAndExpire() {
        let r = ButtonReceipt(key: "aim_1", window: window, mapping: map, seq: 12, time: 20)
        #expect(r.permits("aim_1", frame: 13, mapping: map, now: 21))
        #expect(!r.permits("aim_2", frame: 13, mapping: map, now: 21))
        #expect(!r.permits("aim_1", frame: 12, mapping: map, now: 21))
        #expect(!r.permits("aim_1", frame: 13, mapping: map, now: 26))
        #expect(!r.permits("aim_1", frame: 13, mapping: map, now: 19))
        let resized = Mapping(shotW: 600, shotH: 450, display: map.display)
        #expect(!r.permits("aim_1", frame: 13, mapping: resized, now: 22))
    }

    private func config() -> SessionConfig {
        var cfg = SessionConfig()
        cfg.ownerToken = "fixture"
        cfg.mode = .drive
        cfg.driveConsent = true
        return cfg
    }

    @MainActor @Test func capabilityNeedsASharingPairedDriveSession() {
        var cfg = config()
        func advertised() -> Bool {
            ClientSession(config: cfg, poster: RecordingPoster()).capabilities.contains("click.find")
        }
        #expect(advertised())
        for mode in [InputMode.guide, .background, .dryRun] {
            cfg.mode = mode
            #expect(!advertised())
        }
        cfg = config()
        cfg.ownerToken = nil
        #expect(!advertised())
        cfg = config()
        cfg.driveConsent = false
        #expect(!advertised())
        cfg = config()
        cfg.captureEnabled = false
        #expect(!advertised())
    }

    @MainActor @Test func aReplacedWindowOrCancelledClickCannotAdvanceTheList() async throws {
        let p = RecordingPoster()
        let s = ClientSession(config: config(), poster: p)
        s.brainVerified = true
        s.latest = map
        s.executor.checksDrivePointer = true
        s.executor.waitForPointer = { _ in }
        s.executor.mayPostPointer = { true }
        s.executor.pointerLocation = { (140, 202) }
        let point = CGPoint(x: 140, y: 202)
        let received = TestReceipts<String>()
        s.events.commandDone = { _, out in received.record(out.error ?? out.via) }
        func issue(_ n: UInt32, _ target: ButtonWindow, _ previous: String, _ valid: Bool = true) {
            s.frames[n] = map
            s.lastFrameSeq = n
            var c = WireCommand(cmdID: "c_\(n)", line: "click 140 202", frameSeq: n, mode: "drive")
            c.aim_id = "aim_\(n)"
            s.aimLocks["aim_\(n)"] = AimLock(seq: n, mapping: map, point: point, pixel: (140, 202),
                                            role: "AXButton", verify: { valid }, buttonWindow: target, previous: previous)
            s.queue = [c]
            s.pump()
        }
        issue(1, window, "start")
        #expect(try await received.next() == "hid-events")
        #expect(s.lastButton?.key == "aim_1" && s.pendingButton == nil)
        issue(2, window, "aim_1")
        #expect(try await received.next() == "hid-events")
        #expect(s.lastButton?.key == "aim_2")
        issue(3, ButtonWindow(process: window.process, number: 888), "aim_2")
        #expect(try await received.next() == "stale_target")
        #expect(s.lastButton == nil)
        issue(4, window, "aim_2")
        #expect(try await received.next() == "stale_target")
        issue(5, window, "start", false)
        #expect(try await received.next() == "stale_target")
        #expect(s.lastButton == nil && s.pendingButton == nil)
        #expect(p.log.filter { $0.0.kind == .mouseDown }.count == 2)
        issue(6, window, "start")
        #expect(try await received.next() == "hid-events")
        s.userStop()
        #expect(s.lastButton == nil && s.pendingButton == nil && s.aimLocks.isEmpty)
    }
}
