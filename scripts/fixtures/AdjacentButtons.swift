// Only for scripts/test_aim.sh. Non-activating, behind other windows. No
// screen recording, real pointer moves or global events. Quit after 15 s.
import AppKit

final class Board: NSObject {
    let folder: URL
    let window = NSPanel(contentRect: CGRect(x: 50, y: 80, width: 224, height: 54),
                         styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
    var buttons = [NSButton]()
    var moved = false
    init(_ path: String) {
        folder = URL(fileURLWithPath: path)
        super.init()
        window.title = "Cloudhop · 点击测试"
        window.isFloatingPanel = false
        window.hidesOnDeactivate = false
        window.level = .normal
        for (i, title) in ["上一个", "保存", "不保存", "下一个"].enumerated() {
            let b = NSButton(title: title, target: self, action: #selector(hit(_:)))
            b.frame = CGRect(x: 6 + i * 53, y: 12, width: 51, height: 27)
            b.bezelStyle = .smallSquare
            b.setAccessibilityLabel(title)
            window.contentView?.addSubview(b)
            buttons.append(b)
        }
        window.orderBack(nil)
        let height = CGDisplayBounds(CGMainDisplayID()).height
        let frames = buttons.map { b -> [Double] in
            let r = window.convertToScreen(b.convert(b.bounds, to: nil))
            return [r.minX, height - r.maxY, r.width, r.height]
        }
        try? JSONEncoder().encode(frames).write(to: folder.appendingPathComponent("frames"), options: .atomic)
    }

    @objc func hit(_ button: NSButton) {
        try? button.title.write(to: folder.appendingPathComponent("selected"), atomically: true, encoding: .utf8)
    }

    func tick() {
        if !moved, FileManager.default.fileExists(atPath: folder.appendingPathComponent("move").path) {
            moved = true
            window.setFrameOrigin(CGPoint(x: window.frame.minX + 31, y: window.frame.minY + 19))
            try? Data().write(to: folder.appendingPathComponent("moved"))
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let board = Board(CommandLine.arguments[1])
Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in board.tick() }
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { NSApp.terminate(nil) }
app.run()
