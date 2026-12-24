import Foundation

// Runs both production samplers and their diff stage against the same frame
// pair, alternating order. Digest checks keep the comparisons observable.
let w = 1280, h = 800, stride = w * 4
let repeats = 250
func measure(_ op: (Int) -> Int) -> (Double, Int) {
    var digest = 0
    let start = DispatchTime.now().uptimeNanoseconds
    for i in 0..<repeats { digest &+= op(i) }
    return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1000 / Double(repeats), digest)
}
func sample(_ tag: String, _ a: [UInt8], _ b: [UInt8]) {
    var old = UpstreamFrameGate(), new = FrameGate()
    var left: [Double] = [], right: [Double] = []
    a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in
        let buffers = [pa.baseAddress!, pb.baseAddress!]
        for pointer in buffers {
            let baseline = UpstreamFrameGate.grid(bytes: pointer, width: w, height: h, bytesPerRow: stride)
            let current = FrameGate.grid(bytes: pointer, width: w, height: h, bytesPerRow: stride)
            precondition(baseline == current)
            precondition(old.feed(baseline, width: w, height: h) == new.feed(current, width: w, height: h))
        }
        func before() -> (Double,Int) {
            measure { i in
                let grid = UpstreamFrameGate.grid(bytes: buffers[i & 1], width: w, height: h, bytesPerRow: stride)
                let d = old.feed(grid, width: w, height: h)
                return Int(grid[i % grid.count]) + (d?[2] ?? 0)
            }
        }
        func after() -> (Double,Int) {
            measure { i in
                let grid = FrameGate.grid(bytes: buffers[i & 1], width: w, height: h, bytesPerRow: stride)
                let d = new.feed(grid, width: w, height: h)
                return Int(grid[i % grid.count]) + (d?[2] ?? 0)
            }
        }
        for k in 0..<16 {
            let x: (Double,Int), y: (Double,Int)
            if k % 2 == 0 { x = before(); y = after() } else { y = after(); x = before() }
            precondition(x.1 == y.1)
            if k > 0 { left.append(x.0); right.append(y.0) }
        }
    }}
    let x = left.sorted()[7], y = right.sorted()[7]
    print(tag, String(format: "upstream=%.2f µs  cloudhop=%.2f µs  speedup=%.2fx  p95=%.2f/%.2f µs", x, y, x/y, left.max()!, right.max()!))
}
let a = [UInt8](repeating: 200, count: stride * h)
var b = a
for y in 282...297 { for x in 463...518 {
    for c in 0..<3 { b[y * stride + 4 * x + c] = 40 }
}}
sample("idle", a, a)
sample("text", a, b)
sample("full", a, [UInt8](repeating: 40, count: stride * h))
