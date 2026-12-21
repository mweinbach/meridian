import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PhysicsBenchmarkCommandTests: XCTestCase {
    private func send(_ session: AgentSession, _ request: String, ok: Bool = true) throws -> JSON {
        let response = try session.execute(Data(request.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(360), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: response.response).at("/result") ?? .null
    }

    func testReportsWarmAndColdRunsWithoutTouchingTheOpenScene() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"put","name":"crate","position":[0,4,0],"body":"dynamic"}"#)
        let before = s.game.entities, tick = s.game.tick
        let report = try send(s, #"{"op":"physicsBenchmark","scene":"stack","ticks":60,"start":"both","velocityIterations":16}"#)
        XCTAssertEqual(try report.at("/velocityIterations"), .integer(16))
        XCTAssertEqual(try report.at("/substeps"), .integer(4))
        XCTAssertEqual(try report.at("/warm/0/scene"), .string("stack"))
        XCTAssertEqual(try report.at("/warm/0/bodies"), .integer(10))
        // At sixteen iterations the stack now comes to rest, at tick 38, and most of its rows are the landing's.
        XCTAssertGreaterThan(try XCTUnwrap(try report.at("/warm/0/resumed")?.number), 0.3)
        XCTAssertEqual(try XCTUnwrap(try report.at("/cold/0/resumed")?.number), 0)
        XCTAssertNotNil(try report.at("/warm/0/millisecondsPerTick")?.number)
        XCTAssertLessThanOrEqual(try XCTUnwrap(try report.at("/warm/0/velocityIterations")?.number), 16)
        XCTAssertEqual(s.game.entities, before)
        XCTAssertEqual(s.game.tick, tick)

        let warm = try send(s, #"{"op":"physicsBenchmark","scene":"chain","ticks":20}"#)
        XCTAssertNil(try warm.at("/cold"))
        XCTAssertEqual(try warm.at("/velocityIterations"), .integer(24))
        _ = try send(s, #"{"op":"physicsBenchmark","scene":"tower"}"#, ok: false)
        _ = try send(s, #"{"op":"physicsBenchmark","ticks":0}"#, ok: false)
        _ = try send(s, #"{"op":"physicsBenchmark","start":"lukewarm"}"#, ok: false)
        _ = try send(s, #"{"op":"physicsBenchmark","broadphase":"grid"}"#, ok: false)
        for search in ["sweep", "tree"] {
            let other = try send(s, #"{"op":"physicsBenchmark","scene":"chain","ticks":20,"broadphase":"\#(search)"}"#)
            XCTAssertEqual(try other.at("/warm/0/checksum"), try warm.at("/warm/0/checksum"))
        }
        _ = try send(s, #"{"op":"physicsBenchmark","substeps":17}"#, ok: false)
        let schema = try send(s, #"{"op":"schema"}"#)
        XCTAssertNotNil(try schema.at("/operations/physicsBenchmark/fields/start"))
    }

    func testLimbsGivesTheFiguresCapsulesAndIsRefusedElsewhere() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let boxes = try send(s, #"{"op":"physicsBenchmark","scene":"ragdolls","ticks":30}"#)
        XCTAssertNil(try boxes.at("/limbs"))
        let named = try send(s, #"{"op":"physicsBenchmark","scene":"ragdolls","ticks":30,"limbs":"box"}"#)
        XCTAssertEqual(try named.at("/warm/0/checksum"), try boxes.at("/warm/0/checksum"))
        let capsules = try send(s, #"{"op":"physicsBenchmark","scene":"ragdolls","ticks":30,"limbs":"capsule"}"#)
        XCTAssertEqual(try capsules.at("/limbs"), .string("capsule"))
        XCTAssertEqual(try capsules.at("/warm/0/bodies"), try boxes.at("/warm/0/bodies"))
        XCTAssertNotEqual(try capsules.at("/warm/0/checksum"), try boxes.at("/warm/0/checksum"))
        _ = try send(s, #"{"op":"physicsBenchmark","scene":"ragdolls","limbs":"sphere"}"#, ok: false)
        _ = try send(s, #"{"op":"physicsBenchmark","scene":"stack","limbs":"capsule"}"#, ok: false)
        XCTAssertNotNil(try send(s, #"{"op":"schema"}"#).at("/operations/physicsBenchmark/fields/limbs"))
    }

    func testSweepsTravelRunsTheSolverThatDidNotFollowTurning() throws {
        try skipUnlessRecordedHere()
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        // Crates land on hinged planks, which swing away under them.
        let now = try send(s, #"{"op":"physicsBenchmark","scene":"bridge","ticks":60}"#)
        XCTAssertNil(try now.at("/sweeps"))
        let named = try send(s, #"{"op":"physicsBenchmark","scene":"bridge","ticks":60,"sweeps":"turning"}"#)
        XCTAssertEqual(try named.at("/warm/0/checksum"), try now.at("/warm/0/checksum"))
        let travel = try send(s, #"{"op":"physicsBenchmark","scene":"bridge","ticks":60,"sweeps":"travel"}"#)
        XCTAssertEqual(try travel.at("/sweeps"), .string("travel"))
        XCTAssertNotEqual(try travel.at("/warm/0/checksum"), try now.at("/warm/0/checksum"))
        // The solver as it was before islands never followed turning, and still gives the bytes it gave then.
        let before = try send(s, #"{"op":"physicsBenchmark","scene":"bridge","ticks":60,"islands":"before"}"#)
        XCTAssertEqual(try before.at("/warm/0/checksum"), .string("b82d7fab28aeaa67"))
        // Nothing in a stack turns, so it is the same either way.
        let stack = try send(s, #"{"op":"physicsBenchmark","scene":"stack","ticks":60}"#)
        let still = try send(s, #"{"op":"physicsBenchmark","scene":"stack","ticks":60,"sweeps":"travel"}"#)
        XCTAssertEqual(try still.at("/warm/0/checksum"), try stack.at("/warm/0/checksum"))
        _ = try send(s, #"{"op":"physicsBenchmark","scene":"stack","sweeps":"none"}"#, ok: false)
        XCTAssertNotNil(try send(s, #"{"op":"schema"}"#).at("/operations/physicsBenchmark/fields/sweeps"))
    }

    func testWithoutLeavesCorrectionsOutByNameAndIsReported() throws {
        try skipUnlessRecordedHere()
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let now = try send(s, #"{"op":"physicsBenchmark","scene":"rollers","ticks":60}"#)
        XCTAssertNil(try now.at("/without"))
        XCTAssertEqual(try now.at("/warm/0/bodies"), .integer(40))
        let plain = try send(s, #"{"op":"physicsBenchmark","scene":"rollers","ticks":60,"without":"spin"}"#)
        XCTAssertEqual(try plain.at("/without"), .array([.string("spin")]))
        XCTAssertNotEqual(try plain.at("/warm/0/checksum"), try now.at("/warm/0/checksum"))
        // Nothing in the scene has a joint, so the answer of the locks changes nothing in it.
        let stops = try send(s, #"{"op":"physicsBenchmark","scene":"rollers","ticks":60,"without":"stops, squeezed"}"#)
        XCTAssertEqual(try stops.at("/without"), .array([.string("squeezed"), .string("stops")]))
        XCTAssertEqual(try stops.at("/warm/0/checksum"), try now.at("/warm/0/checksum"))
        let all = try send(s, #"{"op":"physicsBenchmark","scene":"cart","ticks":120,"without":"all"}"#)
        XCTAssertEqual(try all.at("/without"), .array(["carried", "claimed", "corners", "depths", "downslope", "drives", "held", "islandTOI", "meshCorners", "paired", "parted", "rolled", "rollingLoad", "shared", "slack", "spin", "springs", "squeezed", "stacked",
                                                         "stalls", "stops", "wedged"].map(JSON.string)))
        XCTAssertEqual(try all.at("/warm/0/checksum"), .string("112c02fed30a54e7"), "the cart as it drove before the corrections")
        // The blades of the mill stop at their posts and the scene sleeps.
        let mill = try send(s, #"{"op":"physicsBenchmark","scene":"mill","ticks":60,"substeps":1}"#)
        XCTAssertEqual(try mill.at("/warm/0/bodies"), .integer(21))
        XCTAssertEqual(try mill.at("/warm/0/restTick"), .integer(31))
        _ = try send(s, #"{"op":"physicsBenchmark","scene":"mill","without":"gravity"}"#, ok: false)
        let fields = try send(s, #"{"op":"schema"}"#)
        XCTAssertNotNil(try fields.at("/operations/physicsBenchmark/fields/without"))
    }
}
