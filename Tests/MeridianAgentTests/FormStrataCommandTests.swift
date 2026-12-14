import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The strata and fracture nodes reach agents through generateForm and formNodes.
final class FormStrataCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    func testALayeredBrokenBlockBuildsAsOneSolid() throws {
        let reference = try send(#"{"op":"formNodes","kind":"strata"}"#)
        XCTAssertEqual(try reference.at("/kinds/0/kind"), .string("strata"))
        XCTAssertNotNil(try send(#"{"op":"formNodes","kind":"fracture"}"#).at("/kinds/0/fields/count"))
        try send(#"{"op":"generateForm","name":"Ledge","detail":0.04,"form":{"kind":"strata","thickness":0.25,"amplitude":0.05,"children":[{"kind":"fracture","count":6,"amplitude":0.2,"seed":3,"children":[{"kind":"box","size":[2,1.5,1]}]}]}}"#)
        let topology = try XCTUnwrap(send(#"{"op":"inspectMesh","source":"Ledge","merge":true}"#).at("/parts/0/topology"))
        for key in ["isClosed", "isOriented", "isManifold"] { XCTAssertEqual(try topology.at("/" + key), .bool(true), key) }
        XCTAssertEqual(try topology.at("/shells")?.number, 1)
        guard case .string(let message)? = try send(#"{"op":"generateForm","name":"Bad","form":{"kind":"strata","count":3,"children":[{"kind":"sphere"}]}}"#, ok: false).at("/message") else { return XCTFail("no message") }
        XCTAssertTrue(message.contains("count"), message)
    }
}
