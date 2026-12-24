import AppKit
import ApplicationServices
import SkydiveCore

/// A probe never clicks. It can return one pixel in the original frame. The
/// AX reference stays on this Mac, for a second hit test after safety approval.
struct AimLock {
    let seq: UInt32
    let mapping: Mapping
    let point: CGPoint
    let pixel: (x: Int, y: Int)
    let role: String
    let verify: () -> Bool
    var buttonWindow: ButtonWindow?
    var previous: String?
}

enum AimReply {
    case matched(AimLock)
    case refused(String)
}

struct SpokenPoint {
    let id: String
    let mapping: Mapping
    let point: CGPoint
    let seq: UInt32
}

/// Some Macs report the Dock as covering the entire display even when a
/// normal window receives a hit. Restrict the exception to that exact system
/// image, window level and display geometry. The AX hit still has to agree.
enum WindowHit {
    static func dockSurface(_ row: [String: Any],
                            path: (pid_t) -> String? = SecureFieldMask.processPath,
                            onDisplay: (CGRect) -> Bool = { bounds in
                                Displays.all().contains { CGDisplayBounds($0.id) == bounds }
                            }) -> Bool {
        guard (row[kCGWindowLayer as String] as? NSNumber)?.int32Value == CGWindowLevelForKey(.dockWindow),
              let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
              let b = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
              path(pid) == "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock" else { return false }
        return onDisplay(rect)
    }

    static func owner(_ p: CGPoint) -> pid_t? {
        // No names, titles or values from the hit are read.
        guard AXPermission.trusted, let hit = AXNode.systemWide.element(at: p), hit.pid > 0 else { return nil }
        return hit.pid
    }
}

enum AimProbe {
    /// Check the app's hit node and at most three enclosing levels. No full
    /// accessibility tree walk, reading form values or querying other apps.
    static func control(_ app: AXNode, at p: CGPoint, pid: pid_t) -> AXNode? {
        var node = app.element(at: p)
        for _ in 0..<4 {
            guard let n = node, n.pid == pid else { return nil }
            let role = n.role
            if AXNode.textRoles.contains(role) || role == "AXSecureTextField" || role == "AXWindow" || role == "AXApplication" {
                return nil
            }
            if ClickPrecision.roles.contains(role), n.frame?.contains(p) == true, !n.isSecure { return n }
            node = n.parent
        }
        return nil
    }

    static func candidate(_ node: AXNode) -> ClickPrecision.Candidate? {
        let role = node.role
        guard ClickPrecision.roles.contains(role), !node.isSecure, let bounds = node.frame else { return nil }
        // Don't match an internal AX identifier, hidden value or a fuzzy prefix.
        let title = node.title
        let name = title.isEmpty ? node.label : title
        let label = name.isEmpty ? node.string(kAXHelpAttribute) ?? "" : name
        return .init(role: role, name: label, bounds: bounds, enabled: node.enabled)
    }

    /// Deterministic neighborhood in *points*, never scaled screenshot pixels.
    /// Only contacts in the same window are eligible. Two matches are a refusal.
    static func samples(around p: CGPoint) -> [CGPoint] {
        var points = [p]
        for delta: CGFloat in [8, 16] {
            points += [(-delta, 0), (delta, 0), (0, -delta), (0, delta)].map {
                CGPoint(x: p.x + $0.0, y: p.y + $0.1)
            }
        }
        for dx: CGFloat in [-11, 11] {
            for dy: CGFloat in [-11, 11] { points.append(CGPoint(x: p.x + dx, y: p.y + dy)) }
        }
        return points
    }

    /// A whole-screen query belongs to the visible window at the original
    /// point, even if the floating search bar is the key window. A sheet,
    /// a moved panel or an overlapping window must invalidate the lock.
    static func visibleWindow(at p: CGPoint, rows: [[String: Any]], own: pid_t,
                              ignored: Set<Int>, blocking: [CGRect],
                              dock: ([String: Any]) -> Bool = { WindowHit.dockSurface($0) },
                              hitOwner: (CGPoint) -> pid_t? = WindowHit.owner) -> (pid_t, CGWindowID)? {
        if blocking.contains(where: { $0.contains(p) }) { return nil }
        var hit: pid_t?
        for row in rows {
            guard (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let b = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.contains(p) else { continue }
            guard let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let number = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            if pid == own, ignored.contains(Int(number)) { continue }
            if dock(row) {
                guard hit == nil, let receiver = hitOwner(p), receiver > 0, receiver != pid else { return nil }
                hit = receiver
                continue
            }
            guard pid > 0, pid != own, hit == nil || hit == pid,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return nil }
            return (pid, number)
        }
        return nil
    }

