import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Forms with sharp, wandering creases take a height map through refinement
/// to a million triangles, as smooth forms always could.
final class FormRefineCreaseTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Quarry"}"#)
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":512,"heightMap":true}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func assertSolid(_ model: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let topology = try XCTUnwrap(send(#"{"op":"inspectMesh","source":"\#(model)","merge":true}"#).at("/parts/0/topology"))
        for key in ["isClosed", "isOriented", "isManifold"] { XCTAssertEqual(try topology.at("/" + key), .bool(true), "\(model) \(key)", file: file, line: line) }
        XCTAssertEqual(try topology.at("/degenerateTriangles")?.number, 0, model, file: file, line: line)
        XCTAssertEqual(try topology.at("/shells")?.number, 1, model, file: file, line: line)
    }

    static let ridged = #"{"kind":"displace","noise":"ridged","amplitude":0.1,"frequency":2,"seed":4,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}"#

    private func refinesToAMillion(_ name: String, _ form: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let built = try send(#"{"op":"generateForm","name":"\#(name)","triangleBudget":75000,"unwrap":true,"form":\#(form)}"#)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(built.at("/minimumQuality")?.number), 0.1, name, file: file, line: line)
        try assertSolid(name, file: file, line: line)
        let fine = try send(#"{"op":"generateMesh","name":"\#(name) fine","form":"refine","source":"\#(name)","levels":2,"heightMap":"Stone/height","displacement":0.002}"#)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(fine.at("/triangles")?.number), 1_000_000, name, file: file, line: line)
        try assertSolid("\(name) fine", file: file, line: line)
    }

    func testARidgedRockRefinesToAMillionTriangles() throws {
        try refinesToAMillion("Ridged", Self.ridged)
        // As first meshed, before needles were mended, the same chain was refused.
        try send(#"{"op":"generateForm","name":"Raw","triangleBudget":75000,"unwrap":true,"tidy":false,"form":\#(Self.ridged)}"#)
        let refused = try send(#"{"op":"generateMesh","name":"Raw fine","form":"refine","source":"Raw","levels":2,"heightMap":"Stone/height","displacement":0.002}"#, ok: false)
        guard case .string(let message)? = try refused.at("/message") else { return XCTFail("no message") }
        XCTAssertTrue(message.contains("collapsed or inverted"), message)
    }

    func testACellularRockRefinesToAMillionTriangles() throws {
        try refinesToAMillion("Cellular", #"{"kind":"displace","noise":"cellular","amplitude":0.08,"frequency":3,"seed":2,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}"#)
    }

    func testABoxWithDiagonalCreasesRefinesToAMillionTriangles() throws {
        try refinesToAMillion("Tilted", #"{"kind":"box","size":[1,0.6,0.8],"yaw":0.3,"pitch":0.2,"roll":0.5}"#)
    }
}
