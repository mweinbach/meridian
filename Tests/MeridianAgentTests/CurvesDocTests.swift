import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Curves.md and checks what the prose claims.
/// Lines that copy an installed font run on macOS only.
final class CurvesDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Curves.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false, skippedShapes: [String] = []
        #if os(macOS)
        let installedFonts = true
        #else
        let installedFonts = false
        #endif
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            // Without installed fonts, skip each font line and every later line about the shape it would make.
            if !installedFonts {
                if line.contains("systemFont") {
                    if case .string(let name)? = try JSONDecoder().decode(JSON.self, from: Data(line.utf8)).at("/name") { skippedShapes.append(name) }
                    continue
                }
                if skippedShapes.contains(where: { line.contains("\"name\":\"\($0)\"") }) { continue }
            }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, installedFonts ? 23 : 14)
        func number(_ i: Int, _ pointer: String) throws -> Double { try XCTUnwrap(results[i].at(pointer)?.number, "result \(i) \(pointer)") }
        // The scroll: one closed bar, 1.56 m wide, tilted 45° at its middle and thinned at its start.
        XCTAssertEqual(try results[4].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try results[4].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try results[4].at("/topology/shells"), .integer(1))
        XCTAssertEqual(try results[4].at("/topology/faces"), .integer(766))
        XCTAssertEqual(try number(4, "/topology/bounds/1/0") - number(4, "/topology/bounds/0/0"), 1.56, accuracy: 0.01)
        let scroll = try XCTUnwrap(session.game.shapes["scroll"]?.curve?.splines.first)
        XCTAssertEqual(scroll.points[6].tilt, 0.785)
        XCTAssertEqual(scroll.points[0].radius, 0.3)
        // The bottle: one closed shell of 3,698 faces whose monotone heel stays on the base ring;
        // smooth interpolation dips it 13 mm below.
        XCTAssertEqual(try results[7].at("/topology/faces"), .integer(3698))
        XCTAssertEqual(try results[7].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try number(7, "/topology/bounds/0/1"), 0, accuracy: 1e-5)
        var smooth = try XCTUnwrap(session.game.shapes["bottle"])
        smooth.loft?.interpolation = nil
        XCTAssertEqual(Double(try smooth.polygons().bounds.low.y), -0.013, accuracy: 0.001)
        XCTAssertEqual(try number(7, "/topology/bounds/1/1"), 1.28, accuracy: 1e-5)
        // The canopy: an open sheet of 64 quads rising to 0.3 m.
        XCTAssertEqual(try results[9].at("/topology/closed"), .bool(false))
        XCTAssertEqual(try results[9].at("/topology/faces"), .integer(64))
        XCTAssertEqual(try number(9, "/topology/bounds/1/1"), 0.3, accuracy: 1e-5)
        // The logo: two shells, 1.5 m by 0.625 m, Euler 0 + 2, one text element skipped.
        XCTAssertEqual(try results[10].at("/skipped/text"), .integer(1))
        XCTAssertEqual(try results[11].at("/topology/shells"), .integer(2))
        XCTAssertEqual(try results[11].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try number(11, "/topology/bounds/1/0") - number(11, "/topology/bounds/0/0"), 1.5, accuracy: 1e-5)
        XCTAssertEqual(try number(11, "/topology/bounds/1/1") - number(11, "/topology/bounds/0/1"), 0.625, accuracy: 1e-5)
        // The badge: three parts in order of first appearance, three shells, the disc holed twice.
        let colours = try (0..<3).map { try results[12].at("/parts/\($0)/hex") }
        XCTAssertEqual(colours, [.string("#1b3a6b"), .string("#f2b705"), .string("#ffffff")])
        XCTAssertNil(try results[12].at("/parts/3"))
        XCTAssertEqual(try results[13].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try results[13].at("/topology/shells"), .integer(3))
        XCTAssertEqual(try results[13].at("/topology/euler"), .integer(2))
        guard installedFonts else { return }
        // Type: Arial kerns AV by -152 of 2048 units; the sign has 11 letter shells and 5 holes; the arch 8 capitals.
        XCTAssertEqual(try results[14].at("/unitsPerEm"), .integer(2048))
        XCTAssertEqual(try results[14].at("/kerning/AV"), .integer(-152))
        XCTAssertEqual(try results[14].at("/copyable"), .bool(true))
        XCTAssertEqual(try results[16].at("/topology/shells"), .integer(11))
        XCTAssertEqual(try results[16].at("/topology/euler"), .integer(2 * 11 - 2 * 5))
        XCTAssertEqual(session.game.shapes["sign"]?.text?.glyphs?.glyphs.count, 11, "C u r v e s & T y p and the space")
        XCTAssertEqual(try results[18].at("/topology/shells"), .integer(8))
        // Didot narrows its bevel at the hairlines; the full bevel stays elsewhere.
        XCTAssertEqual(try results[19].at("/bevelNarrowed"), .bool(true))
        XCTAssertLessThan(try number(19, "/narrowestBevel"), 0.01)
        XCTAssertTrue(try session.game.shapePolygons("hairline").isClosed)
        // Georgia and the system's fallback for the Japanese characters.
        guard case .array(let fonts) = try XCTUnwrap(results[20].at("/fonts")) else { return XCTFail("No fonts") }
        XCTAssertEqual(fonts.first, .string("Georgia"))
        XCTAssertEqual(fonts.count, 2)
        // STIX Two Text at its Bold instance is wider than at its default.
        let bold = try XCTUnwrap(session.game.shapes["bold"])
        XCTAssertEqual(bold.text?.glyphs?.variation, TextVariation(instance: "Bold"))
        var regular = bold
        regular.text?.variation = nil
        regular.text?.glyphs = nil
        try session.game.modelShape(regular, as: "regular")
        XCTAssertGreaterThan(try session.game.shapePolygons("bold").bounds.high.x, try session.game.shapePolygons("regular").bounds.high.x)
        // STIXGeneral sets "ffi" as one ligature glyph, saved with the copied glyphs.
        XCTAssertTrue(session.game.shapes["office"]?.text?.glyphs?.glyphs.contains { $0.character == "ffi" } ?? false)
    }
}
