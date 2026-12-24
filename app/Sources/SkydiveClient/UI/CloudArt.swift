import CoreGraphics
import Foundation

/// The two sweeps of the Cloudhop wing in a top-left 100 x 100 view box.
/// The menu bar and small in-app marks keep a larger optical gap than the ICNS.
public enum CloudArt {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255,
            CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, a])!
    }

    static func parts(small: Bool) -> [CGPath] {
        let top = CGMutablePath()
        top.move(to: CGPoint(x: 8, y: 86))
        top.addCurve(to: CGPoint(x: 92, y: 10), control1: CGPoint(x: 25, y: 23), control2: CGPoint(x: 70, y: 50))
        top.addCurve(to: CGPoint(x: 8, y: 86), control1: CGPoint(x: 87, y: small ? 64 : 68),
                     control2: CGPoint(x: 38, y: small ? 38 : 46))
        top.closeSubpath()
        let bottom = CGMutablePath()
        bottom.move(to: CGPoint(x: small ? 18 : 8, y: 86))
        bottom.addCurve(to: CGPoint(x: 84, y: small ? 48 : 45),
                        control1: CGPoint(x: 38, y: small ? 56 : 41), control2: CGPoint(x: 66, y: small ? 77 : 66))
        bottom.addCurve(to: CGPoint(x: small ? 18 : 8, y: 86),
                        control1: CGPoint(x: 63, y: small ? 96 : 86), control2: CGPoint(x: 50, y: small ? 64 : 44))
        bottom.closeSubpath()
        return [bottom, top]
    }

    public static func draw(in ctx: CGContext, frame: CGRect, sky: Bool, small: Bool = false, template: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: frame.minX, y: frame.minY)
        ctx.scaleBy(x: frame.width / 100, y: frame.height / 100)
        func gradient(_ path: CGPath, _ stops: [UInt32], _ start: CGPoint, _ end: CGPoint) {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.addPath(path)
            if template {
                ctx.setFillColor(color(0x000000))
                ctx.fillPath()
            } else {
                ctx.clip()
                let values = stops.map { color($0) }
                let g = CGGradient(colorsSpace: space, colors: values as CFArray, locations: nil)!
                ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        if sky {
            let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                              cornerWidth: 24, cornerHeight: 24, transform: nil)
            gradient(tile, [0xF7FCFF, 0xE0EFFE, 0xF7FCFF], .zero, CGPoint(x: 100, y: 100))
            ctx.addPath(tile)
            ctx.setStrokeColor(color(0x86AECF, 0.32))
            ctx.setLineWidth(2)
            ctx.strokePath()
        }
        let layers = parts(small: small)
        gradient(layers[0], [0x0A68D3, 0x3AC8FF, 0x94F5FF, 0x10B7F7], CGPoint(x: 18, y: 68), CGPoint(x: 84, y: 54))
        gradient(layers[1], [0x1FB4FC, 0x006EF5, 0x0053CE, 0x00B7FF, 0x0078FC],
                 CGPoint(x: 16, y: 55), CGPoint(x: 92, y: 34))
    }
}
