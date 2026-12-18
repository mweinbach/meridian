import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Curve, text and loft shapes through the agent: `shape` with the new kinds, `curveEdit`, `importSVG` and `fontInfo`.
final class SplineCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ json: JSON, _ pointer: String) throws -> Double { try XCTUnwrap(json.at(pointer)?.number) }

    func testCurveShapeAndItsEdits() throws {
        try send(#"{"op":"shape","name":"rod","kind":"curve","curve":{"splines":[{"points":[[0,0,0],[1,0,0]]}],"bevel":{"radius":0.05,"sides":8}}}"#)
        let start = try XCTUnwrap(session.game.shapePolygons("rod"))
        XCTAssertTrue(start.isClosed)
        var result = try send(#"{"op":"curveEdit","name":"rod","action":"add","position":[2,1,0]}"#)
        XCTAssertEqual(try result.at("/target"), .string("splines"))
        XCTAssertEqual(try result.at("/splines/0/points"), .integer(3))
        result = try send(#"{"op":"curveEdit","name":"rod","action":"insert","t":0.5}"#)
        XCTAssertEqual(try result.at("/splines/0/points"), .integer(4))
        let length = try number(result, "/splines/0/length")
        result = try send(#"{"op":"curveEdit","name":"rod","action":"move","near":[2,1,0],"by":[0,1,0]}"#)
        XCTAssertGreaterThan(try number(result, "/splines/0/length"), length + 0.5)
        try send(#"{"op":"curveEdit","name":"rod","action":"radius","point":0,"value":2}"#)
        XCTAssertEqual(session.game.shapes["rod"]?.curve?.splines[0].points[0].radius, 2)
        try send(#"{"op":"curveEdit","name":"rod","action":"handle","point":1,"kind":"vector"}"#)
        // A failed edit says why and leaves the shape as it was.
        let before = session.game.shapes["rod"]
        let fault = try send(#"{"op":"curveEdit","name":"rod","action":"remove","point":9}"#, ok: false)
        XCTAssertTrue("\(fault)".contains("point"), "\(fault)")
        try send(#"{"op":"curveEdit","name":"rod","action":"radius","point":0,"value":-1}"#, ok: false)
        try send(#"{"op":"curveEdit","name":"rod","action":"spin"}"#, ok: false)
        XCTAssertEqual(session.game.shapes["rod"], before)
        try send(#"{"op":"curveEdit","name":"nothing","action":"close"}"#, ok: false)
    }

    func testFilledCurveLoftAndRail() throws {
        let square = #"{"kind":"poly","points":[[-1,-1],[1,-1],[1,1],[-1,1]],"closed":true}"#
        let hole = #"{"kind":"poly","points":[[-0.5,-0.5],[-0.5,0.5],[0.5,0.5],[0.5,-0.5]],"closed":true}"#
        try send(#"{"op":"shape","name":"frame","kind":"curve","curve":{"splines":["# + square + "," + hole
                 + #"],"fill":{"depth":0.2,"bevel":{"width":0.02}}}}"#)
        let frame = try session.game.shapePolygons("frame")
        XCTAssertTrue(frame.isClosed)
        XCTAssertEqual(frame.eulerCharacteristic, 0)
        XCTAssertEqual(Double(frame.bounds.high.z - frame.bounds.low.z), 0.2, accuracy: 1e-5)
        let ring = { (r: Double, z: Double) in "{\"points\":[[\(r),0,\(z)],[0,\(r),\(z)],[\(-r),0,\(z)],[0,\(-r),\(z)]],\"closed\":true}" }
        try send(#"{"op":"shape","name":"vase","kind":"loft","loft":{"sections":["# + ring(0.3, 0) + "," + ring(0.4, 0.5) + "," + ring(0.15, 1)
                 + #"],"points":24}}"#)
        let vase = try session.game.shapePolygons("vase")
        XCTAssertTrue(vase.isClosed)
        XCTAssertEqual(Double(vase.bounds.high.z), 1, accuracy: 1e-5)
        let result = try send(#"{"op":"curveEdit","name":"vase","action":"move","spline":1,"point":0,"position":[0.6,0,0.5]}"#)
        XCTAssertEqual(try result.at("/target"), .string("sections"))
        XCTAssertGreaterThan(try session.game.shapePolygons("vase").bounds.high.x, 0.55)
        try send(#"{"op":"curveEdit","name":"vase","target":"path","action":"close"}"#, ok: false)
    }

    func testImportSVGFillsHolesAndReportsWhatItSkipped() throws {
        let svg = #"<svg viewBox='0 0 100 100'><path fill-rule='evenodd' d='M0 0H100V100H0Z M25 25H75V75H25Z'/><text>Hi</text></svg>"#
        var result = try send(#"{"op":"importSVG","name":"badge","svg":"# + "\"\(svg)\"" + #","size":2,"depth":0.1,"bevel":{"width":0.01}}"#)
        XCTAssertEqual(try result.at("/filled"), .bool(true))
        XCTAssertEqual(try result.at("/splines"), .integer(2))
        XCTAssertEqual(try result.at("/skipped/text"), .integer(1))
        XCTAssertEqual(try number(result, "/bounds/1/0"), 1, accuracy: 1e-6)
        let badge = try session.game.shapePolygons("badge")
        XCTAssertTrue(badge.isClosed)
        XCTAssertEqual(badge.eulerCharacteristic, 0)
        // From a file in the workspace; a drawing of strokes only becomes tubes.
        try Data(#"<svg><polyline points="0,0 10,0 10,10" fill="none" stroke="black" stroke-width="2"/></svg>"#.utf8)
            .write(to: root.appendingPathComponent("wire.svg"))
        result = try send(#"{"op":"importSVG","name":"wire","path":"wire.svg","scale":0.1}"#)
        XCTAssertEqual(try result.at("/filled"), .bool(false))
        XCTAssertTrue(try session.game.shapePolygons("wire").isClosed)
        // Half the 2 unit stroke at 0.1 m per unit.
        XCTAssertEqual(Double(session.game.shapes["wire"]?.curve?.splines.first?.points.first?.radius ?? 0), 0.1, accuracy: 1e-6)
        try send(#"{"op":"importSVG","name":"none","svg":"<svg><text>only</text></svg>"}"#, ok: false)
        try send(#"{"op":"importSVG","name":"both","svg":"<svg/>","path":"wire.svg"}"#, ok: false)
        XCTAssertNil(session.game.shapes["none"])
    }

    func testRepliesNoteNarrowedBevelsColourPartsAndFonts() throws {
        // A bar 0.02 m thick cannot take a 0.03 m bevel on both sides: the bevel narrows to half the thickness.
        let bar = #"{"splines":[{"kind":"poly","closed":true,"points":[[0,0,0],[1,0,0],[1,0.02,0],[0,0.02,0]]}]"#
        var result = try send(#"{"op":"shape","name":"bar","kind":"curve","curve":"# + bar + #","fill":{"depth":0.1,"bevel":{"width":0.03}}}}"#)
        XCTAssertEqual(try result.at("/bevelNarrowed"), .bool(true))
        XCTAssertEqual(try number(result, "/narrowestBevel"), 0.01, accuracy: 1e-4)
        XCTAssertTrue(try session.game.shapePolygons("bar").isClosed)
        let strict = try send(#"{"op":"shape","name":"bar2","kind":"curve","curve":"# + bar
                              + #","fill":{"depth":0.1,"bevel":{"width":0.03,"clamp":false}}}}"#, ok: false)
        XCTAssertTrue("\(strict)".contains("too wide"), "\(strict)")
        XCTAssertNil(session.game.shapes["bar2"])
        result = try send(#"{"op":"shape","name":"bar","kind":"curve","curve":"# + bar + #","fill":{"depth":0.1,"bevel":{"width":0.005}}}}"#)
        XCTAssertNil(try result.at("/bevelNarrowed"))
        // Two colours, one covering the other: two parts, each colour in hex and linear light, and a note.
        let svg = #"<svg><rect width='10' height='10' fill='#ff0000'/><circle cx='5' cy='5' r='3' fill='url(#g)'/>"#
            + #"<linearGradient id='g'><stop offset='0' stop-color='#808080'/></linearGradient></svg>"#
        result = try send(#"{"op":"importSVG","name":"badge","svg":"# + "\"\(svg)\"" + #","size":1,"depth":0.05}"#)
        XCTAssertEqual(try result.at("/parts/0/hex"), .string("#ff0000"))
        XCTAssertEqual(try result.at("/parts/1/hex"), .string("#808080"))
        XCTAssertEqual(try number(result, "/parts/1/linear/0"), 0.2159, accuracy: 1e-4)
        XCTAssertTrue("\(try XCTUnwrap(result.at("/notes")))".contains("first stop"))
        XCTAssertEqual(Set(session.game.shapes["badge"]?.curve?.fill?.parts ?? []), [0, 1])
        result = try send(#"{"op":"importSVG","name":"one","svg":"# + "\"\(svg)\"" + #","colors":"unite"}"#)
        XCTAssertEqual(try result.at("/parts/0/hex"), .string("#ff0000"))
        XCTAssertNil(try result.at("/parts/1"))
        try send(#"{"op":"importSVG","name":"bad","svg":"<svg/>","colors":"rainbow"}"#, ok: false)
        try send(#"{"op":"importSVG","name":"bad","svg":"<svg/>","strokes":"rope"}"#, ok: false)
        #if os(macOS)
        result = try send(#"{"op":"shape","name":"sign","kind":"text","text":{"string":"Ab","systemFont":"Georgia","size":0.3}}"#)
        XCTAssertEqual(try result.at("/fonts"), .array([.string("Georgia")]))
        #endif
    }

    func testFontInfoAndTextShapes() throws {
        try send(#"{"op":"fontInfo","path":"missing.ttf"}"#, ok: false)
        try send(#"{"op":"fontInfo"}"#, ok: false)
        try send(#"{"op":"shape","name":"t","kind":"text","text":{"string":"Hi","font":"nothing"}}"#, ok: false)
        #if os(macOS)
        let info = try send(#"{"op":"fontInfo","systemFont":"Arial","sample":"AVo"}"#)
        XCTAssertEqual(try info.at("/copyable"), .bool(true))
        XCTAssertLessThan(try number(info, "/kerning/AV"), 0)
        XCTAssertEqual(try info.at("/unitsPerEm"), .integer(2048))
        try send(#"{"op":"shape","name":"sign","kind":"text","text":{"string":"Open\nlate","systemFont":"Georgia","size":0.3,"depth":0.05,"bevel":{"width":0.004},"alignment":"center"}}"#)
        let sign = try session.game.shapePolygons("sign")
        XCTAssertTrue(sign.isClosed)
        XCTAssertEqual(Double(sign.bounds.high.z - sign.bounds.low.z), 0.05, accuracy: 1e-5)
        // The glyphs are copied into the saved shape, so it builds without the font installed.
        let copied = try XCTUnwrap(session.game.shapes["sign"]?.text?.glyphs)
        XCTAssertEqual(copied.name, "Georgia")
        XCTAssertEqual(Set(copied.glyphs.map(\.character)), Set(["O", "p", "e", "n", " ", "l", "a", "t"]), "the space keeps its advance")
        try send(#"{"op":"shape","name":"bad","kind":"text","text":{"string":"x","systemFont":"No Such Font 123"}}"#, ok: false)
        #endif
    }

    func testOperationsAreListedForAgents() throws {
        let catalog = Catalog(swiftPMEnabled: false)
        for op in ["curveEdit", "importSVG", "fontInfo"] { XCTAssertNotNil(catalog.operations[op], op) }
        XCTAssertTrue(catalog.operations["shape"]?.fields["text"]?.contains("systemFont") ?? false)
    }
}
