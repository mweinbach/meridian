import Foundation
import MeridianAgent
#if canImport(Metal)
import Metal
#endif

/// Commands about the installation itself. None of them opens a project.
enum SetupCLI {
    static let commands: Set<String> = ["version", "--version", "docs", "agents", "doctor"]

    static func run(_ command: String, _ args: [String], usage: String) throws -> Int32 {
        switch command {
        case "version", "--version":
            print("meridian \(EngineVersion.current)")
            return 0
        case "docs": return try docs(args)
        case "doctor": return try doctor(args)
        default: return try agents(args, usage: usage)
        }
    }

    private static func note(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }

    private static func docs(_ args: [String]) throws -> Int32 {
        let installation = try Installation.current()
        guard let name = args.first else {
            guard !installation.guides.isEmpty else { throw ProjectCLI.Invalid("The guides are missing from this installation.") }
            print(installation.guides.joined(separator: "\n"))
            return 0
        }
        guard args.count == 1 else { throw ProjectCLI.Invalid("Name one guide.") }
        print(try installation.guide(name), terminator: "")
        return 0
    }

    private static func agents(_ args: [String], usage: String) throws -> Int32 {
        #if os(Windows)
        // The launcher is a link, and the plugin starts it through a shell.
        throw ProjectCLI.Invalid("Meridian connects agents on macOS and Linux. On Windows, add an MCP server to your agent that runs: \(try Installation.current().executable.path) mcp --tools compact")
        #else
        var args = args
        let json = args.contains("--json")
        args.removeAll { $0 == "--json" }
        let setup = AgentSetup(installation: try Installation.current())
        func show(_ statuses: [AgentStatus]) throws {
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                print(String(decoding: try encoder.encode(statuses), as: UTF8.self))
                return
            }
            for status in statuses { print(describe(status)) }
        }
        let action = args.isEmpty ? "status" : args.removeFirst()
        switch action {
        case "status":
            guard args.isEmpty else { note(usage); return 2 }
            try show(setup.status())
            return 0
        case "link":
            // The installer runs this so the command works before any agent is connected.
            guard args.isEmpty else { note(usage); return 2 }
            print(try setup.linkLauncher() ?? "\(setup.launcher.path) is up to date")
            return 0
        case "install", "remove":
            let all = args.isEmpty || args == ["all"]
            let hosts = try all ? AgentHost.allCases.filter { setup.executable(for: $0) != nil } : args.map { name in
                guard let host = AgentHost(rawValue: name) else {
                    throw ProjectCLI.Invalid("Unknown agent \(name). Use \(AgentHost.allCases.map(\.rawValue).joined(separator: ", ")) or all.")
                }
                return host
            }
            if hosts.isEmpty {
                let names = AgentHost.allCases.map(\.name)
                note("No agents found on this computer. Meridian works with \(names.dropLast().joined(separator: ", ")) and \(names.last!).")
                return action == "install" ? 1 : 0
            }
            var failed = false
            for host in hosts {
                do {
                    let changes = try action == "install" ? setup.install(host) : setup.remove(host)
                    if !json { changes.forEach { print($0) } }
                } catch {
                    failed = true
                    note("\(host.name): \(error)")
                }
            }
            if json { try show(setup.status()) }
            else if action == "install" && !failed { print("Start a new agent session to use it.") }
            return failed ? 1 : 0
        default:
            note(usage)
            return 2
        }
        #endif
    }

    private static func describe(_ status: AgentStatus) -> String {
        let name = status.name.padding(toLength: 12, withPad: " ", startingAt: 0)
        return switch status.state {
        case .missing: "\(name)not installed on this computer"
        case .available: "\(name)not connected. Run meridian agents install \(status.host.rawValue)"
        case .connected: "\(name)connected (\(status.version ?? ""))"
        case .outdated: "\(name)connected to version \(status.version ?? "unknown"). Run meridian agents install \(status.host.rawValue) to update"
        }
    }

    /// Checks each part an agent depends on, ending with a real server start.
    private static func doctor(_ args: [String]) throws -> Int32 {
        guard args.isEmpty else { throw ProjectCLI.Invalid("doctor takes no options.") }
        let installation = try Installation.current()
        let setup = AgentSetup(installation: installation)
        var healthy = true
        func check(_ passed: Bool, _ label: String, _ good: String, _ bad: String) {
            if !passed { healthy = false }
            print("\(passed ? "ok  " : "FAIL") \(label.padding(toLength: 10, withPad: " ", startingAt: 0))\(passed ? good : bad)")
        }
        check(true, "engine", "\(EngineVersion.current) at \(installation.executable.path)", "")
        #if canImport(Metal)
        let device = MTLCreateSystemDefaultDevice()
        check(device != nil, "metal", device?.name ?? "", "No Metal device. Only the software renderer will work.")
        #endif
        let player = installation.executable.deletingLastPathComponent().appendingPathComponent("meridian-metal")
        check(FileManager.default.isExecutableFile(atPath: player.path), "player", player.path,
              "meridian-metal is missing beside the engine. Metal renders, render jobs and movies will fail.")
        check(!installation.skills.isEmpty, "skills", "\(installation.skills.count) bundled", "The agent plugin is missing. Reinstall Meridian.")
        check(!installation.guides.isEmpty, "guides", "\(installation.guides.count) bundled", "The guides are missing. Reinstall Meridian.")
        let linked = setup.launcher.resolvingSymlinksInPath() == installation.executable
        check(linked, "launcher", setup.launcher.path,
              "\(setup.launcher.path) does not point to this engine. Run meridian agents install.")
        if linked {
            do {
                let tools = try setup.checkServer()
                check(tools > 0, "server", "started, \(tools) tools listed", "The server started but listed no tools.")
            } catch { check(false, "server", "", "\(error)") }
        }
        for status in setup.status() { print("     \(describe(status))") }
        return healthy ? 0 : 1
    }
}
