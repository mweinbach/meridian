import Foundation
import XCTest
@testable import Meridian

final class AgentBehaviorTests: XCTestCase {
    private func pier(width: Float = 4) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "pier", position: D3(0, -0.5, 0), scale: V3(width, 1, 32),
                               solid: true, surface: .wood))
        return game
    }

    private func state(_ game: Game, _ id: String = "guard") throws -> AgentState {
        try XCTUnwrap(game.routes[id]?.agent)
    }

    func testPatrolWaitLookAndPositionalCueResumeAtInterruptedStop() throws {
        let game = try pier()
        try game.upsert(Entity(id: "guard", position: .zero))
        let plan = AgentPlan(patrol: [D3(0, 0, -1), D3(0, 0, -5)], waitTicks: 30,
                             lookAt: D3(4, 0, -1), reaction: .ignore, memoryTicks: 12)
        try game.setAgent(plan, on: "guard", speed: 3)
        game.step()
        XCTAssertEqual(try state(game).action, .patrol)
        game.step(ticks: 24)
        let waiting = try state(game)
        XCTAssertEqual(waiting.action, .look)
        XCTAssertEqual(waiting.patrolIndex, 1)
        XCTAssertGreaterThan(waiting.waitRemaining, 0)
        XCTAssertGreaterThan(game.entities["guard"]!.yaw, 0.2)
        XCTAssertEqual(try game.signalAgents(at: D3(0, 0, 4), radius: 1), [])
        XCTAssertEqual(try game.signalAgents(at: D3(0, 0, 4), radius: 6), ["guard"])
        game.step(ticks: 6)
        XCTAssertEqual(try state(game).action, .investigate)
        XCTAssertEqual(try state(game).waitRemaining, waiting.waitRemaining)
        let restored = try game.fork()
        game.step(ticks: 8)
        XCTAssertEqual(try state(game).action, .look)
        game.step(ticks: 30)
        XCTAssertEqual(try state(game).action, .patrol)
        XCTAssertEqual(try state(game).goal, plan.patrol[1])
        restored.step(ticks: 38)
        XCTAssertEqual(try restored.save(), try game.save())
    }

    func testConeOcclusionAndInvestigationDoNotTrackThroughWalls() throws {
        let game = try pier()
        try game.upsert(Entity(id: "guard", position: .zero))
        try game.upsert(Entity(id: "runner", position: D3(0, 0, 4)))
        let plan = AgentPlan(target: "runner", reaction: .follow, sightRange: 7, fieldOfView: 75, memoryTicks: 24)
        try game.setAgent(plan, on: "guard")
        game.step(ticks: 6)
        XCTAssertNil(try state(game).lastKnown, "behind the cone")
        let seen = D3(0, 0, -5)
        try game.upsert(Entity(id: "runner", position: seen))
        try game.upsert(Entity(id: "screen", position: D3(0, 1, -2), scale: V3(4, 2, 0.04), solid: true))
        game.step(ticks: 6)
        XCTAssertFalse(try state(game).visible)
        XCTAssertEqual(try state(game).action, .wait)
        game.remove("screen")
        try game.upsert(Entity(id: "sensor", position: D3(0, 1, -2), scale: V3(4, 2, 0.04), body: Body(kind: .trigger)))
        game.step(ticks: 6)
        XCTAssertEqual(try state(game).action, .follow)
        XCTAssertEqual(try state(game).lastKnown, seen)
        XCTAssertTrue(try state(game).walking)
        try game.upsert(Entity(id: "screen", position: D3(0, 1, -2), scale: V3(4, 2, 0.04), solid: true))
        try game.upsert(Entity(id: "runner", position: D3(1, 0, -6)))
        game.step(ticks: 6)
        let lost = try state(game)
        XCTAssertEqual(lost.action, .investigate)
        XCTAssertFalse(lost.visible)
        XCTAssertEqual(lost.lastKnown, seen)
        let fork = try game.fork()
        game.step(ticks: 26)
        fork.step(ticks: 26)
        XCTAssertNil(try state(game).lastKnown)
        XCTAssertEqual(try state(game).action, .wait)
        XCTAssertEqual(try game.save(), try fork.save())
    }

    func testPlayerPriorityFleeOnPierAndFollowStandoff() throws {
        let game = try pier(width: 1.6)
        try game.upsert(Entity(id: "guard", position: .zero))
        try game.setAgent(AgentPlan(patrol: [D3(0, 0, -6)], reaction: .flee, fieldOfView: 360), on: "guard")
        game.setView(.firstPerson, at: D3(0, 0, -3))
        game.step(ticks: 60)
        XCTAssertEqual(try state(game).action, .flee)
        XCTAssertGreaterThan(game.entities["guard"]!.position.z, 1.8)
        XCTAssertEqual(game.entities["guard"]!.position.x, 0, accuracy: 0.001)
        try game.setAgent(AgentPlan(reaction: .follow, fieldOfView: 360, followDistance: 1.5), on: "guard")
        game.step(ticks: 180)
        let gap = (game.entities["guard"]!.position - game.player!.feet).norm
        XCTAssertEqual(gap, 1.5, accuracy: 0.05)
        XCTAssertFalse(try state(game).walking)
        game.setView(.firstPerson, at: D3(0, 0, -5))
        game.step(ticks: 30)
        XCTAssertTrue(try state(game).walking)
    }

    func testClosedPierAndMissingSupportBackOffThenReplanWithoutWarping() throws {
        let game = try pier(width: 2)
        try game.upsert(Entity(id: "guard", position: D3(0, 0, 3)))
        try game.setAgent(AgentPlan(patrol: [D3(0, 0, -3)], reaction: .ignore), on: "guard", speed: 3)
        game.step(ticks: 10)
        try game.upsert(Entity(id: "barrier", position: D3(0, 1.2, 0), scale: V3(4, 2.4, 0.15), solid: true))
        game.step(ticks: 50)
        XCTAssertEqual(game.routes["guard"]?.status, .blocked)
        let attempted = try state(game).lastPlanTick
        let p = game.entities["guard"]!.position
        XCTAssertGreaterThan(p.z, 0.31)
        game.step(ticks: 12)
        XCTAssertEqual(try state(game).lastPlanTick, attempted)
        XCTAssertEqual(game.entities["guard"]!.position, p)
        game.remove("barrier")
        game.step(ticks: 170)
        XCTAssertLessThan(game.entities["guard"]!.position.z, -2.87)
        try game.setAgent(AgentPlan(patrol: [D3(5, 0, 0)]), on: "guard")
        game.step()
        XCTAssertEqual(game.routes["guard"]?.status, .blocked)
        XCTAssertEqual(try state(game).blockage, .noSupport)
        XCTAssertGreaterThan(try state(game).retryTicks, 0)
    }

    func testRenamePreservesCursorTargetAndOneShotCompatibility() throws {
        let game = try pier()
        try game.upsert(Entity(id: "guard", position: .zero))
        try game.upsert(Entity(id: "runner", position: D3(0, 0, -4)))
        try game.setAgent(AgentPlan(target: "runner", reaction: .follow), on: "guard")
        try game.setAgent(AgentPlan(patrol: [D3(0, 0, -9)]), on: "runner")
        game.step(ticks: 14)
        let before = try XCTUnwrap(game.routes["runner"])
        var replacement = try XCTUnwrap(game.entities["runner"])
        replacement.id = "porter"
        try game.upsert(replacement)
        try game.renameAgentReferences(from: "runner", to: "porter")
        XCTAssertTrue(game.remove("runner"))
        XCTAssertEqual(game.routes["porter"], before)
        XCTAssertEqual(try state(game).plan.target, "porter")
        game.step(ticks: 8)
        XCTAssertTrue(try state(game).visible)
        game.stopNavigation("porter")
        try game.navigate("porter", to: D3(0, 0, -8))
        let data = try game.save()
        let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let routes = try XCTUnwrap(snapshot["routes"] as? [String: [String: Any]])
        XCTAssertNil(routes["porter"]?["agent"])
        let restored = Game(terrain: false)
        try restored.load(data)
        XCTAssertEqual(restored.routes, game.routes)
    }

    func testCorruptMemoryOrPatrolCursorDoesNotReplaceTheLiveGame() throws {
        let game = try pier()
        try game.upsert(Entity(id: "guard", position: .zero))
        try game.setAgent(AgentPlan(patrol: [D3(0, 0, 2)]), on: "guard")
        let clean = try game.save()
        var snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: clean) as? [String: Any])
        var routes = try XCTUnwrap(snapshot["routes"] as? [String: [String: Any]])
        let original = try XCTUnwrap(routes["guard"]?["agent"] as? [String: Any])
        for key in ["patrolIndex", "memoryRemaining", "retryTicks", "stalledTicks"] {
            var state = original
            state[key] = 36001
            routes["guard"]?["agent"] = state
            snapshot["routes"] = routes
            XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: snapshot)))
            XCTAssertEqual(try game.save(), clean)
        }
    }

    func testPassingOnNarrowDeckUsesRightShoulderAndKeepsSupport() throws {
        let game = try pier(width: 1.75)
        for (id, sign) in [("a", 1.0), ("b", -1.0)] {
            try game.upsert(Entity(id: id, position: D3(0, 0, 3 * sign)))
            try game.setAgent(AgentPlan(patrol: [D3(0, 0, -3 * sign)], reaction: .ignore), on: id)
        }
        var minimum = 10.0
        for _ in 0..<240 {
            game.step()
            let a = game.entities["a"]!.position, b = game.entities["b"]!.position
            minimum = min(minimum, (a - b).norm)
            XCTAssertLessThan(max(abs(a.x), abs(b.x)), 1.19)
            XCTAssertEqual(a.y, 0)
            XCTAssertEqual(b.y, 0)
        }
        XCTAssertGreaterThanOrEqual(minimum, 0.639)
        XCTAssertLessThan(game.entities["a"]!.position.z, -2.87)
        XCTAssertGreaterThan(game.entities["b"]!.position.z, 2.87)
    }

    func testClearancesIncludeStillWatchersAndSideWalls() throws {
        let game = try pier()
        try game.upsert(Entity(id: "wall", position: D3(0.57, 1, 0), scale: V3(0.1, 2, 12), solid: true))
        try game.upsert(Entity(id: "guard", position: D3(0, 0, 3)))
        try game.upsert(Entity(id: "watcher", position: .zero))
        try game.setAgent(AgentPlan(), on: "watcher")
        try game.setAgent(AgentPlan(patrol: [D3(0, 0, -3)]), on: "guard")
        for _ in 0..<245 {
            game.step()
            let foot = game.entities["guard"]!.position
            XCTAssertGreaterThanOrEqual(foot.norm, 0.639)
            XCTAssertNil(CharacterObstacle(game.entities["wall"]!).span(foot, 0.309))
        }
        XCTAssertLessThan(game.entities["guard"]!.position.z, -2.87)
    }

    func testTimedRigCuesAndAtomicPlanChanges() throws {
        let game = try pier()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: root)
        try game.upsert(Entity(id: "guard", mesh: "courier", position: .zero))
        let plan = AgentPlan(patrol: [D3(0, 0, -2)])
        try game.setAgent(plan, on: "guard", walkClip: "Stride", idleClip: "Wave")
        game.step(ticks: 5)
        XCTAssertEqual(game.entities["guard"]?.clips?.last?.clip, "Stride")
        let before = try game.save()
        XCTAssertThrowsError(try game.setAgent(plan, on: "guard", walkClip: "missing"))
        XCTAssertThrowsError(try game.setAgent(AgentPlan(fieldOfView: 361), on: "guard"))
        XCTAssertThrowsError(try game.setAgent(AgentPlan(target: "ghost"), on: "guard"))
        XCTAssertEqual(try game.save(), before)
        game.step(ticks: 60)
        XCTAssertEqual(game.entities["guard"]?.clips?.last?.clip, "Wave")
        try game.navigate("guard", to: .zero)
        XCTAssertNil(game.routes["guard"]?.agent)
        game.stopNavigation("guard")
        XCTAssertNil(game.routes["guard"])
    }
}
