import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// Inject a fake OS pointer. No desktop, accessibility request or event tap.
@Suite struct DriveDeliveryTests {
    private let map = Mapping(shotW: 640, shotH: 480, display:
        DisplayGeometry(id: 12, x: -640, y: 0, widthPt: 640, heightPt: 480, scale: 2))
    private let command = Command.click(x: 320, y: 140, button: .left, count: 1)

    private func setup(_ poster: RecordingPoster) -> Executor {
        let e = Executor(mode: .drive, poster: poster)
        e.checksDrivePointer = true
        e.mayPostPointer = { true }
        e.waitForPointer = { _ in }
        e.pointerLocation = { poster.log.isEmpty ? (10.0, 10.0) : (-320.0, 140.0) }
        return e
    }

    @Test func confirmsArrivalAndNeverReplaysAMove() {
        let p = RecordingPoster(), model = BuddyModel()
        let e = setup(p)
        var reads = 0
        e.pointerLocation = {
            reads += 1
            return reads < 4 ? (10.0, 10.0) : (-320.5, 140.0)
        }
        let out = e.execute(command, mapping: map)
        #expect(out.ok && out.pointerOrigin == CGPoint(x: 10, y: 10))
        #expect(p.log.map { $0.0.kind } == [.mouseMove, .mouseDown, .mouseUp])
        #expect(!out.observed.keys.contains("pointerOrigin"))
        model.preview(to: .zero)
        model.delivered(out)
        #expect(model.deliveries.count == 1 && model.deliveries.first?.clicks == 1)
        #expect(model.deliveries.first?.point == CGPoint(x: -319.5, y: 140.5))
        #expect(model.deliveries.first?.origin == CGPoint(x: 10, y: 10))
        #expect(!model.previewing && !model.flightRipples)
        model.setLabel("Thinking")
        #expect(model.pillText == "已点击 · 查看结果")
        model.setLabel("Listening")
        #expect(model.pillText == "正在听")
        model.showError("权限已变更")
        #expect(model.pillText == "权限已变更")
        model.setLabel("Working")
        model.advance(pointer: .zero, now: BuddyModel.now + 1)
        #expect(model.deliveries.isEmpty && model.ripple == nil)
        #expect(model.pillText == "正在操作")
        #expect(model.pose.tip.x > -300 && model.pose.tip.y >= 160)
    }

    @Test func movingDoesNotMeanClicking() {
        let p = RecordingPoster(), model = BuddyModel()
        let e = setup(p)
        let out = e.execute(.move(x: 320, y: 140), mapping: map)
        #expect(out.ok && p.log.map { $0.0.kind } == [.mouseMove])
        for _ in 0..<6 { model.delivered(out) }
        #expect(model.deliveries.count == 3 && model.deliveries.allSatisfy { $0.clicks == 0 })
        model.clearDeliveries()
        model.visible = false
        model.delivered(out)
        #expect(model.deliveries.isEmpty)
        model.visible = true
        var other = out
        other.via = "pid-events"
        model.delivered(other)
        model.delivered(ExecOutcome(ok: true, via: "hid-events", cursor: .zero))
        #expect(model.deliveries.isEmpty)
    }

    @Test(arguments: ["offset", "user", "moved", "denied", "cancelled", "late", "window"])
    func refusesBeforeDown(_ scenario: String) {
        let p = RecordingPoster(), model = BuddyModel()
        let e = setup(p)
        var stopped = false
        e.mayPostPointer = { scenario != "denied" }
        e.waitForPointer = { _ in if scenario == "cancelled" || scenario == "user" { stopped = true } }
        e.pointerLocation = {
            if scenario == "offset" || (stopped && (scenario == "user" || scenario == "late")) { return (-318.0, 140.0) }
            return (-320, 140)
        }
        let out = e.execute(command, mapping: map, confirmed: false, project: nil, recheck: {
            stopped = true
            return scenario != "moved"
        }, current: { !(scenario == "cancelled" && stopped) && scenario != "window" })
        model.delivered(out)
        #expect(!out.ok && out.pointerOrigin == nil && model.deliveries.isEmpty)
        #expect(p.log.map { $0.0.kind } == (["denied", "window"].contains(scenario) ? [] : [.mouseMove]))
        if ["offset", "cancelled", "user", "late"].contains(scenario) { #expect(out.error == "pointer_interrupted") }
        if scenario == "moved" { #expect(out.error == "stale_target") }
        #expect(e.held.isEmpty)
    }
}
