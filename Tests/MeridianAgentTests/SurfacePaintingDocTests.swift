import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/SurfacePainting.md and checks what the prose claims.
final class SurfacePaintingDocTests: XCTestCase {
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/SurfacePainting.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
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
}
