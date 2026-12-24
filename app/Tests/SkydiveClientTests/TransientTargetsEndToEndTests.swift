import AppKit
import Foundation
import Testing
@testable import SkydiveClient
@testable import SkydiveCore

/// Only a new test instance may be used or closed. Never terminate another
/// process by name or attach the test to an existing app.
enum FixtureLauncher {
    @MainActor static func open(_ path: String, scenario: String? = nil) async throws -> NSRunningApplication {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        cfg.createsNewApplicationInstance = true
        if let scenario { cfg.environment = ["FIXTURE_SCENARIO": scenario] }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "ai.skydive.fixture")
        guard instances.allSatisfy({ $0.isTerminated }) else { throw CocoaError(.fileWriteFileExists) }
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        guard !instances.contains(where: { $0.processIdentifier == app.processIdentifier }),
              app.bundleIdentifier == "ai.skydive.fixture",
              app.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        else { throw CocoaError(.featureUnsupported) }
        return app
    }

    @MainActor static func stop(_ app: NSRunningApplication) async {
        app.terminate()
        for _ in 0..<30 where !app.isTerminated { try? await Task.sleep(nanoseconds: 30_000_000) }
    }
}

/// FixtureApp opens a popover or its in-window Actions menu (AXMenu, as web
/// and Electron apps draw menus) by itself (FIXTURE_SCENARIO), never
/// activated and with no input from the test. The real AX walk must
/// list what is in it first, marked with its layer, ahead of the window's
/// own "Archive" button; omit all password field text and identifiers, and read
/// nothing but FixtureApp.
/// Opt in:
///
///   SKYDIVE_CONFIG=debug app/scripts/bundle.sh
///   SKYDIVE_E2E_TRANSIENT=1 app/scripts/test.sh --filter TransientTargetsEndToEndTests
@Suite(.serialized) struct TransientTargetsEndToEndTests {
    static let env = ProcessInfo.processInfo.environment
    static let fixture = BrainProcessTests.root + "/app/build/FixtureApp.app"
    static var enabled: Bool {
        env["SKYDIVE_E2E_TRANSIENT"] == "1" && FileManager.default.fileExists(atPath: fixture) && AXIsProcessTrusted()
    }

    @MainActor func launch(_ scenario: String) async throws -> NSRunningApplication {
        try await FixtureLauncher.open(Self.fixture, scenario: scenario)
    }

    /// The whole main display: the popover and the menu may reach past the window.
    var mapping: Mapping {
        let b = CGDisplayBounds(CGMainDisplayID())
        return Mapping(shotW: Int(b.width), shotH: Int(b.height),
                       display: DisplayGeometry(id: CGMainDisplayID(), x: b.minX, y: b.minY, widthPt: b.width, heightPt: b.height, scale: 1))
    }

    /// Read the table until `ready` holds (the app builds its tree a moment after it opens something).
    func table(_ app: NSRunningApplication, until ready: ([ElementEntry<AXNode>]) -> Bool) async throws -> [ElementEntry<AXNode>] {
        var entries: [ElementEntry<AXNode>] = []
        for _ in 0..<40 {
            entries = ElementReader.table(of: app, mapping: mapping).entries
            if ready(entries) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return entries
    }

    func check(_ entries: [ElementEntry<AXNode>], app: NSRunningApplication, layer: String, first ids: [String]) throws {
        let listed = entries.map { "#\($0.info.n ?? 0) \($0.info.id ?? $0.info.title ?? $0.info.role) \($0.info.layer ?? "-")" }
        // What is open is listed first, in its layer.
        let top = entries.prefix(while: { $0.info.layer != nil })
        for id in ids {
            let e = try #require(entries.first { $0.info.id == id }, "\(id) not listed: \(listed)")
            #expect(e.info.layer == layer, "\(listed)")
            #expect(top.contains { $0.info.id == id }, "\(id) not ahead of the window: \(listed)")
        }
        // The same name behind it comes later.
        let behind = try #require(entries.first { $0.info.id == "window-archive" }, "\(listed)")
        #expect(behind.info.layer == nil)
        let archive = try #require(entries.first { $0.info.id == ids.last })
        #expect((archive.info.n ?? 0) < (behind.info.n ?? 0))
        // Only FixtureApp is read. The gate needs a password field's
        // location and role; the rest of its metadata must not escape.
        #expect(entries.allSatisfy { $0.snapshot.pid == app.processIdentifier })
        #expect(!entries.contains { $0.info.id == "popover-passcode" })
        if layer == "popover" {
            let secure = try #require(entries.first { $0.info.role == "AXSecureTextField" })
            #expect(secure.info.w > 0 && secure.info.h > 0)
            #expect(secure.snapshot.name.isEmpty && secure.snapshot.role == "AXSecureTextField")
            #expect(secure.ref.summary == ["role": "AXSecureTextField"])
            #expect(secure.ref.description == "AXSecureTextField")
            let allowed: Set<String> = ["role", "n", "x", "y", "w", "h"]
            let data = try JSONEncoder().encode(secure.info)
            let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(fields.keys).isSubset(of: allowed))
        }
        print("transient \(layer): \(listed.prefix(8))")
    }

    @MainActor @Test(.enabled(if: TransientTargetsEndToEndTests.enabled)) func anOpenPopoverIsTargetedFirst() async throws {
        let app = try await launch("popover")
        defer { if !app.isTerminated { app.terminate() } }
        let entries = try await table(app) { es in es.contains { $0.info.id == "popover-archive" } }
        try check(entries, app: app, layer: "popover", first: ["popover-keep", "popover-archive"])
        await FixtureLauncher.stop(app)
    }

    @MainActor @Test(.enabled(if: TransientTargetsEndToEndTests.enabled)) func anOpenMenuIsTargetedFirst() async throws {
        let app = try await launch("menu")
        defer { if !app.isTerminated { app.terminate() } }
        let entries = try await table(app) { es in es.contains { $0.info.id == "menu-archive" } }
        try check(entries, app: app, layer: "menu", first: ["menu-rename", "menu-archive"])
        await FixtureLauncher.stop(app)
    }
}
