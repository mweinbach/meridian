import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Turning entries off, applying a stack and starting one shape from another, through the agent.
final class ShapeStackCommandTests: XCTestCase {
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

    private let extrude = #"{"kind":"extrude","select":{"kind":"normal","direction":[0,1,0]},"amount":0.5}"#

    func testDisableAndEnableToggleOneEntryAndTheFieldRoundTrips() throws {
        try send(#"{"op":"shape","name":"block","kind":"box","edits":["# + extrude + "]}")
        var result = try send(#"{"op":"shapeEdits","name":"block","action":"disable","index":0}"#)
        XCTAssertEqual(try result.at("/edits"), .integer(1))
        XCTAssertEqual(try result.at("/topology/volume")?.number ?? 0, 1, accuracy: 1e-5)
        XCTAssertEqual(session.game.shapes["block"]?.edits?.first?.disabled, true)
        result = try send(#"{"op":"shapeEdits","name":"block","action":"enable","index":0}"#)
        XCTAssertEqual(try result.at("/topology/volume")?.number ?? 0, 1.5, accuracy: 1e-5)
        try send(#"{"op":"shapeEdits","name":"block","action":"disable","index":1}"#, ok: false)
        try send(#"{"op":"shapeEdits","name":"block","action":"disable","index":0,"edits":["# + extrude + "]}", ok: false)
        // The field rides on the edits of any stack operation.
        result = try send(#"{"op":"shapeEdits","name":"block","action":"set","edits":[{"kind":"flip","disabled":true},"# + extrude + "]}")
        XCTAssertEqual(try result.at("/topology/volume")?.number ?? 0, 1.5, accuracy: 1e-5)
        XCTAssertEqual(session.game.shapes["block"]?.edits?.map(\.disabled), [true, false])
    }

    func testApplyBakesThePrefixLosslesslyAndKeepsTheRest() throws {
        let crease = #"{"kind":"crease","select":{"kind":"sharp"},"amount":0.5}"#
        try send(#"{"op":"shape","name":"block","kind":"box","edits":["# + extrude + "," + crease + #",{"kind":"subdivide"}]}"#)
        let before = try session.game.shapePolygons("block")
        let result = try send(#"{"op":"shapeEdits","name":"block","action":"apply","upTo":2}"#)
        XCTAssertEqual(try result.at("/edits"), .integer(1))
        XCTAssertEqual(try result.at("/applied"), .integer(2))
        let recipe = try XCTUnwrap(session.game.shapes["block"])
        XCTAssertEqual(recipe.kind, "polygons")
        XCTAssertEqual(recipe.edits?.map(\.kind), ["subdivide"])
        XCTAssertEqual(try session.game.shapePolygons("block"), before)
        XCTAssertGreaterThan(try XCTUnwrap(recipe.base).creases.filter { $0 == 0.5 }.count, 0)
        try send(#"{"op":"shapeEdits","name":"block","action":"apply","upTo":5}"#, ok: false)
        try send(#"{"op":"shapeEdits","name":"block","action":"apply"}"#)
        XCTAssertNil(session.game.shapes["block"]?.edits)
        XCTAssertEqual(try session.game.shapePolygons("block"), before)
    }

    func testDecimateRecoversQuadsWhenAsked() throws {
        let sphere = #"{"op":"shape","name":"ball","kind":"sphere","segments":24,"edits":[{"kind":"subdivide"},{"kind":"decimate","ratio":0.5"#
        try send(sphere + "}]}")
        let paired = try send(sphere + #","quads":true}]}"#)
        XCTAssertEqual(try paired.at("/edits/1/quads"), .bool(true))
        let faces = { (name: String) in try self.send(#"{"op":"shapeTopology","name":""# + name + #""}"#).at("/topology/faces") }
        let fewer = try XCTUnwrap(faces("ball")?.number)
        try send(#"{"op":"shapeEdits","name":"ball","action":"replace","index":1,"edits":[{"kind":"decimate","ratio":0.5}]}"#)
        XCTAssertLessThan(fewer, try XCTUnwrap(faces("ball")?.number), "pairs of triangles became quads")
        let kinds = try send(#"{"op":"shapeModifiers","kind":"decimate"}"#)
        XCTAssertNotNil(try kinds.at("/0/fields/quads"))
        try send(#"{"op":"shapeEdits","name":"ball","action":"append","edits":[{"kind":"bevel","quads":true}]}"#, ok: false)
    }

    func testAShapeCanStartFromAnotherAndFollowsIt() throws {
        try send(#"{"op":"shape","name":"block","kind":"box","edits":["# + extrude + "]}")
        try send(#"{"op":"shape","name":"copy","kind":"mesh","source":"block","edits":[{"kind":"transform","scale":[2,1,1]}]}"#)
        XCTAssertEqual(try session.game.shapePolygons("copy").volume, 3, accuracy: 1e-5)
        let reads = try send(#"{"op":"shapeDependencies","name":"block"}"#)
        XCTAssertEqual(try reads.at("/readBy"), .array([.string("copy")]))
        try send(#"{"op":"shapeEdits","name":"block","action":"disable","index":0}"#)
        XCTAssertEqual(try session.game.shapePolygons("copy").volume, 2, accuracy: 1e-5)
        try send(#"{"op":"shape","name":"block","kind":"mesh","source":"copy"}"#, ok: false)
        try send(#"{"op":"shapeRemove","name":"block"}"#, ok: false)
        try send(#"{"op":"shapeRename","name":"block","to":"brick"}"#)
        XCTAssertEqual(session.game.shapes["copy"]?.source, "brick")
    }
}
