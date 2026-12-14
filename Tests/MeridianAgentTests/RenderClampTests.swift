import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The optional limit on what a path sample gathers after a blurry bounce,
/// from the render operation and from a render job item.
final class RenderClampTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    private func luminance(_ result: JSON) throws -> Double {
        switch try result.at("/meanLuminance") {
        case .real(let value)?: return value
        case .integer(let value)?: return Double(value)
        default: XCTFail("no luminance in \(result)"); return 0
        }
    }

    func testSchemaListsClampOnRenderAndOnJobItems() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("MCP tools missing") }
        let render = try XCTUnwrap(tools.first { try $0.at("/name") == .string("render") })
        XCTAssertEqual(try render.at("/inputSchema/properties/clamp/exclusiveMinimum"), .integer(0))
        let job = try XCTUnwrap(tools.first { try $0.at("/name") == .string("renderJob") })
        XCTAssertEqual(try job.at("/inputSchema/properties/job/properties/items/items/properties/clamp/maximum"), .integer(65504))
    }

    /// A lamp under a slab, over a pale floor, with the sun off: the floor is
    /// lit directly, the underside of the slab mostly by light off the floor.
    func testRenderClampDimsBouncedLightOnlyAndNeedsSamples() throws {
        try call(#"{"op":"environment","sunColor":[0,0,0]}"#)
        try call(#"{"op":"put","name":"Floor","mesh":"cube","position":[0,29.5,0],"scale":[8,1,8],"color":[0.9,0.9,0.9],"roughness":1}"#)
        try call(#"{"op":"put","name":"Slab","mesh":"cube","position":[0,32.2,0],"scale":[8,0.2,8],"color":[0.9,0.9,0.9],"roughness":1}"#)
        try call(#"{"op":"put","name":"Lamp","mesh":"cube","position":[0,32,0],"scale":[0.5,0.2,0.5],"color":[0,0,0],"emission":[1,1,1],"emissionStrength":40}"#)
        let shot = #""viewpoint":{"position":[0,31,3.5],"lookAt":[0,31.2,0],"fovY":0.9},"width":32,"height":24,"samples":16,"bounces":3"#
        let free = try call("{\"op\":\"render\",\(shot)}")
        let loose = try call("{\"op\":\"render\",\(shot),\"clamp\":65504}")
        let tight = try call("{\"op\":\"render\",\(shot),\"clamp\":0.01}")
        XCTAssertEqual(try luminance(loose), try luminance(free))
        XCTAssertLessThan(try luminance(tight), try luminance(free) * 0.98)
        XCTAssertGreaterThan(try luminance(tight), try luminance(free) * 0.3)
        try call(#"{"op":"render","width":32,"height":24,"clamp":1}"#, ok: false)
        try call("{\"op\":\"render\",\(shot),\"clamp\":0}", ok: false)
    }

    func testJobItemCarriesClampOnlyForPathTracing() throws {
        var item = RenderJobItem(output: "f.####.exr")
        item.renderer = .cpuPath
        XCTAssertNil(try item.plan().clamp)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(item), as: UTF8.self).contains("clamp"))
        item.clamp = 4
        XCTAssertEqual(try item.plan().clamp, 4)
        let read = try JSONDecoder().decode(RenderJobItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(read.clamp, 4)
        item.clamp = 0
        XCTAssertThrowsError(try item.plan())
        item.clamp = 4
        item.renderer = .software
        XCTAssertThrowsError(try item.plan())
    }
}
