// Use app/scripts/make_icon.sh to compile with the in-app vector artist.
import AppKit
import CoreGraphics
import Foundation

func drawIcon(size px: Int, art: CGImage) -> NSBitmapImageRep {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext

    // Flip to top-left origin so art coordinates match SwiftUI directly.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // Standard macOS Big Sur+ icon inset (~9.7% margin, continuous-feel rounded rect).
    let inset = s * (100.0 / 1024.0)
    let box = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = box.width * 0.23
    let squircle = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle outer elevation shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.032, color: CloudArt.color(0x114678, 0.24))
    ctx.addPath(squircle)
    ctx.setFillColor(CloudArt.color(0xE8F3FF))
    ctx.fillPath()
    ctx.restoreGState()

    // Lay the opal wing tile into the macOS icon's standard safe area.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    ctx.interpolationQuality = .high
    ctx.translateBy(x: box.minX, y: box.maxY)
    ctx.scaleBy(x: box.width / 1108, y: -box.height / 1090)
    ctx.draw(art, in: CGRect(x: -66, y: -78, width: 1254, height: 1254))
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

@main enum ExportIcon {
    static func main() throws {
        let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "app/Resources/AppIcon.icns"
        let artPath = ProcessInfo.processInfo.environment["CLOUDHOP_ICON_ART"] ?? "app/Resources/CloudhopWing.png"
        guard let art = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: artPath)))?.cgImage else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fm = FileManager.default
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Cloudhop-\(ProcessInfo.processInfo.processIdentifier).iconset")
        try? fm.removeItem(at: tmpDir)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // iconset names: icon_<pt>x<pt>.png and the 2x variant with an "@2x" suffix.
        let specs: [(String, Int)] = [16, 32, 128, 256, 512].flatMap { pt in
            [1, 2].map { scale in ("icon_\(pt)x\(pt)\(scale == 2 ? "@" + "2x" : "").png", pt * scale) }
        }

        for (name, px) in specs {
            let rep = drawIcon(size: px, art: art)
            let data = rep.representation(using: .png, properties: [:])!
            try data.write(to: tmpDir.appendingPathComponent(name))
        }

        let outURL = URL(fileURLWithPath: outPath)
        try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        proc.arguments = ["-c", "icns", tmpDir.path, "-o", outURL.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
            exit(1)
        }

        // Keep a 512px preview copy only if SKYDIVE_ICON_PREVIEW is set.
        if let preview = ProcessInfo.processInfo.environment["SKYDIVE_ICON_PREVIEW"], !preview.isEmpty {
            try? fm.removeItem(atPath: preview)
            try fm.copyItem(at: tmpDir.appendingPathComponent("icon_512x512.png"), to: URL(fileURLWithPath: preview))
        }

        try? fm.removeItem(at: tmpDir)
        print("wrote \(outURL.path)")
    }
}