    static func window(at p: CGPoint, bound: ProcessIdentity?) -> (pid_t, CGWindowID)? {
        if let bound {
            guard let w = CGEventPoster.windowID(pid: bound.pid, at: p) else { return nil }
            return (bound.pid, w)
        }
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let own = OwnWindows.snapshot()
        return visibleWindow(at: p, rows: rows, own: ProcessInfo.processInfo.processIdentifier,
                             ignored: own.clickThrough, blocking: own.takingClicks)
    }

    static func resolve(_ q: AimQuery, _ m: Mapping, _ bound: ProcessIdentity?) -> AimReply {
        let original = m.toGlobal(Double(q.x), Double(q.y))
        let p = CGPoint(x: original.x, y: original.y)
        guard AXPermission.trusted, let (pid, windowID) = window(at: p, bound: bound),
              pid != ProcessInfo.processInfo.processIdentifier,
              let process = ProcessIdentity.of(pid), bound == nil || process == bound
        else { return .refused("unavailable") }
        let app = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.08)
        var nodes: [AXNode] = []
        var choices: [ClickPrecision.Candidate] = []
        let end = ProcessInfo.processInfo.systemUptime + 0.25
        for at in samples(around: p) where m.bounds.contains(at) {
            if ProcessInfo.processInfo.systemUptime > end { return .refused("stale") }
            if choices.contains(where: { $0.bounds.contains(at) }) { continue }
            guard let node = control(app, at: at, pid: pid),
                  !nodes.contains(where: { CFEqual($0.element, node.element) }),
                  let item = candidate(node), item.bounds.contains(at),
                  item.bounds.width <= 480, item.bounds.height <= 120 else { continue }
            nodes.append(node)
            choices.append(item)
        }
        switch ClickPrecision.choose(choices, label: q.label, near: p, within: m.bounds) {
        case .mismatch: return .refused("mismatch")
        case .ambiguous: return .refused("ambiguous")
        case .unavailable: return .refused("unavailable")
        case let .matched(i, point):
            let node = nodes[i], item = choices[i]
            guard let pixel = m.toShot(point.x, point.y) else { return .refused("stale") }
            let check = {
                guard ProcessIdentity.stillBound(process, current: ProcessIdentity.of(pid)),
                      let target = window(at: point, bound: bound), target.0 == pid, target.1 == windowID,
                      let hit = control(app, at: point, pid: pid), CFEqual(hit.element, node.element),
                      let now = candidate(node), item.bounds == now.bounds, now.enabled,
                      now.role == item.role, now.name == item.name else { return false }
                return true
            }
            guard check() else { return .refused("stale") }
            return .matched(AimLock(seq: q.frame_seq, mapping: m, point: point, pixel: pixel, role: item.role, verify: check))
        }
    }
}

extension ClientSession {
    func answerAim(_ q: AimQuery, key: String) {
        func reply(_ status: String, _ entry: AXElementInfo? = nil) {
            var r = AXResult(queryID: key, app: nil, elements: entry.map { [$0] } ?? [])
            r.aim_status = status
            send(EventType.axResult, r)
        }
        let bound = capturer?.bound
        guard !stopped, brainVerified, capabilities.contains("click.aim"), framesHeld == nil,
              !config.isPrivate || bound != nil, config.targetApp == nil || bound != nil,
              key.hasPrefix("aim_"), key.utf8.count <= 64, aimLocks[key] == nil,
              !ClickPrecision.normalized(q.label).isEmpty, q.label.count <= 64,
              let m = frames[q.frame_seq], m == latest,
              q.x >= 0, q.x < m.shotW, q.y >= 0, q.y < m.shotH else { reply("stale"); return }
        if let find = q.find {
            guard capabilities.contains("click.find"), q.x == 0, q.y == 0, !inputUnfinished,
                  find == "start" || lastButton?.permits(find, frame: q.frame_seq, mapping: m, now: clock.now()) == true
            else { reply("stale"); return }
        }
        let ticket = generation
        let prior = q.find == "start" ? nil : lastButton?.window
        let lookup = findButton
        let probe = aimProbe
        axWork.async { [weak self] in
            guard let self, self.generation == ticket else { return }
            let result = q.find == nil ? probe(q, m, bound) : lookup(q, m, bound, prior)
            DispatchQueue.main.async {
                guard !self.stopped, self.generation == ticket, self.framesHeld == nil,
                      self.frames[q.frame_seq] == m, self.latest == m else { reply("stale"); return }
                switch result {
                case .refused(let why): reply(why)
                case .matched(let lock):
                    guard q.find == lock.previous, (lock.buttonWindow != nil) == (q.find != nil),
                          q.find == nil || prior == nil || lock.buttonWindow == prior else { reply("stale"); return }
                    if self.aimLocks.count >= 16 { self.aimLocks.removeAll() }
                    self.aimLocks[key] = lock
                    // No AX strings, neighboring labels, values, app or window names.
                    reply("matched", AXElementInfo(role: lock.role, x: lock.pixel.x, y: lock.pixel.y, w: 1, h: 1))
                }
            }
        }
    }

