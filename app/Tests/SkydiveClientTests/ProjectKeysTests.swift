import AppKit
import Testing
@testable import SkydiveCore
@testable import SkydiveClient

/// The poster is always a recorder, even when exercising the Drive pipeline.
@Suite struct ProjectKeysTests {
    func fixture(_ editor: ProjectEditor = .blender) -> ProjectWindow {
        ProjectWindow(editor: editor, process: .init(pid: 812, startSec: 10, startUsec: 71), window: 42,
                      area: CGRect(x: 1, y: 5, width: 680, height: 520), title: 10)
    }

    @Test func distinguishesPhysicalPadAndMainRow() throws {
        for (key, code) in [("numpad1", 83), ("numpad3", 85), ("numpad7", 89), ("numpaddecimal", 65)] {
            let parsed = try #require(CommandParser.parse("press " + key)?.command)
            #expect(parsed == .press(keys: [key]))
            #expect(KeyboardLayout.shared.resolveStroke(key)?.code == UInt16(code))
        }
        #expect(Keys.codes["1"] != Keys.codes["numpad1"])
        #expect(Keys.codes["."] != Keys.codes["numpaddecimal"])
    }

    @Test func onlyRealEditorIDsCanBind() {
        #expect(ProjectEditor(bundle: "org.blenderfoundation.blender") == .blender)
        #expect(ProjectEditor(bundle: "com.lemon.lvpro") == .jianying)
        for name in ["Blender", "剪映专业版", "com.lemon.lvpro.copy", "", "org.blenderfoundation.blender.backup"] {
            #expect(ProjectEditor(bundle: name) == nil)
        }
        #expect(ProjectEditor.blender.needsPointer)
        #expect(!ProjectEditor.jianying.needsPointer)
        #expect(!ProjectEditor.jianying.accepts(["numpad1"]))
        #expect(!ProjectEditor.blender.accepts(["cmd", "b"]))
    }

