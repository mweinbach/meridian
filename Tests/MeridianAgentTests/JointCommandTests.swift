import XCTest
import Meridian
@testable import MeridianAgent

final class JointCommandTests: XCTestCase {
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

    func testJointIsMadeChangedMeasuredAndRemoved() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"door","body":"dynamic","mass":8,"position":[0.5,1,0],"scale":[1,2,0.1]}"#)
        let made = try send(#"{"op":"bodyJoint","name":"hinge","kind":"hinge","a":"door","anchor":[0,1,0],"axis":[0,1,0],"angular":{"twist":{"limit":{"lower":-1.2,"upper":1.2},"motor":{"velocity":1.5,"maxForce":40}}}}"#)
        XCTAssertEqual(try made.at("/joint/angular/twist/motion"), .string("limited"))
        XCTAssertEqual(try made.at("/joint/frameB/position/1")?.number, 1)
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/bodyJoints/hinge/kind"}"#), .string("hinge"))

        // The motor swings the door to its stop and holds it there.
        try send(#"{"op":"step","ticks":120}"#)
        let report = try send(#"{"op":"jointReport"}"#)
        XCTAssertEqual(try XCTUnwrap(report.at("/joints/hinge/axes/3/value")?.number), 1.2, accuracy: 0.01)
        XCTAssertEqual(try report.at("/joints/hinge/axes/3/stop"), .string("upper"))
        XCTAssertLessThan(try XCTUnwrap(report.at("/error")?.number), 0.001)
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/jointStates/hinge/axes/3/name"}"#), .string("twist"))

        // Without kind the fields given change the joint in place; null clears.
        let reversed = try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"motor":{"velocity":-1.5,"maxForce":40}}},"breakTorque":900}"#)
        XCTAssertEqual(try reversed.at("/joint/angular/twist/limit/upper")?.number, 1.2)
        XCTAssertEqual(try reversed.at("/joint/breakTorque")?.number, 900)
        try send(#"{"op":"step","ticks":120}"#)
        XCTAssertEqual(try XCTUnwrap(send(#"{"op":"jointReport","name":"hinge"}"#).at("/joints/hinge/axes/3/value")?.number), -1.2, accuracy: 0.01)
        let freed = try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"limit":null,"motor":null,"friction":2}},"breakTorque":null}"#)
        XCTAssertEqual(try freed.at("/joint/angular/twist/motion"), .string("free"))
        XCTAssertNil(try freed.at("/joint/breakTorque"))
        XCTAssertEqual(try send(#"{"op":"bodyJoint","name":"hinge"}"#).at("/joint/angular/twist/friction")?.number, 2)

        // Mistakes say where they are.
        try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"limt":{"lower":0,"upper":1}}}}"#, error: "angular.twist: Unexpected field: limt")
        try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"limit":{"lower":0}}}}"#, error: "angular.twist.limit: Missing field: upper")
        try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"motor":{"velocity":"fast","maxForce":1}}}}"#, error: "angular.twist.motor.velocity has the wrong type")
        try send(#"{"op":"bodyJoint","name":"hinge","angular":{"twist":{"limit":{"lower":-4,"upper":4}}}}"#, error: "twist limit needs lower ≤ upper within")
        try send(#"{"op":"bodyJoint","name":"hinge","kind":"elastic","a":"door"}"#, error: "kind must be one of ball, hinge")
        try send(#"{"op":"bodyJoint","name":"latch","angular":{"twist":{"friction":1}}}"#, error: "give kind and a to make one")
        try send(#"{"op":"bodyJoint","name":"hinge","a":"door"}"#, error: "give kind as well")
        try send(#"{"op":"bodyJoint","name":"latch","kind":"fixed","a":"nobody","anchor":[0,0,0]}"#, error: "No collider named nobody")
        try send(#"{"op":"bodyJoint","name":"latch","kind":"fixed","a":"door","anchor":[0,0,0],"frameA":{}}"#, error: "not both")
        try send(#"{"op":"jointReport","name":"latch"}"#, error: "No six-axis joint or coupling named latch")
        XCTAssertEqual(try send(#"{"op":"remove","name":"door"}"#, error: "joint references door").at("/code"), .string("inUse"))

        try send(#"{"op":"bodyJoint","name":"hinge","remove":true}"#)
        XCTAssertEqual(try send(#"{"op":"bodyJoint","name":"hinge"}"#, error: "No joint named hinge").at("/code"), .string("notFound"))
        try send(#"{"op":"remove","name":"door"}"#)
    }

    func testCouplingGearsTwoJointsAndBreakingIsReported() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"physics","gravity":0}"#)
        for (name, x) in [("small", 0.0), ("large", 2.0)] {
            try send(#"{"op":"put","name":"\#(name)","body":"dynamic","mass":1,"position":[\#(x),1,0]}"#)
            try send(#"{"op":"bodyJoint","name":"\#(name)Axle","kind":"hinge","a":"\#(name)","anchor":[\#(x),1,0],"axis":[0,0,1]}"#)
        }
        try send(#"{"op":"bodyJoint","name":"smallAxle","angular":{"twist":{"motor":{"velocity":2,"maxForce":50}}}}"#)
        try send(#"{"op":"coupling","name":"mesh","a":"smallAxle","b":"largeAxle","ratio":3}"#)
        try send(#"{"op":"step","ticks":60}"#)
        let report = try send(#"{"op":"jointReport"}"#)
        let small = try XCTUnwrap(report.at("/joints/smallAxle/axes/3/rate")?.number)
        let large = try XCTUnwrap(report.at("/joints/largeAxle/axes/3/rate")?.number)
        XCTAssertEqual(small, 2, accuracy: 0.01)
        XCTAssertEqual(large, -small / 3, accuracy: 0.01)
        XCTAssertNotNil(try report.at("/couplings/mesh/load"))
        XCTAssertEqual(try send(#"{"op":"coupling","name":"mesh","ratio":-3}"#).at("/coupling/ratio")?.number, -3)
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/couplings/mesh/b"}"#), .string("largeAxle"))
        try send(#"{"op":"coupling","name":"mesh","axisA":"swingY"}"#, error: "swingY of smallAxle is locked")
        try send(#"{"op":"coupling","name":"cord","kind":"pulley","a":"smallAxle","b":"largeAxle"}"#, error: "a pulley needs a length")
        try send(#"{"op":"coupling","name":"cord","ratio":2}"#, error: "give the joints a and b")
        try send(#"{"op":"bodyJoint","name":"smallAxle","remove":true}"#, error: "used by coupling mesh")
        try send(#"{"op":"coupling","name":"mesh","remove":true}"#)

        // A weld that cannot carry its load breaks, and the step that broke it says so.
        try send(#"{"op":"physics","gravity":9.8}"#)
        try send(#"{"op":"put","name":"shelf","body":"dynamic","mass":20,"position":[5,2,0]}"#)
        try send(#"{"op":"bodyJoint","name":"weld","kind":"fixed","a":"shelf","anchor":[4.5,2,0],"breakForce":50}"#)
        let step = try send(#"{"op":"step","ticks":1}"#)
        XCTAssertEqual(try step.at("/brokenJoints"), .array([.string("weld")]))
        try send(#"{"op":"bodyJoint","name":"weld"}"#, error: "No joint named weld")
    }

    func testRagdollBalancePatchesHitsAndReportsSupport() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        let built = try send(#"{"op":"ragdoll","entity":"hero","preset":"humanoid","weight":1,"balance":{"riseTicks":80}}"#)
        XCTAssertEqual(try built.at("/ragdoll/balance/riseTicks"), .integer(80))
        try send(#"{"op":"ragdoll","entity":"hero","balance":{"fallSpeeed":1}}"#, error: "fallSpeeed")
        try send(#"{"op":"ragdoll","entity":"hero","balance":{"feet":["unknown"]}}"#, error: "foot")
        try send(#"{"op":"ragdoll","entity":"hero","hit":{"joint":"unknown","impulse":[10,0,0]}}"#, error: "hit")
        try send(#"{"op":"step","ticks":14}"#)
        let pushed = try send(#"{"op":"ragdoll","entity":"hero","balance":{"fallSpeed":1.4},"hit":{"joint":"mixamorig:Hips","impulse":[15,0,0]}}"#)
        XCTAssertEqual(try pushed.at("/ragdoll/balance/riseTicks"), .integer(80))
        XCTAssertEqual(try pushed.at("/ragdoll/hit/impulse/0")?.number, 15)
        try send(#"{"op":"step","ticks":1}"#)
        let state = try send(#"{"op":"ragdoll","entity":"hero"}"#)
        XCTAssertNil(try state.at("/ragdoll/hit"))
        XCTAssertEqual(try state.at("/state/balance/phase"), .string("staggering"))
        XCTAssertNotNil(try state.at("/state/balance/planted/0"))
        let off = try send(#"{"op":"ragdoll","entity":"hero","balance":null}"#)
        XCTAssertNil(try off.at("/ragdoll/balance"))
        XCTAssertNil(try off.at("/state/balance"))
    }

    func testRagdollIsBuiltDroppedKeyedAndRemoved() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        try send(#"{"op":"ragdoll","entity":"hero"}"#, error: "hero has no ragdoll; build one with preset")
        let preset = try send(#"{"op":"ragdollPreset","model":"courier","mass":60}"#)
        XCTAssertEqual(try preset.at("/bones/0/joint"), .string("mixamorig:Hips"))
        XCTAssertEqual(try preset.at("/mass")?.number, 60)

        let built = try send(#"{"op":"ragdoll","entity":"hero","preset":"humanoid","mass":60,"modes":{"mixamorig:Head":"limp"}}"#)
        XCTAssertEqual(try XCTUnwrap(built.at("/state/mass")?.number), 60, accuracy: 0.01)
        XCTAssertEqual(try built.at("/state/bones/0/simulated"), .bool(false))
        guard case .array(let bones) = try built.at("/ragdoll/bones") else { return XCTFail("No bones") }
        XCTAssertEqual(bones.count, 16)
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/ragdolls/hero/bones/1/link"}"#), .string("hero.mixamorig:Spine"))
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/bodyJoints/hero.mixamorig:Spine/kind"}"#), .string("coneTwist"))
        // The preset's arms and legs are capsules along the bone; a pelvis is a box, which writes no shape.
        XCTAssertEqual(try preset.at("/bones/4/shape"), .string("capsule"))
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/entities/hero.mixamorig:LeftUpLeg/body/shape"}"#), .string("capsule"))
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/entities/hero.mixamorig:LeftUpLeg/body/collider/axis"}"#), .string("x"))
        XCTAssertNil(session.game.entities["hero.mixamorig:Hips"]?.body?.shape)

        // Released limp, the character falls; the joints hold.
        let limp = try send(#"{"op":"ragdoll","entity":"hero","weight":1,"mode":"limp"}"#)
        XCTAssertEqual(try limp.at("/ragdoll/mode"), .string("limp"))
        try send(#"{"op":"step","ticks":150}"#)
        let fallen = try send(#"{"op":"ragdoll","entity":"hero"}"#)
        XCTAssertEqual(try fallen.at("/state/bones/0/simulated"), .bool(true))
        XCTAssertLessThan(try XCTUnwrap(fallen.at("/state/bones/0/position/1")?.number), 0.5)
        XCTAssertLessThan(try XCTUnwrap(send(#"{"op":"jointReport"}"#).at("/error")?.number), 0.01)

        // Keys on the world clock bring the weight back down to the clip.
        let tick = session.game.tick
        let keyed = try send(#"{"op":"ragdoll","entity":"hero","mode":"powered","weightKeys":{"keys":[{"tick":\#(tick),"value":1,"interpolation":"linear"},{"tick":\#(tick + 30),"value":0,"interpolation":"linear"}]}}"#)
        XCTAssertEqual(try keyed.at("/state/weight")?.number, 1)
        try send(#"{"op":"step","ticks":40}"#)
        let risen = try send(#"{"op":"ragdoll","entity":"hero"}"#)
        XCTAssertEqual(try risen.at("/state/weight")?.number, 0)
        XCTAssertEqual(try risen.at("/state/bones/0/simulated"), .bool(false))
        XCTAssertNil(try send(#"{"op":"ragdoll","entity":"hero","weightKeys":null}"#).at("/ragdoll/keys"))

        try send(#"{"op":"ragdoll","entity":"hero","weight":1.5}"#, error: "weight must be a number in 0.0...1.0")
        try send(#"{"op":"ragdoll","entity":"hero","modes":{"mixamorig:Tail":"limp"}}"#, error: "no bone on joint mixamorig:Tail")
        try send(#"{"op":"ragdoll","entity":"hero","mode":"floppy"}"#, error: "mode must be one of animated, powered, limp")
        try send(#"{"op":"ragdoll","entity":"hero","drive":{"frequency":4,"stifness":3}}"#, error: "drive: Unexpected field: stifness")
        try send(#"{"op":"ragdoll","entity":"hero","sequence":"nowhere","weightKeys":null}"#, error: "No sequence named nowhere")
        try send(#"{"op":"ragdoll","entity":"hero","mass":50}"#, error: "mass applies to a build")
        try send(#"{"op":"ragdoll","entity":"floor","preset":"humanoid"}"#, error: "no skinned model")
        try send(#"{"op":"ragdoll","entity":"hero","description":{"bones":[{"joint":"mixamorig:Hips","kind":"slider"}]}}"#, error: "takes a coneTwist, hinge, ball or fixed joint")
        try send(#"{"op":"bodyJoint","name":"hero.mixamorig:Spine","remove":true}"#, error: "belongs to ragdoll hero")
        try send(#"{"op":"remove","name":"hero"}"#, error: "references hero")

        // A description picks the bones; removing the ragdoll takes its bodies and joints along.
        let arm = try send(#"{"op":"ragdoll","entity":"hero","description":{"bones":[{"joint":"mixamorig:Spine1"},{"joint":"mixamorig:RightArm","shape":"capsule","twist":0.5,"swing":[1,1]},{"joint":"mixamorig:RightForeArm","kind":"hinge","bend":[0,0,1],"range":[0,2]}],"mass":20}}"#)
        guard case .array(let few) = try arm.at("/ragdoll/bones") else { return XCTFail("No bones") }
        XCTAssertEqual(few.count, 3)
        // A named capsule is one; a forearm that names nothing and ends the chain is a box; a named box stays one.
        XCTAssertEqual(session.game.entities["hero.mixamorig:RightArm"]?.body?.shape, .capsule)
        XCTAssertNil(session.game.entities["hero.mixamorig:RightForeArm"]?.body?.shape)
        try send(#"{"op":"ragdoll","entity":"hero","description":{"bones":[{"joint":"mixamorig:Spine1"},{"joint":"mixamorig:RightArm","twist":0.5,"swing":[1,1]},{"joint":"mixamorig:RightForeArm","shape":"box","kind":"hinge","bend":[0,0,1],"range":[0,2]},{"joint":"mixamorig:RightHand"}]}}"#)
        XCTAssertEqual(session.game.entities["hero.mixamorig:RightArm"]?.body?.shape, .capsule, "unnamed, with one described child")
        XCTAssertNil(session.game.entities["hero.mixamorig:RightForeArm"]?.body?.shape, "named a box")
        XCTAssertNil(session.game.entities["hero.mixamorig:Hips"])
        try send(#"{"op":"ragdoll","entity":"hero","remove":true}"#)
        XCTAssertTrue(session.game.ragdolls.isEmpty)
        XCTAssertTrue(session.game.bodyJoints.isEmpty)
        XCTAssertEqual(Set(session.game.entities.keys), ["floor", "hero"])
        try send(#"{"op":"remove","name":"hero"}"#)
    }

    func testBenchmarkMeasuresJointedScenesWithEitherSolver() throws {
        let block = try send(#"{"op":"physicsBenchmark","scene":"bridge","ticks":40}"#)
        let rows = try send(#"{"op":"physicsBenchmark","scene":"bridge","ticks":40,"joints":"rows"}"#)
        XCTAssertEqual(try block.at("/warm/0/bodies"), .integer(36))
        XCTAssertLessThan(try XCTUnwrap(block.at("/warm/0/drift")?.number), try XCTUnwrap(rows.at("/warm/0/drift")?.number))
        XCTAssertNotEqual(try block.at("/warm/0/checksum"), try rows.at("/warm/0/checksum"))
        try send(#"{"op":"physicsBenchmark","scene":"cart","ticks":10,"joints":"loose"}"#, error: "joints must be block or rows")
    }

    func testToolSchemasDescribeEveryNestedField() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        for name in Catalog.jointCommands.keys { XCTAssertNoThrow(try fields(name), name) }
        let joint = try fields("bodyJoint")
        XCTAssertEqual(try joint.at("/kind/enum"), .array(Joint.Kind.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try joint.at("/anchor/minItems"), .integer(3))
        XCTAssertEqual(try joint.at("/angular/properties/twist/properties/limit/required"), .array([.string("lower"), .string("upper")]))
        XCTAssertEqual(try joint.at("/angular/properties/twist/properties/motor/type"), .array([.string("object"), .string("null")]))
        XCTAssertEqual(try joint.at("/linear/properties/y/properties/spring/properties/frequency/minimum")?.number, 0.01)
        XCTAssertEqual(try joint.at("/drive/properties/target/maxItems"), .integer(4))
        XCTAssertEqual(try joint.at("/breakForce/type"), .array([.string("number"), .string("null")]))
        XCTAssertEqual(try fields("coupling").at("/axisA/enum"), .array(Joint.axisNames.map(JSON.string)))
        let ragdoll = try fields("ragdoll")
        XCTAssertEqual(try ragdoll.at("/balance/properties/riseTicks/minimum"), .integer(30))
        XCTAssertEqual(try ragdoll.at("/hit/properties/impulse/minItems"), .integer(3))
        XCTAssertEqual(try ragdoll.at("/description/properties/bones/items/properties/kind/enum/1"), .string("hinge"))
        XCTAssertEqual(try ragdoll.at("/weight/maximum")?.number, 1)
        XCTAssertNotNil(try ragdoll.at("/weightKeys/properties/keys"))
        XCTAssertEqual(try ragdoll.at("/modes/additionalProperties/enum/0"), .string("animated"))
        // Every nested field has a shape of its own, not the default string.
        for (name, schema) in Catalog.jointSchemas {
            for field in schema.fields.keys where field != "joint" {
                let shape = try XCTUnwrap(server.jointParameter(field, operation: name))
                XCTAssertTrue(shape["type"] != .string("string") || shape["enum"] != nil, "\(name).\(field)")
            }
        }
    }

    /// A worker stages joints, a coupling and a ragdoll in a draft; the merge
    /// brings them, and the bodies the ragdoll made, into the project scene.
    func testWorkerDraftsStageJointsCouplingsAndRagdolls() throws {
        try send(#"{"op":"createProject","path":"Yard"}"#)
        let models = workspace.appendingPathComponent("Yard/Models")
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.courier, to: models.appendingPathComponent("Courier.gltf"))
        try send(#"{"op":"planWork","tasks":[{"task":"gate","title":"Gate","scopes":["/entities/*","/bodyJoints/*","/couplings/*","/ragdolls/*","/assets/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"rigger","task":"gate"}"#)
        let commands = [
            #"{"op":"put","name":"left","body":"dynamic","position":[-1,1,0]}"#,
            #"{"op":"put","name":"right","body":"dynamic","position":[1,1,0]}"#,
            #"{"op":"bodyJoint","name":"leftPin","kind":"hinge","a":"left","anchor":[-1.5,1,0],"axis":[0,1,0],"angular":{"twist":{"limit":{"lower":0,"upper":1.5}}}}"#,
            #"{"op":"bodyJoint","name":"rightPin","kind":"hinge","a":"right","anchor":[1.5,1,0],"axis":[0,1,0]}"#,
            #"{"op":"coupling","name":"linkage","a":"leftPin","b":"rightPin","ratio":1}"#,
            #"{"op":"asset","kind":"model","name":"courier","path":"@models/Courier.gltf"}"#,
            #"{"op":"put","name":"guard","mesh":"courier","position":[0,0,3]}"#,
            #"{"op":"ragdoll","entity":"guard","preset":"humanoid","power":0.5}"#
        ].joined(separator: ",")
        try send(#"{"op":"stageWork","task":"gate","worker":"rigger","revision":1,"commands":[\#(commands)],"submit":true}"#)
        XCTAssertTrue(session.game.bodyJoints.isEmpty)
        try send(#"{"op":"mergeWork","task":"gate","revision":2}"#)
        let game = session.game
        XCTAssertEqual(game.bodyJoints["leftPin"]?.angular[0].limit?.upper, 1.5)
        XCTAssertEqual(game.couplings["linkage"]?.b, "rightPin")
        XCTAssertEqual(game.ragdolls["guard"]?.power, 0.5)
        XCTAssertEqual(game.ragdolls["guard"]?.bones.count, 16)
        XCTAssertNotNil(game.entities["guard.mixamorig:Hips"])
        XCTAssertNotNil(game.bodyJoints["guard.mixamorig:Head"])
        // Simulation stays out of a draft.
        try send(#"{"op":"planWork","tasks":[{"task":"run","title":"Run","scopes":["/entities/*"]}]}"#)
        try send(#"{"op":"claimWork","worker":"rigger","task":"run"}"#)
        try send(#"{"op":"stageWork","task":"run","worker":"rigger","revision":1,"commands":[{"op":"jointReport"}]}"#, error: "jointReport is unavailable in an authoring draft")
    }
}
