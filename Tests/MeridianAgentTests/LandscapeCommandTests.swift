import Foundation
import XCTest
@testable import MeridianAgent

final class LandscapeCommandTests: XCTestCase {
    func testRecipeInspectionAndAtomicHistoryReplay() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        @discardableResult func send(_ line: String, succeeds: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(line.utf8))
            XCTAssertEqual(reply.ok, succeeds, String(decoding: reply.response, as: UTF8.self))
            let envelope = try JSONDecoder().decode(JSON.self, from: reply.response)
            return try XCTUnwrap(envelope.at(succeeds ? "/result" : "/error"))
        }
        try send(#"{"op":"sculpt","mode":"flatten","xz":[140,30],"value":4,"radius":60,"falloff":0}"#)
        try send(#"{"op":"sculpt","mode":"paint","xz":[140,30],"radius":40,"value":1,"biome":{"kind":"marsh","seed":42,"moisture":[0,1],"maxSlope":15}}"#)
        try send(#"{"op":"sculpt","mode":"road","xz":[104,30],"value":5,"radius":6,"knots":[[140,5,30],[176,5,30]]}"#)
        let probe = try send(#"{"op":"terrainHabitat","xz":[140,30]}"#)
        XCTAssertEqual(try probe.at("/height")?.number, 5)
        XCTAssertEqual(try probe.at("/exclusion")?.number, 1)
        XCTAssertEqual(try probe.at("/marsh")?.number, 1)
        let inspect = #"{"op":"inspect","path":"/terrainEdits"}"#
        let layer = try send(inspect)
        try send(#"{"op":"sculpt","mode":"paint","xz":[140,30],"radius":20,"value":1,"biome":{"kind":"woodland","bogus":1}}"#, succeeds: false)
        try send(#"{"op":"sculpt","mode":"river","xz":[0,0],"radius":4,"value":0,"knots":[]}"#, succeeds: false)
        XCTAssertEqual(try send(inspect), layer)
        let history = String(decoding: try JSONEncoder().encode(layer), as: UTF8.self)
        try send(#"{"op":"replaceTerrainEdits","edits":[]}"#)
        try send(#"{"op":"replaceTerrainEdits","edits":\#(history)}"#)
        XCTAssertEqual(try send(inspect), layer)
        try send(#"{"op":"placeStreet","route":2,"name":"Quay","source":"missing"}"#, succeeds: false)
        XCTAssertEqual(try send(inspect), layer)
        let district = try send(#"{"op":"placeStreet","route":2,"name":"Quay","side":"left","seed":7}"#)
        XCTAssertEqual(try district.at("/0"), .string("Quay 1"))
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/entities/Quay 1/solid"}"#), .bool(true))
    }
}