    @Test func noReferenceSurvivesExpiryWrongRequestOrChangeOfKeys() throws {
        var b = ProjectBinding(window: fixture(.jianying), now: 21)
        let token = b.id
        #expect(token.hasPrefix("jianying.") && token.count == 41)
        #expect(b.take(token, keys: ["cmd", "b"], now: 22) == true)
        #expect(b.take(token, keys: ["cmd", "b"], now: 23) == false)
        var timeline = ProjectBinding(window: fixture(), now: 0)
        let first = timeline.id
        for i in 1...12 { #expect(timeline.take(first, keys: ["left"], now: Double(i)) == true) }
        #expect(timeline.take(first, keys: ["left"], now: 14) == false)
        var changed = ProjectBinding(window: fixture(), now: 0)
        let ticket = changed.id
        #expect(changed.take(ticket, keys: ["right"], now: 4) == true)
        #expect(changed.take(ticket, keys: ["left"], now: 5) == false)
        var old = ProjectBinding(window: fixture(), now: 10)
        let expired = old.id
        #expect(old.take(expired, keys: ["left"], now: 102) == false)
        var wrong = ProjectBinding(window: fixture(), now: 0)
        #expect(wrong.take(first, keys: ["left"], now: 1) == false)
    }

    @Test func aDialogCannotBeSkippedToFindAWindowUnderneath() {
        func window(_ id: UInt32, width: Int, title: String) -> [String: Any] {
            [kCGWindowOwnerPID as String: 812, kCGWindowNumber as String: id, kCGWindowLayer as String: 0,
             kCGWindowBounds as String: CGRect(x: 1, y: 4, width: width, height: 500).dictionaryRepresentation,
             kCGWindowName as String: title]
        }
        let doc = window(2, width: 670, title: "Fixture")
        let next = window(2, width: 670, title: "Another")
        #expect(ProjectWindow.top(812, rows: [doc])?.0 == 2)
        #expect(ProjectWindow.top(812, rows: [doc])?.2 != ProjectWindow.top(812, rows: [next])?.2)
        #expect(ProjectWindow.top(812, rows: [window(3, width: 228, title: "Busy"), doc]) == nil)
        #expect(ProjectWindow.top(847, rows: [doc]) == nil)
    }

    @Test func blenderOnlyIgnoresItsOwnUnsavedMarker() {
        let clean = "Example.blend - Blender 5"
        let edited = "* " + clean
        let original = ProjectWindow.fingerprint(clean, editor: .blender)
        #expect(ProjectWindow.fingerprint(edited, editor: .blender) == original)
        #expect(ProjectWindow.fingerprint("* Other.blend - Blender 5", editor: .blender) != original)
        #expect(ProjectWindow.fingerprint("*" + clean, editor: .blender) != original)
        #expect(ProjectWindow.fingerprint(edited, editor: .jianying) != original)
        #expect(ProjectWindow.fingerprint(nil, editor: .blender) == nil)
    }

    @Test func aQueuedRequestCannotJumpBetweenDocumentsOrEditors() {
        let original = PendingEditor(editor: .blender, window: fixture())
        let other = PendingEditor(editor: .jianying, window: fixture(.jianying))
        let unreadable = PendingEditor(editor: .blender, window: nil)
        #expect(PendingEditor.unchanged(nil, nil))
        #expect(PendingEditor.unchanged(original, original))
        #expect(!PendingEditor.unchanged(nil, original))
        #expect(!PendingEditor.unchanged(original, nil))
        #expect(!PendingEditor.unchanged(original, other))
        #expect(!PendingEditor.unchanged(unreadable, unreadable))
        let w = fixture()
        let otherFile = ProjectWindow(editor: .blender, process: w.process, window: w.window, area: w.area, title: 11)
        #expect(!PendingEditor.unchanged(original, .init(editor: .blender, window: otherFile)))
    }

    @Test func textSheetsAndPasswordFieldsAreNeverEditorTargets() {
        #expect(ProjectWindow.mayFocus("AXGroup", subrole: "", modal: false, editable: false))
        for role in ["AXTextArea", "AXTextField", "AXSecureTextField", "AXSheet", "AXButton", "AXComboBox", ""] {
            #expect(!ProjectWindow.mayFocus(role, subrole: "", modal: false, editable: false))
        }
        #expect(!ProjectWindow.mayFocus("AXGroup", subrole: "", modal: true, editable: false))
        #expect(!ProjectWindow.mayFocus("AXGroup", subrole: "", modal: false, editable: true))
    }

    @Test func keyDownAndReleaseStayOnTheBoundProcess() {
        for mode in [InputMode.background, .drive] {
            let poster = RecordingPoster()
            let e = Executor(mode: mode, poster: poster)
            var checks = 0
            e.projectCheck = { _, _, _ in checks += 1; return nil }
            let result = e.execute(.press(keys: ["cmd", "b"]), mapping: nil, confirmed: false,
                                   project: fixture(.jianying), current: { true })
            #expect(result.ok && result.via == "project-keys")
            #expect(checks == 2 && e.held.isEmpty)
            #expect(poster.log.map { $0.0.key } == ["cmd", "b", "b", "cmd"])
            #expect(poster.log.allSatisfy { $0.1 == .process(812) })
            #expect(e.lastPID == nil && e.keyPID == nil)
        }
    }

    @Test func switchingWindowsBetweenCommandAndBPostsOnlyTheRelease() {
        for mode in [InputMode.background, .drive] {
            let poster = RecordingPoster()
            let e = Executor(mode: mode, poster: poster)
            var checks = 0
            e.projectCheck = { _, _, _ in checks += 1; return checks == 1 ? nil : "project_changed" }
            let out = e.execute(.press(keys: ["cmd", "b"]), mapping: nil, confirmed: false,
                                project: fixture(.jianying), current: { true })
            #expect(!out.ok && out.error == "project_changed")
            #expect(poster.log.map { $0.0.kind } == [.keyDown, .keyUp])
            #expect(poster.log.allSatisfy { $0.0.key == "cmd" && $0.1 == .process(812) })
            #expect(e.held.isEmpty)
        }
    }

    @Test @MainActor func lateListeningPreservesOnlyANewWindowRequest() throws {
        let session = ClientSession(config: SessionConfig(), poster: RecordingPoster())
        let binding = ProjectBinding(window: fixture(), now: 10)
        func label(_ value: String) {
            session.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": .string(value)]))
        }
        session.project = binding
        session.spokenProjectID = binding.id
        label("Listening")
        #expect(session.project?.id == binding.id && session.spokenProjectID == binding.id)
        #expect(session.project?.take(binding.id, keys: ["right"], now: 11) == true)
        label("Listening")
        #expect(session.project == nil && session.spokenProjectID == nil)
        session.project = binding
        label("Paused")
        #expect(session.project == nil)
        session.project = binding
        session.userStop()
        #expect(session.project == nil)
    }

    @Test func stopDuringProbeOrMismatchAlwaysPostsNothing() {
        let poster = RecordingPoster()
        let e = Executor(mode: .drive, poster: poster)
        var running = true
        e.projectCheck = { _, _, _ in running = false; return nil }
        let out = e.execute(.press(keys: ["numpad3"]), mapping: nil, confirmed: false, project: fixture(), current: { running })
        #expect(!out.ok && poster.log.isEmpty)
        for c: Command in [.press(keys: ["cmd","q"]), .press(keys: ["cmd","b"]), .press(keys: ["return"]), .type(text: "hidden")] {
            let blocked = e.execute(c, mapping: nil, confirmed: true, project: fixture(), current: { true })
            #expect(!blocked.ok && poster.log.isEmpty)
        }
    }
}
