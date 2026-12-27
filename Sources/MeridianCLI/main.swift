import Foundation
import Meridian
import MeridianAgent

private let usage = """
Usage: meridian <command> [--workspace DIR] [--project PATH] [--allow-swiftpm]

  \(RenderFarmCommand.usage)

  schema          Print the machine-readable command catalog (result.operations).
  serve           Read JSONL from stdin, one response per request. Continue after errors.
  mcp             Serve Model Context Protocol tools over stdio with inline PNG previews.
                  --tools compact lists the common tools plus findTools and runTool.
  run FILE        Replay a JSONL scenario. Stop at the first failure and exit nonzero.
  coop [--demo | PATH]  Play a two-seat relay locally, run the example or open a relay scene/project.
  call OP [JSON]  Run one operation. Add --save to persist the resulting scene.
  project create DIR [--name NAME] [--folder role=path] [--entry PATH] [--terrain]
  project link DIR [--scene PATH]   Open or adopt an existing project.
  work plan FILE                    Add task definitions from a JSON array.
  work board [TASK]                 List scopes, dependencies, assignments and revisions.
  work claim [TASK] --worker NAME   Reserve a task. Use --revision N to renew it.
  work stage TASK --worker NAME --revision N --script PATH [--append] [--submit]
  work submit TASK --worker NAME --revision N
  work review TASK [--details] [--png @renders/review.png] [--backend metal]
  work merge TASK --revision N
  work release TASK --revision N [--worker NAME] [--note TEXT] [--cancel]
  project info | files [--folder ROLE] | configure [--folder role=path] [--entry PATH]
  bundle FILE DIR [--max-texture PIXELS] Package DIR/main.scene.json. Optionally cap surface maps and sky height.

  agents [status]                   Show whether Claude Code, Codex and OpenCode are connected.
  agents install [NAME...|all]      Connect agents to the Meridian tools and skills.
  agents link                       Point ~/.local/bin/meridian at this copy of the engine.
  agents remove [NAME...|all]       Disconnect agents. Add --json to any agents command for a report.
  docs [NAME]                       List the guides, or print one.
  doctor                            Check the installation and start the server as an agent would.
  version                           Print the engine version.

The workspace defaults to the current directory. Create and link remember the
project for mcp, call and project commands unless --no-remember is given.
Use --project PATH or --linked with run. FILE is relative to the invoking
directory, or use @scripts/file.jsonl in a linked project. Only enable SwiftPM
in trusted workspaces: package manifests, plugins and tests execute host code.

  meridian run Examples/smoke.jsonl
  echo '{"op":"inspect","path":"/camera"}' | meridian serve
"""

