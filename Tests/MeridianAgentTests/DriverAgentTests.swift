import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class DriverAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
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
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(1000), as: UTF8.self))
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testDriverCRUDEvaluateAndValidation() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"car","mesh":"cube","position":[2,0,0]}"#)
        try send(#"{"op":"put","name":"wheel","mesh":"sphere","position":[0,0.5,0]}"#)
        try send(#"{"op":"cutscene","name":"drive","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,2,5]}],"tracks":[{"target":"entity:car","path":"position","channels":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":6}]},{"keys":[{"tick":0,"value":0}]},{"keys":[{"tick":0,"value":0}]}]}]}}"#)

        let setReply = try send(#"{"op":"setDriver","name":"roll","target":{"kind":"property","target":"entity:wheel","path":"yaw"},"variables":[{"name":"x","kind":"property","target":"entity:car","path":"position","channel":0}],"expression":"x * 2"}"#)
        XCTAssertEqual(try setReply.at("/result/value")?.number, 4)
        XCTAssertEqual(try setReply.at("/result/variables"), .array([.string("x")]))
        XCTAssertEqual(try send(#"{"op":"presented","name":"wheel"}"#).at("/result/yaw")?.number, 4)

        // Evaluate at sequence tick 30 (car.x = 3 -> roll = 6) without mutating playback.
        let evalReply = try send(#"{"op":"evaluateDrivers","names":["roll"],"sequence":"drive","tick":30}"#)
        XCTAssertEqual(try evalReply.at("/result/0/variables/x")?.number, 3)
        XCTAssertEqual(try evalReply.at("/result/0/value")?.number, 6)
        XCTAssertNil(session.game.playback)

        // List filtered by entity.
        let listAll = try send(#"{"op":"listDrivers"}"#)
        guard case .array(let all) = try listAll.at("/result") else { return XCTFail() }
        XCTAssertEqual(all.count, 1)
        let listCar = try send(#"{"op":"listDrivers","entity":"car"}"#)
        guard case .array(let carList) = try listCar.at("/result") else { return XCTFail() }
        XCTAssertEqual(carList.count, 1)
        let listOther = try send(#"{"op":"listDrivers","entity":"nobody"}"#)
        guard case .array(let emptyList) = try listOther.at("/result") else { return XCTFail() }
        XCTAssertEqual(emptyList.count, 0)

        // Unknown nested field rejected, cycle rejected atomically.
        try send(#"{"op":"setDriver","name":"bad","target":{"kind":"property","target":"entity:wheel","path":"pitch","extra":1},"variables":[{"name":"x","kind":"property","target":"entity:car","path":"position","channel":0}],"expression":"x"}"#, ok: false)
        try send(#"{"op":"setDriver","name":"cycle","target":{"kind":"property","target":"entity:car","path":"position","channel":0},"variables":[{"name":"y","kind":"property","target":"entity:wheel","path":"yaw"}],"expression":"y + 1"}"#, ok: false)
        XCTAssertEqual(session.game.drivers?.count, 1)

        // Remove missing fails unless ifExists is true.
        try send(#"{"op":"removeDriver","name":"missing"}"#, ok: false)
        try send(#"{"op":"removeDriver","name":"missing","ifExists":true}"#)
        try send(#"{"op":"removeDriver","name":"roll"}"#)
        XCTAssertNil(session.game.drivers)
    }

    func testExtendedConstraintsAndSpaceSwitchOps() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"hand","mesh":"cube","position":[0,1,0]}"#)
        try send(#"{"op":"put","name":"table","mesh":"cube","position":[2,0.5,0]}"#)
        try send(#"{"op":"put","name":"cup","mesh":"sphere","position":[0.3,1.2,0.1]}"#)
        try send(#"{"op":"put","name":"ball","mesh":"sphere","position":[0,-3,0]}"#)
        try send(#"{"op":"shape","name":"rail","kind":"curve","curve":{"splines":[{"kind":"poly","points":[[0,0,0],[4,0,0]]}],"bevel":{"radius":0.02}}}"#)
        try send(#"{"op":"put","name":"orb","mesh":"sphere","position":[0,0,0]}"#)

        try send(#"{"op":"poseStack","entity":"ball","stack":{"constraints":[{"kind":"floor","axis":"+Y","floorOffset":0.5}]}}"#)
        XCTAssertEqual(try send(#"{"op":"presented","name":"ball"}"#).at("/result/position/1")?.number, 0.5)

        try send(#"{"op":"poseStack","entity":"orb","stack":{"constraints":[{"kind":"followPath","curve":"rail","offset":{"keys":[{"tick":0,"value":0.5}]}}]}}"#)
        XCTAssertEqual(try XCTUnwrap(send(#"{"op":"presented","name":"orb"}"#).at("/result/position/0")?.number), 2.0, accuracy: 1e-12)

        try send(#"{"op":"cutscene","name":"s","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,2,5]}],"tracks":[{"target":"entity:hand","path":"position","channels":[{"keys":[{"tick":0,"value":0,"interpolation":"linear"},{"tick":60,"value":2,"interpolation":"linear"},{"tick":90,"value":0}]},{"keys":[{"tick":0,"value":1}]},{"keys":[{"tick":0,"value":0}]}]}]}}"#)
        try send(#"{"op":"poseStack","entity":"cup","sequence":"s","stack":{"constraints":[{"kind":"childOf","target":{"entity":"hand"},"influence":{"keys":[{"tick":0,"value":0,"interpolation":"constant"}]}},{"kind":"childOf","target":{"entity":"table"},"influence":{"keys":[{"tick":0,"value":0,"interpolation":"constant"}]}}]}}"#)

        let sw1 = try send(#"{"op":"switchSpace","entity":"cup","sequence":"s","index":0,"tick":30}"#)
        XCTAssertNotNil(try? sw1.at("/result/inverse"))
        let sw2 = try send(#"{"op":"switchSpace","entity":"cup","sequence":"s","index":1,"tick":60}"#)
        let bx = try XCTUnwrap(sw2.at("/result/worldBefore/offset/0")?.number)
        let ax = try XCTUnwrap(sw2.at("/result/worldAfter/offset/0")?.number)
        XCTAssertEqual(bx, ax, accuracy: 1e-6)

        // setConstraintInverse directly.
        try send(#"{"op":"setConstraintInverse","entity":"cup","sequence":"s","index":0,"tick":15}"#)
    }

    func testMCPSchemasAndToolIndex() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            try XCTUnwrap(XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }).at("/inputSchema/properties"))
        }
        for name in ["setDriver", "removeDriver", "listDrivers", "evaluateDrivers", "setConstraintInverse", "switchSpace"] {
            XCTAssertNoThrow(try fields(name), name)
        }
        XCTAssertEqual(try fields("setDriver").at("/variables/items/properties/kind/enum"),
                       .array(DriverVariableKind.allCases.map { .string($0.rawValue) }))
        XCTAssertEqual(try fields("removeDriver").at("/ifExists/type"), .string("boolean"))
        XCTAssertEqual(try fields("poseStack").at("/stack/properties/constraints/items/properties/scale/type"), .string("boolean"))
        XCTAssertEqual(try fields("poseStack").at("/stack/properties/constraints/items/properties/curve/type"), .string("string"))
        XCTAssertNotNil(try? fields("poseStack").at("/stack/properties/constraints/items/properties/offset/properties/keys"))
        XCTAssertTrue(ToolIndex.readOnly.contains("listDrivers"))
        XCTAssertTrue(ToolIndex.readOnly.contains("evaluateDrivers"))
        XCTAssertTrue(ToolIndex.readOnly.contains("sampleMotionPath"))
        XCTAssertNoThrow(try fields("sampleMotionPath"))
        XCTAssertEqual(try fields("setDriver").at("/target/properties/kind/enum"),
                       .array([.string("property"), .string("shapeKey"), .string("joint")]))
        XCTAssertEqual(try fields("poseStack").at("/stack/properties/constraints/items/properties/chainLength/maximum"),
                       .integer(64))
    }

    func testJointDriverSixConstraintsAndMotionPathOps() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        try send(#"{"op":"put","name":"slider","mesh":"cube","position":[0.4,0,0]}"#)
        try send(#"{"op":"put","name":"goal","mesh":"sphere","position":[0,2,2]}"#)

        let drv = try send(#"{"op":"setDriver","name":"armX","target":{"kind":"joint","entity":"hero","joint":"mixamorig:RightArm","channel":"rotX"},"variables":[{"name":"x","kind":"property","target":"entity:slider","path":"position","channel":0}],"expression":"x * 1.5"}"#)
        XCTAssertEqual(try XCTUnwrap(drv.at("/result/value")?.number), 0.6, accuracy: 1e-6)
        // Cycle rejected.
        try send(#"{"op":"setDriver","name":"badCycle","target":{"kind":"joint","entity":"hero","joint":"mixamorig:RightArm","channel":"rotY"},"variables":[{"name":"a","kind":"jointAngle","entity":"hero","joint":"mixamorig:RightArm","axis":"angle"}],"expression":"a"}"#, ok: false)

        // All six new constraint kinds accepted via poseStack.
        try send(#"{"op":"shape","name":"arc","kind":"curve","curve":{"splines":[{"kind":"poly","points":[[0,1.2,0],[0.3,1.5,0.2],[0.7,1.4,0.4]]}],"bevel":{"radius":0.01}}}"#)
        try send(#"{"op":"poseStack","entity":"hero","stack":{"constraints":[{"kind":"copyLocation","joint":"mixamorig:LeftHand","target":{"entity":"goal"},"useX":true,"useY":false,"useZ":false,"invertX":true,"useOffset":false,"ownerSpace":"local","targetSpace":"world"},{"kind":"copyRotation","joint":"mixamorig:Head","target":{"entity":"goal"},"useX":true,"useY":true,"useZ":false},{"kind":"limitDistance","joint":"mixamorig:LeftHand","target":{"entity":"goal"},"distance":3,"limitMode":"inside"},{"kind":"dampedTrack","joint":"mixamorig:Spine1","target":{"entity":"goal"},"trackAxis":"+Y"},{"kind":"stretchTo","joint":"mixamorig:LeftForeArm","target":{"entity":"goal"},"volumeMode":"xz","volumeVariation":1},{"kind":"splineIK","joint":"mixamorig:RightHand","curve":"arc","chainLength":3,"evenDivisions":true,"yScaleMode":"fitCurve"}]}}"#)

        let mp = try send(#"{"op":"sampleMotionPath","entity":"hero","joint":"mixamorig:RightHand","startTick":0,"endTick":10,"step":5}"#)
        guard case .array(let samples) = try mp.at("/result/samples") else { return XCTFail() }
        XCTAssertEqual(samples.count, 3)
        // Over cap rejected.
        try send(#"{"op":"sampleMotionPath","entity":"hero","startTick":0,"endTick":5000,"step":1}"#, ok: false)
    }
}
