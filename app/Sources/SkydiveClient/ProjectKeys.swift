import AppKit
import ApplicationServices
import SkydiveCore

/// Only the profile and a short-lived nonce travel to the paired service.
/// The pid, window, title fingerprint and AX checks never leave this Mac.
public enum ProjectEditor: String {
    case blender, jianying

    public init?(bundle: String?) {
        switch bundle?.lowercased() {
        case "org.blenderfoundation.blender": self = .blender
        case "com.lemon.lvpro": self = .jianying
        default: return nil
        }
    }

    static let timeline: Set<String> = ["left", "right", "space"]
    static let blenderKeys: Set<String> = [
        "numpad1", "numpad3", "numpad7", "control+numpad1", "control+numpad3", "control+numpad7",
        "numpad0", "numpad5", "numpaddecimal", "home", "tab", "shift+a", "control+a", "f3",
        "n", "t", "option+z", "shift+z", "shift+option+z", "control+1", "control+2",
        "shift+left", "shift+right", "up", "down"
    ]

    func accepts(_ keys: [String]) -> Bool {
        let chord = keys.joined(separator: "+")
        if Self.timeline.contains(chord) { return true }
        return self == .blender ? Self.blenderKeys.contains(chord) : chord == "cmd+b"
    }

    // With the pointer outside its window Blender can ignore even frame
    // arrows. Do not claim a successful operation in that case.
    var needsPointer: Bool { self == .blender }
}

/// Fetch a related group in one AX round trip. Unsupported optional
/// attributes arrive as individual AXError values, not screen text.
private struct ProjectAX {
    let fields: [String: AnyObject]

    init?(_ element: AXNode, _ names: [String]) {
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element.element, names as CFArray, [], &values)
        if status == .notImplemented {
            // A custom AX bridge may implement only individual attribute reads.
            // A timeout, a lost element or a permission failure always stops.
            var single = [String: AnyObject]()
            for name in names {
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element.element, name as CFString, &value)
                if error == .attributeUnsupported || error == .noValue { continue }
                guard error == .success, let value else { return nil }
                single[name] = value
            }
            fields = single
            return
        }
        guard status == .success, let result = values as? [AnyObject], result.count == names.count else { return nil }
        var present = [String: AnyObject]()
        for (name, value) in zip(names, result) {
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                var error = AXError.failure
                guard AXValueGetValue(value as! AXValue, .axError, &error),
                      error == .attributeUnsupported || error == .noValue else { return nil }
                continue
            }
            if !(value is NSNull) { present[name] = value }
        }
        fields = present
    }

    func node(_ name: String) -> AXNode? {
        guard let value = fields[name], CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXNode(value as! AXUIElement)
    }

    var role: String { fields[kAXRoleAttribute] as? String ?? "" }
    var subrole: String { fields[kAXSubroleAttribute] as? String ?? "" }
    var frame: CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let p = fields[kAXPositionAttribute], let s = fields[kAXSizeAttribute],
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static let focus = [kAXRoleAttribute, kAXSubroleAttribute, "AXEditable"]
    static let window = focus + [kAXPositionAttribute, kAXSizeAttribute, kAXModalAttribute, "AXSheets", kAXChildrenAttribute]
}

struct ProjectWindow: Equatable {
    let editor: ProjectEditor
    let process: ProcessIdentity
    let window: CGWindowID
    let area: CGRect
    let title: Int?

    // Blender adds this marker after the first timeline step, even on the
    // factory cube. Keep the full document identity and every other change.
    static func fingerprint(_ title: String?, editor: ProjectEditor?) -> Int? {
        guard let title else { return nil }
        if editor == .blender && title.hasPrefix("* ") {
            return String(title.dropFirst(2)).hashValue
        }
        return title.hashValue
    }

    static func top(_ pid: pid_t, rows: [[String: Any]], editor: ProjectEditor? = nil) -> (CGWindowID, CGRect, Int?)? {
        for row in rows {
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { continue }
            // A small dialog or popup must block, never look behind it.
            guard let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id != 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  r.width >= 360, r.height >= 220 else { return nil }
            let name = fingerprint(row[kCGWindowName as String] as? String, editor: editor)
            return (id, r, name)
        }
        return nil
    }

