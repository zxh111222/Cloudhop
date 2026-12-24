import Testing
@testable import SkydiveClient

struct SkyPixelsTests {
    @Test func sizingAndShortBuffers() {
        var gate = FrameGate()
        var g = [UInt8](repeating: 80, count: FrameGate.cols * FrameGate.rows)
        #expect(gate.feed([], width: 10, height: 5) == nil)
        #expect(gate.feed(g, width: 320, height: 200) == [0,0,320,200])
        #expect(gate.feed(g, width: 43, height: 25) == [0,0,43,25])
        g[0] = 87
        #expect(gate.feed(g, width: 43, height: 25) == [0,0,1,1])
        g[g.count - 1] = 88
        #expect(gate.feed(g, width: 43, height: 25) == [42,24,1,1])
        #expect(gate.feed(g, width: 0, height: 25) == nil)
        #expect(gate.feed(g, width: 43, height: 25) == nil)
        gate.reset()
        #expect(gate.feed(g, width: 43, height: 25) == [0,0,43,25])
    }

    @Test func gridMatchesReferenceWithPaddedRows() {
        for (w, h) in [(1,1), (7, 13), (256, 160), (873, 581), (1280, 800), (1775, 992)] {
            let stride = 4 * w + 11
            var pixels = [UInt8](repeating: 0, count: stride * h)
            for i in pixels.indices { pixels[i] = UInt8(truncatingIfNeeded: i &* 73 ^ (i >> 6)) }
            let got = pixels.withUnsafeBytes {
                FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: stride)
            }
            var expected: [UInt8] = []
            for y in 0..<160 {
                let row = ((y * h + h / 2) / 160) * stride
                for x in 0..<256 {
                    let i = row + 4 * ((x * w + w / 2) / 256)
                    let sum = 29 * Int(pixels[i]) + 150 * Int(pixels[i+1]) + 77 * Int(pixels[i+2])
                    expected.append(UInt8(sum >> 8))
                }
            }
            #expect(got == expected)
            let invalid = pixels.withUnsafeBytes {
                FrameGate.grid(bytes: $0.baseAddress!, width: w, height: h, bytesPerRow: 4 * w - 1)
            }
            #expect(invalid.isEmpty)
        }
    }

    @Test func vectorBoundsMatchScalarOnRandomSparseAndDenseFrames() {
        var seed: UInt64 = 72890754
        func rand(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(n))
        }
        for threshold in [0,6,127,254,255] {
            var gate = FrameGate(threshold: threshold)
            var baseline = [UInt8](repeating: 0, count: 256 * 160)
            _ = gate.feed(baseline, width: 1280, height: 800)
            for k in 0..<70 {
                var new = baseline
                for _ in 0..<[0,1,3,33,1000,40000][k % 6] { new[rand(new.count)] = UInt8(rand(256)) }
                var x1 = 256, y1 = 160, x2 = -1, y2 = -1
                for i in new.indices where abs(Int(new[i]) - Int(baseline[i])) > threshold {
                    x1 = min(x1, i % 256); x2 = max(x2, i % 256)
                    y1 = min(y1, i / 256); y2 = max(y2, i / 256)
                }
                let expected = x2 < 0 ? nil : [x1 * 5,y1 * 5,(x2 - x1 + 1) * 5,(y2 - y1 + 1) * 5]
                #expect(gate.feed(new, width: 1280, height: 800) == expected)
                if expected != nil { baseline = new }
            }
        }
    }

    @Test func chineseKeyboardPrefersMainPeriodButKeepsLocalKeys() {
        let ascii = [".": KeyStroke(code: 47), "/": KeyStroke(code: 44), "a": KeyStroke(code: 0)]
        var current = [".": KeyStroke(code: 65), "。": KeyStroke(code: 47), "/": KeyStroke(code: 26, flags: 1)]
        KeyboardLayout.mergeASCII(ascii, into: &current)
        #expect(current["."]?.code == 47 && current["。"]?.code == 47)
        #expect(current["a"]?.code == 0 && current["/"] == KeyStroke(code: 26, flags: 1))
    }
}
