import Foundation
import XCTest
@testable import Meridian

/// Headless work budget. Motion and search counts are gates; elapsed time is a
/// measurement for comparing hosts, never an input to the scheduler.
final class AgentCrowdBenchmarkTests: XCTestCase {
    private func convoy(reverse: Bool) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "pier", position: D3(0, -0.5, 0), scale: V3(2.6, 1, 68), solid: true))
        // Force actual segment casts, without switching every actor to look.
        try game.upsert(Entity(id: "lookout", position: D3(0, 0, -31)))
        try game.upsert(Entity(id: "shutter", position: D3(0, 1, -29), scale: V3(3, 2, 0.1), solid: true))
        let indices = Array(0..<32)
        for index in reverse ? Array(indices.reversed()) : indices {
            let lane = index.isMultiple(of: 2) ? 0.51 : -0.51
            let start = D3(lane, 0, Double(index / 2) * 1.6 - 6)
            let name = "porter-\(index)"
            try game.upsert(Entity(id: name, position: start))
            let plan = AgentPlan(patrol: [start - D3(0, 0, 20), start], waitTicks: 10,
                                 target: "lookout", reaction: .look, sightRange: 64)
            try game.setAgent(plan, on: name, speed: 1.6)
        }
        return game
    }

    func testBoundedPierCrowdAtSixtyHzAndCheckpointRepeatability() throws {
        let game = try convoy(reverse: false), reordered = try convoy(reverse: true)
        var searches = 0, samples = 0
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<180 {
            let tick = game.tick
            game.step()
            var planned = 0, sensed = 0, expanded = 0
            for route in game.routes.values {
                if route.agent?.lastPlanTick == tick {
                    planned += 1
                    expanded += route.path.expanded
                }
                if route.agent?.lastSenseTick == tick { sensed += 1 }
            }
            XCTAssertLessThanOrEqual(planned, 2)
            XCTAssertLessThanOrEqual(sensed, 8)
            XCTAssertLessThanOrEqual(expanded, 768)
            searches += planned
            samples += sensed
        }
        let elapsed = start.duration(to: clock.now)
        print("Pier · 32 agents × 180 ticks · \(searches) plans · \(samples) sense slots · \(elapsed)")
        XCTAssertEqual(searches, 32, "every walker receives a slot and a static goal needs only one search")
        XCTAssertEqual(samples, 32 * 36)
        XCTAssertTrue(game.routes.values.allSatisfy { $0.agent?.walking == true })
        reordered.step(ticks: 180)
        XCTAssertEqual(try game.save(), try reordered.save())
        let restored = Game(terrain: false)
        try restored.load(game.save())
        game.step(ticks: 145)
        restored.step(ticks: 145)
        XCTAssertEqual(try game.save(), try restored.save())
        for i in 0..<32 {
            let foot = try XCTUnwrap(game.entities["porter-\(i)"]?.position)
            XCTAssertLessThan(foot.z, Double(i / 2) * 1.6 - 13)
        }
    }

    func testSerializedRetryAndStaggeredAlertStayWithinBudget() throws {
        let game = try convoy(reverse: true)
        try game.upsert(Entity(id: "gate", position: D3(0, 1, -8), scale: V3(5, 2, 0.1), solid: true))
        game.step(ticks: 10)
        XCTAssertEqual(try game.signalAgents(at: D3(0, 0, -10), radius: 50).count, 32)
        game.step(ticks: 16)
        XCTAssertTrue(game.routes.values.allSatisfy { $0.status == .blocked })
        let fork = try game.fork()
        for _ in 0..<96 {
            let tick = game.tick
            game.step()
            XCTAssertLessThanOrEqual(game.routes.values.filter { $0.agent?.lastPlanTick == tick }.count, 2)
            XCTAssertTrue(game.entities.values.filter { $0.id.hasPrefix("porter-") }.allSatisfy { $0.position.z > -7.65 })
        }
        fork.step(ticks: 96)
        XCTAssertEqual(try game.save(), try fork.save())
    }
}