    static func read(app: NSRunningApplication, scope: ProcessIdentity?) -> ProjectWindow? {
        guard !app.isTerminated, let kind = ProjectEditor(bundle: app.bundleIdentifier),
              let process = ProcessIdentity.of(app.processIdentifier), scope == nil || scope == process,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]], let (id, area, title) = top(process.pid, rows: rows, editor: kind) else { return nil }
        return ProjectWindow(editor: kind, process: process, window: id, area: area, title: title)
    }

    static func mayFocus(_ role: String, subrole: String, modal: Bool, editable: Bool) -> Bool {
        guard !modal, !editable, !AXSearch.isSecure(role: role, subrole: subrole),
              !AXNode.textRoles.contains(role) else { return false }
        return ["AXWindow", "AXGroup", "AXLayoutArea", "AXScrollArea", "AXImage", "AXSplitGroup",
                "AXUnknown", "AXApplication", "AXCanvas", "AXPanel"].contains(role)
    }

    /// Called on the serialized input queue. Never activate another app.
    func check(keys: [String], panelAllowed: Bool) -> String? {
        let pid = process.pid
        let front = Apps.frontmost?.processIdentifier
        let panel = panelAllowed && front == ProcessInfo.processInfo.processIdentifier
        guard editor.accepts(keys), front == pid || panel, AXPermission.trusted,
              let app = NSRunningApplication(processIdentifier: pid),
              Self.read(app: app, scope: process) == self else { return "project_changed" }
        if let reason = checkFocus(panel: panel) { return reason }
        // Focus queries can cross multiple app event loops. A switch while
        // they were running must not target a different document in this pid.
        guard Apps.frontmost?.processIdentifier == front, Self.read(app: app, scope: process) == self else {
            return "project_changed"
        }
        return nil
    }

    func checkFocus(panel: Bool) -> String? {
        let pid = process.pid
        let ax = AXNode.application(pid: pid)
        AXUIElementSetMessagingTimeout(ax.element, 0.08)
        let names = [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute] + (panel ? [kAXMainWindowAttribute] : [])
        guard let app = ProjectAX(ax, names),
              let win = app.node(kAXFocusedWindowAttribute) ?? (panel ? app.node(kAXMainWindowAttribute) : nil),
              win.pid == pid, let info = ProjectAX(win, ProjectAX.window), info.role == "AXWindow",
              !["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains(info.subrole),
              let frame = info.frame, abs(frame.midX - area.midX) <= 3, abs(frame.midY - area.midY) <= 3,
              abs(frame.width - area.width) <= 5, abs(frame.height - area.height) <= 5,
              (info.fields["AXSheets"] as? [AXUIElement] ?? []).isEmpty else { return "project_changed" }
        let children = info.fields[kAXChildrenAttribute] as? [AXUIElement] ?? []
        for child in children.prefix(16) {
            guard let kind = AXNode(child).string(kAXRoleAttribute), kind != "AXSheet" else { return "project_changed" }
        }
        let node = app.node(kAXFocusedUIElementAttribute) ?? win
        guard node.pid == pid,
              let focus = CFEqual(node.element, win.element) ? info : ProjectAX(node, ProjectAX.focus),
              Self.mayFocus(focus.role, subrole: focus.subrole, modal: info.fields[kAXModalAttribute] as? Bool == true,
                            editable: focus.fields["AXEditable"] as? Bool == true) else { return "project_focus" }
        if editor.needsPointer {
            let point = Displays.pointer
            guard area.insetBy(dx: 2, dy: 6).contains(point),
                  let hit = AimProbe.window(at: point, bound: nil), hit.0 == pid, hit.1 == window,
                  WindowHit.owner(point) == pid else { return "project_pointer" }
        }
        let flags = CGEventSource.flagsState(.hidSystemState)
        if !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty ||
            CGEventSource.buttonState(.hidSystemState, button: .left) ||
            CGEventSource.buttonState(.hidSystemState, button: .right) { return "project_input" }
        return nil
    }
}

/// A typed request can spend several seconds waiting for the local service.
/// Compare the original window again after connecting, before sending text.
/// Contains no screen contents, file paths or window names.
public struct PendingEditor: Equatable {
    let editor: ProjectEditor
    let window: ProjectWindow?

    public static func current(behindPanel: (() -> NSRunningApplication?)?) -> PendingEditor? {
        guard let front = Apps.frontmost,
              let app = front.processIdentifier == ProcessInfo.processInfo.processIdentifier ? behindPanel?() : front,
              let editor = ProjectEditor(bundle: app.bundleIdentifier) else { return nil }
        return PendingEditor(editor: editor, window: ProjectWindow.read(app: app, scope: nil))
    }

    public static func unchanged(_ before: PendingEditor?, _ after: PendingEditor?) -> Bool {
        guard before == after else { return false }
        return before == nil || before?.window != nil
    }
}

/// One request, one project. Only a series of identical timeline steps can
/// consume the same reference more than once.
struct ProjectBinding {
    let id: String
    let window: ProjectWindow
    let created: Double
    var previous: [String]?
    private static let limit = 12
    var remaining = Self.limit
    var unused: Bool { previous == nil && remaining == Self.limit }

    init(window: ProjectWindow, now: Double) {
        self.window = window
        id = window.editor.rawValue + "." + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        created = now
    }

    mutating func take(_ reference: String, keys: [String], now: Double) -> Bool {
        guard id == reference, now >= created, now - created <= 90, remaining > 0, window.editor.accepts(keys),
              previous == nil || (previous == keys && (keys == ["left"] || keys == ["right"])) else {
            remaining = 0
            return false
        }
        previous = keys
        remaining -= 1
        return true
    }
}

extension ClientSession {
    /// Use the editor that was active before the floating input bar. Never
    /// recover an arbitrary editor by name or switch to an older document.
    func bindProject() -> String? {
        project = nil
        guard supportsProjects, brainVerified, !stopped, config.captureEnabled, !config.chatOnly,
              config.mode != .guide, framesHeld == nil, let front = Apps.frontmost else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        guard let app = front.processIdentifier == own ? editorBehindPanel?() : front else { return nil }
        let scope = capturer?.bound
        guard !config.isPrivate || (scope != nil && scope?.pid == app.processIdentifier),
              let window = ProjectWindow.read(app: app, scope: scope) else { return nil }
        let binding = ProjectBinding(window: window, now: clock.now())
        project = binding
        return binding.id
    }
}
