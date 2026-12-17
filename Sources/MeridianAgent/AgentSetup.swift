import Foundation

/// A coding agent Meridian can connect itself to.
public enum AgentHost: String, CaseIterable, Codable, Sendable {
    case claude, codex, opencode

    public var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        }
    }
}

public struct AgentStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The agent itself is not on this computer.
        case missing
        /// The agent is here without Meridian.
        case available
        case connected
        /// Connected to another version of Meridian.
        case outdated
    }

    public let host: AgentHost
    public let name: String
    public let state: State
    public let version: String?
    public let executable: String?
}

/// Connects agents to this installation: the MCP server and the skills.
/// Claude Code and Codex install the bundled plugin with their own commands.
/// OpenCode registers the server with its own command and reads skills from
/// its configuration folder.
public struct AgentSetup {
    public struct Output: Sendable {
        public var status: Int32
        public var text: String
        public init(status: Int32, text: String) { (self.status, self.text) = (status, text) }
    }
    public typealias Runner = (_ executable: URL, _ arguments: [String], _ environment: [String: String]) throws -> Output

    static let plugin = "meridian@meridian"
    /// Marks a skill folder as one this installer wrote.
    static let marker = ".meridian-version"

    private let installation: Installation
    private let home: URL
    private let environment: [String: String]
    private let runner: Runner
    private let files = FileManager.default

    public init(installation: Installation, environment: [String: String] = ProcessInfo.processInfo.environment,
                home: URL? = nil, runner: @escaping Runner = AgentSetup.run) {
        self.installation = installation
        self.home = home ?? environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        self.environment = environment
        self.runner = runner
    }

    // MARK: Launcher

    /// The fixed path every agent starts the engine from, so moving or
    /// updating Meridian never leaves an agent with a stale command.
    public var launcher: URL { home.appendingPathComponent(".local/bin/meridian") }

