import XCTest
import Meridian
@testable import MeridianAgent

/// generateTravel: footsteps planned along a route, planted feet measured
/// from playback, for two legs and four.
final class GenerateTravelCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")

    /// A four-legged rig built from commands, as the hound presets build it.
    static let hound = #"""
{"op":"skeleton","name":"hound","skeleton":{"joints":[{"name":"hips","position":[0,0.58,-0.3]},{"name":"spine","position":[0,0.02,0.2],"parent":"hips"},{"name":"chest","position":[0,0.01,0.22],"parent":"spine"},{"name":"neck","position":[0,0.06,0.18],"parent":"chest"},{"name":"head","position":[0,0.14,0.1],"parent":"neck","tail":[0,0.02,0.2]},{"name":"tail","position":[0,0.03,-0.1],"parent":"hips"},{"name":"tail.001","position":[0,-0.02,-0.16],"parent":"tail"},{"name":"tail.002","position":[0,-0.05,-0.15],"parent":"tail.001","tail":[0,-0.04,-0.12]},{"name":"thigh.L","position":[0.1,-0.04,0],"parent":"hips"},{"name":"shin.L","position":[0,-0.22,0.07],"parent":"thigh.L"},{"name":"foot.L","position":[0,-0.2,-0.09],"parent":"shin.L"},{"name":"toe.L","position":[0,-0.1,0.04],"parent":"foot.L","tail":[0,0,0.06]},{"name":"upper_arm.L","position":[0.1,-0.08,-0.02],"parent":"chest"},{"name":"forearm.L","position":[0,-0.21,-0.05],"parent":"upper_arm.L"},{"name":"hand.L","position":[0,-0.21,0.03],"parent":"forearm.L"},{"name":"paw.L","position":[0,-0.09,0.03],"parent":"hand.L","tail":[0,0,0.06]},{"name":"thigh.R","position":[-0.1,-0.04,0],"parent":"hips"},{"name":"shin.R","position":[0,-0.22,0.07],"parent":"thigh.R"},{"name":"foot.R","position":[0,-0.2,-0.09],"parent":"shin.R"},{"name":"toe.R","position":[0,-0.1,0.04],"parent":"foot.R","tail":[0,0,0.06]},{"name":"upper_arm.R","position":[-0.1,-0.08,-0.02],"parent":"chest"},{"name":"forearm.R","position":[0,-0.21,-0.05],"parent":"upper_arm.R"},{"name":"hand.R","position":[0,-0.21,0.03],"parent":"forearm.R"},{"name":"paw.R","position":[0,-0.09,0.03],"parent":"hand.R","tail":[0,0,0.06]}]}}
{"op":"shape","name":"houndTail","kind":"sweep","segments":8,"spine":[[0,0.6,-0.38],[0,0.58,-0.55],[0,0.52,-0.72],[0,0.47,-0.86]],"radii":[0.045,0.035,0.025,0.012]}
{"op":"shape","name":"houndHindL","kind":"sweep","segments":8,"spine":[[0.1,0.6,-0.3],[0.1,0.54,-0.3],[0.1,0.32,-0.23],[0.1,0.12,-0.32],[0.1,0.03,-0.28],[0.1,0.02,-0.2]],"radii":[0.075,0.07,0.045,0.035,0.035,0.03]}
{"op":"shape","name":"houndFrontL","kind":"sweep","segments":8,"spine":[[0.1,0.6,0.1],[0.1,0.5,0.09],[0.1,0.31,0.05],[0.1,0.11,0.08],[0.1,0.03,0.11],[0.1,0.02,0.17]],"radii":[0.065,0.055,0.04,0.032,0.033,0.03]}
{"op":"shape","name":"houndHindR","kind":"sweep","segments":8,"spine":[[-0.1,0.6,-0.3],[-0.1,0.54,-0.3],[-0.1,0.32,-0.23],[-0.1,0.12,-0.32],[-0.1,0.03,-0.28],[-0.1,0.02,-0.2]],"radii":[0.075,0.07,0.045,0.035,0.035,0.03]}
{"op":"shape","name":"houndFrontR","kind":"sweep","segments":8,"spine":[[-0.1,0.6,0.1],[-0.1,0.5,0.09],[-0.1,0.31,0.05],[-0.1,0.11,0.08],[-0.1,0.03,0.11],[-0.1,0.02,0.17]],"radii":[0.065,0.055,0.04,0.032,0.033,0.03]}
{"op":"shape","name":"houndBody","kind":"sweep","segments":12,"spine":[[0,0.6,-0.42],[0,0.6,-0.3],[0,0.61,-0.1],[0,0.62,0.1],[0,0.63,0.28],[0,0.68,0.42],[0,0.76,0.5],[0,0.8,0.56],[0,0.79,0.66],[0,0.76,0.76]],"radii":[0.05,0.13,0.14,0.15,0.14,0.08,0.075,0.08,0.06,0.035],"edits":[{"kind":"boolean","mode":"union","operand":"houndTail"},{"kind":"boolean","mode":"union","operand":"houndHindL"},{"kind":"boolean","mode":"union","operand":"houndHindR"},{"kind":"boolean","mode":"union","operand":"houndFrontL"},{"kind":"boolean","mode":"union","operand":"houndFrontR"}]}
{"op":"bind","name":"hound","shape":"houndBody","skeleton":"hound","weights":"heat"}
"""#

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.models.appendingPathComponent("Courier.gltf"), to: workspace.appendingPathComponent("Courier.gltf"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, to target: AgentSession? = nil,
                                         file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try (target ?? session).execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(900), as: UTF8.self)
        XCTAssertEqual(reply.ok, error == nil, text, file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func courier(_ target: AgentSession? = nil, at position: String = "[0,0,0]") throws {
        try send(#"{"op":"reset","terrain":false}"#, to: target)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#, to: target)
        try send(#"{"op":"put","name":"Walker","mesh":"courier","position":\#(position)}"#, to: target)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Walker","fovY":0.7}]}}"#, to: target)
    }

    private func houndScene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        for line in Self.hound.split(separator: "\n") { try send(String(line)) }
        try send(#"{"op":"put","name":"Dog","mesh":"hound","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"Go","timeline":{"duration":60,"cameras":[{"tick":0,"position":[4,1.2,0],"target":"Dog","fovY":0.7}]}}"#)
    }

    private func travel(_ recipe: String, entity: String = "Walker", to target: AgentSession? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        try send(#"{"op":"generateTravel","entity":"\#(entity)","sequence":"Go","recipe":\#(recipe)}"#, to: target, file: file, line: line)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    private func steps(_ made: JSON) throws -> [(leg: Int, lift: Double, land: Double, position: [Double])] {
        guard case .array(let list)? = try made.at("/footsteps") else { XCTFail("no footsteps"); return [] }
        return try list.map { step in
            guard case .array(let p)? = try step.at("/position") else { throw Fault("position") }
            return (Int(try number(step, "/leg")), try number(step, "/lift"), try number(step, "/land"), p.compactMap(\.number))
        }
    }

    /// The worst planted-foot drift, sinking and floating a take reports.
    private func assertPlanted(_ made: JSON, slide: Double, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard case .array(let slides)? = try made.at("/footSlide") else { return XCTFail("no footSlide", file: file, line: line) }
        for (i, s) in slides.enumerated() { XCTAssertLessThan(s.number ?? 1, slide, "\(label) leg \(i) slides", file: file, line: line) }
        XCTAssertLessThan(try number(made, "/penetration"), 0.001, "\(label) sinks", file: file, line: line)
        XCTAssertLessThan(try number(made, "/float"), 0.003, "\(label) floats", file: file, line: line)
        XCTAssertEqual(try number(made, "/kneeBackwards"), 0, "\(label) bends a knee backward", file: file, line: line)
        XCTAssertEqual(try number(made, "/limitViolations"), 0, label, file: file, line: line)
    }

    /// A straight walk starts from rest, alternates feet, stops on the goal
    /// with both feet down, and replays the same in another session, in a
    /// fork and after a save and load.
    func testWalkStraightPlantsFeetAndStopsOnTheGoal() throws {
        try courier()
        let made = try travel(#"{"points":[[0,0,0],[0,0,5]]}"#)
        try assertPlanted(made, slide: 0.003, "straight")
        XCTAssertEqual(try number(made, "/distance"), 5, accuracy: 0.01)
        XCTAssertEqual(try made.at("/end/2")?.number ?? 0, 5, accuracy: 0.005)
        let plan = try steps(made)
        XCTAssertGreaterThanOrEqual(plan.count, 10)
        let moving = plan.filter { $0.lift > 0 }.sorted { $0.lift < $1.lift }
        for (a, b) in zip(moving, moving.dropFirst()).prefix(6) { XCTAssertNotEqual(a.leg, b.leg, "Feet alternate") }
        let lastLand = plan.map(\.land).max() ?? 0
        XCTAssertLessThan(lastLand, try number(made, "/duration"), "Both feet are down before the take ends")
        for leg in 0..<2 {
            let last = try XCTUnwrap(plan.last { $0.leg == leg })
            XCTAssertEqual(last.position[2], 5, accuracy: 0.03, "Foot \(leg) stops beside the goal")
        }
        let clip = try XCTUnwrap(session.game.poseClips["Walker.travel"]), take = try XCTUnwrap(session.game.cutscenes["Go"])
        XCTAssertNotNil(take.tracks?.first { $0.path == "position" })

        let other = try AgentSession(workspace: workspace)
        try courier(other)
        let again = try travel(#"{"points":[[0,0,0],[0,0,5]]}"#, to: other)
        XCTAssertEqual(try again.at("/footsteps"), try made.at("/footsteps"))
        XCTAssertEqual(other.game.poseClips["Walker.travel"], clip)
        XCTAssertEqual(other.game.cutscenes["Go"], take)
        let fork = try session.game.fork()
        XCTAssertEqual(fork.poseClips["Walker.travel"], clip)
        XCTAssertEqual(fork.cutscenes["Go"], take)
        try send(#"{"op":"save","path":"walk.scene.json"}"#)
        try send(#"{"op":"load","path":"walk.scene.json"}"#)
        XCTAssertEqual(session.game.poseClips["Walker.travel"], clip)
        XCTAssertEqual(session.game.cutscenes["Go"], take)
    }

    /// Curves, stairs and a route behind the character: feet stay within a
    /// centimetre, never sink, and the character turns on the spot first.
    func testCurvesStairsAndTurningOnTheSpot() throws {
        try courier()
        let curve = try travel(#"{"points":[[0,0,0],[0,0,2],[2,0,4],[4,0,4],[5,0,2]]}"#)
        try assertPlanted(curve, slide: 0.01, "curve")

        for n in 1...5 {
            let h = 0.17 * Double(n)
            try send(#"{"op":"put","name":"Step\#(n)","mesh":"cube","solid":true,"position":[0,\#(h / 2),\#(1.95 + 0.3 * Double(n))],"scale":[1.2,\#(h),1.8]}"#)
        }
        let stairs = try travel(#"{"points":[[0,0,0],[0,0.85,4.2]]}"#)
        try assertPlanted(stairs, slide: 0.01, "stairs")
        let plan = try steps(stairs)
        XCTAssertEqual(try XCTUnwrap(plan.last).position[1], 0.85, accuracy: 0.01, "Stands on the top step")
        // Every foot lands flat on the floor or a tread, and climbs one leg at a time, never down.
        for leg in 0..<2 {
            let heights = plan.filter { $0.leg == leg }.map { $0.position[1] }
            for h in heights { XCTAssertEqual(h, (h / 0.17).rounded() * 0.17, accuracy: 0.005, "Lands on a tread, not an edge: \(h)") }
            for (a, b) in zip(heights, heights.dropFirst()) { XCTAssertGreaterThanOrEqual(b, a - 1e-6) }
        }

        try courier()
        let turn = try travel(#"{"points":[[0,0,0],[0,0,-3]]}"#)
        try assertPlanted(turn, slide: 0.01, "turn")
        // The first step pivots near the start while the body swings round; the walk follows.
        guard case .array(let list)? = try turn.at("/footsteps"), let pivot = list.first(where: { (try? $0.at("/lift")?.number ?? 0) ?? 0 > 0 }) else {
            return XCTFail("no steps")
        }
        let p = try XCTUnwrap(pivot.at("/position")), yaw = try number(pivot, "/yaw")
        XCTAssertLessThan(hypot(try number(p, "/0"), try number(p, "/2")), 0.3, "Pivots in place")
        XCTAssertGreaterThan(abs(yaw), 0.8, "The pivot step already faces round")
    }

    /// Speed drives the gait: a walk speeds into a jog and a run and slows
    /// back, cadence rising with it, the feet planted throughout.
    func testGaitFollowsSpeed() throws {
        try courier()
        let made = try travel(#"{"points":[[0,0,0],[0,0,30]],"speeds":[[0,1.2],[8,4],[20,4],[26,1.2]]}"#)
        try assertPlanted(made, slide: 0.003, "speed")
        guard case .array(let changes)? = try made.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertEqual(changes.map { try? $0.at("/gait") }, ["walk", "jog", "run", "jog", "walk"].map(JSON.string))
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,3]],"gait":"gallop"}}"#, error: "four legs")
    }

    /// Walking backward and strafing keep the facing; a limp shortens one
    /// stance; variation moves steps by seed and repeats with the same seed.
    func testBackwardStrafeLimpAndVariation() throws {
        try courier()
        let back = try travel(#"{"points":[[0,0,0],[0,0,-3]],"facing":"fixed","yaw":0}"#)
        try assertPlanted(back, slide: 0.003, "backward")
        XCTAssertEqual(try number(back, "/endYaw"), 0, accuracy: 1e-6)
        let side = try travel(#"{"points":[[0,0,0],[3,0,0]],"facing":"fixed","yaw":0}"#)
        try assertPlanted(side, slide: 0.003, "strafe")
        // Each foot keeps its own side of the other.
        let plan = try steps(side)
        for step in plan where step.leg == 1 {
            let left = try XCTUnwrap(plan.last { $0.leg == 0 && $0.land <= step.land })
            XCTAssertLessThan(step.position[0], left.position[0] - 0.1, "The right foot stays right of the left")
        }

        let limp = try travel(#"{"points":[[0,0,0],[0,0,4]],"limp":[0,0.8]}"#)
        try assertPlanted(limp, slide: 0.003, "limp")
        let limped = try steps(limp).filter { $0.lift > 0 && $0.land < 200 }
        func stance(_ leg: Int) -> Double {
            let mine = limped.filter { $0.leg == leg }
            let gaps = zip(mine, mine.dropFirst()).map { $1.lift - $0.land }
            return gaps.reduce(0, +) / Double(max(1, gaps.count))
        }
        XCTAssertLessThan(stance(1), stance(0) - 3, "The hurt leg stays down for less time")

        let a = try steps(try travel(#"{"points":[[0,0,0],[0,0,4]],"variation":1,"seed":4}"#))
        let b = try steps(try travel(#"{"points":[[0,0,0],[0,0,4]],"variation":1,"seed":5}"#))
        let c = try steps(try travel(#"{"points":[[0,0,0],[0,0,4]],"variation":1,"seed":4}"#))
        XCTAssertNotEqual(a.map(\.position), b.map(\.position))
        XCTAssertEqual(a.map(\.position), c.map(\.position))
        let loaded = try travel(#"{"points":[[0,0,0],[0,0,4]],"load":1}"#)
        try assertPlanted(loaded, slide: 0.003, "load")
    }

    /// The returned plan, edited, drives a new take: the moved footstep is
    /// where the foot plants.
    func testEditedFootstepsRegenerate() throws {
        try courier()
        let made = try travel(#"{"points":[[0,0,0],[0,0,4]]}"#)
        guard case .array(var list)? = try made.at("/footsteps") else { return XCTFail("no footsteps") }
        let index = 4
        guard case .object(var step) = list[index], case .array(var position)? = step["position"] else { return XCTFail("step") }
        let moved = (position[0].number ?? 0) + 0.06
        position[0] = .real(moved)
        step["position"] = .array(position)
        list[index] = .object(step)
        let edited = String(decoding: try JSONEncoder().encode(JSON.array(list)), as: UTF8.self)
        let again = try travel(#"{"points":[[0,0,0],[0,0,4]],"footsteps":\#(edited)}"#)
        try assertPlanted(again, slide: 0.003, "edited")
        XCTAssertEqual(try steps(again)[index].position[0], moved, accuracy: 1e-9)
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,4]],"footsteps":[{"leg":0,"lift":5,"land":2,"position":[0,0,0],"yaw":0}]}}"#, error: "footsteps")
    }

    /// Four legs: the hound trots in diagonal pairs, gallops with the gait
    /// changing up and back down, and rounds a figure of eight.
    func testQuadrupedTrotsGallopsAndTurns() throws {
        try houndScene()
        let trot = try travel(#"{"points":[[0,0,0],[0,0,6]],"gait":"trot","speed":2.2}"#, entity: "Dog")
        try assertPlanted(trot, slide: 0.003, "trot")
        XCTAssertEqual(try trot.at("/legs"), .array(["hindLeft", "hindRight", "frontLeft", "frontRight"].map(JSON.string)))
        // Diagonal pairs land together: hind left with front right.
        let plan = try steps(trot).filter { $0.lift > 80 && $0.land < 155 }
        for step in plan where step.leg == 0 {
            XCTAssertTrue(plan.contains { $0.leg == 3 && abs($0.land - step.land) < 2 }, "A front right lands with the hind left at \(step.land)")
            XCTAssertFalse(plan.contains { $0.leg == 2 && abs($0.land - step.land) < 2 }, "The front left does not")
        }
        let gallop = try travel(#"{"points":[[0,0,0],[0,0,16]],"speed":5}"#, entity: "Dog")
        try assertPlanted(gallop, slide: 0.003, "gallop")
        guard case .array(let changes)? = try gallop.at("/gaits") else { return XCTFail("no gaits") }
        XCTAssertEqual(changes.map { try? $0.at("/gait") }, ["walk", "trot", "canter", "gallop", "canter", "trot", "walk"].map(JSON.string))
        let eight = try travel(#"{"points":[[0,0,0],[1.5,0,1.5],[0,0,3],[-1.5,0,1.5],[0,0,0],[1.5,0,-1.5],[0,0,-3],[-1.5,0,-1.5],[0,0,0]],"speed":2}"#, entity: "Dog")
        try assertPlanted(eight, slide: 0.003, "figure of eight")
    }

    /// generateClip makes looping four-legged cycles from the same planner:
    /// each closes its loop, keeps its paws planted and quickens with the gait.
    /// A walk stays two-legged unless legs asks for four.
    func testQuadrupedCyclesLoopWithPlantedPaws() throws {
        try houndScene()
        var periods: [String: Double] = [:]
        for kind in ["trot", "pace", "canter", "gallop"] {
            let made = try send(#"{"op":"generateClip","model":"hound","name":"\#(kind)","recipe":{"kind":"\#(kind)"}}"#)
            XCTAssertLessThan(try number(made, "/loopSeam"), 1e-6, kind)
            XCTAssertLessThan(try number(made, "/footSlide"), 0.003, kind)
            XCTAssertGreaterThan(try number(made, "/footSlide"), 0, "\(kind) measures planted paws")
            XCTAssertEqual(try number(made, "/kneeBackwards"), 0, kind)
            XCTAssertEqual(try made.at("/roles/frontLeftFoot"), .string("hand.L"), kind)
            periods[kind] = try number(made, "/duration")
        }
        XCTAssertLessThan(periods["gallop"]!, periods["trot"]!, "A gallop cycles faster than a trot")
        let walk = try send(#"{"op":"generateClip","model":"hound","name":"walk4","recipe":{"kind":"walk","legs":"quadruped"}}"#)
        XCTAssertLessThan(try number(walk, "/loopSeam"), 1e-6)
        XCTAssertLessThan(try number(walk, "/footSlide"), 0.003)
        let carried = try send(#"{"op":"generateClip","model":"hound","name":"gallop2","recipe":{"kind":"gallop","speed":6,"rootMotion":true}}"#)
        XCTAssertEqual(try number(carried, "/rootSpeed"), 6, accuracy: 1e-9)
        XCTAssertEqual(session.game.poseClips["gallop2"]?.rootMotion?.mode, .accumulate)
        try send(#"{"op":"generateClip","model":"hound","name":"x","recipe":{"kind":"jog","legs":"quadruped"}}"#, error: "quadruped")
        try courier()
        try send(#"{"op":"generateClip","model":"courier","name":"x","recipe":{"kind":"trot"}}"#, error: "No four legs")
    }

    /// Misspelled or out-of-range recipes are refused before anything changes.
    func testRefusesBadRecipes() throws {
        try courier()
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,3]],"sped":2}}"#, error: "sped")
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,3]],"facing":"sideways"}}"#, error: "facing")
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{"points":[[0,0,0],[0,0,3]],"speeds":[[2,1],[1,2]]}}"#, error: "speeds")
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Go","recipe":{}}"#, error: "route")
        try send(#"{"op":"generateTravel","entity":"Walker","sequence":"Missing","recipe":{"points":[[0,0,3]]}}"#, error: "Missing")
        try send(#"{"op":"put","name":"Box","mesh":"cube","position":[3,0,0]}"#)
        try send(#"{"op":"generateTravel","entity":"Box","sequence":"Go","recipe":{"points":[[0,0,3]]}}"#, error: "skinned")
        XCTAssertNil(session.game.poseClips["Walker.travel"])
    }
}
