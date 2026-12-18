import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/SurfacePainting.md and checks what the prose claims.
final class SurfacePaintingDocTests: XCTestCase {
    /// The JSONL blocks of the page, each a list of lines.
    private static func blocks() throws -> [[String]] {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/SurfacePainting.md"), encoding: .utf8)
        var blocks: [[String]] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inBlock = line == "```jsonl"
                if inBlock { blocks.append([]) }
                continue
            }
            if inBlock { blocks[blocks.count - 1].append(String(line)) }
        }
        return blocks
    }

    /// Run one block in a fresh workspace. With MERIDIAN_PAINT_PICTURES set,
    /// every picture a reply shows is saved there as `<prefix>-<n>.png`.
    private func run(_ lines: [String], pictures prefix: String) throws -> (results: [JSON], session: AgentSession, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try AgentSession(workspace: root)
        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_PAINT_PICTURES"] {
            var count = 0
            session.onRender = { frame, settings, _ in
                count += 1
                try frame.png(settings: settings).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)-\(count).png"))
            }
        }
        var results: [JSON] = []
        for line in lines {
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response.prefix(900), as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        return (results, session, root)
    }

    func testWorkedExampleRunsAsDocumented() throws {
        let (results, session, root) = try run(Self.blocks()[0], pictures: "worked")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(results.count, 7)

        // The crate covers about 54% of the atlas.
        XCTAssertEqual(try results[1].at("/coveredTexels"), .integer(141_257))

        // One stroke, mirrored onto both halves of the front panel in one pass.
        let stroke = results[2]
        XCTAssertEqual(try stroke.at("/strokesAdded"), .integer(1))
        guard case .array(let tiles) = try stroke.at("/changedTiles") else { return XCTFail("No tiles") }
        XCTAssertGreaterThan(tiles.count, 1)

        let info = results[3]
        XCTAssertEqual(try info.at("/layers/2/name"), .string("wear"))
        XCTAssertEqual(try info.at("/layers/2/mask"), .string("multiply curvature, multiply noise"))
        XCTAssertEqual(try info.at("/layers/3/strokes"), .integer(1))

        // Four maps, no emission; the document and its cache beside them.
        let flat = results[5]
        guard case .object(let maps) = try flat.at("/maps") else { return XCTFail("No maps") }
        XCTAssertEqual(maps.keys.sorted(), ["CrateWear/color", "CrateWear/height", "CrateWear/normal", "CrateWear/orm"])
        let folder = root.appendingPathComponent("@textures/CrateWear")
        for file in ["color.png", "normal.png", "orm.png", "height.png", "paint.json", "paint.cache"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), file)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("emission.png").path))
        XCTAssertEqual(session.game.entities["Crate"]?.texture, "CrateWear/color")
        XCTAssertEqual(session.game.entities["Crate"]?.normalMap, "CrateWear/normal")

        // The stripe is red on both sides of x = 0, and the wood shows between them.
        let color = try Texture2D(data: Data(contentsOf: folder.appendingPathComponent("color.png")), sRGB: true)
        let mesh = try XCTUnwrap(session.game.model("Crate")?.parts.first?.mesh ?? session.game.mesh("Crate"))
        func colour(at point: V3) -> V3 {
            var best = (distance: Float.infinity, uv: V2.zero)
            for vertex in mesh.vertices {
                let d = length(vertex.position - point)
                if d < best.distance, dot(vertex.normal, [0, 0, 1]) > 0.9 { best = (d, vertex.uv) }
            }
            let s = color.sample(best.uv, lod: 0)
            return V3(s.x, s.y, s.z)
        }
        for x: Float in [-0.18, 0.18] {
            let red = colour(at: [x, 0.2, 0.46])
            XCTAssertLessThan(red.y, 0.2 * red.x, "x \(x): \(red)")
        }
        // Linear wood is a warm brown, green near half its red.
        let wood = colour(at: [0, -0.2, 0.46])
        XCTAssertGreaterThan(wood.y, 0.3 * wood.x, "\(wood)")
    }

    func testAgentPaintsFromPicturesAlone() throws {
        let (results, _, root) = try run(Self.blocks()[1], pictures: "agent")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(results.count, 10)
        // Every reply that shows the document hands back pictures to aim the next strokes at.
        for i in [1, 3, 4, 5, 6, 7] {
            guard case .array(let pictures) = try results[i].at("/pictures") else { return XCTFail("line \(i + 1) shows no pictures") }
            XCTAssertFalse(pictures.isEmpty)
        }
        // Every stroke aimed at a sheet found the object: none was split or lost off its edge.
        XCTAssertEqual(try results[4].at("/strokesAdded"), .integer(6))
        XCTAssertEqual(try results[5].at("/strokesAdded"), .integer(5))
        XCTAssertEqual(try results[6].at("/strokesAdded"), .integer(2))
        XCTAssertEqual(try results[7].at("/strokesAdded"), .integer(1))
        XCTAssertEqual(try results[8].at("/maps/Weathered~1color"), .string("@textures/Weathered/color.png"))
        XCTAssertEqual(try results[9].at("/maps/Face~1color"), .string("@textures/Face/color.png"))
    }
}
