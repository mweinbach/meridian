import Foundation
import XCTest
@testable import MeridianAgent

final class SkinCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"reset","terrain":false}"#)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func send(_ line: String, succeeds: Bool = true, file: StaticString = #filePath, lineNumber: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertEqual(reply.ok, succeeds, String(decoding: reply.response, as: UTF8.self), file: file, line: lineNumber)
        let json = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(json.at(succeeds ? "/result" : "/error"), file: file, line: lineNumber)
    }

    private let fork = #"{"points":[[0,0,0],[0,1,0],[-0.5,1.6,0],[0.5,1.6,0]],"radii":[0.2,0.2,0.1,0.1],"links":[[0,1],[1,2],[1,3]]"#

    func testSkinShapeBuildsAQuadCageAndASkeleton() throws {
        try send(#"{"op":"shape","name":"fork","kind":"skin","skin":"# + fork + #","names":["root","hub","left","right"]}}"#)
        let topology = try send(#"{"op":"shapeTopology","name":"fork"}"#)
        XCTAssertEqual(try topology.at("/topology/closed"), .bool(true))
        XCTAssertEqual(try topology.at("/topology/euler"), .integer(2))
        let faces = try topology.at("/topology/faces"), triangles = try topology.at("/topology/triangles")
        if case .integer(let f) = faces, case .integer(let t) = triangles { XCTAssertEqual(t, 2 * f, "every face is a quad") }
        else { XCTFail("no face count") }

        let skeleton = try send(#"{"op":"skeleton","name":"forkBones","fromShape":"fork"}"#)
        let text = String(decoding: try JSONEncoder().encode(skeleton), as: UTF8.self)
        for name in ["root", "hub", "left", "right"] { XCTAssertTrue(text.contains("\"\(name)\""), text) }
    }

    func testRefusedGraphsLeaveTheSceneAsItWas() throws {
        try send(#"{"op":"shape","name":"fork","kind":"skin","skin":"# + fork + "}}")
        let before = try send(#"{"op":"shapeTopology","name":"fork"}"#)
        // A loop, a radius out of range and a link to a missing point are refused.
        for skin in [#"{"points":[[0,0,0],[1,0,0],[0,1,0]],"radii":[0.1,0.1,0.1],"links":[[0,1],[1,2],[2,0]]}"#,
                     #"{"points":[[0,0,0],[1,0,0]],"radii":[0.1,0],"links":[[0,1]]}"#,
                     #"{"points":[[0,0,0],[1,0,0]],"radii":[0.1,0.1],"links":[[0,2]]}"#] {
            try send(#"{"op":"shape","name":"fork","kind":"skin","skin":"# + skin + "}", succeeds: false)
        }
        try send(#"{"op":"shape","name":"box","kind":"box","skin":"# + fork + "}}", succeeds: false)
        try send(#"{"op":"shape","name":"plain","kind":"box"}"#)
        try send(#"{"op":"skeleton","name":"bones","fromShape":"plain"}"#, succeeds: false)
        XCTAssertEqual(try send(#"{"op":"shapeTopology","name":"fork"}"#), before)
    }
    func testFlatEndsTravelThroughTheShapeRequest() throws {
        let flat = #"{"points":[[0,0,0],[0,1,0],[-0.5,1.6,0],[0.5,1.6,0]],"radii":[0.2,0.2,0.1,0.1],"links":[[0,1],[1,2],[1,3]],"flatEnds":[0]}"#
        try send(#"{"op":"shape","name":"round","kind":"skin","skin":"# + fork + "}}")
        try send(#"{"op":"shape","name":"flat","kind":"skin","skin":"# + flat + "}")
        // The flat end drops its wrapping ring: four quads fewer.
        guard case .integer(let round) = try send(#"{"op":"shapeTopology","name":"round"}"#).at("/topology/faces"),
              case .integer(let flatFaces) = try send(#"{"op":"shapeTopology","name":"flat"}"#).at("/topology/faces") else {
            return XCTFail("no face counts")
        }
        XCTAssertEqual(flatFaces, round - 4)
        try send(#"{"op":"shape","name":"bad","kind":"skin","skin":{"points":[[0,0,0],[0,1,0]],"radii":[0.2,0.2],"links":[[0,1]],"flatEnds":[0,0]}}"#,
                 succeeds: false)
    }

    /// A number too large for a 32-bit float names its field instead of calling the request invalid JSON.
    func testHugeNumbersNameTheirField() throws {
        try send(#"{"op":"shape","name":"fork","kind":"skin","skin":"# + fork + "}}")
        let before = try send(#"{"op":"shapeTopology","name":"fork"}"#)
        let reply = try session.execute(Data(#"{"op":"shape","name":"x","kind":"box","edits":[{"kind":"displace","amount":1e40}]}"#.utf8))
        XCTAssertFalse(reply.ok)
        let text = String(decoding: reply.response, as: UTF8.self)
        XCTAssertTrue(text.contains("edits[0].amount is 1e+40"), text)
        XCTAssertFalse(text.contains("not valid JSON"), text)
        let skin = try session.execute(Data(#"{"op":"shape","name":"fork","kind":"skin","skin":{"points":[[0,0,0],[0,1,-1e39]],"radii":[0.1,0.1],"links":[[0,1]]}}"#.utf8))
        XCTAssertTrue(String(decoding: skin.response, as: UTF8.self).contains("skin.points[1][2] is -1e+39"),
                      String(decoding: skin.response, as: UTF8.self))
        XCTAssertEqual(try send(#"{"op":"shapeTopology","name":"fork"}"#), before)
    }

    func testSecondRadiiTravelThroughTheShapeRequest() throws {
        try send(#"{"op":"shape","name":"round","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]]}}"#)
        try send(#"{"op":"shape","name":"flat","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]],"secondRadii":[0.06,0.06]}}"#)
        let roundBounds = try send(#"{"op":"shapeTopology","name":"round"}"#).at("/topology/bounds")
        let flatBounds = try send(#"{"op":"shapeTopology","name":"flat"}"#).at("/topology/bounds")
        XCTAssertNotEqual(roundBounds, flatBounds)
        // Null entries keep points round; invalid count/range/oversized values are refused without altering the scene.
        try send(#"{"op":"shape","name":"mixed","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]],"secondRadii":[null,0.06]}}"#)
        let before = try send(#"{"op":"shapeTopology","name":"flat"}"#)
        try send(#"{"op":"shape","name":"flat","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]],"secondRadii":[0.06]}}"#, succeeds: false)
        try send(#"{"op":"shape","name":"flat","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]],"secondRadii":[0,0.06]}}"#, succeeds: false)
        let huge = try session.execute(Data(#"{"op":"shape","name":"flat","kind":"skin","skin":{"points":[[0,0,0],[0,2,0]],"radii":[0.2,0.2],"links":[[0,1]],"secondRadii":[0.06,1e40]}}"#.utf8))
        XCTAssertFalse(huge.ok)
        XCTAssertTrue(String(decoding: huge.response, as: UTF8.self).contains("skin.secondRadii[1]"), String(decoding: huge.response, as: UTF8.self))
        XCTAssertEqual(try send(#"{"op":"shapeTopology","name":"flat"}"#), before)
    }
}
