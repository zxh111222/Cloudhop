import Foundation
import Testing
@testable import SkydiveCore

@Suite struct PrecisionTests {
    typealias Item = ClickPrecision.Candidate
    let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let save = Item(role: "AXButton", name: "保存", bounds: CGRect(x: 120, y: 80, width: 20, height: 20))
    let discard = Item(role: "AXButton", name: "不保存", bounds: CGRect(x: 141, y: 80, width: 20, height: 20))

    @Test func choosesExactNeighborOrNothing() {
        for x in [119, 121, 137, 140, 142, 149, 154] {
            let p = CGPoint(x: x, y: 92)
            #expect(ClickPrecision.choose([discard, save], label: "保存", near: p, within: screen)
                == .matched(index: 1, point: CGPoint(x: 130, y: 90)))
        }
        let p = CGPoint(x: 145, y: 90)
        #expect(ClickPrecision.choose([discard], label: "保存", near: p, within: screen) == .mismatch)
        #expect(ClickPrecision.choose([discard, save], label: "存", near: p, within: screen) == .mismatch)
        #expect(ClickPrecision.choose([save], label: "保存", near: CGPoint(x: 156, y: 91), within: screen) == .unavailable)
        #expect(ClickPrecision.choose([save], label: "保存", near: CGPoint(x: 152, y: 112), within: screen) == .unavailable)
        #expect(ClickPrecision.choose([save, save], label: "保存", near: p, within: screen) == .ambiguous)
        let duplicate = Item(role: "AXButton", name: "保存", bounds: discard.bounds)
        #expect(ClickPrecision.choose([save, duplicate], label: "保存", near: p, within: screen) == .ambiguous)
    }

    @Test func neverGuessesAnUnavailableOrUnsafeControl() {
        let guess = CGPoint(x: 131, y: 92)
        let disabled = Item(role: save.role, name: save.name, bounds: save.bounds, enabled: false)
        let secure = Item(role: "AXSecureTextField", name: save.name, bounds: save.bounds)
        let plain = Item(role: "AXStaticText", name: save.name, bounds: save.bounds)
        let clipped = CGRect(x: 122, y: 72, width: 36, height: 40)
        #expect(ClickPrecision.choose([disabled], label: "保存", near: guess, within: screen) == .ambiguous)
        #expect(ClickPrecision.choose([secure, plain], label: "保存", near: guess, within: screen) == .unavailable)
        #expect(ClickPrecision.choose([save], label: "保存", near: guess, within: clipped) == .ambiguous)
        #expect(ClickPrecision.choose([save], label: "", near: guess, within: screen) == .unavailable)
        #expect(ClickPrecision.normalized("  ＳＡＶＥ  as ") == "save as")
        #expect(ClickPrecision.normalized("Save\u{0} now") == "")
    }

    @Test func wideTargetsAreInsetNotPulledAcrossTheScreen() throws {
        let row = Item(role: "AXLink", name: "Settings", bounds: CGRect(x: 100, y: 88, width: 374, height: 22))
        for p in [CGPoint(x: 99, y: 96), CGPoint(x: 472, y: 101)] {
            let result = ClickPrecision.choose([row], label: "settings", near: p, within: screen)
            guard case .matched(_, let landing) = result else { Issue.record("expected a match"); return }
            #expect(row.bounds.contains(landing))
            #expect(hypot(landing.x - p.x, landing.y - p.y) < 12)
        }
    }

    @Test func finalEventPreservesNativePointAndOnlyApprovedPixel() throws {
        let displays = [
            DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 2560, heightPt: 1440, scale: 1),
            DisplayGeometry(id: 2, x: -1920, y: -420, widthPt: 1920, heightPt: 1080, scale: 2),
            DisplayGeometry(id: 3, x: 153.5, y: 31.25, widthPt: 512, heightPt: 384, scale: 2),
            DisplayGeometry(id: 4, x: 0, y: 0, widthPt: 1512, heightPt: 982, scale: 2),
            DisplayGeometry(id: 5, x: -3840, y: 100, widthPt: 3840, heightPt: 2160, scale: 1)
        ]
        var worstBefore = 0.0, worstAfter = 0.0
        var total = 0
        for d in displays {
            let (w, h) = Mapping.frameSize(widthPt: d.widthPt, heightPt: d.heightPt, scale: d.scale)
            let m = Mapping(shotW: w, shotH: h, display: d)
            for seed in 0..<2000 {
                let p = CGPoint(x: d.x + Double((seed * 193) % Int(d.widthPt)) + Double(seed % 4) * 0.25,
                                y: d.y + Double((seed * 211) % Int(d.heightPt)) + Double(seed % 5) * 0.2)
                let pixel = try #require(m.toShot(p.x, p.y))
                let old = m.toShot(p.x.rounded(), p.y.rounded()).map { m.toGlobal(Double($0.x), Double($0.y)) }
                if let old { worstBefore = max(worstBefore, hypot(old.x - p.x, old.y - p.y)) }
                let exact = try #require(m.pinned(p, x: pixel.x, y: pixel.y))
                var held = HeldState()
                let events = try EventPlanner.plan(.click(x: pixel.x, y: pixel.y, button: .left, count: 1),
                                                   mapping: exact, held: &held)
                for ev in events {
                    guard let x = ev.x, let y = ev.y else { Issue.record("missing coordinates"); return }
                    worstAfter = max(worstAfter, hypot(x - p.x, y - p.y))
                }
                if m.pinned(p, x: pixel.x + 1, y: pixel.y) != nil { Issue.record("unapproved pixel"); return }
                total += 1
            }
        }
        print("Native pointer sweep:", total, "max Euclidean error (pt):", worstBefore, "->", worstAfter)
        #expect(total == 10000 && worstAfter == 0 && worstBefore > 1)
    }
}
