import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PhysicsIslandCommandTests: XCTestCase {
    private func send(_ session: AgentSession, _ request: String, ok: Bool = true) throws -> JSON {
        let response = try session.execute(Data(request.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(360), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: response.response).at("/result") ?? .null
    }

    func testListsIslandsWithTheirSleepAndWakesOneAlone() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"put","name":"floor","position":[0,-0.5,0],"scale":[40,1,40],"solid":true}"#)
        _ = try send(s, #"{"op":"put","name":"lower","position":[0,0.51,0],"body":"dynamic"}"#)
        _ = try send(s, #"{"op":"put","name":"upper","position":[0,1.53,0],"body":"dynamic"}"#)
        _ = try send(s, #"{"op":"put","name":"apart","position":[6,0.51,0],"body":"dynamic"}"#)
        _ = try send(s, #"{"op":"step","ticks":120}"#)

        var report = try send(s, #"{"op":"physicsIslands"}"#)
        XCTAssertEqual(try report.at("/count"), .integer(2))
        XCTAssertEqual(try report.at("/sleeping"), .integer(2))
        XCTAssertEqual(try report.at("/awake"), .integer(0))
        XCTAssertEqual(try report.at("/largest"), .integer(2))
        XCTAssertEqual(try report.at("/islands/0/bodies"), .array([.string("apart")]))
        XCTAssertEqual(try report.at("/islands/1/bodies"), .array([.string("lower"), .string("upper")]))
        XCTAssertEqual(try send(s, #"{"op":"inspect","path":"/sleepingBodyCount"}"#), .integer(3))
        XCTAssertEqual(try send(s, #"{"op":"bodyReport","name":"upper"}"#).at("/sleeping"), .bool(true))

        // A push wakes the island it lands in and leaves the other asleep.
        _ = try send(s, #"{"op":"impulse","name":"apart","impulse":[0,3,0]}"#)
        report = try send(s, #"{"op":"physicsIslands"}"#)
        XCTAssertEqual(try report.at("/awake"), .integer(1))
        XCTAssertEqual(try report.at("/islands/0/sleeping"), .bool(false))
        XCTAssertEqual(try report.at("/islands/1/sleeping"), .bool(true))
        _ = try send(s, #"{"op":"step","ticks":10}"#)
        XCTAssertEqual(try send(s, #"{"op":"bodyReport","name":"lower"}"#).at("/sleeping"), .bool(true))
        XCTAssertEqual(try send(s, #"{"op":"bodyReport","name":"apart"}"#).at("/sleeping"), .bool(false))

        let one = try send(s, #"{"op":"physicsIslands","name":"upper"}"#)
        XCTAssertEqual(try one.at("/count"), .integer(1))
        XCTAssertEqual(try one.at("/islands/0/bodies"), .array([.string("lower"), .string("upper")]))
        _ = try send(s, #"{"op":"physicsIslands","name":"floor"}"#, ok: false)
        let schema = try send(s, #"{"op":"schema"}"#)
        XCTAssertNotNil(try schema.at("/operations/physicsIslands/fields/name"))
        XCTAssertNotNil(try schema.at("/operations/physicsThreads/fields/threads"))
    }

    func testThreadsChangeNothingButTime() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        XCTAssertEqual(try send(s, #"{"op":"physicsThreads"}"#).at("/threads"), .integer(1))
        XCTAssertEqual(try send(s, #"{"op":"physicsThreads","threads":4}"#).at("/threads"), .integer(4))
        XCTAssertEqual(s.game.physicsThreads, 4)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(try send(s, #"{"op":"physicsThreads"}"#).at("/processors")?.number), 1)
        _ = try send(s, #"{"op":"physicsThreads","threads":0}"#, ok: false)
        _ = try send(s, #"{"op":"physicsThreads","threads":65}"#, ok: false)

        let single = try send(s, #"{"op":"physicsBenchmark","scene":"piles","ticks":12}"#)
        XCTAssertEqual(try single.at("/threads"), .integer(1))
        XCTAssertEqual(try single.at("/warm/0/bodies"), .integer(600))
        XCTAssertEqual(try single.at("/warm/0/largestIsland"), .integer(6))
        // A wall's boxes are released apart and are several islands until they meet.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(try single.at("/warm/0/islands")?.number), 100)
        XCTAssertLessThan(try XCTUnwrap(try single.at("/warm/0/islands")?.number), 300)
        XCTAssertEqual(try XCTUnwrap(try single.at("/warm/0/awakeBodies")?.number), 600, accuracy: 0.001)
        let several = try send(s, #"{"op":"physicsBenchmark","scene":"piles","ticks":12,"threads":3}"#)
        XCTAssertEqual(try several.at("/threads"), .integer(3))
        for field in ["checksum", "penetration", "kineticEnergy", "rows", "velocityIterations"] {
            XCTAssertEqual(try several.at("/warm/0/\(field)"), try single.at("/warm/0/\(field)"), field)
        }
        // Iterating the islands together is a different solve of the same scene.
        let together = try send(s, #"{"op":"physicsBenchmark","scene":"piles","ticks":12,"islands":"together"}"#)
        XCTAssertEqual(try together.at("/warm/0/bodies"), .integer(600))
        _ = try send(s, #"{"op":"physicsBenchmark","islands":"apart"}"#, ok: false)
        _ = try send(s, #"{"op":"physicsBenchmark","threads":0}"#, ok: false)
        let schema = try send(s, #"{"op":"schema"}"#)
        XCTAssertNotNil(try schema.at("/operations/physicsBenchmark/fields/threads"))
        XCTAssertNotNil(try schema.at("/operations/physicsBenchmark/fields/islands"))
    }
}
