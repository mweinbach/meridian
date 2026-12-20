import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class USDCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"createProject","path":"Works","remember":false}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    private func world(_ id: String) throws -> (D3, V3) {
        let e = try XCTUnwrap(session.game.entities[id])
        return (e.position, e.scale)
    }

    func testExportThenImportIntoAFreshProject() throws {
        try call(#"{"op":"generateMaterial","name":"Rust","pattern":"paintedSteel","size":64}"#)
        try call(#"{"op":"material","action":"set","name":"Hull","base":"steel","roughness":0.3,"texture":"Rust/color","orm":"Rust/orm"}"#)
        try call(#"{"op":"put","name":"Hull","position":[1,2,3],"scale":[2,1,1],"yaw":0.5,"visualMaterial":"Hull"}"#)
        try call(#"{"op":"put","name":"Mast","mesh":"sphere","position":[0,1.5,0],"parent":"Hull","color":[0.9,0.2,0.1]}"#)
        try call(#"{"op":"put","name":"Buoy","mesh":"sphere","position":[4,6,0],"body":"dynamic"}"#)
        let hull = try world("Hull")
        let animated = try call(#"{"op":"exportUSD","path":"shot.usda","ticks":10,"stride":5}"#)
        XCTAssertEqual(try animated.at("/samples"), .integer(3))
        let text = try String(contentsOf: root.appendingPathComponent("Works/shot.usda"), encoding: .utf8)
        XCTAssertTrue(text.contains("timeSamples"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Works/shot_textures").path))
        try call(#"{"op":"assert","path":"/entities/Buoy/position/1","equals":6}"#)
        try call(#"{"op":"exportUSD","path":"still.usdz","root":"Hull","camera":false}"#)
        try call(#"{"op":"exportUSD","path":"still.obj"}"#, ok: false)
        try call(#"{"op":"exportUSD","path":"x.usda","stride":0}"#, ok: false)
        try call(#"{"op":"exportUSD","path":"x.usda","sequence":"Missing"}"#, ok: false)

        try call(#"{"op":"save"}"#)
        try call(#"{"op":"createProject","path":"Fresh","remember":false}"#)
        let report = try call(#"{"op":"importUSD","source":"Works/still.usdz","name":"Hull"}"#)
        XCTAssertEqual(try report.at("/entities"), .array([.string("Hull"), .string("Mast")]))
        XCTAssertEqual(try report.at("/camera"), .bool(false))
        let imported = try world("Hull")
        XCTAssertLessThan((imported.0 - hull.0).max(), 1e-9)
        XCTAssertLessThan((hull.0 - imported.0).max(), 1e-9)
        XCTAssertEqual(imported.1, hull.1)
        try call(#"{"op":"assert","path":"/entities/Mast/parent","equals":"Hull"}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Hull/roughness","equals":0.3}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Hull/metallic","equals":1}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Hull/physicalMaterial","equals":"metal"}"#)
        XCTAssertNotNil(session.game.visualMaterial(named: "Hull")?.orm)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Fresh/Models/Hull/Hull.obj").path))
        try call(#"{"op":"save"}"#)
        let scene = try XCTUnwrap(session.link?.scene)
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(scene)"}"#)
        try call(#"{"op":"assert","path":"/entities/Mast/visualMaterial","equals":"Mast_0"}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Mast_0/color/0","equals":0.9}"#)
        // Reusing the name would overwrite the first import's files.
        try call(#"{"op":"importUSD","source":"Works/still.usdz","name":"Hull"}"#, ok: false)
        try call(#"{"op":"importUSD","source":"Works/shot.usda","name":"Shot","camera":false,"lights":false}"#)
        try call(#"{"op":"assert","path":"/entities/Buoy/position/1","equals":6}"#)
    }

    func testShotExportWithCamerasReimportsAsASequence() throws {
        try call(#"{"op":"put","name":"Post","position":[0,1,0]}"#)
        try call(#"{"op":"put","name":"Lens","position":[0,1.5,6],"camera":{"focalLength":40,"fStop":2}}"#)
        try call(#"{"op":"cutscene","name":"Push","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,2,8]}]}}"#)
        try call(#"{"op":"shot","sequence":"Push","name":"in","shot":{"name":"in","start":0,"end":120,"camera":"Lens"}}"#)
        try call(#"{"op":"cameraMove","sequence":"Push","kind":"dolly","camera":"Lens","from":0,"to":119,"distance":2}"#)
        let result = try call(#"{"op":"exportUSD","path":"push.usda","sequence":"Push","shot":"in","fps":30,"cameras":true,"tolerance":0.0001}"#)
        XCTAssertEqual(try result.at("/samples"), .integer(60))
        let text = try String(contentsOf: root.appendingPathComponent("Works/push.usda"), encoding: .utf8)
        XCTAssertTrue(text.contains("timeCodesPerSecond = 30"))
        XCTAssertTrue(text.contains("def Camera \"Lens\""))
        try call(#"{"op":"exportUSD","path":"x.usda","fps":0}"#, ok: false)
        try call(#"{"op":"exportUSD","path":"x.usda","tolerance":2}"#, ok: false)
        try call(#"{"op":"exportUSD","path":"x.usda","subdivision":true}"#, ok: false)
        try call(#"{"op":"exportUSD","path":"x.usda","shot":"in"}"#, ok: false)

        try call(#"{"op":"save"}"#)
        try call(#"{"op":"createProject","path":"Back","remember":false}"#)
        try call(#"{"op":"importUSD","source":"Works/push.usda","name":"Push","sequence":"Back","maxSamples":0}"#, ok: false)
        let report = try call(#"{"op":"importUSD","source":"Works/push.usda","name":"Push","cameras":true,"sequence":"Back","maxSamples":1000}"#)
        XCTAssertEqual(try report.at("/sequence"), .string("Back"))
        try call(#"{"op":"assert","path":"/entities/Lens/camera/focalLength","min":39.999,"max":40.001}"#)
        try call(#"{"op":"assert","path":"/cutscenes/Back/shots/0/camera","equals":"Lens"}"#)
        // The stage ends on frame 59 at 30 fps, which lasts until tick 120: the round trip keeps the length.
        try call(#"{"op":"assert","path":"/cutscenes/Back/duration","equals":120}"#)
    }

    func testImportUnderAnUnevenlyScaledParentKeepsTheWorldShape() throws {
        try call(#"{"op":"put","name":"Gem","position":[1.7,1,2.95],"yaw":0.6,"pitch":0.6,"roll":0.4,"mesh":"cube","scale":[0.18,0.18,0.18]}"#)
        try call(#"{"op":"exportUSD","path":"gem.usdz","root":"Gem","camera":false}"#)
        try call(#"{"op":"put","name":"Shelf","position":[4,0.5,4],"scale":[0.8,1,0.8]}"#)
        try call(#"{"op":"importUSD","source":"Works/gem.usdz","name":"GemProp","parent":"Shelf"}"#)
        // Scale composes per axis, never as shear, so the local scale divides the parent's out.
        let local = try XCTUnwrap(session.game.entities["Gem_2"]?.scale) - V3(0.225, 0.18, 0.225)
        XCTAssertLessThan(length(local), 1e-6)
        let gem = try XCTUnwrap(session.game.worldEntity("Gem")), copy = try XCTUnwrap(session.game.worldEntity("Gem_2"))
        let offset = copy.position - gem.position
        XCTAssertLessThan((offset * offset).sum(), 1e-10)
        XCTAssertLessThan(length(copy.scale - gem.scale), 1e-5)
        let a = gem.rotation, b = copy.rotation
        XCTAssertGreaterThan(abs(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w), 1 - 1e-6)
    }

    func testBinaryUSDAndMissingFilesReportClearly() throws {
        try Data("PXR-USDC".utf8).write(to: root.appendingPathComponent("prop.usdc"))
        let fault = try call(#"{"op":"importUSD","source":"prop.usdc","name":"Prop","convertBinary":false}"#, ok: false)
        guard case .string(let message) = try fault.at("/message") else { return XCTFail("\(fault)") }
        XCTAssertTrue(message.contains("Binary USD (.usdc) is not supported"), message)
        let autoFault = try call(#"{"op":"importUSD","source":"prop.usdc","name":"Prop"}"#, ok: false)
        guard case .string(let autoMsg) = try autoFault.at("/message") else { return XCTFail("\(autoFault)") }
        XCTAssertTrue(autoMsg.contains("Binary USD (.usdc)"), autoMsg)
        try call(#"{"op":"importUSD","source":"missing.usda","name":"Prop"}"#, ok: false)
        try call(#"{"op":"importUSD","source":"prop.usdc","name":"A/B"}"#, ok: false)
    }

    func testMCPDescribesUSDFields() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("No tools") }
        let export = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("exportUSD") })
        XCTAssertEqual(try export.at("/inputSchema/properties/ticks/type"), .string("integer"))
        XCTAssertEqual(try export.at("/inputSchema/properties/deforming/type"), .string("boolean"))
        XCTAssertEqual(try export.at("/inputSchema/required"), .array([.string("path")]))
        let load = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("importUSD") })
        XCTAssertEqual(try load.at("/inputSchema/properties/source/type"), .string("string"))
        XCTAssertEqual(try load.at("/inputSchema/properties/camera/type"), .string("boolean"))
        XCTAssertEqual(try export.at("/inputSchema/properties/fps/type"), .string("integer"))
        XCTAssertEqual(try export.at("/inputSchema/properties/tolerance/type"), .string("number"))
        XCTAssertEqual(try export.at("/inputSchema/properties/skeletons/type"), .string("boolean"))
        XCTAssertEqual(try load.at("/inputSchema/properties/sequence/type"), .string("string"))
        XCTAssertEqual(try load.at("/inputSchema/properties/maxSamples/type"), .string("integer"))
        XCTAssertEqual(try load.at("/inputSchema/properties/dome/type"), .string("boolean"))
    }
}