    func audioEndPayload(at p: CGPoint) -> JSONValue {
        var data: [String: JSONValue] = ["pointer": .object(["x": .number(p.x), "y": .number(p.y)])]
        spokenPoint = nil
        if !config.voiceReview, capabilities.contains("pointer.exact"), let m = latest,
           frames[lastFrameSeq] == m, framesHeld == nil, m.toShot(p.x, p.y) != nil {
            let id = UUID().uuidString
            spokenPoint = SpokenPoint(id: id, mapping: m, point: p, seq: lastFrameSeq)
            data["pointer_id"] = .string(id)
        }
        return .object(data)
    }
}

struct Landing {
    let mapping: Mapping?
    var verify: (() -> Bool)?
}

extension ClientSession {
    enum AimError: Error { case stale }

    func staleDrop(_ cmd: Command, seq: UInt32?) -> Bool {
        guard case .drag(_, _, let x, let y) = cmd else { return false }
        return history.isStale(seq: seq, now: clock.now(), point: (x, y))
    }

    /// Reject geometry changes irrespective of frame age. A frame sequence
    /// that has fallen out of the 64-frame cache cannot name a live target.
    func resolveLanding(_ wire: WireCommand, command: Command, base: Mapping?) throws -> Landing {
        let plain = Landing(mapping: base)
        if case .inspect = command, wire.aim_id == nil, wire.pointer_id == nil { return plain }
        guard let pixel = command.point else {
            if wire.aim_id != nil || wire.pointer_id != nil { throw AimError.stale }
            return plain
        }
        if let seq = wire.frame_seq {
            guard let m = frames[seq], m == base, m == latest else { throw AimError.stale }
        }
        if let key = wire.aim_id {
            guard wire.pointer_id == nil, case .click(_, _, .left, 1) = command,
                  let target = aimLocks.removeValue(forKey: key),
                  wire.frame_seq == target.seq, target.mapping == base,
                  framesHeld == nil, let mapping = base?.pinned(target.point, x: pixel.x, y: pixel.y)
            else { throw AimError.stale }
            if let window = target.buttonWindow {
                guard capabilities.contains("click.find"), wire.mode == "drive", let previous = target.previous,
                      previous == "start" || (lastButton?.window == window &&
                          lastButton?.permits(previous, frame: target.seq, mapping: target.mapping, now: clock.now()) == true)
                else { throw AimError.stale }
                lastButton = nil
                pendingButton = ButtonReceipt(key: key, window: window, mapping: target.mapping, seq: target.seq, time: clock.now())
            }
            return Landing(mapping: mapping, verify: target.verify)
        }
        if let key = wire.pointer_id {
            guard let anchor = spokenPoint, key == anchor.id else { throw AimError.stale }
            spokenPoint = nil
            switch command {
            case .click, .double, .scroll: break
            default: throw AimError.stale
            }
            guard let seq = wire.frame_seq, seq >= anchor.seq, frames[anchor.seq] == anchor.mapping,
                  anchor.mapping == base, framesHeld == nil,
                  let mapping = base?.pinned(anchor.point, x: pixel.x, y: pixel.y),
                  !history.isStale(seq: anchor.seq, now: clock.now(), point: pixel) else { throw AimError.stale }
            return Landing(mapping: mapping)
        }
        return plain
    }
}
