import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// The clocks and the activity indicator can animate on opposite sides of
/// an unchanged button during one model turn. All pixels here are fabricated.
@Suite struct PointerFreshnessTests {
    func delta(_ indices: [Int], width: Int = 1280, height: Int = 720) throws -> ([Int], FrameHistory.LocalChanges) {
        var gate = FrameGate()
        var grid = [UInt8](repeating: 0, count: FrameGate.cols * FrameGate.rows)
        #expect(gate.feed(grid, width: width, height: height) != nil)
        #expect(gate.changedTiles == nil)
        for index in indices { grid[index] = 200 }
        let change = gate.feed(grid, width: width, height: height)
        let rect = try #require(change)
        let tiles = try #require(FrameHistory.LocalChanges(width: width, height: height, rows: gate.changedTiles))
        #expect(gate.feed(grid, width: width, height: height) == nil && gate.changedTiles == nil)
        return (rect, tiles)
    }

    @Test func twoChangesDoNotInvalidateTheGapButRealChangesStillStop() throws {
        let end = FrameGate.cols * FrameGate.rows - 1
        let (rect, sparse) = try delta([0, end])
        #expect(rect == [0, 0, 1280, 720])
        var h = FrameHistory()
        h.record(seq: 1, ts: 0, changedRect: nil)
        h.record(seq: 2, ts: 0.5, changedRect: rect)
        #expect(h.isStale(seq: 1, now: 2, point: (640, 360))) // conservative fallback
        h = FrameHistory()
        h.record(seq: 1, ts: 0, changedRect: nil)
        h.record(seq: 2, ts: 0.5, changedRect: rect, local: sparse)
        h.record(seq: 3, ts: 1.1, changedRect: [])
        #expect(!h.isStale(seq: 1, now: 3.8, point: (640, 360)))
        #expect(h.isStale(seq: 1, now: 3.8, point: (30, 15)))
        #expect(h.isStale(seq: 1, now: 3.8, point: (1279, 719)))
        #expect(h.isStale(seq: 1, now: 3.8))
        let (r, center) = try delta([0, 80 * FrameGate.cols + 128, end])
        h.record(seq: 4, ts: 1.3, changedRect: r, local: center)
        h.record(seq: 5, ts: 1.5, changedRect: rect, local: sparse)
        #expect(h.isStale(seq: 1, now: 3.8, point: (640, 360)))
        #expect(h.isStale(seq: 1, now: 3.8, point: (592, 312)))
        #expect(!h.isStale(seq: 4, now: 3.8, point: (640, 360)))
        #expect(FrameHistory.LocalChanges(width: 10, height: 10, rows: [0]) == nil)
        #expect(FrameHistory.LocalChanges(width: 10, height: 10, rows: Array(repeating: 0, count: 40)) == nil)
    }

    @Test func neverExcludesASampledChangeAfterRescaling() throws {
        let indices = (0..<73).map { ($0 * 1151) % (256 * 160) }
        for (w, h) in [(1, 1), (47, 39), (811, 533), (1280, 720), (1920, 1187)] {
            let (_, tiles) = try delta(indices, width: w, height: h)
            var missed = 0
            for i in indices {
                let x = i % 256, y = i / 256
                for radius in [0, 48] {
                    for a in [max(0, x * w / 256 - radius), min(w-1, ((x+1)*w+255)/256+radius)] {
                        for b in [max(0, y * h / 160 - radius), min(h-1, ((y+1)*h+159)/160+radius)] {
                            if !tiles.intersects(x: a, y: b, radius: radius) { missed += 1 }
                        }
                    }
                }
            }
            #expect(missed == 0)
        }
    }

    @MainActor @Test func delayedClickAndMoveReachTheRealDispatchPathOnlyForAnUnchangedTarget() async throws {
        let end = FrameGate.cols * FrameGate.rows - 1
        for center in [false, true] {
            for verb in ["click", "move"] {
                let poster = RecordingPoster()
                var cfg = SessionConfig()
                cfg.mode = .drive
                cfg.driveConsent = true
                cfg.ownerToken = "fixture"
                let s = ClientSession(config: cfg, poster: poster)
                s.brainVerified = true
                let m = Mapping(shotW: 1280, shotH: 720, display:
                    DisplayGeometry(id: 7, x: -1280, y: 0, widthPt: 1280, heightPt: 720, scale: 2))
                s.latest = m
                s.frames = [1: m, 2: m]
                let (rect, local) = try delta([0, end] + (center ? [256*80+128] : []))
                s.history.record(seq: 1, ts: s.clock.now() - 3.7, changedRect: nil)
                s.history.record(seq: 2, ts: s.clock.now() - 0.35, changedRect: rect, local: local)
                let result = TestReceipts<String>()
                s.events.commandDone = { _, out in result.record(out.error ?? out.via) }
                s.queue = [WireCommand(cmdID: "one", line: "\(verb) 640 360", frameSeq: 1, mode: "drive")]
                s.pump()
                let status = try await result.next()
                if center {
                    #expect(status == "stale_target" && poster.log.isEmpty)
                } else {
                    #expect(status == "hid-events")
                    #expect(poster.log.map { $0.0.kind } == (verb == "click" ? [.mouseMove, .mouseDown, .mouseUp] : [.mouseMove]))
                }
            }
        }
    }
}
