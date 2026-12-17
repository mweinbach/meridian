import Foundation
import XCTest
@testable import MeridianAgent

/// The skills are instructions agents copy from, so every command in them has
/// to match this engine. script/check-skills.sh runs the recipes themselves.
final class BundledSkillTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var plugin: URL { Self.root.appendingPathComponent("plugins/meridian") }

    private func skills() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: plugin.appendingPathComponent("skills"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
    }

    private func pages() throws -> [(String, String)] {
        try skills().flatMap { skill -> [(String, String)] in
            let references = skill.appendingPathComponent("references")
            let extra = (try? FileManager.default.contentsOfDirectory(at: references, includingPropertiesForKeys: nil)) ?? []
            return try ([skill.appendingPathComponent("SKILL.md")] + extra.filter { $0.pathExtension == "md" })
                .map { ("\(skill.lastPathComponent)/\($0.lastPathComponent)", try String(contentsOf: $0, encoding: .utf8)) }
        }
    }

    private func blocks(_ text: String, _ language: String) -> [String] {
        text.components(separatedBy: "\n```\(language)\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
    }

    func testManifestsCarryTheEngineVersion() throws {
        struct Manifest: Decodable { var name, version: String }
        for path in [".claude-plugin/plugin.json", ".codex-plugin/plugin.json"] {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: plugin.appendingPathComponent(path)))
            XCTAssertEqual(manifest.name, "meridian")
            XCTAssertEqual(manifest.version, EngineVersion.current, path)
        }
    }

    func testFrontmatterNamesEachSkillAndFitsEveryAgent() throws {
        for skill in try skills() {
            let lines = try String(contentsOf: skill.appendingPathComponent("SKILL.md"), encoding: .utf8).components(separatedBy: "\n")
            XCTAssertEqual(lines[0], "---")
            XCTAssertEqual(lines[1], "name: \(skill.lastPathComponent)")
            XCTAssertTrue(lines[2].hasPrefix("description: "), skill.lastPathComponent)
            XCTAssertEqual(lines[3], "---", "\(skill.lastPathComponent): keep the description on one line")
            // Agents reject or cut longer descriptions, and a bare colon breaks YAML.
            let description = lines[2].dropFirst("description: ".count)
            XCTAssertLessThanOrEqual(description.count, 1024, skill.lastPathComponent)
            XCTAssertFalse(description.contains(": ") && !description.hasPrefix("\""), "\(skill.lastPathComponent): quote a description with a colon")
        }
    }

    func testCommandsUseRealOperationsAndFields() throws {
        let operations = try AgentSession(workspace: FileManager.default.temporaryDirectory).catalog.operations
        let decoder = JSONDecoder()
        var checked = 0
        for (page, text) in try pages() {
            var commands = blocks(text, "jsonl").flatMap { $0.split(separator: "\n").map(String.init) }
            commands += blocks(text, "json").flatMap { block -> [String] in
                (try? decoder.decode(JSON.self, from: Data(block.utf8))) == nil ? block.split(separator: "\n").map(String.init) : [block]
            }
            for command in commands {
                guard case .object(let fields) = try? decoder.decode(JSON.self, from: Data(command.utf8)) else {
                    XCTFail("\(page): not a JSON object: \(command.prefix(120))")
                    continue
                }
                guard let op = fields["op"] else { continue }
                guard case .string(let name) = op, let operation = operations[name] else { XCTFail("\(page): unknown operation in \(command.prefix(120))"); continue }
                XCTAssertNoThrow(try operation.validate(Arguments(fields: fields)), "\(page): \(command.prefix(160))")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 5)
    }

    func testReferencesPointAtThingsThatShip() throws {
        let names = Set(try skills().map(\.lastPathComponent))
        let guides = Installation(executable: Self.root.appendingPathComponent(".build/release/meridian")).guides
        for (page, text) in try pages() {
            for match in text.matches(of: /meridian docs ([A-Z][A-Za-z]+)/) {
                XCTAssertTrue(guides.contains(String(match.1)), "\(page): no guide named \(match.1)")
            }
            for match in text.matches(of: /`(meridian-[a-z]+)`/) where match.1 != "meridian-metal" && match.1 != "meridian-studio" {
                XCTAssertTrue(names.contains(String(match.1)), "\(page): no skill named \(match.1)")
            }
            for match in text.matches(of: /\]\((references\/[^)#]+)/) {
                let folder = plugin.appendingPathComponent("skills").appendingPathComponent(String(page.split(separator: "/")[0]))
                XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(String(match.1)).path), "\(page): \(match.1)")
            }
        }
    }
}
