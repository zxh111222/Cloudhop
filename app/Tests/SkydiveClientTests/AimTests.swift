import AppKit
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

@Suite(.serialized) struct AimTests {
    let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 2560, heightPt: 1440, scale: 1)
    var m: Mapping { Mapping(shotW: 1280, shotH: 720, display: display) }

    @MainActor func session() -> ClientSession {
        var config = SessionConfig()
        config.mode = .dryRun
        config.ownerToken = "isolated test"
        let s = ClientSession(config: config)
        s.frames[77] = m
        s.latest = m
        s.lastFrameSeq = 77
        s.brainVerified = true
        return s
    }

    @Test @MainActor func buttonsInAnOffscreenAppKitView() throws {
        // Actual NSButton hit testing, no window, no external input events.
        let board = NSView(frame: m.bounds)
        var buttons: [NSButton] = []
        var items: [ClickPrecision.Candidate] = []
        for index in 0..<10 {
            let button = NSButton(title: "目标\(index)", target: nil, action: nil)
            button.frame = CGRect(x: 340 + 23 * index, y: 340, width: 21, height: 20)
            board.addSubview(button)
            buttons.append(button)
            items.append(.init(role: "AXButton", name: button.title, bounds: button.frame))
        }
        var n = 0, before = 0, after = 0, sent = 0
        for i in 1...8 {
            for dx in -10...10 {
                for dy in -7...7 {
                    let center = buttons[i].frame
                    let x = Int(center.midX / 2) + dx, y = Int(center.midY / 2) + dy
                    let approx = m.toGlobal(Double(x), Double(y))
                    let p = CGPoint(x: approx.x, y: approx.y)
                    if board.hitTest(p) === buttons[i] { before += 1 }
                    n += 1
                    let result = ClickPrecision.choose(items, label: buttons[i].title, near: p, within: board.bounds)
                    guard case .matched(_, let point) = result, let px = m.toShot(point.x, point.y),
                          let exact = m.pinned(point, x: px.x, y: px.y) else { continue }
                    var held = HeldState()
                    let planned = try EventPlanner.plan(.click(x: px.x, y: px.y, button: .left, count: 1), mapping: exact, held: &held)
                    guard let down = planned.first(where: { $0.kind == .mouseDown }), let px = down.x, let py = down.y else { continue }
                    sent += 1
                    if board.hitTest(CGPoint(x: px, y: py)) === buttons[i] { after += 1 }
                }
            }
        }
        print("Adjacent NSButtons, points:", n, "inside before:", before, "after:", after, "wrong:", sent - after)
        #expect(n == 2520 && before > 0 && before < n && after == sent && after == n)
    }

    @Test @MainActor func singleUseOnlyForIntendedPixelAndSequence() throws {
        let s = session()
        let c = Command.click(x: 125, y: 101, button: .left, count: 1)
        let point = CGPoint(x: 250.25, y: 202.75)
        var w = WireCommand(cmdID: "c", line: "click 125 101", frameSeq: 77)
        w.aim_id = "aim_1"
        let lock = AimLock(seq: 77, mapping: m, point: point, pixel: (125, 101), role: "AXButton", verify: { true })
        s.aimLocks["aim_1"] = lock
        let landing = try s.resolveLanding(w, command: c, base: m)
        #expect(landing.mapping?.nativePoint == point)
        #expect(throws: ClientSession.AimError.stale) { try s.resolveLanding(w, command: c, base: m) }
        s.aimLocks["aim_1"] = lock
        #expect(throws: ClientSession.AimError.stale) {
            try s.resolveLanding(w, command: .click(x: 126, y: 101, button: .left, count: 1), base: m)
        }
        s.aimLocks["aim_1"] = lock
        w.pointer_id = "bogus"
        #expect(throws: ClientSession.AimError.stale) { try s.resolveLanding(w, command: c, base: m) }
        w.aim_id = nil
        w.pointer_id = nil
        w.frame_seq = 76
        #expect(throws: ClientSession.AimError.stale) { try s.resolveLanding(w, command: c, base: m) }
        w.frame_seq = 77
        var next = m
        next.display.x += 24
        s.latest = next
        #expect(throws: ClientSession.AimError.stale) { try s.resolveLanding(w, command: c, base: m) }
        // Inspect is a read of the turn's frame and remains valid.
        _ = try s.resolveLanding(w, command: .inspect(x: 40, y: 50, w: 16, h: 20), base: m)
    }

    @Test @MainActor func subpixelVoiceAndIndependentReview() throws {
        let s = session()
        let p = CGPoint(x: 174.75, y: 409.125)
        let payload = s.audioEndPayload(at: p)
        let stored = try #require(s.spokenPoint)
        guard case .object(let body) = payload else { Issue.record("missing point"); return }
        #expect(body["pointer"] == .object(["x": .number(p.x), "y": .number(p.y)]))
        var w = WireCommand(cmdID: "v", line: "double 87 204", frameSeq: 77)
        w.pointer_id = stored.id
        let landing = try s.resolveLanding(w, command: .double(x: 87, y: 204), base: m)
        #expect(landing.mapping?.nativePoint == p && s.spokenPoint == nil)
        #expect(throws: ClientSession.AimError.stale) { try s.resolveLanding(w, command: .double(x: 87, y: 204), base: m) }
        _ = s.audioEndPayload(at: p)
        s.userInput(.killAll)
        #expect(s.spokenPoint == nil)
    }

    @Test @MainActor func windowChangesCancelAnApprovedClickBeforePosting() async throws {
        for valid in [false, true] {
            let s = session()
            var result: ExecOutcome?
            s.events.commandDone = { _, out in result = out }
            var w = WireCommand(cmdID: "click", line: "click 65 45", frameSeq: 77, mode: "dry-run")
            w.aim_id = "aim_checked"
            s.aimLocks["aim_checked"] = AimLock(seq: 77, mapping: m, point: CGPoint(x: 130.25, y: 90.75),
                                                 pixel: (65, 45), role: "AXButton", verify: { valid })
            s.queue = [w]
            s.pump()
            for _ in 0..<100 where result == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            let out = try #require(result)
            #expect(out.ok == valid && s.aimLocks.isEmpty)
            if valid {
                #expect(out.cursor == CGPoint(x: 130.25, y: 90.75))
                #expect(out.planned.filter { $0.kind == .mouseDown }.count == 1)
            } else {
                #expect(out.error == "stale_target" && out.planned.isEmpty)
            }
        }
    }

    @Test func onlyAnExactDockSurfaceWithAnIndependentHitMayPassThrough() {
        let bounds = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let point = CGPoint(x: -760, y: 330)
        let path = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
        func row(_ pid: Int, _ id: Int, _ layer: Int) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowNumber as String: id, kCGWindowBounds as String: bounds.dictionaryRepresentation]
        }
        let dock = row(11, 51, Int(CGWindowLevelForKey(.dockWindow)))
        let app = row(22, 62, 0), other = row(23, 63, 0), ours = row(44, 77, 10)
        func surface(_ row: [String: Any]) -> Bool {
            WindowHit.dockSurface(row, path: { $0 == 11 ? path : nil }, onDisplay: { $0 == bounds })
        }
        #expect(surface(dock) && !surface(app) && !surface(row(11, 51, 0)))
        #expect(!WindowHit.dockSurface(dock, path: { _ in "/Applications/Dock" }, onDisplay: { _ in true }))
        #expect(!WindowHit.dockSurface(dock, path: { _ in path }, onDisplay: { _ in false }))
        func actual(_ rows: [[String: Any]], _ pid: pid_t?, ignore: Bool = false, block: Bool = false) -> CGWindowID? {
            AimProbe.visibleWindow(at: point, rows: rows, own: 44, ignored: ignore ? [77] : [],
                blocking: block ? [bounds] : [], dock: surface, hitOwner: { _ in pid })?.1
        }
        #expect(actual([dock, app], 22) == 62)
        #expect(actual([dock, app], nil) == nil && actual([dock, app], 11) == nil)
        #expect(actual([dock, other, app], 22) == nil && actual([other, app], 22) == 63)
        #expect(actual([ours, dock, app], 22) == nil)
        #expect(actual([ours, dock, app], 22, ignore: true) == 62)
        #expect(actual([ours, dock, app], 22, ignore: true, block: true) == nil)
        var surfaceRow = StackedWindow(x: -1440, y: 0, w: 1440, h: 900, isTarget: false)
        surfaceRow.hitThroughTo = 22
        var underlying = surfaceRow
        underlying.hitThroughTo = nil
        underlying.isTarget = true
        let click = [OSEvent(.mouseDown, x: -760, y: 330), OSEvent(.mouseUp, x: -760, y: 330)]
        let stack = [surfaceRow, underlying]
        #expect(CaptureSource.offTarget(click, stack: stack, pointer: (0,0)) != nil)
        #expect(CaptureSource.offTarget(click, stack: stack, pointer: (0,0), hitOwner: { _ in 22 }) == nil)
        #expect(CaptureSource.offTarget(click, stack: stack, pointer: (0,0), hitOwner: { _ in 11 }) != nil)
        #expect(CaptureSource.offTarget(click, stack: [surfaceRow], pointer: (0,0), hitOwner: { _ in 22 }) != nil)
        var hits: [Int32] = [22, 23]
        #expect(CaptureSource.offTarget(click, stack: stack, pointer: (0,0), hitOwner: { _ in hits.removeFirst() }) != nil)
    }

    @Test func aWindowGapHasNoFallbackAndTransparentRowsAreIgnored() {
        func row(_ id: Int, x: Int, alpha: Double) -> [String: Any] {
            [kCGWindowOwnerPID as String: 22, kCGWindowLayer as String: 0,
             kCGWindowAlpha as String: alpha, kCGWindowNumber as String: id,
             kCGWindowBounds as String: CGRect(x: x, y: 100, width: 80, height: 80).dictionaryRepresentation]
        }
        let windows = [row(88, x: 90, alpha: 0), row(77, x: 96, alpha: 1), row(66, x: 200, alpha: 1)]
        func hit(_ x: Int) -> CGWindowID? { CGEventPoster.windowID(in: windows, pid: 22, at: CGPoint(x: x, y: 130)) }
        #expect(hit(92) == nil && hit(120) == 77 && hit(175) == 77)
        #expect(hit(176) == nil && hit(190) == nil && hit(200) == 66)
    }
}