private func report(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func run() throws -> Int32 {
    var args = CommandLine.arguments.dropFirst()
    guard let command = args.popFirst(), !["--help", "-h", "help"].contains(command) else {
        print(usage)
        return 0
    }
    if command == "farm" { try RenderFarmCommand.run(Array(args)); return 0 }
    if SetupCLI.commands.contains(command) { return try SetupCLI.run(command, Array(args), usage: usage) }
    if command == "coop" { return try CoopCLI.run(Array(args)) }
    if command == "bundle" {
        guard let input = args.popFirst(), let output = args.popFirst() else {
            report(usage)
            return 2
        }
        var maxTexture: Int?
        if let option = args.popFirst() {
            guard option == "--max-texture", let value = args.popFirst(), let pixels = Int(value), pixels > 0,
                  args.isEmpty else {
                report("Expected --max-texture followed by a positive pixel count.")
                return 2
            }
            maxTexture = pixels
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try Game.bundle(scene: URL(fileURLWithPath: input), to: directory, maxTexture: maxTexture)
        print(directory.appendingPathComponent("main.scene.json").path)
        return 0
    }
    let scenario = command == "run" ? args.popFirst() : nil
    var call = try ProjectCLI(command, args: &args)
    guard command == "serve" || command == "mcp" || command == "schema" || scenario != nil || !call.request.isEmpty else {
        report(usage)
        return 2
    }
    var workspace: String?
    var allowSwiftPM = false
    var project: String?
    var linked = command == "mcp" || !call.request.isEmpty
    var save = false
    var listing = ToolListing.all
    while let option = args.popFirst() {
        switch option {
        case "--workspace":
            guard let path = args.popFirst() else { report(usage); return 2 }
            workspace = path
        case "--allow-swiftpm": allowSwiftPM = true
        case "--project":
            guard let path = args.popFirst() else { report(usage); return 2 }
            project = path
        case "--linked": linked = true
        case "--tools" where command == "mcp":
            guard let name = args.popFirst(), let value = ToolListing(rawValue: name) else {
                report("Use --tools all or --tools compact.")
                return 2
            }
            listing = value
        case "--save" where command == "run" || command == "call": save = true
        case _ where command == "project" || command == "work": try call.option(option, args: &args)
        default: report("Unknown option: \(option)\n\(usage)"); return 2
        }
    }
    if workspace == nil, let path = project, path.hasPrefix("/") {
        workspace = path
        project = "."
    }
    let directory = URL(fileURLWithPath: workspace ?? FileManager.default.currentDirectoryPath, isDirectory: true)
    let session: AgentSession
    let lazy = command == "work" || command == "mcp" || command == "call"
    if let project {
        session = try AgentSession(workspace: directory, allowSwiftPM: allowSwiftPM, project: project, deferScene: lazy)
    } else if linked && !call.linking {
        do {
            session = try AgentSession(workspace: directory, allowSwiftPM: allowSwiftPM,
                                       project: AgentSession.linkedProject(in: directory), deferScene: lazy)
        } catch {
            // A moved project must not prevent an MCP client from relinking.
            guard command == "mcp" else { throw error }
            report("Could not open the linked project. Use linkProject. \(error)")
            session = try AgentSession(workspace: directory, allowSwiftPM: allowSwiftPM)
        }
    } else {
        session = try AgentSession(workspace: directory, allowSwiftPM: allowSwiftPM)
    }
    let mcp = command == "mcp" ? MCPServer(session: session, listing: listing) : nil
    func send(_ line: Data) throws -> Bool {
        if let mcp {
            if var response = try mcp.execute(line) {
                response.append(0x0A)
                try FileHandle.standardOutput.write(contentsOf: response)
            }
            return true
        }
        var reply = try session.execute(line)
        reply.response.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: reply.response)
        return reply.ok
    }
    if command == "schema" { return try send(Data(#"{"op":"schema"}"#.utf8)) ? 0 : 1 }
    let saveCommand = Data(#"{"op":"save"}"#.utf8)
    if !call.request.isEmpty {
        let request = try JSONSerialization.data(withJSONObject: call.request)
        guard try send(request) else { return 1 }
        if save, try !send(saveCommand) { return 1 }
        return 0
    }

    let file = try scenario.map {
        let url = try $0.hasPrefix("@") ? session.scriptURL($0) : URL(fileURLWithPath: $0)
        return try FileHandle(forReadingFrom: url)
    }
    defer { try? file?.close() }
    var line = Data()
    var lineNumber = 0
    var submitted = false
    var failed = false
    func submit() throws -> Bool {
        lineNumber += 1
        defer { line.removeAll(keepingCapacity: true) }
        let trimmed = line.drop(while: { $0 == 0x20 || $0 == 0x0D || $0 == 0x09 })
        if line.count <= AgentSession.maximumRequestBytes && trimmed.isEmpty { return true }
        if scenario != nil, trimmed.first == 0x23 { return true }
        submitted = true
        if try send(line) { return true }
        failed = true
        if let scenario {
            report("\(scenario):\(lineNumber): command failed")
            return false
        }
        return true
    }
    while true {
        let chunk: Data
        if let file { chunk = try file.read(upToCount: 64 * 1024) ?? Data() }
        else { chunk = FileHandle.standardInput.availableData }
        if chunk.isEmpty { break }
        var start = chunk.startIndex
        while start != chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 0x0A) ?? chunk.endIndex
            // Retain just enough to reject an oversize line, then resynchronize at the next LF.
            line.append(contentsOf: chunk[start..<end].prefix(AgentSession.maximumRequestBytes + 1 - line.count))
            if end == chunk.endIndex { break }
            if try !submit() { return 1 }
            start = end + 1
        }
    }
    if !line.isEmpty, try !submit() { return 1 }
    if scenario != nil && !submitted { report("Scenario contains no requests"); return 1 }
    if save && !failed, try !send(saveCommand) { return 1 }
    return failed ? 1 : 0
}

do {
    exit(try run())
} catch {
    report("meridian: \(error)")
    exit(2)
}
