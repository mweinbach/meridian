import XCTest
import Meridian
@testable import MeridianAgent

final class PoseCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let courier = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.courier, to: workspace.appendingPathComponent("Courier.gltf"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, ok: Bool = true) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    private func scene() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,1.5,4]}]}}"#)
    }

    func testCharacterControlsValidateMatchAndRoundTripThroughPoseStack() throws {
        try scene()
        let actor = #""entity":"hero","sequence":"shot""#
        let arm = #"["mixamorig:RightArm","mixamorig:RightForeArm","mixamorig:RightHand"]"#
        try send(#"{"op":"controlRig",\#(actor),"action":"setup","groups":[{"part":"rightArm","joints":["noJoint"]}]}"#, ok: false)
        try send(#"{"op":"controlRig",\#(actor),"action":"setup","groups":[{"part":"rightArm","joints":\#(arm),"visble":true}]}"#, ok: false)
        try send(#"{"op":"controlRig",\#(actor),"action":"setup","groups":[{"part":"rightArm","joints":\#(arm)}]}"#)
        let ik = try send(#"{"op":"controlKey",\#(actor),"part":"rightArm","mode":"ik","tick":12}"#)
        XCTAssertNotNil(try ik.at("/result/goal/pole"))
        try send(#"{"op":"controlKey",\#(actor),"part":"rightArm","mode":"ik","tick":18,"pole":[1,0,1],"target":[0.4,1.2,0.15]}"#)
        let state = try send(#"{"op":"controlRig",\#(actor),"tick":18}"#)
        XCTAssertEqual(try state.at("/result/groups/0/mode"), .string("ik"))
        let stack = try send(#"{"op":"poseStack",\#(actor)}"#)
        let payload = try XCTUnwrap(stack.at("/result"))
        let encoded = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        try send(#"{"op":"poseStack",\#(actor),"stack":\#(encoded)}"#)
        try send(#"{"op":"controlKey",\#(actor),"part":"rightArm","mode":"fk","tick":19}"#)
        try send(#"{"op":"controlKey",\#(actor),"part":"rightArm","mode":"fk","tick":20,"joint":"mixamorig:RightForeArm","rotation":[0,0.5,0]}"#)
        try send(#"{"op":"controlKey",\#(actor),"part":"rightArm","mode":"ik","tick":61}"#, ok: false)
        try send(#"{"op":"removeControlKey",\#(actor),"part":"rightArm","tick":20}"#)
        try send(#"{"op":"removeControlKey",\#(actor),"part":"rightArm","tick":19}"#)
        XCTAssertEqual(try send(#"{"op":"poseStack",\#(actor)}"#).at("/result"), payload)
        try send(#"{"op":"controlRig",\#(actor),"action":"remove"}"#)
        let cleared = try send(#"{"op":"poseStack",\#(actor)}"#)
        XCTAssertNil(try? cleared.at("/result/controlRig"))
    }

    private let bend = #"{"model":"courier","duration":60,"joints":[{"joint":"mixamorig:RightForeArm","rotation":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":0,"interpolation":"linear"}]},{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":1.2,"interpolation":"linear"}]},{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":0,"interpolation":"linear"}]}]}]}"#

    func testClipKeysQueriesAndTools() throws {
        try scene()
        let names = try send(#"{"op":"joints","model":"courier"}"#)
        guard case .array(let list) = try names.at("/result/joints") else { return XCTFail("No joints") }
        XCTAssertTrue(list.contains(.string("mixamorig:RightHand")))

        try send(#"{"op":"poseClip","name":"Bend","clip":\#(bend)}"#)
        XCTAssertEqual(try send(#"{"op":"poseClip","name":"Bend"}"#).at("/result/duration")?.number, 60)
        try send(#"{"op":"poseClip","name":"Bad","clip":{"model":"courier","duration":60,"joints":[{"joint":"mixamorig:RightForeArm","rotaton":[]}]}}"#, ok: false)
        try send(#"{"op":"poseClip","name":"Bad","clip":{"model":"courier","duration":60,"joints":[{"joint":"Nope","rotation":[{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0}]}]}]}}"#, ok: false)
        try send(#"{"op":"put","name":"hero","animation":"Bend"}"#)

        try send(#"{"op":"jointKey","clip":"Bend","joint":"mixamorig:Head","tick":30,"rotation":[0.4,0,0]}"#)
        let clip = try send(#"{"op":"poseClip","name":"Bend"}"#)
        XCTAssertEqual(try clip.at("/result/joints/1/joint"), .string("mixamorig:Head"))
        try send(#"{"op":"jointKey","clip":"Bend","joint":"mixamorig:Head","tick":30,"delete":true}"#)
        guard case .array(let joints) = try send(#"{"op":"poseClip","name":"Bend"}"#).at("/result/joints") else { return XCTFail() }
        XCTAssertEqual(joints.count, 1)

        let pose = try send(#"{"op":"capturePose","entity":"hero","tick":30,"mirror":true,"into":"sequence:shot","at":10}"#)
        XCTAssertNotNil(try? pose.at("/result/mixamorig:LeftForeArm"))
        XCTAssertNotNil(try? send(#"{"op":"poseStack","entity":"hero","sequence":"shot"}"#).at("/result/joints/0/rotation"))
        let info = try send(#"{"op":"joints","entity":"hero","sequence":"shot","tick":10}"#)
        guard case .array(let posed) = try info.at("/result") else { return XCTFail("No pose") }
        XCTAssertTrue(posed.contains { (try? $0.at("/name")) == .string("mixamorig:LeftForeArm") && (try? $0.at("/world/translation")) != nil })

        try send(#"{"op":"poseStack","entity":"hero","stack":{"constraints":[{"kind":"chain","joint":"mixamorig:RightHand","root":"mixamorig:Spine1","target":{"offset":[0.3,1.3,0.4]}}]}}"#)
        try send(#"{"op":"poseStack","entity":"hero","stack":{"constraints":[{"kind":"chain","target":{"ofset":[0,0,0]}}]}}"#, ok: false)
        let baked = try send(#"{"op":"bakePose","entity":"hero","from":0,"to":20,"tolerance":{"rotation":0.01}}"#)
        guard case .array(let bakedJoints) = try baked.at("/result/joints") else { return XCTFail("Nothing baked") }
        XCTAssertEqual(bakedJoints.first, .string("mixamorig:Spine1"))
        let solved = try send(#"{"op":"poseStack","entity":"hero"}"#)
        XCTAssertEqual(try solved.at("/result/constraints/0/kind"), .string("chain"))
        XCTAssertEqual(try solved.at("/result/bake/joints/0/joint"), bakedJoints.first)

        let converted = try send(#"{"op":"convertClip","model":"courier","clip":"Wave","name":"WaveEdit","tolerance":{"rotation":0.005}}"#)
        XCTAssertGreaterThan(try XCTUnwrap(converted.at("/result/keys")?.number), 0)
        try send(#"{"op":"mirrorClip","clip":"Bend","name":"BendLeft"}"#)
        let edited = try send(#"{"op":"editClip","clip":"BendLeft","name":"Short","trimFrom":10,"trimTo":40,"retime":2,"loopMatch":6}"#)
        XCTAssertEqual(try edited.at("/result/duration")?.number, 60)
        let export = try send(#"{"op":"exportAnimatedModel","model":"courier","path":"out/courier.glb"}"#)
        XCTAssertEqual(try export.at("/result/path"), .string("out/courier.glb"))
        let glb = try Data(contentsOf: workspace.appendingPathComponent("out/courier.glb"))
        let model = try Model(data: glb, baseURL: workspace)
        XCTAssertTrue(["Bend", "BendLeft", "Short", "WaveEdit"].allSatisfy(model.animations.contains))

        // Saved scenes keep the library.
        try send(#"{"op":"save","path":"pose.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"pose.scene.json"}"#)
        XCTAssertEqual(try send(#"{"op":"poseClip","name":"Short"}"#).at("/result/duration")?.number, 60)
    }

    func testRiggedArmLoopDefaultsAndStripBoundariesWithoutRender() throws {
        let script = Self.courier.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RiggedArm.jsonl")
        let lines = try String(contentsOf: script, encoding: .utf8).split(separator: "\n")
        for line in lines {
            if line.contains(#""op":"render""#) { break }
            try send(String(line))
        }
        let first = String(try XCTUnwrap(lines.first { $0.contains(#""id":"tip0""#) }))
        let last = String(try XCTUnwrap(lines.first { $0.contains(#""id":"tip80""#) }))
        try send(first.replacingOccurrences(of: "\"tick\":0", with: "\"tick\":19"))
        try send(first.replacingOccurrences(of: "\"tick\":0", with: "\"tick\":81"))
        let source = String(try XCTUnwrap(lines.first { $0.contains(#""op":"poseClip""#) }))
        try send(source.replacingOccurrences(of: ",\"loop\":false", with: ""))
        // With only the layer's explicit false, the final source key still holds.
        try send(last)
        // A start-only layer with both flags missing must still wrap on either side.
        try send(#"{"op":"poseStack","entity":"Arm","sequence":"Flex","stack":{"layers":[{"clip":"Curl","start":20}]}}"#)
        try send(first, ok: false)
        try send(last, ok: false)
    }

    func testTakeAndStripCommandsAreScopedToOneShot() throws {
        try scene()
        try send(#"{"op":"poseStack","entity":"hero","sequence":"shot","stack":{"layers":[{"clip":"Wave","inTick":2,"outTick":22}]}}"#)
        try send(#"{"op":"bakePose","entity":"hero","sequence":"shot","name":"Grip","from":3,"to":15,"joints":["mixamorig:RightHand"]}"#)
        try send(#"{"op":"bakePose","entity":"hero","sequence":"shot","name":"Lift","from":9,"to":20,"joints":["mixamorig:LeftHand"]}"#)
        try send(#"{"op":"bakePose","entity":"hero","sequence":"shot","name":"Overlap","from":15,"to":20,"joints":["mixamorig:RightHand"]}"#, ok: false)
        try send(#"{"op":"jointKey","entity":"hero","sequence":"shot","take":"Grip","joint":"mixamorig:LeftHand","tick":10,"rotation":[0.4,0,0]}"#, ok: false)
        try send(#"{"op":"jointKey","entity":"hero","sequence":"shot","take":"Grip","joint":"mixamorig:RightHand","tick":10.5,"rotation":[0.4,0,0]}"#)
        let grip = try send(#"{"op":"poseTake","entity":"hero","sequence":"shot","name":"Grip"}"#)
        XCTAssertEqual(try grip.at("/result/joints/0/joint"), .string("mixamorig:RightHand"))
        try send(#"{"op":"poseTake","entity":"hero","sequence":"shot","name":"Lift","muted":true}"#)
        try send(#"{"op":"bakePose","entity":"hero","sequence":"shot","name":"Grip","replace":true}"#)
        try send(#"{"op":"removePoseBake","entity":"hero","sequence":"shot"}"#, ok: false)
        try send(#"{"op":"removePoseBake","entity":"hero","sequence":"shot","name":"Grip"}"#)
        let split = try send(#"{"op":"editPoseStrip","entity":"hero","sequence":"shot","index":0,"action":"split","tick":12}"#)
        XCTAssertEqual(try split.at("/result/1/start")?.number, 2)
        try send(#"{"op":"editPoseStrip","entity":"hero","sequence":"shot","index":0,"action":"blend","lane":1,"ticks":6}"#)
        try send(#"{"op":"editPoseStrip","entity":"hero","sequence":"shot","index":1,"action":"reuse","lane":0,"tick":32}"#)
        try send(#"{"op":"editPoseStrip","entity":"hero","sequence":"shot","index":0,"action":"trim","tick":33,"through":41}"#)
        let query = #"{"op":"poseStack","entity":"hero","sequence":"shot"}"#
        let saved = try send(query)
        XCTAssertEqual(try saved.at("/result/layers/0/inTick")?.number, 33)
        XCTAssertEqual(try saved.at("/result/layers/2/blendIn")?.number, 6)
        XCTAssertEqual(try saved.at("/result/bakes/0/name"), .string("Lift"))
        XCTAssertEqual(try saved.at("/result/bakes/0/muted"), .bool(true))
        try send(#"{"op":"editPoseStrip","entity":"hero","sequence":"shot","index":2,"action":"reuse","tick":59}"#, ok: false)
        XCTAssertEqual(try send(query).at("/result"), try saved.at("/result"))
        try send(#"{"op":"poseStack","entity":"hero","stack":{"bakes":[{"name":"X","from":1,"to":3,"joints":[],"mutedd":true}]}}"#, ok: false)
    }

    func testPoseStripRoundTripAndValidation() throws {
        try scene()
        try send(#"{"op":"poseClip","name":"Bend","clip":\#(bend)}"#)
        let set = #"{"op":"poseStack","entity":"hero","sequence":"shot","stack":{"layers":[{"clip":"Bend","inTick":10,"outTick":50,"trimFrom":5.5,"trimTo":42,"blendIn":5,"blendOut":10,"loop":false,"muted":false}]}}"#
        try send(set)
        let query = #"{"op":"poseStack","entity":"hero","sequence":"shot"}"#
        let prior = try send(query).at("/result/layers")
        try send(set.replacingOccurrences(of: "\"outTick\":50", with: "\"outTick\":61"), ok: false)
        try send(set.replacingOccurrences(of: "\"trimTo\":42", with: "\"trimTo\":80"), ok: false)
        try send(set.replacingOccurrences(of: "\"blendIn\":5", with: "\"blendIn\":35"), ok: false)
        try send(set.replacingOccurrences(of: "\"muted\"", with: "\"muteed\""), ok: false)
        try send(#"{"op":"save","path":"strips.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"strips.scene.json"}"#)
        let reply = try send(query)
        XCTAssertEqual(try reply.at("/result/layers"), prior)
        XCTAssertEqual(try reply.at("/result/layers/0/loop"), .bool(false))
        XCTAssertEqual(try reply.at("/result/layers/0/trimFrom")?.number, 5.5)
        XCTAssertEqual(try reply.at("/result/layers/0/outTick")?.number, 50)
    }

    func testRiggedArmRangeBakeKeepsFlexBeforeAndAfterAndSurvivesReload() throws {
        let example = Self.courier.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RiggedArm.jsonl")
        let lines = try String(contentsOf: example, encoding: .utf8).split(separator: "\n")
        // Stop before the skinning checks and render. Replace the Curl layer with IK.
        for line in lines.prefix(16) { try send(String(line)) }
        let bakeExample = example.deletingLastPathComponent().appendingPathComponent("RiggedArmBake.jsonl")
        let commands = try String(contentsOf: bakeExample, encoding: .utf8).split(separator: "\n")
        let setup = try XCTUnwrap(commands.first)
        try send(String(setup))
        func pose(_ tick: Int) throws -> JSON {
            try XCTUnwrap(send(#"{"op":"joints","entity":"Arm","sequence":"Flex","tick":\#(tick)}"#).at("/result"))
        }
        let ticks = [0, 9, 10, 30, 50, 51, 90, 120]
        let before = try ticks.map(pose)
        let results = try commands.dropFirst().map { try send(String($0)).at("/result") }
        guard results.count == 7 else { return XCTFail("Expected three captures, a bake and three more captures") }
        XCTAssertEqual(results[0], results[4])
        XCTAssertEqual(results[2], results[6])
        let stack = try send(#"{"op":"poseStack","entity":"Arm","sequence":"Flex"}"#)
        XCTAssertEqual(try stack.at("/result/bake/from")?.number, 10)
        XCTAssertEqual(try stack.at("/result/bake/to")?.number, 50)
        XCTAssertEqual(try stack.at("/result/constraints/0/kind"), .string("chain"))

        func check() throws {
            for (tick, expected) in zip(ticks, before) {
                let result = try pose(tick)
                if !(10...50).contains(tick) { XCTAssertEqual(result, expected, "outside at \(tick)") }
                for axis in 0..<3 {
                    let path = "/2/world/translation/\(axis)"
                    XCTAssertEqual(try XCTUnwrap(result.at(path)?.number), try XCTUnwrap(expected.at(path)?.number),
                                   accuracy: 0.001, "tip at \(tick)")
                }
            }
        }
        try check()
        try send(#"{"op":"save","path":"flex.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"flex.scene.json"}"#)
        try check()
        try send(#"{"op":"jointKey","entity":"Arm","sequence":"Flex","joint":"forearm","tick":30,"rotation":[0,0,0]}"#)
        XCTAssertNotEqual(try pose(30), before[3])
        XCTAssertEqual(try pose(90), before[6])
        try send(#"{"op":"removePoseBake","entity":"Arm","sequence":"Flex"}"#)
        XCTAssertEqual(try pose(30), before[3])
        let live = try send(#"{"op":"poseStack","entity":"Arm","sequence":"Flex"}"#)
        XCTAssertNil(try? live.at("/result/bake"))
        XCTAssertNil(try? live.at("/result/joints"))
    }

    func testSchemasDescribeNestedPoseObjects() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        for name in Catalog.poseCommands.keys { XCTAssertNoThrow(try fields(name), name) }
        let clip = try fields("poseClip")
        XCTAssertNotNil(try? clip.at("/clip/properties/joints/items/properties/rotation/items/properties/keys"))
        let stack = try fields("poseStack")
        for name in ["inTick", "outTick", "blendIn", "blendOut"] {
            XCTAssertEqual(try stack.at("/stack/properties/layers/items/properties/\(name)/type"), .string("integer"))
        }
        XCTAssertEqual(try stack.at("/stack/properties/layers/items/properties/trimTo/type"), .string("number"))
        XCTAssertEqual(try stack.at("/stack/properties/layers/items/properties/muted/type"), .string("boolean"))
        XCTAssertEqual(try stack.at("/stack/properties/bake/properties/from/type"), .string("integer"))
        XCTAssertNotNil(try? stack.at("/stack/properties/bake/properties/joints/items/properties/rotation/items/properties/keys"))
        XCTAssertEqual(try stack.at("/stack/properties/constraints/items/properties/kind/enum"),
                       .array(PoseConstraintKind.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try stack.at("/stack/properties/constraints/items/properties/target/properties/offset/type"), .string("array"))
        XCTAssertEqual(try fields("capturePose").at("/mirror/type"), .string("boolean"))
    }
}
