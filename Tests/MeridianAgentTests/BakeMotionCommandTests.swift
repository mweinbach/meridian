import XCTest
import Meridian
@testable import MeridianAgent

final class BakeMotionCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let courier = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.courier, to: workspace.appendingPathComponent("Courier.gltf"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, file: StaticString = #filePath,
                                         line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(900), as: UTF8.self)
        XCTAssertEqual(reply.ok, error == nil, text, file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    private func stage() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#)
        try send(#"{"op":"put","name":"crate","mesh":"cube","body":"dynamic","mass":2,"position":[0,3,0],"yaw":0.4,"pitch":0.3,"scale":[0.4,0.4,0.4]}"#)
        try send(#"{"op":"cutscene","name":"take","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,1.5,6]}]}}"#)
    }

    private func sample(_ path: String, _ tick: Int, target: String) throws -> [Double] {
        let reply = try send(#"{"op":"sampleTrack","sequence":"take","target":"\#(target)","path":"\#(path)","tick":\#(tick)}"#)
        guard case .array(let rows) = try reply.at("/values"), case .array(let row) = rows.first else { return [] }
        return row.compactMap(\.number)
    }

    /// The angle between two yaw, pitch, roll orientations.
    private func turn(between a: [Double], _ b: [Double]) -> Double {
        let p = Quaternion(pitch: a[1], yaw: a[0], roll: a[2]), q = Quaternion(pitch: b[1], yaw: b[0], roll: b[2])
        return 2 * acos(min(1, abs(p.x * q.x + p.y * q.y + p.z * q.z + p.w * q.w)))
    }

    /// A falling, tumbling crate becomes position and rotation keys that
    /// match the simulation; released, it stops simulating, and the world
    /// that baked it has not moved.
    func testRigidBodyBakesToTracksThatMatchTheSimulation() throws {
        try stage()
        let live = try session.game.fork()
        var truth: [Int: (D3, [Double])] = [:]
        for k in 0...150 {
            if [0, 30, 60, 100, 150].contains(k) { let e = live.entities["crate"]!
                truth[k] = (e.position, [Double(e.yaw), Double(e.pitch ?? 0), Double(e.roll ?? 0)]) }
            live.step()
        }
        let tickBefore = session.game.tick
        let baked = try send(#"{"op":"bakeMotion","sequence":"take","ticks":150,"fit":{"tolerance":0.0005}}"#)
        XCTAssertEqual(try baked.at("/released/0"), .string("crate"))
        XCTAssertEqual(session.game.tick, tickBefore)
        XCTAssertNil(session.game.entities["crate"]?.body)
        XCTAssertEqual(session.game.cutscenes["take"]?.duration, 150, "The sequence grows to hold the take")
        for (k, (position, angles)) in truth {
            let p = try sample("position", k, target: "entity:crate")
            XCTAssertEqual(p[0], position.x, accuracy: 0.001)
            XCTAssertEqual(p[1], position.y, accuracy: 0.001)
            XCTAssertEqual(p[2], position.z, accuracy: 0.001)
            let r = try sample("rotation", k, target: "entity:crate")
            // Keys run on continuously, so compare orientations, not angle triples.
            XCTAssertLessThan(turn(between: r, angles), 0.005, "tick \(k)")
        }
        XCTAssertLessThan(try sample("position", 150, target: "entity:crate")[1], 0.5, "It landed")
    }

    /// A limp ragdoll's fall becomes a pose clip and actor tracks; replayed in
    /// the sequence without the ragdoll, the joints are where the bodies put them.
    func testRagdollBakesToAClipThatReplaysTheFall() throws {
        try stage()
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[2,0,0]}"#)
        try send(#"{"op":"ragdoll","entity":"hero","preset":"humanoid","mass":60,"weight":1,"mode":"limp"}"#)
        let live = try session.game.fork()
        live.step(ticks: 90)
        let fallen = try live.joints(of: "hero")
        let baked = try send(#"{"op":"bakeMotion","sequence":"take","ticks":120,"ragdoll":"hero"}"#)
        XCTAssertEqual(try baked.at("/clip"), .string("hero.baked"))
        XCTAssertEqual(try baked.at("/released"), .array([.string("hero")]), "Only the ragdoll is baked")
        XCTAssertNil(session.game.ragdolls["hero"])
        XCTAssertNotNil(session.game.entities["crate"]?.body)
        XCTAssertEqual(session.game.poseClips["hero.baked"]?.loop, false)
        XCTAssertEqual(session.game.cutscenes["take"]?.clips?["hero"]?.first?.clip, "hero.baked")
        let replayed = try session.game.joints(of: "hero", sequence: "take", tick: 90)
        var worst = 0.0
        for joint in fallen {
            guard let other = replayed.first(where: { $0.name == joint.name }) else { return XCTFail("Missing \(joint.name)") }
            let d = zip(joint.world.translation, other.world.translation).map { $0 - $1 }
            worst = max(worst, d.map { $0 * $0 }.reduce(0, +).squareRoot())
        }
        XCTAssertLessThan(worst, 0.02, "Baked joints within 2 cm of the simulated ones")
        let hips = try XCTUnwrap(replayed.first { $0.name == "mixamorig:Hips" })
        XCTAssertLessThan(hips.world.translation[1], 0.6, "The replayed hero has fallen")
    }

    func testBakeCanKeepLiveCollidersUntilTheFinalSample() throws {
        try stage()
        let take = try send(#"{"op":"bakeMotion","sequence":"take","ticks":12,"release":false,"fit":{"mode":"tick"}}"#)
        XCTAssertEqual(try take.at("/released"), .array([]))
        XCTAssertEqual(try take.at("/tracks/2/path"), .string("physics.kinematic"))
        XCTAssertEqual(session.game.entities["crate"]?.body?.kind, .dynamic)
        try send(#"{"op":"director","action":"play","name":"take"}"#)
        try send(#"{"op":"step","ticks":11}"#)
        XCTAssertTrue(session.game.isKeyframed("crate"))
        let held = try XCTUnwrap(session.game.entities["crate"])
        XCTAssertEqual(session.game.presentedEntity("crate")?.position, held.position)
        try send(#"{"op":"step","ticks":1}"#)
        XCTAssertFalse(session.game.isKeyframed("crate"))
        let free = try XCTUnwrap(session.game.entities["crate"])
        XCTAssertLessThan(free.velocity.y, 0)
        try send(#"{"op":"step","ticks":1}"#)
        XCTAssertLessThan(try XCTUnwrap(session.game.entities["crate"]).position.y, free.position.y)
        XCTAssertEqual(session.game.presentedEntity("crate")?.position, session.game.worldEntity("crate")?.position)
    }

    func testPerTickKeysAndRefusals() throws {
        try stage()
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":30,"ragdoll":"crate"}"#, error: "crate has no ragdoll")
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":30,"bodies":["floor"]}"#, error: "not a dynamic body")
        try send(#"{"op":"bakeMotion","sequence":"nowhere","ticks":30}"#, error: "nowhere")
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":0}"#, error: "ticks must be")
        XCTAssertNotNil(session.game.entities["crate"]?.body, "A refused bake changes nothing")
        let baked = try send(#"{"op":"bakeMotion","sequence":"take","at":10,"ticks":30,"fit":{"mode":"tick"}}"#)
        XCTAssertEqual(try baked.at("/tracks/0/keys/1")?.number, 31)
        XCTAssertEqual(session.game.cutscenes["take"]?.tracks?.first?.channels[1].keys.first?.tick, 10)
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":30}"#, error: "Nothing to bake")
    }

    /// A wheel driven round a hinge for several turns bakes with its joint:
    /// the yaw keys run on past a turn instead of jumping back, the keys
    /// replay the simulated orientation, and the joint goes with the release.
    func testSpinningJointHeldBodyBakesWithContinuousKeys() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"wheel","mesh":"cube","body":"dynamic","mass":3,"position":[0,1,0],"scale":[1,0.1,0.2]}"#)
        try send(#"{"op":"bodyJoint","name":"axle","kind":"hinge","a":"wheel","anchor":[0,1,0],"axis":[0,1,0],"angular":{"twist":{"motor":{"velocity":6,"maxForce":400}}}}"#)
        try send(#"{"op":"cutscene","name":"take","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,1.5,6]}]}}"#)
        let live = try session.game.fork()
        var truth: [Int: [Double]] = [:]
        for k in 0...300 {
            if k % 50 == 0 { let e = live.entities["wheel"]!; truth[k] = [Double(e.yaw), Double(e.pitch ?? 0), Double(e.roll ?? 0)] }
            live.step()
        }
        let baked = try send(#"{"op":"bakeMotion","sequence":"take","ticks":300,"bodies":["wheel"]}"#)
        XCTAssertEqual(try baked.at("/removedJoints"), .array([.string("axle")]))
        try send(#"{"op":"inspect","path":"/bodyJoints/axle"}"#, error: "axle")
        let yaw = try XCTUnwrap(session.game.cutscenes["take"]?.tracks?.first { $0.path == "rotation" }?.channels[0].keys)
        for (a, b) in zip(yaw, yaw.dropFirst()) { XCTAssertLessThan(abs(b.value - a.value), .pi, "Keys run on without a jump at \(b.tick)") }
        XCTAssertGreaterThan(abs(yaw.last!.value - yaw.first!.value), 4 * .pi, "Several turns show as several turns")
        for (k, angles) in truth {
            let keyed = try sample("rotation", k, target: "entity:wheel")
            XCTAssertLessThan(turn(between: keyed, angles), 0.002, "tick \(k)")
        }

        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"a","mesh":"cube","body":"dynamic","mass":1,"position":[0,1,0]}"#)
        try send(#"{"op":"put","name":"b","mesh":"cube","body":"dynamic","mass":1,"position":[2,1,0]}"#)
        try send(#"{"op":"bodyJoint","name":"link","kind":"ball","a":"a","b":"b","anchor":[1,1,0]}"#)
        try send(#"{"op":"cutscene","name":"take","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,1.5,6]}]}}"#)
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":30,"bodies":["a"]}"#, error: "bake b too")
        let both = try send(#"{"op":"bakeMotion","sequence":"take","ticks":30}"#)
        XCTAssertEqual(try both.at("/removedJoints"), .array([.string("link")]))
    }
}
