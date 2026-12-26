import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/PolygonModeling.md and checks what the prose claims.
final class PolygonModelingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/PolygonModeling.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 14)
        let edited = results[13]
        XCTAssertNotNil(try edited.at("/Left"))
        XCTAssertNotNil(try edited.at("/Right"))
        XCTAssertNotEqual(try edited.at("/Left"), try edited.at("/Right"))
        let crate = results[2]
        XCTAssertEqual(try crate.at("/topology/vertices"), .integer(96))
        XCTAssertEqual(try crate.at("/topology/edges"), .integer(224))
        XCTAssertEqual(try crate.at("/topology/faces"), .integer(130))
        for (i, euler) in [(2, 2), (5, 2), (8, 0), (9, 0)] {
            XCTAssertEqual(try results[i].at("/topology/closed"), .bool(true), "result \(i)")
            XCTAssertEqual(try results[i].at("/topology/euler"), .integer(euler), "result \(i)")
            XCTAssertEqual(try results[i].at("/topology/shells"), .integer(1), "result \(i)")
        }
        let chair = results[5]
        XCTAssertEqual(try chair.at("/selection/count"), .integer(25))
        XCTAssertEqual(try chair.at("/topology/bounds/0/1")?.number ?? 0, -0.44, accuracy: 1e-5)
        XCTAssertEqual(try chair.at("/topology/bounds/1/1")?.number ?? 0, 0.47, accuracy: 1e-5)
        XCTAssertEqual(try results[9].at("/topology/faces"), .integer(2112))
        let obj = try String(contentsOf: root.appendingPathComponent("mug.obj"), encoding: .utf8)
        XCTAssertEqual(obj.split(separator: "\n").filter { $0.hasPrefix("f ") }.count, 2112)
        // Creases hold the rim and base heights through subdivision.
        XCTAssertEqual(try results[9].at("/topology/bounds/1/1")?.number ?? 0, 0.05, accuracy: 1e-5)
        XCTAssertEqual(try results[9].at("/topology/bounds/0/1")?.number ?? 0, -0.05, accuracy: 1e-5)
    }

    func testAgentSpinExtrudeAlongPathAndGLTFPart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func call(_ cmd: String, ok: Bool = true) throws -> JSON {
            let r = try session.execute(Data(cmd.utf8))
            XCTAssertEqual(r.ok, ok, String(decoding: r.response.prefix(512), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: r.response).at(ok ? "/result" : "/error") ?? .null
        }
        try call(#"{"op":"createProject","path":"Poly","remember":false}"#)
        // Curve + extrudeAlongPath.
        try call(#"{"op":"shape","name":"rail","kind":"curve","curve":{"splines":[{"kind":"poly","points":[{"position":[0,0,0]},{"position":[0,1,0]},{"position":[1,2,0]}]}],"bevel":{"radius":0.01}}}"#)
        try call(#"{"op":"shape","name":"tube","kind":"box","radius":0.2,"height":0.4,"edits":[{"kind":"extrudeAlongPath","select":{"kind":"normal","element":"face","direction":[0,1,0]},"curve":"rail","steps":8,"twist":0.5,"taper":0.6}]}"#)
        let tube = try call(#"{"op":"shapeTopology","name":"tube"}"#)
        XCTAssertEqual(try tube.at("/topology/closed"), .bool(true))
        // Spin extended fields.
        try call(#"{"op":"shape","name":"ring","kind":"plane","radius":0.2,"height":0.4,"edits":[{"kind":"transform","offset":[1,0,0],"rotation":[1.5707963,0,0]},{"kind":"spin","steps":12,"angle":6.2831853,"autoMerge":true}]}"#)
        let spun = try call(#"{"op":"shapeTopology","name":"ring"}"#)
        XCTAssertEqual(try spun.at("/topology/closed"), .bool(true))

        // glTF with two named nodes sharing a material -> shape kind "mesh" with model + part.
        let pts: [Float] = [
            0, 0, 0, 1, 0, 0, 0, 1, 0,  0, 0, 0, 0, 1, 0, 0, 0, 1,
            0, 0, 0, 0, 0, 1, 1, 0, 0,  1, 0, 0, 0, 0, 1, 0, 1, 0,
            4, 0, 0, 5, 0, 0, 4, 1, 0,  4, 0, 0, 4, 1, 0, 4, 0, 1,
            4, 0, 0, 4, 0, 1, 5, 0, 0,  5, 0, 0, 4, 0, 1, 4, 1, 0,
        ]
        let bin = pts.withUnsafeBytes { Data($0) }
        let doc: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0, 1]]],
            "nodes": [["name": "LeftTet", "mesh": 0], ["name": "RightTet", "mesh": 1]],
            "buffers": [["byteLength": bin.count, "uri": "data:application/octet-stream;base64," + bin.base64EncodedString()]],
            "bufferViews": [["buffer": 0, "byteOffset": 0, "byteLength": bin.count]],
            "accessors": [
                ["bufferView": 0, "byteOffset": 0, "componentType": 5126, "count": 12, "type": "VEC3"],
                ["bufferView": 0, "byteOffset": 12 * 12, "componentType": 5126, "count": 12, "type": "VEC3"],
            ],
            "meshes": [
                ["primitives": [["attributes": ["POSITION": 0]]]],
                ["primitives": [["attributes": ["POSITION": 1]]]],
            ],
        ]
        try JSONSerialization.data(withJSONObject: doc).write(to: root.appendingPathComponent("Poly/tets.gltf"))
        try call(#"{"op":"asset","name":"tets","kind":"model","path":"tets.gltf"}"#)
        try call(#"{"op":"shape","name":"right","kind":"mesh","model":"tets","part":"RightTet"}"#)
        let right = try call(#"{"op":"shapeTopology","name":"right"}"#)
        XCTAssertEqual(try right.at("/topology/bounds/0/0")?.number ?? -1, 4, accuracy: 1e-4)
        let err = try call(#"{"op":"shape","name":"bad","kind":"mesh","model":"tets","part":"Nope"}"#, ok: false)
        let msg: String
        if case .string(let s) = try err.at("/message") { msg = s } else { msg = "" }
        XCTAssertTrue(msg.contains("Nope") && msg.contains("RightTet"), msg)
        // Conflicting source + model is rejected.
        _ = try call(#"{"op":"shape","name":"dup","kind":"mesh","source":"tets","model":"tets"}"#, ok: false)
    }
}
