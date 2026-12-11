import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class WorldCommandsTests: XCTestCase {
    private func send(_ session: AgentSession, _ request: String, ok: Bool = true) throws -> JSON {
        let response = try session.execute(Data(request.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(360), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: response.response).at("/result") ?? .null
    }

    func testAtomicWorldChangesAndLookaheadWithSIUnits() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"physics","gravity":1.62,"waterDensity":1025,"substeps":8,"characterGravityScale":1}"#)
        let installed = s.game.physics
        for bad in [#""gravity":-9.8"#, #""gravity":0,"velocityIterations":65"#, #""substeps":1.5"#, #""watery":3"#] {
            _ = try send(s, #"{"op":"physics",\#(bad)}"#, ok: false)
            XCTAssertEqual(s.game.physics, installed)
        }
        XCTAssertEqual(try send(s, #"{"op":"projectOverview"}"#).at("/physics/substeps"), .integer(8))
        XCTAssertEqual(try send(s, #"{"op":"inspect","path":"/physics/waterDensity"}"#), .integer(1025))
        _ = try send(s, #"{"op":"put","name":"crate","body":"dynamic","position":[0,3,0],"mass":512.5,"displacement":1,"waterDrag":0.5}"#)
        let predicted = try send(s, #"{"op":"bodyReport","name":"crate","ticks":60}"#)
        XCTAssertEqual(try XCTUnwrap(predicted.at("/velocity/1")?.number), -1.62, accuracy: 1e-8)
        XCTAssertEqual(s.game.tick, 0)
        _ = try send(s, #"{"op":"put","name":"crate","buoyancy":3}"#, ok: false)
        _ = try send(s, #"{"op":"environment","ocean":{"height":0,"level":3},"textureBudgetMiB":64,"geometryError":0.75}"#)
        let report = try send(s, #"{"op":"bodyReport","name":"crate"}"#)
        XCTAssertEqual(try XCTUnwrap(report.at("/water/displacedMass")?.number), 512.5, accuracy: 1e-8)
        _ = try send(s, #"{"op":"environment","geometryError":-1,"textureBudgetMiB":16}"#, ok: false)
        XCTAssertEqual(s.game.environment.textureBudgetMiB, 64)
        _ = try send(s, #"{"op":"physics","reset":true}"#)
        XCTAssertEqual(s.game.physics, WorldPhysics())
    }

    func testPatchRunningTankAndClearOverridesWithoutReseeding() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"physics","gravity":3.72,"waterDensity":780}"#)
        _ = try send(s, #"{"op":"put","name":"tank","liquid":{"size":[1,1,1],"spacing":0.125,"gravity":[1,0,0],"density":1050,"twoWay":false}}"#)
        _ = try send(s, #"{"op":"step","ticks":3}"#)
        let state = try XCTUnwrap(s.game.liquidState("tank"))
        _ = try send(s, #"{"op":"put","name":"tank","liquid":{"gravity":null,"density":null,"viscosity":0.2,"twoWay":true}}"#)
        XCTAssertEqual(s.game.liquidState("tank"), state)
        let report = try send(s, #"{"op":"liquidReport","name":"tank"}"#)
        XCTAssertEqual(try report.at("/density"), .integer(780))
        XCTAssertEqual(try XCTUnwrap(report.at("/gravity/1")?.number), -3.72, accuracy: 0.00001)
        XCTAssertEqual(s.game.entities["tank"]?.liquid?.size, V3(repeating: 1))
        _ = try send(s, #"{"op":"put","name":"tank","liquid":{"densitty":700}}"#, ok: false)
        XCTAssertEqual(s.game.liquidState("tank"), state)
    }

    func testSeparablePhysicsScopesForConcurrentWorkers() throws {
        let game = Game(terrain: false)
        let base = try game.save()
        game.physics.gravity = 1.62
        let authored = try game.save()
        game.physics = WorldPhysics(waterDensity: 1025)
        let current = try game.save()
        let patch = try ScenePatch(base: base, proposal: authored, current: current)
        try patch.checkScopes(["/physics/gravity"])
        XCTAssertEqual(patch.changes.map(\.path), ["/physics/gravity"])
        XCTAssertTrue(patch.conflicts.isEmpty)
        let merged = try patch.merged
        try game.load(merged)
        XCTAssertEqual(game.physics, WorldPhysics(gravity: 1.62, waterDensity: 1025))
        game.physics.gravity = 3.72
        let conflict = try ScenePatch(base: base, proposal: authored, current: game.save())
        XCTAssertEqual(conflict.conflicts, ["/physics/gravity"])
    }

    func testBasinBedEditsForecastAndMapValidation() throws {
        let s = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        _ = try send(s, #"{"op":"reset","terrain":false}"#)
        _ = try send(s, #"{"op":"put","name":"gate","position":[0,0.35,0],"scale":[0.25,0.7,1]}"#)
        _ = try send(s, #"{"op":"put","name":"run","basin":{"columns":32,"rows":16,"cellSize":0.125,"level":0.42,"fillMax":[0.45,1]}}"#)
        _ = try send(s, #"{"op":"bakeBasinBed","name":"run","sources":["gate"]}"#)
        let probe = try send(s, #"{"op":"basinSample","name":"run","xz":[0,0],"ticks":20}"#)
        XCTAssertEqual(try probe.at("/depth"), .integer(0))
        XCTAssertEqual(try probe.at("/tick"), .integer(20))
        XCTAssertEqual(try send(s, #"{"op":"basinSample","name":"run","xz":[5,0]}"#), .null)
        let volume = try XCTUnwrap(s.game.basinReport("run")).volume
        let future = try send(s, #"{"op":"basinReport","name":"run","ticks":30}"#)
        XCTAssertEqual(try XCTUnwrap(future.at("/volume")?.number), volume, accuracy: 1e-5)
        XCTAssertEqual(s.game.tick, 0)
        let applied = try send(s, #"{"op":"adjustBasin","name":"run","xz":[1,0],"radius":0.45,"volume":0.036,"velocity":[-1,0.5]}"#)
        XCTAssertEqual(try XCTUnwrap(applied.at("/appliedVolume")?.number), 0.036, accuracy: 1e-6)
        let before = s.game.basinState("run")
        _ = try send(s, #"{"op":"put","name":"run","basin":{"friction":0.04}}"#)
        XCTAssertEqual(s.game.basinState("run"), before)
        _ = try send(s, #"{"op":"put","name":"run","basin":{"patches":[{"center":[0,0],"size":[1,1],"height":1,"typo":true}]}}"#, ok: false)
        _ = try send(s, #"{"op":"put","name":"run","basin":{"cellSize":0}}"#, ok: false)
        _ = try send(s, #"{"op":"bakeBasinBed","name":"run","sources":["no such asset"]}"#, ok: false)
        _ = try send(s, #"{"op":"adjustBasin","name":"run","xz":[0,0],"radius":1}"#, ok: false)
        XCTAssertEqual(s.game.basinState("run"), before)
    }
}
