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
            for c in 0..<3 { XCTAssertEqual(remainder(r[c] - angles[c], 2 * .pi), 0, accuracy: 0.005, "tick \(k) channel \(c)") }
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

    func testPerTickKeysAndRefusals() throws {
        try stage()
        try send(#"{"op":"bakeMotion","sequence":"take","ticks":30,"release":false}"#, error: "release: true")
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
}
