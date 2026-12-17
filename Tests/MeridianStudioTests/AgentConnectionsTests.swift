#if os(macOS)
import AppKit
import MeridianAgent
import SwiftUI
import XCTest
@testable import MeridianStudio

@MainActor final class AgentConnectionsTests: XCTestCase {
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)").resolvingSymlinksInPath()
        for path in ["bin/claude", "bin/codex", "App/meridian", "App/meridian-metal"] {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for folder in [".claude-plugin", ".agents", "plugins", "Docs", "Package.swift"] {
            try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(folder), withDestinationURL: root.appendingPathComponent(folder))
        }
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: home) }

    /// Claude connects. Codex is installed but refuses. OpenCode is missing.
    private func model() -> AgentConnections {
        let home = home!, flag = home.appendingPathComponent("connected")
        return AgentConnections {
            AgentSetup(installation: Installation(executable: home.appendingPathComponent("App/meridian")),
                       environment: ["PATH": home.appendingPathComponent("bin").path], home: home) { program, arguments, _ in
                if program.lastPathComponent == "codex" { return .init(status: arguments.contains("list") ? 0 : 1, text: "Codex could not read its settings") }
                if arguments.contains("install") { try Data().write(to: flag) }
                if arguments.contains("uninstall") { try FileManager.default.removeItem(at: flag) }
                let on = FileManager.default.fileExists(atPath: flag.path)
                return .init(status: 0, text: on ? #"[{"id":"meridian@meridian","version":"\#(EngineVersion.current)","enabled":true}]"# : "[]")
            }
        }
    }

    func testConnectAllReportsEachAgentOnItsOwn() async throws {
        let model = model()
        await model.refresh()
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.agents.map(\.state), [.available, .available, .missing])
        XCTAssertEqual(model.connectable, [.claude, .codex])
        XCTAssertFalse(model.changed)
        await model.connect(model.connectable)
        XCTAssertEqual(model.agents.map(\.state), [.connected, .available, .missing])
        XCTAssertTrue(try XCTUnwrap(model.problems[.codex]).contains("could not read its settings"))
        XCTAssertNil(model.problems[.claude])
        XCTAssertTrue(model.busy.isEmpty)
        XCTAssertTrue(model.changed)
        try capture(model, "agents")
        await model.disconnect(.claude)
        XCTAssertEqual(model.agents.first?.state, .available)
    }

    func testMissingEngineIsExplained() async throws {
        let model = AgentConnections { throw StudioError.message("No meridian command here") }
        await model.refresh()
        XCTAssertEqual(model.failure, "No meridian command here")
        XCTAssertTrue(model.connectable.isEmpty)
    }

    private func capture(_ model: AgentConnections, _ name: String) throws {
        let view = NSHostingView(rootView: AgentConnectionsView(model: model))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        XCTAssertEqual(view.fittingSize.width, 460)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_CAPTURE_DIR"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }
}
#endif
