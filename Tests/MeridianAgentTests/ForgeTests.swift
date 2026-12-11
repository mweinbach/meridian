import Foundation
import XCTest
@testable import MeridianAgent

final class ForgeTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func send(_ line: String, succeeds: Bool = true, file: StaticString = #filePath, lineNumber: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertEqual(reply.ok, succeeds, String(decoding: reply.response, as: UTF8.self), file: file, line: lineNumber)
        let json = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(json.at(succeeds ? "/result" : "/error"), file: file, line: lineNumber)
    }

    func testBrushHistoryPreservesWorldPrecisionAndRejectsPartialReplacement() throws {
        let ground = #"{"op":"ground","xz":[100000123.25,-110.75]}"#
        let before = try send(ground)
        let stroke = try send(#"{"op":"sculpt","xz":[100000123.25,-110.75],"radius":2,"mode":"flatten","value":17.5,"falloff":0}"#)
        XCTAssertEqual(try send(ground).at("/height"), .real(17.5))
        try send(#"{"op":"replaceTerrainEdits","edits":[{"center":[0,0],"radius":2,"mode":"raise","value":3},{"center":[0,0],"radius":2,"mode":"smooth","value":2}]}"#, succeeds: false)
        XCTAssertEqual(try send(#"{"op":"inspect","path":"/terrainEdits"}"#), .array([stroke]))
        try send(#"{"op":"replaceTerrainEdits","edits":[]}"#)
        XCTAssertEqual(try send(ground), before)
        let history = String(decoding: try JSONEncoder().encode([stroke]), as: UTF8.self)
        try send(#"{"op":"replaceTerrainEdits","edits":\#(history)}"#)
        try send(#"{"op":"save","path":"hill.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        XCTAssertEqual(try send(#"{"op":"terrainPoint"}"#), .null)
        try send(#"{"op":"sculpt","xz":[0,0],"radius":2,"mode":"raise","value":1}"#, succeeds: false)
        try send(#"{"op":"load","path":"hill.scene.json"}"#)
        XCTAssertEqual(try send(ground).at("/height"), .real(17.5))
    }

    func testBallastPatchAndClearingPreserveUnrelatedBodyProperties() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"none","ballast":0.6}"#, succeeds: false)
        try send(#"{"op":"put","name":"fixed","body":"kinematic","ballast":0.6}"#, succeeds: false)
        try send(#"{"op":"put","name":"float","body":"dynamic","buoyancy":2.12,"ballast":0.5}"#)
        try send(#"{"op":"put","name":"float","ballast":1.01}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/entities/float/body/ballast","equals":0.5}"#)
        try send(#"{"op":"put","name":"float","ballast":0.62}"#)
        try send(#"{"op":"assert","path":"/entities/float/body/ballast","min":0.619,"max":0.621}"#)
        try send(#"{"op":"put","name":"float","ballast":null}"#)
        try send(#"{"op":"assert","path":"/entities/float/body/ballast","exists":false}"#)
        try send(#"{"op":"assert","path":"/entities/float/body/buoyancy","min":2.119,"max":2.121}"#)
    }

    func testImpulseUsesWorldPointAndInvalidBodyPatchesLeaveFrameIntact() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"ball","mesh":"sphere","position":[0,0,-3],"body":"dynamic","collider":"sphere","mass":2,"gravity":0,"angularVelocity":[0,1,0]}"#)
        try send(#"{"op":"render","width":12,"height":9}"#)
        try send(#"{"op":"put","name":"ball","body":null,"collider":"box"}"#, succeeds: false)
        try send(#"{"op":"put","name":"ball","collider":"capsule"}"#, succeeds: false)
        try send(#"{"op":"impulse","name":"ball","impulse":[4,0,0],"point":[0,1]}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/frame","exists":true}"#)
        try send(#"{"op":"impulse","name":"ball","impulse":[4,0,0],"point":[0,0.5,-3]}"#)
        try send(#"{"op":"assert","path":"/frame","exists":false}"#)
        try send(#"{"op":"assert","path":"/entities/ball/velocity/0","equals":2}"#)
        try send(#"{"op":"assert","path":"/entities/ball/body/angularVelocity/2","max":-0.1}"#)
        try send(#"{"op":"assert","path":"/entities/ball/body/shape","equals":"sphere"}"#)
        try send(#"{"op":"put","name":"gate","body":"trigger","position":[0,0,-3],"scale":[3,3,3]}"#)
        try send(#"{"op":"step"}"#)
        try send(#"{"op":"assert","path":"/contacts/0/point/0","exists":true}"#)
        try send(#"{"op":"assert","path":"/contacts/0/impulse","equals":0}"#)
    }

    func testImpactBreaksProjectedWallAndReplayKeepsDamageNotReport() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"wall","fracture":{}}"#, succeeds: false)
        try send(#"{"op":"put","name":"wall","position":[0,0,-4],"scale":[5,5,0.5],"solid":true,"fracture":{"columns":5,"rows":5},"uv":{"projection":"box","scale":[2,3],"offset":[0.25,0]}}"#)
        try send(#"{"op":"render","width":16,"height":12}"#)
        try send(#"{"op":"put","name":"wall","uv":{"scale":[1,2,3]}}"#, succeeds: false)
        try send(#"{"op":"put","name":"wall","fracture":{"columns":32,"rows":32}}"#, succeeds: false)
        try send(#"{"op":"put","name":"wall","fracture":{"damage":[1]}}"#, succeeds: false)
        try send(#"{"op":"impact","uv":[0,-1]}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/frame","exists":true}"#)
        try send(#"{"op":"impact","uv":[0.5,0.5],"radius":1,"energy":50}"#)
        try send(#"{"op":"assert","path":"/frame","exists":false}"#)
        try send(#"{"op":"assert","path":"/lastDamage/released","min":1}"#)
        try send(#"{"op":"assert","path":"/lastDamage/affected","equals":["wall"]}"#)
        try send(#"{"op":"save","path":"breach.scene.json"}"#)
        try send(#"{"op":"load","path":"breach.scene.json"}"#)
        try send(#"{"op":"assert","path":"/lastDamage","exists":false}"#)
        try send(#"{"op":"assert","path":"/entities/wall/fracture/damage/12","equals":1}"#)
        try send(#"{"op":"assert","path":"/entities/wall/uv/scale","equals":[2,3]}"#)
        try send(#"{"op":"damage","position":[-2,-2,-4],"radius":1,"energy":50}"#)
        try send(#"{"op":"assert","path":"/entities/wall/fracture/damage/0","equals":1}"#)
        try send(#"{"op":"put","name":"wall","fracture":null,"uv":null}"#)
        try send(#"{"op":"assert","path":"/entities/wall/fracture","exists":false}"#)
        try send(#"{"op":"assert","path":"/entities/wall/uv","exists":false}"#)
    }

    func testRetargetExportPosesTargetAndRejectsBadOverridesAtomically() throws {
        let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        for name in ["Courier", "Atlas"] {
            let file = name + ".gltf"
            try FileManager.default.copyItem(at: models.appendingPathComponent(file), to: root.appendingPathComponent(file))
            try send(#"{"op":"asset","kind":"model","name":"\#(name)","path":"\#(file)"}"#)
        }
        let binding = #"{"source":"Courier","clip":"Wave","bones":{"mixamorig:Hips":"Pelvis"},"weight":0.75}"#
        try send(#"{"op":"assert","path":"/models/Atlas/jointNames/0","exists":true}"#)
        try send(#"{"op":"put","name":"actor","mesh":"Atlas","retarget":\#(binding)}"#)
        try send(#"{"op":"put","name":"actor","retarget":{"source":"Courier","clip":"Wave","bones":{"mixamorig:Hips":5}}}"#, succeeds: false)
        try send(#"{"op":"put","name":"actor","retarget":{"source":"Courier","clip":"absent"}}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/entities/actor/retarget/weight","equals":0.75}"#)
        try send(#"{"op":"put","name":"belt","parent":"actor","joint":"Pelvis"}"#)
        try send(#"{"op":"put","name":"belt","joint":"absent"}"#, succeeds: false)
        try send(#"{"op":"put","name":"buckle","parent":"belt","solid":true}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/entities/belt/joint","equals":"Pelvis"}"#)
        try send(#"{"op":"put","name":"belt","parent":null,"joint":null,"solid":true}"#)
        try send(#"{"op":"assert","path":"/entities/belt/joint","exists":false}"#)
        try send(#"{"op":"assert","path":"/entities/belt/parent","exists":false}"#)
        try send(#"{"op":"exportOBJ","name":"Atlas","part":0,"path":"rest.obj"}"#)
        try send(#"{"op":"exportOBJ","name":"Atlas","part":0,"retarget":\#(binding),"time":0.6,"path":"wave.obj"}"#)
        XCTAssertNotEqual(try Data(contentsOf: root.appendingPathComponent("rest.obj")),
                          try Data(contentsOf: root.appendingPathComponent("wave.obj")))
        try send(#"{"op":"put","name":"actor","retarget":null}"#)
        try send(#"{"op":"assert","path":"/entities/actor/retarget","exists":false}"#)
    }

    func testMCPSeparatesScreenAndTextureUVAndReturnsTracedHairPreview() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ params: String = "{}") throws -> JSON {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
            let reply = try XCTUnwrap(server.execute(Data(line.utf8)))
            return try JSONDecoder().decode(JSON.self, from: reply)
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        XCTAssertEqual(try fields("impact").at("/uv/items/maximum"), .integer(1))
        XCTAssertEqual(try fields("put").at("/uv/properties/scale/maxItems"), .integer(2))
        XCTAssertEqual(try fields("put").at("/retarget/properties/bones/additionalProperties/type"), .string("string"))
        XCTAssertEqual(try fields("sculpt").at("/radius/minimum"), .real(0.5))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"shape","name":"tuft","kind":"hair","segments":8,"thickness":0.01,"profile":[[0.05,0]]}"#)
        try send(#"{"op":"put","name":"tuft","mesh":"tuft","position":[0,0,-2]}"#)
        let frame = try request("tools/call", #"{"name":"render","arguments":{"width":12,"height":10,"samples":2,"bounces":1}}"#)
        XCTAssertEqual(try frame.at("/result/content/1/mimeType"), .string("image/png"))
        try send(#"{"op":"assert","path":"/frame/triangles","min":1}"#)
        let invalid = try request("tools/call", #"{"name":"render","arguments":{"bounces":2}}"#)
        XCTAssertEqual(try invalid.at("/result/isError"), .bool(true))
        XCTAssertNil(try invalid.at("/result/content/1"))
        try send(#"{"op":"render","samples":0}"#, succeeds: false)
        try send(#"{"op":"environment","indirect":5}"#, succeeds: false)
        try send(#"{"op":"assert","path":"/frame/samples","equals":2}"#)
        try send(#"{"op":"assert","path":"/frame/bounces","equals":1}"#)
        try send(#"{"op":"environment","indirect":0.75}"#)
        try send(#"{"op":"assert","path":"/frame","exists":false}"#)
        try send(#"{"op":"assert","path":"/environment/indirect","equals":0.75}"#)
    }
}