    /// Points the launcher at this installation. Refuses to replace a file
    /// or link that is not Meridian's.
    @discardableResult public func linkLauncher() throws -> String? {
        let target = installation.executable
        // macOS runs an app that was never moved out of its download from a
        // temporary copy, and a disk image goes away.
        guard !target.path.contains("/AppTranslocation/"), !target.path.hasPrefix("/Volumes/") else {
            throw SetupError("Move Meridian Studio to the Applications folder and open it from there, then connect again.")
        }
        if launcher.resolvingSymlinksInPath() == target { return nil }
        if let old = try? files.destinationOfSymbolicLink(atPath: launcher.path) {
            let url = URL(fileURLWithPath: old, relativeTo: launcher.deletingLastPathComponent())
            let player = url.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("meridian-metal")
            guard !files.fileExists(atPath: url.path) || files.fileExists(atPath: player.path) else {
                throw SetupError("\(launcher.path) links to another program, \(old). Move it, then try again.")
            }
            try files.removeItem(at: launcher)
        } else if files.fileExists(atPath: launcher.path) {
            throw SetupError("\(launcher.path) already exists and is not a link to Meridian. Move it, then try again.")
        }
        try files.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: launcher, withDestinationURL: target)
        return "Linked \(launcher.path) to \(target.path)"
    }

    // MARK: Finding agents

    /// Folders agents install into that an app started from the Finder does
    /// not have on its PATH.
    private var searchPath: [String] {
        let usual = [".local/bin", ".claude/local", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".volta/bin", "Library/pnpm"]
            .map { home.appendingPathComponent($0).path }
        var folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        folders += usual + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let node = home.appendingPathComponent(".nvm/versions/node")
        folders += ((try? files.contentsOfDirectory(atPath: node.path)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { node.appendingPathComponent("\($0)/bin").path }
        var seen = Set<String>()
        return folders.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func executable(for host: AgentHost) -> URL? {
        for folder in searchPath {
            let url = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(host.rawValue)
            var directory: ObjCBool = false
            if files.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue, files.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    private func call(_ executable: URL, _ arguments: [String]) throws -> Output {
        var environment = environment
        // Agents installed through npm or bun start with a node script.
        environment["PATH"] = ([executable.deletingLastPathComponent().path] + searchPath).joined(separator: ":")
        return try runner(executable, arguments, environment)
    }

    private func require(_ executable: URL, _ arguments: [String]) throws {
        let output = try call(executable, arguments)
        guard output.status == 0 else {
            let reason = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SetupError("\(executable.lastPathComponent) \(arguments.joined(separator: " ")) failed: \(reason.isEmpty ? "exit status \(output.status)" : reason)")
        }
    }

    // MARK: Status

    public func status() -> [AgentStatus] { AgentHost.allCases.map(status) }

    public func status(_ host: AgentHost) -> AgentStatus {
        guard let executable = executable(for: host) else {
            return AgentStatus(host: host, name: host.name, state: .missing, version: nil, executable: nil)
        }
        let version = host == .opencode ? openCodeVersion() : pluginVersion(host, executable)
        let state: AgentStatus.State = version == nil ? .available : version == EngineVersion.current ? .connected : .outdated
        return AgentStatus(host: host, name: host.name, state: state, version: version, executable: executable.path)
    }

    private struct Plugin: Decodable {
        var id, pluginId, version: String?
        var enabled: Bool?
    }
    private struct Plugins: Decodable { var installed: [Plugin] }

    private func pluginVersion(_ host: AgentHost, _ executable: URL) -> String? {
        guard let output = try? call(executable, ["plugin", "list", "--json"]), output.status == 0 else { return nil }
        // Some versions print a notice before the document.
        guard let start = output.text.firstIndex(where: { $0 == "[" || $0 == "{" }) else { return nil }
        let data = Data(output.text[start...].utf8)
        let decoder = JSONDecoder()
        let plugins = (try? decoder.decode([Plugin].self, from: data)) ?? (try? decoder.decode(Plugins.self, from: data))?.installed ?? []
        guard let plugin = plugins.first(where: { ($0.id ?? $0.pluginId) == Self.plugin }), plugin.enabled != false else { return nil }
        return plugin.version ?? "unknown"
    }

    // MARK: Connecting

    /// Connects one agent and returns what changed.
    public func install(_ host: AgentHost) throws -> [String] {
        guard let marketplace = installation.marketplace, !installation.skills.isEmpty else {
            throw SetupError("The agent plugin is missing from this installation. Reinstall Meridian.")
        }
        guard let executable = executable(for: host) else { throw SetupError("\(host.name) is not installed on this computer.") }
        var changes = [String]()
        if let link = try linkLauncher() { changes.append(link) }
        switch host {
        case .claude:
            try require(executable, ["plugin", "marketplace", "add", marketplace.path])
            try require(executable, ["plugin", "install", Self.plugin])
            if pluginVersion(host, executable) == nil { try require(executable, ["plugin", "enable", Self.plugin]) }
            // An installed plugin keeps its recorded version until it is updated.
            try require(executable, ["plugin", "update", Self.plugin])
        case .codex:
            let add = ["plugin", "marketplace", "add", marketplace.path]
            // Codex does not move a marketplace that another copy registered.
            if try call(executable, add).status != 0 {
                _ = try call(executable, ["plugin", "marketplace", "remove", "meridian"])
                try require(executable, add)
            }
            try require(executable, ["plugin", "add", Self.plugin])
        case .opencode:
            try copySkills()
            try require(executable, ["mcp", "add", "--global", "meridian", "--"] + serverCommand(marketplace))
        }
        changes.append("Connected \(host.name): the Meridian tools and \(installation.skills.count) skills")
        return changes
    }

    public func remove(_ host: AgentHost) throws -> [String] {
        guard let executable = executable(for: host) else { throw SetupError("\(host.name) is not installed on this computer.") }
        switch host {
        case .claude, .codex:
            let listed = try call(executable, ["plugin", "marketplace", "list"])
            guard listed.status == 0, listed.text.contains("meridian") else { return ["\(host.name) was not connected"] }
            _ = try call(executable, ["plugin", host == .claude ? "uninstall" : "remove", Self.plugin])
            try require(executable, ["plugin", "marketplace", "remove", "meridian"])
        case .opencode:
            guard try removeOpenCode() else { return ["\(host.name) was not connected"] }
        }
        return ["Disconnected \(host.name)"]
    }

    /// The command in the bundled plugin, so all agents start the server the same way.
    func serverCommand(_ marketplace: URL) throws -> [String] {
        struct Config: Decodable {
            struct Server: Decodable { var command: String; var args: [String] }
            var mcpServers: [String: Server]
        }
        let data = try Data(contentsOf: marketplace.appendingPathComponent("plugins/meridian/.mcp.json"))
        guard let server = try JSONDecoder().decode(Config.self, from: data).mcpServers["meridian"] else {
            throw SetupError("The agent plugin does not describe its server. Reinstall Meridian.")
        }
        return [server.command] + server.args
    }

    /// Starts the server with the command agents use and counts its tools.
    public func checkServer() throws -> Int {
        guard let marketplace = installation.marketplace else { throw SetupError("The agent plugin is missing.") }
        let command = try serverCommand(marketplace)
        let folder = files.temporaryDirectory.appendingPathComponent("meridian-doctor-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let requests = folder.appendingPathComponent("requests.jsonl")
        try Data("""
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"doctor","version":"1"}}}
            {"jsonrpc":"2.0","id":2,"method":"tools/list"}

            """.utf8).write(to: requests)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = try FileHandle(forReadingFrom: requests)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let last = data.split(separator: 0x0A).last,
              let reply = try? JSONDecoder().decode(JSON.self, from: last),
              case .array(let tools) = try reply.at("/result/tools") else {
            throw SetupError("The server did not answer. Exit status \(process.terminationStatus).")
        }
        return tools.count
    }

    // MARK: OpenCode

    private var openCodeFolder: URL {
        (environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".config")).appendingPathComponent("opencode")
    }
    private var openCodeConfigs: [URL] {
        ["opencode.json", "opencode.jsonc", "config.json"].map(openCodeFolder.appendingPathComponent)
    }
    /// The server's place in current and earlier configuration files.
    private static let openCodePaths = [["mcp", "servers", "meridian"], ["mcp", "meridian"]]

    private func openCodeVersion() -> String? {
        let registered = openCodeConfigs.contains { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return Self.openCodePaths.contains { JSONText(text).value(at: $0) != nil }
        }
        guard registered else { return nil }
        let marker = openCodeFolder.appendingPathComponent("skills/meridian/\(Self.marker)")
        return (try? String(contentsOf: marker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    }

    private func ours(_ skill: URL) -> Bool { files.fileExists(atPath: skill.appendingPathComponent(Self.marker).path) }

    private func copySkills() throws {
        let folder = openCodeFolder.appendingPathComponent("skills")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let targets = installation.skills.map { folder.appendingPathComponent($0.lastPathComponent) }
        for target in targets where files.fileExists(atPath: target.path) && !ours(target) {
            throw SetupError("\(target.path) already exists and was not installed by Meridian. Move it, then try again.")
        }
        try removeSkills()
        for (skill, target) in zip(installation.skills, targets) {
            try files.copyItem(at: skill, to: target)
            try Data((EngineVersion.current + "\n").utf8).write(to: target.appendingPathComponent(Self.marker))
        }
    }

    @discardableResult private func removeSkills() throws -> Bool {
        let folder = openCodeFolder.appendingPathComponent("skills")
        let installed = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter(ours)
        for skill in installed { try files.removeItem(at: skill) }
        return !installed.isEmpty
    }

    private func removeOpenCode() throws -> Bool {
        var changed = try removeSkills()
        for url in openCodeConfigs {
            guard var text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let original = text
            for path in Self.openCodePaths { text = JSONText(text).removing(path) ?? text }
            guard text != original else { continue }
            // Follow a linked dotfile instead of replacing the link.
            try Data(text.utf8).write(to: url.resolvingSymlinksInPath(), options: .atomic)
            changed = true
        }
        return changed
    }

    // MARK: Running

    /// Runs a command with no input and returns its combined output.
    public static func run(_ executable: URL, _ arguments: [String], _ environment: [String: String]) throws -> Output {
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // An agent that waits for a person would otherwise hang the installer.
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 120)
        timer.setEventHandler { process.terminate() }
        timer.resume()
        defer { timer.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, text: String(decoding: data, as: UTF8.self))
    }
}
