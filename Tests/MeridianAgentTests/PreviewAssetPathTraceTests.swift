import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PreviewAssetPathTraceTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"shape","name":"orb","kind":"sphere","radius":0.5,"segments":16}"#)
    }

    override func tearDownWithError() throws {
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func call(_ command: String, ok: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    func testSchemaListsPathTraceFieldsAndRequiresSamplesForBounces() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let raw = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: raw)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        let preview = try XCTUnwrap(tools.first { try $0.at("/name") == .string("previewAsset") })
        let props = try XCTUnwrap(preview.at("/inputSchema/properties"))
        XCTAssertEqual(try props.at("/samples/type"), .string("integer"))
        XCTAssertEqual(try props.at("/samples/minimum"), .integer(RayRenderer.sampleRange.lowerBound))
        XCTAssertEqual(try props.at("/samples/maximum"), .integer(RayRenderer.sampleRange.upperBound))
        XCTAssertEqual(try props.at("/bounces/type"), .string("integer"))
        XCTAssertEqual(try props.at("/bounces/minimum"), .integer(RayRenderer.bounceRange.lowerBound))
        XCTAssertEqual(try props.at("/bounces/maximum"), .integer(RayRenderer.bounceRange.upperBound))
        XCTAssertEqual(try props.at("/denoise/type"), .string("boolean"))
        XCTAssertEqual(try props.at("/clamp/type"), .string("number"))
        XCTAssertEqual(try props.at("/clamp/exclusiveMinimum"), .integer(0))
        XCTAssertEqual(try props.at("/clamp/maximum"), .integer(65504))
        XCTAssertEqual(try preview.at("/inputSchema/if/required"), .array([.string("bounces")]))
        XCTAssertEqual(try preview.at("/inputSchema/then/required"), .array([.string("samples")]))
    }

    func testOmittedSamplesStaysRasterAndDeterministic() throws {
        let a = try call(#"{"op":"previewAsset","name":"orb","width":96,"height":96}"#)
        let b = try call(#"{"op":"previewAsset","name":"orb","width":96,"height":96,"denoise":false}"#)
        XCTAssertEqual(try a.at("/fingerprint"), try b.at("/fingerprint"))
        XCTAssertEqual(try a.at("/renderer"), .string("Software"))
        XCTAssertNil(try? a.at("/samples"))
        XCTAssertNil(try? a.at("/bounces"))
    }

    func testSoftwarePathTraceSingleViewAndContactSheet() throws {
        let single = try call(#"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":4}"#)
        XCTAssertEqual(try single.at("/renderer"), .string("CPU path tracing"))
        XCTAssertEqual(try single.at("/samples"), .integer(4))
        XCTAssertEqual(try single.at("/bounces"), .integer(4))
        let repeatSingle = try call(#"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":4,"bounces":4}"#)
        XCTAssertEqual(try single.at("/fingerprint"), try repeatSingle.at("/fingerprint"))

        let clamped = try call(#"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":4,"bounces":2,"clamp":2.5}"#)
        XCTAssertEqual(try clamped.at("/samples"), .integer(4))
        XCTAssertEqual(try clamped.at("/bounces"), .integer(2))
        if case .real(let lum)? = try clamped.at("/meanLuminance") {
            XCTAssertGreaterThan(lum, 0)
        } else {
            XCTFail("expected meanLuminance")
        }

        let sheet = try call(#"{"op":"previewAsset","name":"orb","width":120,"height":64,"views":["front","threeQuarter"],"samples":2,"bounces":2,"png":"orb-pt.png"}"#)
        XCTAssertEqual(try sheet.at("/renderer"), .string("CPU path tracing"))
        XCTAssertEqual(try sheet.at("/samples"), .integer(2))
        XCTAssertEqual(try sheet.at("/bounces"), .integer(2))
        guard case .array(let pictures) = try sheet.at("/pictures") else { return XCTFail("missing pictures") }
        XCTAssertEqual(pictures.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("orb-pt.png").path))

        // Path-traced output differs from raster output.
        let raster = try call(#"{"op":"previewAsset","name":"orb","width":64,"height":64}"#)
        XCTAssertNotEqual(try single.at("/fingerprint"), try raster.at("/fingerprint"))
    }

    func testValidationRefusesInvalidArgumentsAndTextures() throws {
        let invalid = [
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"bounces":2}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"clamp":2}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"clamp":0}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"clamp":-1}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"clamp":70000}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":0}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":5000}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"bounces":0}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"bounces":17}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"samples":2,"denoise":true}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"backend":"software","samples":2,"denoise":true}"#,
            #"{"op":"previewAsset","name":"orb","width":64,"height":64,"denoise":true}"#,
        ]
        for command in invalid {
            _ = try call(command, ok: false)
        }

        // Textures refuse path-tracing fields.
        try call(#"{"op":"paintTexture","name":"swatch","width":16,"height":16,"background":[0.5,0.2,0.1],"layers":[{"shape":"rectangle","points":[[0,0],[1,1]],"color":[0.25,0.1,0.02]}]}"#)
        let badTexture = [
            #"{"op":"previewAsset","name":"swatch","width":16,"height":16,"samples":2}"#,
            #"{"op":"previewAsset","name":"swatch","width":16,"height":16,"denoise":true}"#,
            #"{"op":"previewAsset","name":"swatch","width":16,"height":16,"clamp":2}"#,
            #"{"op":"previewAsset","name":"swatch","width":16,"height":16,"bounces":2}"#,
        ]
        for command in badTexture {
            _ = try call(command, ok: false)
        }
    }

    func testMetalPathTraceOrUnavailable() throws {
        #if os(macOS)
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let res = try call(#"{"op":"previewAsset","name":"orb","width":96,"height":96,"backend":"metal","samples":4,"denoise":true}"#)
        guard case .string(let name)? = try res.at("/renderer") else { return XCTFail("missing renderer") }
        XCTAssertTrue(name.hasPrefix("Metal path tracing"), name)
        XCTAssertEqual(try res.at("/samples"), .integer(4))
        XCTAssertEqual(try res.at("/bounces"), .integer(4))

        let sheet = try call(#"{"op":"previewAsset","name":"orb","width":160,"height":96,"views":["front","threeQuarter"],"backend":"metal","samples":4,"bounces":3,"denoise":true,"clamp":8}"#)
        XCTAssertEqual(try sheet.at("/samples"), .integer(4))
        XCTAssertEqual(try sheet.at("/bounces"), .integer(3))
        if case .real(let lum)? = try sheet.at("/meanLuminance") {
            XCTAssertGreaterThan(lum, 0)
        } else {
            XCTFail("expected meanLuminance")
        }
        #else
        let err = try call(#"{"op":"previewAsset","name":"orb","width":64,"height":64,"backend":"metal","samples":2}"#, ok: false)
        XCTAssertEqual(try err.at("/code"), .string("unavailable"))
        #endif
    }
}
