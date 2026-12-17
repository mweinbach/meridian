import Foundation
import XCTest
@testable import MeridianAgent

final class AgentSetupTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var home: URL!
    private var calls: [[String]] = []
    /// Replies by the start of a command line. Anything else succeeds silently.
    private var replies: [String: AgentSetup.Output] = [:]

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        home = home.resolvingSymlinksInPath()
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private func program(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// An engine packaged the way the app holds it, with this checkout's plugin.
    private func package(_ app: String = "Apps/Meridian Studio.app") throws -> Installation {
        let engine = try program(app + "/Contents/Helpers/meridian")
        _ = try program(app + "/Contents/Helpers/meridian-metal")
        let agents = home.appendingPathComponent(app + "/Contents/Resources/Agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        for folder in [".claude-plugin", ".agents", "plugins"] {
            try FileManager.default.copyItem(at: Self.root.appendingPathComponent(folder), to: agents.appendingPathComponent(folder))
        }
        return Installation(executable: engine)
    }

    private func setup(_ installation: Installation, agents: [String] = ["claude", "codex", "opencode"]) throws -> AgentSetup {
        #if os(Windows)
        throw XCTSkip("Meridian connects agents on macOS and Linux")
        #endif
        for agent in agents { _ = try program("bin/" + agent) }
        return AgentSetup(installation: installation, environment: ["PATH": home.appendingPathComponent("bin").path], home: home) { [unowned self] url, arguments, _ in
            let line = [url.lastPathComponent] + arguments
            calls.append(line)
            return replies.first { line.joined(separator: " ").hasPrefix($0.key) }?.value ?? .init(status: 0, text: "")
        }
    }

    private func lines(_ host: String) -> [String] { calls.filter { $0[0] == host }.map { $0.dropFirst().joined(separator: " ") } }

    func testPackageAndCheckoutBothFindThePluginAndGuides() throws {
        let packaged = try package()
        XCTAssertEqual(packaged.marketplace?.path, home.appendingPathComponent("Apps/Meridian Studio.app/Contents/Resources/Agents").path)
        XCTAssertNil(packaged.docs)
        let checkout = Installation(executable: Self.root.appendingPathComponent(".build/release/meridian"))
        XCTAssertNotNil(checkout.marketplace)
        XCTAssertTrue(checkout.skills.contains { $0.lastPathComponent == "meridian" })
        XCTAssertTrue(checkout.guides.contains("Joints"))
        XCTAssertTrue(try checkout.guide("joints").hasPrefix("# Joints"))
        XCTAssertThrowsError(try checkout.guide("joi")) { XCTAssertTrue("\($0)".contains("Joints")) }
    }

    func testClaudeInstallsThePluginAndRecordsItsVersion() throws {
        let installation = try package(), setup = try setup(installation)
        replies["claude plugin list"] = .init(status: 0, text: #"[{"id":"meridian@meridian","version":"2.1.0","enabled":true}]"#)
        _ = try setup.install(.claude)
        XCTAssertEqual(lines("claude"), [
            "plugin marketplace add \(installation.marketplace!.path)", "plugin install meridian@meridian",
            "plugin list --json", "plugin update meridian@meridian",
        ])
        XCTAssertEqual(setup.launcher.resolvingSymlinksInPath(), installation.executable)
    }

    func testClaudeEnablesAPluginTheUserTurnedOff() throws {
        let setup = try setup(package())
        replies["claude plugin list"] = .init(status: 0, text: #"[{"id":"meridian@meridian","version":"2.1.0","enabled":false}]"#)
        _ = try setup.install(.claude)
        XCTAssertTrue(lines("claude").contains("plugin enable meridian@meridian"))
    }

    func testCodexMovesAMarketplaceAnotherCopyRegistered() throws {
        let installation = try package(), setup = try setup(installation)
        let add = "plugin marketplace add \(installation.marketplace!.path)"
        replies["codex " + add] = .init(status: 1, text: "already added from a different source")
        XCTAssertThrowsError(try setup.install(.codex)) { XCTAssertTrue("\($0)".contains("different source")) }
        XCTAssertEqual(lines("codex"), [add, "plugin marketplace remove meridian", add])
        calls = []; replies = [:]
        _ = try setup.install(.codex)
        XCTAssertEqual(lines("codex"), [add, "plugin add meridian@meridian"])
    }

    func testOpenCodeGetsTheServerAndSkillsAndGivesThemBack() throws {
        let installation = try package(), setup = try setup(installation)
        let folder = home.appendingPathComponent(".config/opencode")
        let own = folder.appendingPathComponent("skills/mine")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        _ = try setup.install(.opencode)
        XCTAssertEqual(calls.last, ["opencode", "mcp", "add", "--global", "meridian", "--", "/bin/sh", "-c",
                                    "exec \"${MERIDIAN_BIN:-$HOME/.local/bin/meridian}\" mcp --tools compact"])
        let skills = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("skills").path)
        XCTAssertEqual(Set(skills), Set(installation.skills.map(\.lastPathComponent) + ["mine"]))
        XCTAssertEqual(setup.status(.opencode).state, .available, "The server is not registered until OpenCode writes it")

        let config = folder.appendingPathComponent("opencode.json")
        try Data(#"{"mcp":{"servers":{"meridian":{"type":"local"},"other":{}}}}"#.utf8).write(to: config)
        XCTAssertEqual(setup.status(.opencode).state, .connected)
        try Data("1.0.0\n".utf8).write(to: folder.appendingPathComponent("skills/meridian/\(AgentSetup.marker)"))
        XCTAssertEqual(setup.status(.opencode).state, .outdated)
        XCTAssertEqual(try setup.remove(.opencode), ["Disconnected OpenCode"])
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), #"{"mcp":{"servers":{"other":{}}}}"#)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("skills").path), ["mine"])
        XCTAssertEqual(try setup.remove(.opencode), ["OpenCode was not connected"])
    }

    func testInstallLeavesOtherPeoplesFilesAlone() throws {
        let setup = try setup(package())
        let skill = home.appendingPathComponent(".config/opencode/skills/meridian")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        XCTAssertThrowsError(try setup.install(.opencode)) { XCTAssertTrue("\($0)".contains("was not installed by Meridian")) }
        XCTAssertTrue(lines("opencode").isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: skill.path))
    }

    func testLauncherFollowsMeridianButNeverReplacesAnotherProgram() throws {
        let old = try package("Old.app"), new = try package("New.app")
        let first = try setup(old), second = try setup(new)
        XCTAssertNotNil(try first.linkLauncher())
        XCTAssertNil(try first.linkLauncher())
        XCTAssertNotNil(try second.linkLauncher())
        XCTAssertEqual(second.launcher.resolvingSymlinksInPath(), new.executable)
        // A copy that was deleted leaves a link behind.
        try FileManager.default.removeItem(at: home.appendingPathComponent("New.app"))
        XCTAssertNotNil(try first.linkLauncher())

        try FileManager.default.removeItem(at: first.launcher)
        try FileManager.default.createSymbolicLink(at: first.launcher, withDestinationURL: program("other/meridian"))
        XCTAssertThrowsError(try first.linkLauncher())
        try FileManager.default.removeItem(at: first.launcher)
        _ = try program(".local/bin/meridian")
        XCTAssertThrowsError(try first.linkLauncher())
        let mounted = AgentSetup(installation: Installation(executable: URL(fileURLWithPath: "/Volumes/Meridian/meridian")), environment: [:], home: home)
        XCTAssertThrowsError(try mounted.linkLauncher()) { XCTAssertTrue("\($0)".contains("Applications")) }
    }

    func testStatusReadsBothListFormats() throws {
        let setup = try setup(package(), agents: ["claude", "codex"])
        XCTAssertEqual(setup.status().map(\.state), [.available, .available, .missing])
        replies["claude plugin list"] = .init(status: 0, text: #"[{"id":"meridian@meridian","version":"1.9.0","enabled":true}]"#)
        replies["codex plugin list"] = .init(status: 0, text: "note\n" + #"{"installed":[{"pluginId":"meridian@meridian","version":"2.1.0","enabled":true}],"available":[]}"#)
        XCTAssertEqual(setup.status().map(\.state), [.outdated, .connected, .missing])
        XCTAssertThrowsError(try setup.install(.opencode)) { XCTAssertTrue("\($0)".contains("not installed")) }
    }

    func testJSONRemovalKeepsEverythingElse() throws {
        let text = """
            {
              // keep, "mcp": {}
              "a": "br{ace \\" /* not a comment */",
              "mcp": {
                "one": { "command": ["x", "}"] }, /* first */
                "two": { "url": "http://x" },
                "three": 3, // last
              },
            }
            """
        func left(_ name: String) throws -> String { try XCTUnwrap(JSONText(text).removing(["mcp", name])) }
        XCTAssertEqual(try left("two"), text.replacingOccurrences(of: "\n    \"two\": { \"url\": \"http://x\" },", with: ""))
        XCTAssertEqual(try left("three"), text.replacingOccurrences(of: "    \"three\": 3,", with: ""))
        XCTAssertEqual(try left("one"), text.replacingOccurrences(of: "    \"one\": { \"command\": [\"x\", \"}\"] },", with: ""))
        XCTAssertEqual(JSONText("{\n  \"a\": 1, // keep\n  \"b\": 2 }").removing(["b"]), "{\n  \"a\": 1 // keep\n }")
        XCTAssertEqual(JSONText(text).value(at: ["mcp", "two", "url"]), "\"http://x\"")
        XCTAssertNil(JSONText(text).removing(["mcp", "four"]))
        XCTAssertNil(JSONText("{\"mcp\": {").removing(["mcp", "one"]))
        XCTAssertNil(JSONText("").value(at: ["mcp"]))
        XCTAssertEqual(JSONText(#"{"a":1,"b":2}"#).removing(["b"]), #"{"a":1}"#)
        XCTAssertEqual(JSONText(#"{"a":1}"#).removing(["a"]), "{}")
    }
}
