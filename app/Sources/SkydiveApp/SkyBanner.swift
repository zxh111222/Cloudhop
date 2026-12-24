import SwiftUI
import SkydiveClient

/// Static vector drawing. It follows window appearance and has no timer or texture.
struct SkyBanner: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let night = scheme == .dark
        let stops: [UInt32] = night ? [0x112E4C, 0x143D60, 0x2166A0] : [0xEFF8FF, 0xDAF1FF, 0x8DCCFF]
        ZStack {
            LinearGradient(colors: stops.map { Color(nsColor: NSColor(hex: $0)) },
                           startPoint: .leading, endPoint: .trailing)
            Canvas { ctx, size in
                let w = size.width, h = size.height
                let scale = min(w / 640, h / 140)
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    .init(x: w - (640 - x) * scale, y: (y - 70) * scale + h / 2)
                }
                func polygon(_ a: [(CGFloat, CGFloat)], _ color: UInt32, _ alpha: Double = 1) {
                    var path = Path()
                    for (j, p) in a.enumerated() {
                        if j == 0 { path.move(to: point(p.0, p.1)) }
                        else { path.addLine(to: point(p.0, p.1)) }
                    }
                    path.closeSubpath()
                    ctx.fill(path, with: .color(Color(nsColor: NSColor(hex: color)).opacity(alpha)))
                }
                func cloud(_ x: CGFloat, _ y: CGFloat, _ k: CGFloat, opacity: Double) {
                    var path = Path()
                    func p(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { point(x + dx * k, y + dy * k) }
                    path.move(to: p(0, 0))
                    path.addCurve(to: p(19,-12), control1: p(0,-8), control2: p(10,-15))
                    path.addCurve(to: p(55,-10), control1: p(27,-33), control2: p(51,-32))
                    path.addCurve(to: p(76,0), control1: p(65,-13), control2: p(72,-8))
                    path.closeSubpath()
                    ctx.fill(path, with: .color(Color.white.opacity(opacity)))
                }
                let sky = night ? 0.18 : 0.56
                cloud(571, 44, 0.54, opacity: sky)
                cloud(354, 39, 0.42, opacity: sky)
                cloud(438, 106, 0.55, opacity: sky)
                polygon([(277,169), (405,106), (437,119), (509,87), (571,107), (640,61), (640,209), (277,209)], 0x60B5F6, night ? 0.18 : 0.28)
                polygon([(330,165), (476,120), (503,126), (570,92), (654,131), (654,208), (330,208)], 0x348EDA, night ? 0.28 : 0.34)
                polygon([(431,161), (538,127), (569,137), (651,94), (651,201), (431,201)], 0x227AC9, 0.42)
                var tail = Path()
                tail.move(to: point(306,143))
                tail.addCurve(to: point(436,71), control1: point(319,111), control2: point(409,112))
                tail.addCurve(to: point(401,74), control1: point(467,21), control2: point(381,30))
                tail.addCurve(to: point(502,71), control1: point(416,105), control2: point(478,87))
                ctx.stroke(tail, with: .color(night ? .white.opacity(0.74) : Color(nsColor: NSColor(hex: 0x308CD9))),
                           style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, dash: [4*scale, 6*scale]))
                ctx.withCGContext { context in
                    CloudArt.draw(in: context, frame: CGRect(origin: point(453, -2), size: CGSize(width: 121*scale, height: 121*scale)), sky: false)
                }
                cloud(571, 101, 1.12, opacity: sky)
                cloud(538, 127, 0.58, opacity: sky * 0.77)
                for (x,y,k): (CGFloat,CGFloat,CGFloat) in [(456,24,4),(392,92,3),(575,59,5),(610,18,2)] {
                    polygon([(x-k,y),(x-k/4,y-k/4),(x,y-k*1.4),(x+k/4,y-k/4),(x+k,y),
                             (x+k/4,y+k/4),(x,y+k*1.4),(x-k/4,y+k/4)], 0xFFFFFF, 0.9)
                }
            }
        }.accessibilityHidden(true)
    }
}
