import XCTest
import Meridian
@testable import MeridianAgent

final class RigCommandTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var session = try! AgentSession(workspace: workspace)
    private static let courier = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, ok: Bool = true) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    private func number(_ json: JSON, _ path: String) throws -> Double { try XCTUnwrap(json.at(path)?.number, path) }

    /// A 2 m tube along +Y, a three-joint rig along it and the tube bound as model `arm`.
    private func rig(weights: String = "heat") throws {
        try send(#"{"op":"reset","terrain":false}"#)
        let spine = (0...16).map { "[0,\(Double($0) / 8),0]" }.joined(separator: ",")
        try send(#"{"op":"shape","name":"tube","kind":"sweep","radius":0.2,"segments":12,"spine":[\#(spine)]}"#)
        try send(#"{"op":"skeleton","name":"rig","skeleton":{"joints":[{"name":"upper"},{"name":"lower","parent":"upper","position":[0,1,0]},{"name":"hand","parent":"lower","position":[0,1,0]}]}}"#)
        try send(#"{"op":"bind","name":"arm","shape":"tube","skeleton":"rig","weights":"\#(weights)"}"#)
    }

    func testSkeletonSetEditMirrorAndRemove() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"skeleton","name":"rig","skeleton":{"jonts":[]}}"#, ok: false)
        try send(#"{"op":"skeleton","name":"rig","skeleton":{"joints":[{"name":"hip","positon":[0,1,0]}]}}"#, ok: false)
        try send(#"{"op":"skeleton","name":"rig","skeleton":{"joints":[{"name":"a","parent":"b"},{"name":"b","parent":"a"}]}}"#, ok: false)
        try send(#"{"op":"skeleton","name":"rig"}"#, ok: false)
        let made = try send(#"{"op":"skeleton","name":"rig","skeleton":{"joints":[{"name":"thigh.L","parent":"hip","position":[0.2,0,0]},{"name":"hip","position":[0,1,0]}]}}"#)
        // Parents are stored first; heads are model space.
        XCTAssertEqual(try made.at("/result/joints/0/name"), .string("hip"))
        XCTAssertEqual(try number(made, "/result/heads/1/1"), 1, accuracy: 1e-6)

        let added = try send(#"{"op":"editSkeleton","skeleton":"rig","action":"add","joint":"foot.L","parent":"thigh.L","head":[0.2,0,0.1],"tail":[0,0,0.2],"limit":{"min":[-0.5,-1,0],"max":[0.5,1,0]}}"#)
        XCTAssertEqual(try number(added, "/result/joints/2/position/1"), -1, accuracy: 1e-6)
        XCTAssertEqual(try number(added, "/result/joints/2/limit/max/1"), 1, accuracy: 1e-12)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"add","joint":"foot.L"}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"add","joint":"x","to":"y"}"#, ok: false)

        let inserted = try send(#"{"op":"editSkeleton","skeleton":"rig","action":"insert","joint":"shin.L","above":"foot.L"}"#)
        XCTAssertEqual(try inserted.at("/result/joints/2/name"), .string("shin.L"))
        XCTAssertEqual(try number(inserted, "/result/heads/2/1"), 0.5, accuracy: 1e-6)
        XCTAssertEqual(try number(inserted, "/result/heads/3/1"), 0, accuracy: 1e-6)

        let mirrored = try send(#"{"op":"editSkeleton","skeleton":"rig","action":"mirror","joint":"thigh.L"}"#)
        XCTAssertEqual(try mirrored.at("/result/joints"), .array([.string("thigh.R"), .string("shin.R"), .string("foot.R")]))
        let rig = try send(#"{"op":"skeleton","name":"rig"}"#)
        guard case .array(let joints) = try rig.at("/result/joints"), case .array(let heads) = try rig.at("/result/heads") else { return XCTFail() }
        let foot = try XCTUnwrap(joints.firstIndex { (try? $0.at("/name")) == .string("foot.R") })
        XCTAssertEqual(try XCTUnwrap(heads[foot].at("/0")?.number), -0.2, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(heads[foot].at("/2")?.number), 0.1, accuracy: 1e-6)
        // A mirrored yaw limit swaps and negates; mirroring again replaces the counterparts.
        XCTAssertEqual(session.game.skeletons["rig"]?.joints[foot].limit, SkeletonJoint.Limit(min: [-0.5, -1, 0], max: [0.5, 1, 0]))
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"mirror","joint":"thigh.L"}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"mirror","joint":"hip"}"#, ok: false)
        XCTAssertEqual(session.game.skeletons["rig"]?.joints.count, 7)

        let moved = try send(#"{"op":"editSkeleton","skeleton":"rig","action":"move","joint":"hip","head":[0,1.5,0],"turn":[0.3,0,0],"childrenFollow":true}"#)
        XCTAssertEqual(try number(moved, "/result/heads/0/1"), 1.5, accuracy: 1e-6)
        XCTAssertNotNil(try moved.at("/result/joints/0/rotation"))
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"move","joint":"hip","turn":[0,0,0],"rotation":[0,0,0,1]}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"move","joint":"foot.L","tail":null,"limit":null}"#)
        XCTAssertNil(session.game.skeletons["rig"]?.joints.first { $0.name == "foot.L" }?.limit)

        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"reparent","joint":"foot.R","parent":"hip"}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"reparent","joint":"hip","parent":"foot.R"}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"reparent","joint":"foot.R"}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"reparent","joint":"foot.R","parent":null}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"rename","joint":"shin.R","to":"calf.R"}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"rename","joint":"calf.R","to":"hip"}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"remove","joint":"calf.R"}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"spin","joint":"hip"}"#, ok: false)
        XCTAssertEqual(session.game.skeletons["rig"]?.joints.count, 6)

        let list = try send(#"{"op":"skeleton"}"#)
        XCTAssertEqual(try list.at("/result/0/name"), .string("rig"))
        XCTAssertEqual(try list.at("/result/0/joints"), .integer(6))
        try send(#"{"op":"skeleton","name":"rig","skeleton":null}"#)
        XCTAssertTrue(session.game.skeletons.isEmpty)
        try send(#"{"op":"skeleton","name":"rig","skeleton":null}"#, ok: false)
    }

    func testSkeletonFromAnImportedModel() throws {
        try FileManager.default.copyItem(at: Self.courier, to: workspace.appendingPathComponent("Courier.gltf"))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        let copied = try send(#"{"op":"skeleton","name":"courierRig","fromModel":"courier"}"#)
        guard case .array(let joints) = try copied.at("/result/joints") else { return XCTFail("No joints") }
        XCTAssertTrue(joints.contains { (try? $0.at("/name")) == .string("mixamorig:RightHand") })
        try send(#"{"op":"skeleton","name":"other","fromModel":"nothing"}"#, ok: false)
        try send(#"{"op":"skeleton","name":"other","fromModel":"courier","skeleton":{"joints":[]}}"#, ok: false)
    }

    func testBindQueryEditAndPose() throws {
        try rig()
        let bound = try send(#"{"op":"bind","name":"arm"}"#)
        XCTAssertEqual(try bound.at("/result/vertices"), .integer(session.game.bindings["arm"]!.vertices))
        XCTAssertEqual(try bound.at("/result/skinning"), .string("linear"))
        let other = try send(#"{"op":"bind","name":"arm","shape":"tube","skeleton":"rig","weights":"distance","smoothing":1,"skinning":"dualQuaternion","joints":["upper","lower"]}"#)
        XCTAssertEqual(try other.at("/result/report/method"), .string("distance"))
        XCTAssertEqual(try other.at("/result/report/joints"), .integer(2))
        XCTAssertEqual(try other.at("/result/skinning"), .string("dualQuaternion"))
        try send(#"{"op":"bind","name":"arm","shape":"tube","skeleton":"rig","weights":"magic"}"#, ok: false)
        try send(#"{"op":"bind","name":"arm","shape":"tube","skeleton":"rig","joints":["nope"]}"#, ok: false)
        try send(#"{"op":"bind","name":"ghost"}"#, ok: false)
        try send(#"{"op":"bind","name":"arm","shape":"tube","skeleton":"missing"}"#, ok: false)

        // Every listed vertex is normalised with at most four influences.
        let top = try send(#"{"op":"weights","binding":"arm","select":{"kind":"box","element":"vertex","low":[-1,1.9,-1],"high":[1,2.1,1]}}"#)
        XCTAssertEqual(try top.at("/result/entries/0/joints/0"), .string("lower"))
        let all = try send(#"{"op":"weights","binding":"arm","limit":4096}"#)
        guard case .array(let entries) = try all.at("/result/entries") else { return XCTFail("No entries") }
        XCTAssertEqual(entries.count, session.game.bindings["arm"]!.vertices)
        for entry in entries {
            guard case .array(let weights) = try entry.at("/weights") else { return XCTFail() }
            XCTAssertLessThanOrEqual(weights.count, 4)
            XCTAssertEqual(weights.compactMap(\.number).reduce(0, +), 1, accuracy: 1e-4)
        }
        try send(#"{"op":"weights","binding":"arm","limit":5000}"#, ok: false)

        let edited = try send(#"{"op":"editWeights","binding":"arm","edits":[{"kind":"set","joint":"upper","amount":1,"point":[0,2,0],"radius":0.3,"falloff":"constant"},{"kind":"smooth","count":2,"select":{"kind":"box","element":"vertex","low":[-1,1.4,-1],"high":[1,2.1,1]}}]}"#)
        XCTAssertGreaterThan(try number(edited, "/result/edits/0/changed"), 0)
        let after = try send(#"{"op":"weights","binding":"arm","select":{"kind":"nearest","element":"vertex","point":[0,2,0]}}"#)
        XCTAssertEqual(try after.at("/result/entries/0/joints/0"), .string("upper"))
        // A failed edit names its index and changes nothing.
        let before = session.game.bindings["arm"]
        let failed = try session.execute(Data(#"{"op":"editWeights","binding":"arm","edits":[{"kind":"prune","amount":0.1},{"kind":"add","joint":"elbow","amount":0.5}]}"#.utf8))
        XCTAssertFalse(failed.ok)
        XCTAssertTrue(String(decoding: failed.response, as: UTF8.self).contains("Weight edit 1 (add)"))
        XCTAssertEqual(session.game.bindings["arm"], before)
        try send(#"{"op":"editWeights","binding":"arm","edits":[{"kind":"set","joint":"upper","amout":1}]}"#, ok: false)
        try send(#"{"op":"editWeights","binding":"arm","edits":[{"kind":"mirror","axis":"x","side":"negative"},{"kind":"limit","count":2},{"kind":"normalize"}]}"#)

        // The binding is a model: an entity draws it and a clip poses it.
        try send(#"{"op":"put","name":"hero","mesh":"arm","position":[0,0,0]}"#)
        let query = #""op":"weights","binding":"arm","entity":"hero","select":{"kind":"nearest","element":"vertex","point":[0,1.5,0.2]}"#
        let still = try send("{\(query)}")
        for axis in 0..<3 {
            XCTAssertEqual(try number(still, "/result/entries/0/posed/\(axis)"), try number(still, "/result/entries/0/position/\(axis)"), accuracy: 1e-6)
        }
        let curve = { (value: Double) in #"{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":\#(value),"interpolation":"linear"}]}"# }
        try send(#"{"op":"poseClip","name":"Bend","clip":{"model":"arm","duration":60,"loop":false,"joints":[{"joint":"lower","rotation":[\#(curve(0)),\#(curve(1.5707963)),\#(curve(0))]}]}}"#)
        try send(#"{"op":"put","name":"hero","animation":"Bend"}"#)
        try send(#"{"op":"step","ticks":60}"#)
        let posed = try send(#"{"op":"joints","entity":"hero"}"#)
        guard case .array(let joints) = try posed.at("/result") else { return XCTFail("No pose") }
        let hand = try XCTUnwrap(joints.first { (try? $0.at("/name")) == .string("hand") })
        // A quarter turn in pitch swings the hand from straight up to level with the elbow.
        XCTAssertEqual(try number(hand, "/world/translation/1"), 1, accuracy: 1e-4)
        XCTAssertEqual(abs(try number(hand, "/world/translation/2")), 1, accuracy: 1e-4)
        // The same query reports where the pose puts a cage vertex, now or at a tick.
        let bent = try send("{\(query)}")
        XCTAssertEqual(try number(bent, "/result/entries/0/position/1"), 1.5, accuracy: 1e-5)
        XCTAssertLessThan(try number(bent, "/result/entries/0/posed/1"), 1.3)
        XCTAssertGreaterThan(abs(try number(bent, "/result/entries/0/posed/2")), 0.4)
        XCTAssertEqual(try send("{\(query),\"tick\":0}").at("/result/entries/0/posed"), try still.at("/result/entries/0/posed"))
        XCTAssertNil(try send(#"{"op":"weights","binding":"arm","limit":1}"#).at("/result/entries/0/posed"))
        // expect turns the query into a script's assertion on one vertex.
        let y = try number(bent, "/result/entries/0/posed/1"), z = try number(bent, "/result/entries/0/posed/2")
        try send("{\(query),\"expect\":[0,\(y),\(z)],\"tolerance\":1e-5}")
        let missed = try send("{\(query),\"expect\":[0,\(y + 0.01),\(z)]}", ok: false)
        XCTAssertEqual(try missed.at("/error/code"), .string("assertionFailed"))
        try send(#"{"op":"weights","binding":"arm","entity":"hero","expect":[0,0,0]}"#, ok: false)
        try send(#"{"op":"weights","binding":"arm","expect":[0,0,0]}"#, ok: false)
        try send("{\(query),\"tolerance\":1}", ok: false)
        try send(#"{"op":"weights","binding":"arm","tick":3}"#, ok: false)
        try send(#"{"op":"weights","binding":"arm","entity":"nobody"}"#, ok: false)

        try send(#"{"op":"bind","name":"arm","binding":null}"#, ok: false)
        try send(#"{"op":"skeleton","name":"rig","skeleton":null}"#, ok: false)
        try send(#"{"op":"shapeRemove","name":"tube"}"#, ok: false)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"rename","joint":"lower","to":"forearm"}"#)
        XCTAssertEqual(session.game.poseClips["Bend"]?.joints.first?.joint, "forearm")
        XCTAssertTrue(session.game.bindings["arm"]!.weights.contains { $0.joint == "forearm" })
    }

    func testExplicitBindingAndUnbind() throws {
        try rig(weights: "distance")
        let count = session.game.bindings["arm"]!.vertices, all = (0..<count).map(String.init).joined(separator: ",")
        let ones = [String](repeating: "1", count: count).joined(separator: ",")
        let stored = try send(#"{"op":"bind","name":"arm","binding":{"shape":"tube","skeleton":"rig","vertices":\#(count),"weights":[{"joint":"upper","vertices":[\#(all)],"weights":[\#(ones)]}]}}"#)
        XCTAssertEqual(try stored.at("/result/joints/0/vertices"), .integer(count))
        try send(#"{"op":"bind","name":"arm","binding":{"shape":"tube","skeleton":"rig","vertices":\#(count),"weights":[{"joint":"upper","vertices":[0],"weight":[1]}]}}"#, ok: false)
        try send(#"{"op":"bind","name":"arm","binding":{"shape":"tube","skeleton":"rig","vertices":\#(count),"weights":[{"joint":"elbow","vertices":[0],"weights":[1]}]}}"#, ok: false)
        try send(#"{"op":"bind","name":"arm","shape":"tube","binding":null}"#, ok: false)
        XCTAssertEqual(try send(#"{"op":"bind"}"#).at("/result/0/name"), .string("arm"))
        try send(#"{"op":"bind","name":"arm","binding":null}"#)
        XCTAssertTrue(session.game.bindings.isEmpty)
        try send(#"{"op":"put","name":"hero","mesh":"arm"}"#, ok: false)
    }

    func testShapeKeysValuesTracksAndExport() throws {
        try rig()
        let bulge = #"[{"kind":"transform","select":{"kind":"box","element":"vertex","low":[-1,0.4,-1],"high":[1,0.6,1]},"scale":[1.5,1,1.5]}]"#
        let made = try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"bulge.L","edits":\#(bulge)}"#)
        XCTAssertEqual(try made.at("/result/keys/0/vertices"), .integer(12))
        XCTAssertEqual(try number(made, "/result/keys/0/reach"), 0.1, accuracy: 1e-5)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"cut","edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.2,0.05,0]},"count":1}]}"#, ok: false)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"bad","vertices":[0,1],"offsets":[[0,0,0.1]]}"#, ok: false)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"nudge","vertices":[0],"offsets":[[0,0,0.1]],"value":0.25,"minimum":-1,"maximum":2,"relativeTo":"bulge.L"}"#)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"nudge","relativeTo":null,"value":0}"#)
        XCTAssertNil(session.game.bindings["arm"]?.keys?[1].relativeTo)
        XCTAssertEqual(session.game.bindings["arm"]?.keys?[1].maximum, 2)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"nudge","to":"x"}"#, ok: false)
        try send(#"{"op":"shapeKey","binding":"arm","action":"set","name":"missing","value":1}"#, ok: false)

        let moved = try send(#"{"op":"shapeKey","binding":"arm","action":"move","name":"nudge","index":0}"#)
        XCTAssertEqual(try moved.at("/result/keys/0/name"), .string("nudge"))
        try send(#"{"op":"shapeKey","binding":"arm","action":"move","name":"nudge","index":5}"#, ok: false)
        let mirrored = try send(#"{"op":"shapeKey","binding":"arm","action":"mirror","name":"bulge.L"}"#)
        XCTAssertEqual(try mirrored.at("/result/unmatched"), .integer(0))
        XCTAssertEqual(try mirrored.at("/result/keys/2/name"), .string("bulge.R"))
        try send(#"{"op":"shapeKey","binding":"arm","action":"rename","name":"bulge.R","to":"swell"}"#)
        try send(#"{"op":"shapeKey","binding":"arm","action":"duplicate","name":"swell","as":"swell_dup"}"#)
        XCTAssertEqual(session.game.bindings["arm"]?.keys?.count, 4)
        try send(#"{"op":"shapeKey","binding":"arm","action":"remove","name":"swell_dup"}"#)
        try send(#"{"op":"shapeKey","binding":"arm","action":"mirror","name":"swell","axis":"z"}"#)
        XCTAssertEqual(session.game.bindings["arm"]?.keys?.count, 3)
        try send(#"{"op":"shapeKey","binding":"arm","action":"remove","name":"swell"}"#)
        XCTAssertEqual(try send(#"{"op":"shapeKey","binding":"arm"}"#).at("/result/keys/1/name"), .string("bulge.L"))

        // A value on the entity, then a track in a sequence.
        try send(#"{"op":"put","name":"hero","mesh":"arm","position":[0,0,0]}"#)
        try send(#"{"op":"shapeKey","binding":"arm","action":"value","name":"bulge.L","value":0.5,"entity":"hero"}"#)
        XCTAssertEqual(session.game.entities["hero"]?.shapeKeys, ["bulge.L": 0.5])
        try send(#"{"op":"shapeKey","binding":"arm","action":"value","name":"bulge.L","value":0.5,"entity":"nobody"}"#, ok: false)
        try send(#"{"op":"shapeKey","binding":"arm","action":"value","name":"bulge.L"}"#, ok: false)
        let listed = try send(#"{"op":"animatable","target":"entity:hero"}"#)
        guard case .array(let properties) = try listed.at("/result") else { return XCTFail("No property list") }
        XCTAssertTrue(properties.contains { (try? $0.at("/property/path")) == .string("shapeKey.bulge.L") })
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":61,"cameras":[{"tick":0,"position":[0,1,4]}]}}"#)
        let base = #""sequence":"shot","target":"entity:hero","path":"shapeKey.bulge.L""#
        try send(#"{"op":"trackKey",\#(base),"tick":0,"value":0,"interpolation":"linear"}"#)
        try send(#"{"op":"trackKey",\#(base),"tick":60,"value":1,"interpolation":"linear"}"#)
        XCTAssertEqual(try number(send(#"{"op":"sampleTrack",\#(base),"tick":30}"#), "/result/values/0/0"), 0.5, accuracy: 1e-9)
        try send(#"{"op":"trackKey","sequence":"shot","target":"entity:hero","path":"shapeKey.none","tick":0,"value":0}"#, ok: false)
        // A key that a track animates cannot go away under it.
        try send(#"{"op":"shapeKey","binding":"arm","action":"remove","name":"bulge.L"}"#, ok: false)
        try send(#"{"op":"shapeKey","binding":"arm","action":"value","name":"bulge.L","value":null,"entity":"hero"}"#, ok: false)

        let exported = try send(#"{"op":"exportAnimatedModel","model":"arm","path":"arm.glb"}"#)
        XCTAssertNotNil(try exported.at("/result"))
        let data = try Data(contentsOf: workspace.appendingPathComponent("arm.glb"))
        let model = try Model(data: data, baseURL: workspace)
        XCTAssertEqual(model.shapeKeyNames, ["nudge", "bulge.L"])
        XCTAssertEqual(model.jointNames, ["upper", "lower", "hand"])
    }

    func testToolSchemasDescribeNestedRigInputs() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name)
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let joint = try XCTUnwrap(fields("skeleton").at("/skeleton/properties/joints/items"))
        XCTAssertEqual(try joint.at("/required"), .array([.string("name")]))
        XCTAssertEqual(try joint.at("/additionalProperties"), .bool(false))
        XCTAssertEqual(try joint.at("/properties/rotation/minItems"), .integer(4))
        XCTAssertEqual(try joint.at("/properties/limit/properties/min/maxItems"), .integer(3))
        XCTAssertEqual(try fields("skeleton").at("/skeleton/type"), .array([.string("object"), .string("null")]))
        guard case .array(let actions) = try fields("editSkeleton").at("/action/enum") else { return XCTFail("No actions") }
        XCTAssertEqual(actions.count, 10)
        XCTAssertEqual(try fields("editSkeleton").at("/parent/type"), .array([.string("string"), .string("null")]))
        XCTAssertEqual(try fields("bind").at("/weights/enum"), .array([.string("distance"), .string("heat")]))
        XCTAssertEqual(try fields("bind").at("/binding/properties/weights/items/required"),
                       .array([.string("joint"), .string("vertices"), .string("weights")]))
        XCTAssertEqual(try fields("bind").at("/binding/properties/keys/items/properties/offsets/items/minItems"), .integer(3))
        let edit = try XCTUnwrap(fields("editWeights").at("/edits/items"))
        XCTAssertEqual(try edit.at("/properties/kind/enum/0"), .string("set"))
        XCTAssertEqual(try edit.at("/properties/amount/maximum"), .integer(1))
        XCTAssertEqual(try edit.at("/additionalProperties"), .bool(false))
        XCTAssertEqual(try fields("weights").at("/limit/maximum"), .integer(4096))
        XCTAssertEqual(try fields("weights").at("/expect/maxItems"), .integer(3))
        XCTAssertEqual(try fields("weights").at("/tick/type"), .string("integer"))
        XCTAssertEqual(try fields("weights").at("/entity/type"), .string("string"))
        XCTAssertEqual(try fields("shapeKey").at("/value/type"), .array([.string("number"), .string("null")]))
        XCTAssertEqual(try fields("shapeKey").at("/edits/items/required"), .array([.string("kind")]))
    }

    func testWorkersMayCallRigOperations() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MeridianAgent/WorkDraft.swift"), encoding: .utf8)
        for name in Catalog.rigCommands.keys { XCTAssertTrue(source.contains("\"\(name)\""), name) }
    }

    func testEditSkeletonRenameRewriteRollSubdivideSymmetrizeAndAutoNormalize() throws {
        try rig(weights: "distance")
        try send(#"{"op":"put","name":"hero","mesh":"arm","position":[0,0,0]}"#)
        let rot = #"[{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0.3}]},{"keys":[{"tick":0,"value":0}]}]"#
        try send(#"{"op":"poseStack","entity":"hero","stack":{"joints":[{"joint":"lower","rotation":\#(rot)}]}}"#)
        // rewriteReferences: false refuses and leaves skeleton intact.
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"rename","joint":"lower","to":"forearm","rewriteReferences":false}"#, ok: false)
        XCTAssertEqual(session.game.skeletons["rig"]?.joints.map(\.name), ["upper", "lower", "hand"])
        // Default rewriteReferences: true updates the pose stack.
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"rename","joint":"lower","to":"forearm"}"#)
        XCTAssertEqual(session.game.entities["hero"]?.poseStack?.joints?.first?.joint, "forearm")

        // Roll and subdivide.
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"roll","joint":"forearm","angle":0.5}"#)
        try send(#"{"op":"editSkeleton","skeleton":"rig","action":"subdivide","joint":"forearm","to":"midarm"}"#)
        XCTAssertTrue(session.game.skeletons["rig"]?.joints.contains(where: { $0.name == "midarm" }) == true)

        // Symmetrize sided chains without passing joint.
        try send(#"{"op":"skeleton","name":"sym","skeleton":{"joints":[{"name":"spine"},{"name":"arm.L","parent":"spine","position":[0.3,1,0]}]}}"#)
        let sym = try send(#"{"op":"editSkeleton","skeleton":"sym","action":"symmetrize","axis":"x","side":"positive"}"#)
        XCTAssertEqual(try sym.at("/result/joints"), .array([.string("arm.R")]))

        // autoNormalize: false keeps raw weight sum without rebalancing other joints.
        try send(#"{"op":"editWeights","binding":"arm","edits":[{"kind":"set","joint":"upper","amount":1},{"kind":"add","joint":"hand","amount":0.4,"autoNormalize":false,"select":{"kind":"nearest","element":"vertex","point":[0,0,0.2]}}]}"#)
        let row = try send(#"{"op":"weights","binding":"arm","select":{"kind":"nearest","element":"vertex","point":[0,0,0.2]}}"#)
        XCTAssertEqual(try number(row, "/result/entries/0/weights/0"), 1.0, accuracy: 1e-6)
        XCTAssertEqual(try number(row, "/result/entries/0/weights/1"), 0.4, accuracy: 1e-6)
    }
}
