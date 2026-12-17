import Foundation

/// Where a running engine keeps its agent plugin and guides. A packaged app
/// holds them in Contents/Resources. A source checkout uses its own folders.
public struct Installation: Sendable {
    public let executable: URL
    /// The folder agents add as a plugin marketplace.
    public let marketplace: URL?
    public let docs: URL?

    public init(executable: URL) {
        self.executable = executable.resolvingSymlinksInPath()
        var marketplace: URL?, docs: URL?
        var folder = self.executable.deletingLastPathComponent()
        for _ in 0..<6 {
            let resources = folder.appendingPathComponent("Resources")
            for (agents, guides) in [(resources.appendingPathComponent("Agents"), resources.appendingPathComponent("Docs")),
                                     (folder, folder.appendingPathComponent("Docs"))]
            where FileManager.default.fileExists(atPath: agents.appendingPathComponent("plugins/meridian/.claude-plugin/plugin.json").path) {
                marketplace = agents
                docs = FileManager.default.fileExists(atPath: guides.path) ? guides : nil
            }
            if marketplace != nil || folder.path == "/" { break }
            folder = folder.deletingLastPathComponent()
        }
        self.marketplace = marketplace
        self.docs = docs
    }

    public static func current() throws -> Installation {
        guard let executable = Bundle.main.executableURL else { throw SetupError("Could not find the running meridian executable.") }
        return Installation(executable: executable)
    }

    public var skills: [URL] {
        guard let marketplace else { return [] }
        let folder = marketplace.appendingPathComponent("plugins/meridian/skills")
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The guides by name, without their extension.
    public var guides: [String] {
        guard let docs else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? [])
            .filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }.sorted()
    }

    public func guide(_ name: String) throws -> String {
        guard let docs else { throw SetupError("The guides are missing from this installation.") }
        guard let match = guides.first(where: { $0.lowercased() == name.lowercased() }) else {
            let near = guides.filter { $0.lowercased().contains(name.lowercased()) }
            throw SetupError("No guide is named \(name)." + (near.isEmpty ? " Run meridian docs to list them." : " Did you mean \(near.joined(separator: ", "))?"))
        }
        return try String(contentsOf: docs.appendingPathComponent(match + ".md"), encoding: .utf8)
    }
}

public struct SetupError: Error, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}
