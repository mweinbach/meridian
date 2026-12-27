import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class LiquidBackendCommandTests: XCTestCase {
    func testSettingsPatchAndReportPreserveLiveParcels() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        func send(_ command: String, ok: Bool = true) throws {
            let result = try session.execute(Data(command.utf8))
            XCTAssertEqual(result.ok, ok, String(decoding: result.response.prefix(360), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"water","liquid":{"spacing":0.24}}"#)
        try send(#"{"op":"stirLiquid","name":"water","point":[-0.5,0,0],"velocity":[0,1,0],"radius":0.5}"#)
        let start = try XCTUnwrap(session.game.liquidState("water"))
        try send(#"{"op":"put","name":"water","liquid":{"backend":"metal","refineSurface":true,"spray":0.45}}"#)
        try send(#"{"op":"put","name":"water","liquid":{"backend":"auto"}}"#, ok: false)
        try send(#"{"op":"put","name":"water","liquid":{"spray":-0.01}}"#, ok: false)
        try send(#"{"op":"put","name":"water","liquid":{"refineSurface":2}}"#, ok: false)
        let recipe = try XCTUnwrap(session.game.entities["water"]?.liquid)
        XCTAssertEqual(recipe.backend, .metal)
        XCTAssertEqual(recipe.refineSurface, true)
        XCTAssertEqual(recipe.spray, 0.45)
        XCTAssertEqual(start, session.game.liquidState("water"))
        try send(#"{"op":"step","ticks":1}"#)
        try send(#"{"op":"liquidReport","name":"water"}"#)
        let report = try XCTUnwrap(session.game.liquidReport("water"))
        let work = try XCTUnwrap(report.performance)
        XCTAssertEqual(report.backend, .metal)
        XCTAssertEqual(work.cpuPasses + work.metalPasses, recipe.iterations * recipe.substeps)
        XCTAssertEqual(report.particles, start.positions.count)
        if work.metalPasses == 0 { XCTAssertNotNil(work.fallback) }
        let moved = session.game.liquidState("water")
        try send(#"{"op":"put","name":"water","liquid":{"backend":"cpu","spray":0}}"#)
        XCTAssertEqual(moved, session.game.liquidState("water"))
    }
}
