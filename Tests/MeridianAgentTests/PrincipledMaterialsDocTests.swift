import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PrincipledMaterialsDocTests: XCTestCase {
    private func makeSession() throws -> (URL, AgentSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return (root, try AgentSession(workspace: root))
    }

    @discardableResult private func call(_ session: AgentSession, _ command: String, ok: Bool = true,
                                         file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    func testMaterialCommandSetsResetsExtractsAndValidatesPrincipledLayers() throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        try call(session, #"{"op":"createProject","path":"Lab","remember":false}"#)

        let created = try call(session, """
        {"op":"material","action":"set","name":"Coat","base":"carPaint","specular":1.2,"specularTint":[1,0.9,0.8],"ior":1.55,"sheen":0.3,"sheenRoughness":0.4,"sheenTint":[0.9,0.7,1],"opacity":0.85}
        """)
        XCTAssertEqual(try created.at("/clearcoat")?.number, 1.0)
        XCTAssertEqual(try created.at("/ior")?.number ?? 0, 1.55, accuracy: 1e-5)
        XCTAssertEqual(try created.at("/opacity")?.number ?? 0, 0.85, accuracy: 1e-5)

        let glass = try call(session, """
        {"op":"material","action":"set","name":"Emerald","base":"clearGlass","attenuationColor":[0.05,0.85,0.25],"attenuationDistance":0.5,"thinWalled":false}
        """)
        XCTAssertEqual(try glass.at("/transmission")?.number, 1.0)
        XCTAssertEqual(try glass.at("/thinWalled"), .bool(false))

        // Reset field to default (nil) via null
        try call(session, #"{"op":"material","action":"set","name":"Coat","opacity":null,"sheen":null}"#)
        let fetched = try call(session, #"{"op":"material","action":"get","name":"Coat"}"#)
        XCTAssertNil(try? fetched.at("/opacity"))
        XCTAssertNil(try? fetched.at("/sheen"))

        // Extract preserves principled layers
        try call(session, #"{"op":"put","name":"Ball","mesh":"sphere","visualMaterial":"Emerald"}"#)
        let extracted = try call(session, #"{"op":"material","action":"extract","name":"EmeraldCopy","entity":"Ball"}"#)
        XCTAssertEqual(try extracted.at("/transmission")?.number, 1.0)
        XCTAssertEqual(try extracted.at("/attenuationDistance")?.number ?? 0, 0.5, accuracy: 1e-5)

        // Validation errors are clear and leave state untouched
        for bad in [
            #"{"op":"material","action":"set","name":"Bad","ior":0.5}"#,
            #"{"op":"material","action":"set","name":"Bad","specular":3.0}"#,
            #"{"op":"material","action":"set","name":"Bad","clearcoat":1.5}"#,
            #"{"op":"material","action":"set","name":"Bad","sheenTint":[1,2,0]}"#,
            #"{"op":"material","action":"set","name":"Bad","attenuationDistance":0}"#,
            #"{"op":"material","action":"set","name":"Bad","subsurfaceRadius":[0,0.2,0.1]}"#,
            #"{"op":"material","action":"set","name":"Bad","opacity":-0.2}"#,
        ] {
            let err = try call(session, bad, ok: false)
            XCTAssertNotNil(try? err.at("/message"))
        }

        // MCP schema exposes all 16 principled fields
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let listed = try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8))))
        guard case .array(let tools) = try listed.at("/result/tools") else { return XCTFail("Missing tools") }
        let props = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("material") }?.at("/inputSchema/properties"))
        for field in ["specular", "specularTint", "ior", "clearcoat", "clearcoatRoughness",
                      "sheen", "sheenRoughness", "sheenTint", "transmission", "attenuationColor",
                      "attenuationDistance", "thinWalled", "subsurface", "subsurfaceRadius",
                      "subsurfaceScale", "opacity",
                      "anisotropy", "anisotropyRotation", "energyCompensation",
                      "clearcoatMap", "sheenMap", "transmissionMap", "opacityMap"] {
            XCTAssertNotNil(try? props.at("/\(field)"), "MCP missing material.\(field)")
        }

        // New PBR upgrade fields: set, get, reset, and validate.
        let texURL = root.appendingPathComponent("Lab/mask.png")
        try HDRFrame.png(width: 2, height: 2, rgb: Array(repeating: 255, count: 12)).write(to: texURL)
        try call(session, #"{"op":"asset","name":"mask","kind":"texture","path":"mask.png"}"#)
        let brushed = try call(session, """
        {"op":"material","action":"set","name":"Brushed","base":"steel","anisotropy":0.8,"anisotropyRotation":0.25,"energyCompensation":true,"clearcoatMap":"mask","sheenMap":"mask","transmissionMap":"mask","opacityMap":"mask"}
        """)
        XCTAssertEqual(try brushed.at("/anisotropy")?.number ?? -1, 0.8, accuracy: 1e-5)
        XCTAssertEqual(try brushed.at("/anisotropyRotation")?.number ?? -1, 0.25, accuracy: 1e-5)
        XCTAssertEqual(try brushed.at("/energyCompensation"), .bool(true))
        XCTAssertEqual(try brushed.at("/clearcoatMap"), .string("mask"))
        try call(session, #"{"op":"material","action":"set","name":"Brushed","anisotropy":null,"energyCompensation":null,"opacityMap":null}"#)
        let cleared = try call(session, #"{"op":"material","action":"get","name":"Brushed"}"#)
        XCTAssertNil(try? cleared.at("/anisotropy"))
        XCTAssertNil(try? cleared.at("/energyCompensation"))
        XCTAssertNil(try? cleared.at("/opacityMap"))
        for bad in [
            #"{"op":"material","action":"set","name":"Bad","anisotropy":1.5}"#,
            #"{"op":"material","action":"set","name":"Bad","anisotropyRotation":-0.1}"#,
            #"{"op":"material","action":"set","name":"Bad","clearcoatMap":" "}"#,
        ] {
            XCTAssertNotNil(try? call(session, bad, ok: false).at("/message"))
        }
    }

    func testMaterialsDocShowcaseRuns() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("Docs/Materials.md"), encoding: .utf8)
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        var inBlock = false, ran = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            try call(session, trimmed)
            ran += 1
        }
        XCTAssertGreaterThanOrEqual(ran, 8, "Expected runnable jsonl showcase in Docs/Materials.md")
        let png = root.appendingPathComponent("principled-showcase.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: png.path), "Showcase did not write principled-showcase.png")
        XCTAssertGreaterThan(try Data(contentsOf: png).count, 1000)
    }
}
