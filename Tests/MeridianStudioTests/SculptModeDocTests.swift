#if os(macOS)
import Foundation
import Meridian
@testable import MeridianAgent
@testable import MeridianStudio
import XCTest

/// Runs the JSONL blocks of the Studio section of Docs/Sculpting.md with the
/// Studio work the page describes between them: an agent builds and saves an
/// object, a person sculpts it in Studio and saves, and the agent loads the
/// sculpt and lays a quad cage over it.
final class SculptModeDocTests: XCTestCase {
    @MainActor func testTheStudioExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Sculpting.md"), encoding: .utf8)
        var blocks: [[String]] = [], inBlock = false, inSection = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { inSection = line == "## Studio"; continue }
            guard inSection else { continue }
            if line.hasPrefix("```") {
                inBlock = line == "```jsonl"
                if inBlock { blocks.append([]) }
                continue
            }
            if inBlock { blocks[blocks.count - 1].append(String(line)) }
        }
        XCTAssertEqual(blocks.count, 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        func run(_ block: [String]) throws -> [JSON] {
            try block.map { line in
                let response = try session.execute(Data(line.utf8))
                XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
                return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
            }
        }
        let first = try run(blocks[0])
        XCTAssertEqual(try first[2].at("/topology/faces"), .integer(96))

        // In Studio: select the bust, Sculpt this at the proposed level, one stroke, leave, save.
        let scene = root.appendingPathComponent("bust.scene.json")
        let editor = try Editor(url: scene, audioEnabled: false)
        editor.choose(.entity("Bust"))
        let source = try XCTUnwrap(editor.sculptSource)
        let level = editor.proposedSubdivision(source)
        XCTAssertEqual(level, 5)
        XCTAssertEqual(try editor.game.sculptSize(from: source, subdivide: level).vertices, 98_306)
        XCTAssertTrue(text.contains("98,306 vertices"))
        editor.sculptThis(subdivide: level)
        XCTAssertEqual(editor.sculptMode?.name, "Bust sculpt")
        editor.game.camera = Camera(position: D3(0, 0.25, 0.6), yaw: 0, pitch: -0.2)
        let view = ViewRays(camera: editor.game.camera, size: V2(800, 600))
        editor.changeSculptMode { $0.symmetry = BrushSymmetry(mirror: ["x"]) }
        // From the upper left of the front to the lower right, through the bust's inside so the rays land on it.
        let from = try XCTUnwrap(view.project(D3(-0.035, 0.14, 0.04))), to = try XCTUnwrap(view.project(D3(0.025, 0.07, 0.04)))
        SculptModeTests.draw(.init(tool: .brush(.clay), samples: SculptModeTests.arc(from: from, to: to, bend: 8)), in: editor, view: view)
        XCTAssertEqual(SculptModeTests.storedActions(editor).count, 1)
        editor.leaveSculptMode()
        try editor.writeScene(to: scene)
        let file = root.appendingPathComponent("Sculpts/Bust sculpt.sculpt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "saving writes the sculpt beside the scene")
        let saved = try Sculpt(file: Data(contentsOf: file))
        XCTAssertEqual(saved.key, editor.game.sculpt("Bust sculpt")?.key)

        let second = try run(blocks[1])
        XCTAssertEqual(session.game.entities["Bust"]?.mesh, "Bust sculpt", "the agent loads what was sculpted by hand")
        XCTAssertEqual(session.game.sculpt("Bust sculpt")?.key, saved.key)
        let quads = try XCTUnwrap(second[1].at("/quads")?.number)
        XCTAssertEqual(quads, 400, accuracy: 60)
        XCTAssertNotNil(session.game.entities["Bust cage"])
    }
}
#endif
