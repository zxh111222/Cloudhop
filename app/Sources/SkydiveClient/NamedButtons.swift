import AppKit
import ApplicationServices
import SkydiveCore

/// A chain is valid only inside the same process instance, visible window
/// and capture geometry. This identity and the AX nodes never go on the wire.
struct ButtonWindow: Equatable {
    let process: ProcessIdentity
    let number: CGWindowID
}

struct ButtonReceipt {
    let key: String
    let window: ButtonWindow
    let mapping: Mapping
    let seq: UInt32
    let time: Double

    func permits(_ previous: String, frame: UInt32, mapping: Mapping, now: Double) -> Bool {
        key == previous && seq < frame && self.mapping == mapping && now >= time && now - time < 6
    }
}

/// For explicit ordered lists only. Search the focused window for one exact
/// AXButton. No text values, field descendants, menu bar or hidden windows.
enum NamedButtons {
    static func usable(_ item: ClickPrecision.Candidate, label: String, in visible: CGRect) -> Bool {
        let r = item.bounds
        return item.role == "AXButton" && item.enabled && (6...480).contains(r.width) && (6...120).contains(r.height)
            && visible.contains(r) && !label.isEmpty && ClickPrecision.normalized(item.name) == label
    }

    static func ordinaryWindow(_ node: AXNode) -> Bool {
        node.role == "AXWindow" && (node.attr(kAXModalAttribute) as? Bool) != true
            && !["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(node.subrole)
    }

    /// A failed or partial walk is never evidence of a unique match.
    static func find(in root: AXNode, pid: pid_t, label: String, mapping: Mapping,
                     until deadline: Double) -> (AXNode, ClickPrecision.Candidate)? {
        let cap = 600
        var stack = [root]
        var visited = 0
        var match: (AXNode, ClickPrecision.Candidate)?
        while let node = stack.popLast() {
            visited += 1
            guard visited <= cap, ProcessInfo.processInfo.systemUptime < deadline, node.pid == pid else { return nil }
            let role = node.role
            guard !role.isEmpty, !["AXSheet", "AXDialog", "AXPopover", "AXMenu"].contains(role) else { return nil }
            if AXNode.textRoles.contains(role) || role == "AXSecureTextField" || node.isSecure { continue }
            if role == "AXButton" {
                let title = node.title
                let name = title.isEmpty ? node.label : title
                if ClickPrecision.normalized(name) == label {
                    guard match == nil, let rect = node.frame,
                          let enabled = node.attr(kAXEnabledAttribute) as? Bool else { return nil }
                    let item = ClickPrecision.Candidate(role: role, name: name, bounds: rect, enabled: enabled)
                    guard usable(item, label: label, in: mapping.bounds) else { return nil }
                    match = (node, item)
                }
                continue
            }
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(node.element, kAXChildrenAttribute as CFString, &value)
            if result == .attributeUnsupported || result == .noValue { continue }
            guard result == .success, let children = value as? [AXUIElement],
                  visited + stack.count + children.count <= cap else { return nil }
            stack.append(contentsOf: children.map(AXNode.init))
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        return match
    }

    static func resolve(_ q: AimQuery, _ m: Mapping, _ bound: ProcessIdentity?, _ prior: ButtonWindow?) -> AimReply {
        let name = ClickPrecision.normalized(q.label)
        guard !name.isEmpty, AXPermission.trusted, let front = Apps.frontmost,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let process = ProcessIdentity.of(front.processIdentifier),
              bound == nil || process == bound, prior == nil || prior?.process == process else { return .refused("stale") }
        let app = AXNode.application(pid: process.pid)
        AXUIElementSetMessagingTimeout(app.element, 0.06)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.38
        guard let root = app.node(kAXFocusedWindowAttribute), ordinaryWindow(root),
              let (node, item) = find(in: root, pid: process.pid, label: name, mapping: m, until: deadline)
        else { return .refused("unavailable") }

        let center = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        guard let pixel = m.toShot(center.x, center.y),
              let (pid, number) = AimProbe.window(at: center, bound: nil), pid == process.pid else { return .refused("stale") }
        let window = ButtonWindow(process: process, number: number)
        guard prior == nil || prior == window else { return .refused("stale") }

        let check = {
            guard Apps.frontmost?.processIdentifier == pid,
                  ProcessIdentity.stillBound(process, current: ProcessIdentity.of(pid)),
                  let current = app.node(kAXFocusedWindowAttribute), CFEqual(current.element, root.element), ordinaryWindow(current),
                  let top = AimProbe.window(at: center, bound: nil), top.0 == pid, top.1 == number,
                  let hit = AimProbe.control(app, at: center, pid: pid), CFEqual(hit.element, node.element),
                  let fresh = AimProbe.candidate(hit), fresh.bounds == item.bounds, fresh.name == item.name,
                  (hit.attr(kAXEnabledAttribute) as? Bool) == true,
                  usable(fresh, label: name, in: m.bounds) else { return false }
            return true
        }
        guard check() else { return .refused("stale") }
        var lock = AimLock(seq: q.frame_seq, mapping: m, point: center, pixel: pixel, role: item.role, verify: check)
        lock.buttonWindow = window
        lock.previous = q.find
        return .matched(lock)
    }
}
