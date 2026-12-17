import Foundation
import Meridian
@testable import MeridianAgent
import XCTest

/// A rejected entity names the setting that is wrong and what would be
/// accepted, so an agent can fix the request without guessing.
final class EntityErrorTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func withSession(_ body: (AgentSession) throws -> Void) throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try body(AgentSession(workspace: workspace))
    }

    @discardableResult
    private func send(_ json: String, to session: AgentSession, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let reply = try session.execute(Data(json.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(400), as: UTF8.self), file: file, line: line)
        return reply.response
    }

    private func message(_ json: String, from session: AgentSession) throws -> String? {
        let reply = try session.execute(Data(json.utf8))
        guard !reply.ok else { return nil }
        let object = try JSONSerialization.jsonObject(with: reply.response) as? [String: Any]
        return (object?["error"] as? [String: Any])?["message"] as? String
    }

    /// The skinned mannequin of the animation presets, with two clips.
    private func putMannequin(in session: AgentSession) throws {
        let script = try String(contentsOf: Self.root.appendingPathComponent("Examples/Animation/RagdollFall.jsonl"), encoding: .utf8)
        for line in script.split(separator: "\n") where
            [#""op":"skeleton""#, #""op":"shape""#, #""op":"bind""#].contains(where: line.contains) {
            try send(String(line), to: session)
        }
        try send(#"{"op":"generateClip","model":"mannequin","name":"Walk","recipe":{"kind":"walk","speed":1.3}}"#, to: session)
        try send(#"{"op":"generateClip","model":"mannequin","name":"Idle","recipe":{"kind":"idle","seed":5}}"#, to: session)
    }

    func testEveryRejectedCaseSaysWhatIsWrongAndWhatWouldWork() throws {
        try withSession { session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try putMannequin(in: session)
            for line in [
                #"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[60,1,60]}"#,
                #"{"op":"put","name":"Walker","mesh":"mannequin"}"#,
                #"{"op":"put","name":"Rig","position":[3,0,0]}"#,
                #"{"op":"put","name":"Walker2","mesh":"mannequin","parent":"Rig"}"#,
                #"{"op":"put","name":"Ball","mesh":"sphere","body":"dynamic","position":[5,1,0]}"#,
                #"{"op":"put","name":"Cart","position":[8,0,0]}"#,
                #"{"op":"put","name":"CartBed","solid":true,"parent":"Cart","position":[0,0.5,0]}"#,
                #"{"op":"put","name":"Courier","mesh":"mannequin","position":[-5,0,0]}"#,
                #"{"op":"ragdoll","entity":"Courier","preset":"humanoid","mass":60,"weight":0}"#,
                #"{"op":"step","ticks":1}"#,
                #"{"op":"put","name":"Post","position":[-8,0,0]}"#,
                #"{"op":"put","name":"Sensor","body":"trigger","scale":[2,2,2],"position":[0,1,10]}"#,
            ] { try send(line, to: session) }

            // Each request, then words its error must contain.
            let cases: [(String, [String])] = [
                (#"{"op":"put","name":"Hull","body":"dynamic","displacement":0.5,"buoyancy":2}"#,
                 ["Entity Hull:", "displacement and buoyancy", "set one"]),
                (#"{"op":"put","name":"Post","solid":true,"friction":0.4,"twoSided":true}"#,
                 ["friction, twoSided need a body", "kinematic"]),
                (#"{"op":"put","name":"Hull","body":"dynamic","waveDamping":0.5}"#,
                 ["waveDamping needs a displacement above 0"]),
                (#"{"op":"put","name":"Pool","basin":{"columns":8,"rows":8,"cellSize":0.125,"level":0.5},"liquid":{"size":[1,1,1],"spacing":0.05}}"#,
                 ["has both liquid and basin", "second entity"]),
                (#"{"op":"put","name":"Pool","basin":{"columns":1000,"rows":1000,"cellSize":0.125,"level":0.5}}"#,
                 ["1000 columns by 1000 rows", "2...512", "cellSize"]),
                (#"{"op":"avatar","entity":"Walker","idle":"Idle","walk":"Stroll"}"#,
                 ["walk clip Stroll", "Idle, Walk"]),
                (#"{"op":"avatar","entity":"Walker","idle":"Idle","walk":"Walk","leftFoot":"LeftFoot"}"#,
                 ["leftFoot LeftFoot is not a joint", "mixamorig:LeftFoot"]),
                (#"{"op":"avatar","entity":"Walker2","idle":"Idle","walk":"Walk"}"#,
                 ["Entity Walker2:", "has parent Rig"]),
                (#"{"op":"navigate","name":"Ball","to":[6,0,0]}"#,
                 ["has a dynamic body", "impulse"]),
                (#"{"op":"navigate","name":"Cart","to":[9,0,0]}"#,
                 ["has CartBed", "solid", "visual-only"]),
                (#"{"op":"impulse","name":"Courier.mixamorig:Spine1","impulse":[0,0,-30]}"#,
                 ["ragdoll Courier", "weight is 0", #""weight":1"#]),
                (#"{"op":"impulse","name":"Post","impulse":[0,0,-30]}"#,
                 ["has no body", "body dynamic"]),
                (#"{"op":"put","name":"Child","body":"dynamic","parent":"Rig"}"#,
                 ["dynamic body with parent Rig", "root"]),
                (#"{"op":"put","name":"Rock","body":"dynamic","mass":0}"#,
                 ["mass is 0", "0.001...1e6 kg"]),
                (#"{"op":"put","name":"Flat","scale":[1,0,1]}"#,
                 ["scale y", "0.000001...1e9"]),
                (#"{"op":"put","name":"Speaker","audio":{"clip":"Hum","referenceDistance":5,"maxDistance":2}}"#,
                 ["audio maxDistance 2.0 m", "greater than referenceDistance 5.0 m"]),
                (#"{"op":"mission","title":"Go","steps":[{"target":"Nowhere","title":"Reach it"}]}"#,
                 ["no entity named Nowhere"]),
                (#"{"op":"trigger","name":"Sensor","binding":{"enter":{"slide":{"target":"Ghost","to":[0,1,0],"duration":30}}}}"#,
                 ["Entity Ghost:", "does not exist", "kinematic body"]),
                (#"{"op":"trigger","name":"Sensor","binding":{"enter":{"show":"Ghost"}}}"#,
                 ["Entity Ghost:", "cannot show it"]),
                (#"{"op":"cutscene","name":"T","timeline":{"duration":60,"cameras":[],"shots":[{"name":"w","start":0,"end":60,"camera":"Wide cam"}]}}"#,
                 ["Cutscene T:", "cameras needs at least one key", "tick 0"]),
            ]
            var seen: [String: String] = [:]
            for (request, words) in cases {
                guard let text = try message(request, from: session) else { XCTFail("accepted: \(request)"); continue }
                for word in words { XCTAssertTrue(text.contains(word), "\(request)\n  gave: \(text)\n  missing: \(word)") }
                XCTAssertFalse(text.contains("has settings the scene cannot hold"), text)
                XCTAssertFalse(text.contains("The scene data is invalid"), text)
                XCTAssertFalse(text.contains("—"), text)
                if let earlier = seen[text] { XCTFail("\(request) and \(earlier) give the same message: \(text)") }
                seen[text] = request
            }
        }
    }

    func testTheEngineGivesTheReasonToo() throws {
        let game = Game(seed: 1, terrain: false)
        try game.upsert(Entity(id: "Goal", position: .zero))
        XCTAssertThrowsError(try game.setMission(title: "Go", steps: [MissionStep(target: "Nowhere", title: "Reach it")])) { error in
            XCTAssertEqual(error as? SceneError, .invalidEntity("Nowhere"))
            XCTAssertEqual(String(describing: error), "Entity Nowhere: does not exist, but mission steps[0] names it as its target")
        }
        var trigger = Entity(id: "Sensor", position: .zero)
        trigger.body = Body(kind: .trigger)
        try game.upsert(trigger)
        let slide = TriggerBinding(enter: TriggerAction(slide: Slide(target: "Ghost", to: .zero, duration: 30)))
        XCTAssertThrowsError(try game.setTrigger(slide, on: "Sensor")) { error in
            XCTAssertTrue(String(describing: error).hasPrefix("Entity Ghost: does not exist, so a slide cannot move it"), "\(error)")
        }
    }

    func testEqualityIgnoresTheReason() {
        XCTAssertEqual(SceneError.invalidEntity("a", reason: "mass is 0"), .invalidEntity("a"))
        XCTAssertNotEqual(SceneError.invalidEntity("a", reason: "x"), .invalidEntity("b", reason: "x"))
        XCTAssertEqual(SceneError.invalidSnapshot(reason: "Cutscene T: duration"), .invalidSnapshot)
        XCTAssertEqual(SceneError.invalidEntity("a").description, "Entity a has settings the scene cannot hold")
        XCTAssertEqual(SceneError.invalidEntity("a", reason: "mass is 0").description, "Entity a: mass is 0")
        XCTAssertEqual(SceneError.invalidSnapshot.description, "The scene data is invalid")
        XCTAssertEqual(SceneError.invalidSnapshot(reason: "Cutscene T: x").description, "Cutscene T: x")
    }

    func testANewBodyOnTheSphereMeshRollsAsASphere() throws {
        try withSession { session in
            try send(#"{"op":"reset","terrain":false}"#, to: session)
            try send(#"{"op":"put","name":"Floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#, to: session)
            try send(#"{"op":"put","name":"Ball","mesh":"sphere","body":"dynamic","position":[0,1,0],"scale":[0.4,0.4,0.4]}"#, to: session)
            try send(#"{"op":"put","name":"Crate","mesh":"sphere","body":"dynamic","collider":"box","position":[3,1,0],"scale":[0.4,0.4,0.4]}"#, to: session)
            try send(#"{"op":"put","name":"Bead","mesh":"sphere","position":[-3,1,0],"scale":[0.4,0.4,0.4]}"#, to: session)
            try send(#"{"op":"put","name":"Bead","body":"kinematic"}"#, to: session)
            try send(#"{"op":"put","name":"Block","body":"dynamic","position":[6,1,0]}"#, to: session)
            XCTAssertEqual(session.game.entities["Ball"]?.body?.shape, .sphere)
            XCTAssertEqual(session.game.entities["Crate"]?.body?.shape, .box)
            XCTAssertEqual(session.game.entities["Bead"]?.body?.shape, .sphere)
            XCTAssertNil(session.game.entities["Block"]?.body?.shape)
            // An existing body keeps its collider when it is edited.
            try send(#"{"op":"put","name":"Crate","mass":2}"#, to: session)
            XCTAssertEqual(session.game.entities["Crate"]?.body?.shape, .box)
            try send(#"{"op":"step","ticks":180}"#, to: session)
            XCTAssertEqual(try XCTUnwrap(session.game.entities["Ball"]?.position.y), 0.2, accuracy: 0.01)
        }
    }
}
