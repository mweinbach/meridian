import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// A generated form has to be an ordinary model to every tool downstream of it.
final class FormDetailChainTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Yard","folders":{"models":"Art/Models"}}"#)
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":128,"heightMap":true}"#)
        try send(#"{"op":"generateForm","name":"Boulder","triangleBudget":6000,"unwrap":true,"form":{"kind":"displace","amplitude":0.08,"frequency":2.5,"seed":3,"children":[{"kind":"ellipsoid","radii":[0.6,0.4,0.5]}]}}"#)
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

    func testRefinesWithAHeightMapOnTopOfAForm() throws {
        let triangles = try XCTUnwrap(send(#"{"op":"inspectMesh","source":"Boulder"}"#).at("/parts/0/triangles")?.number)
        // Plain refinement quarters every triangle and keeps the solid sealed.
        let plain = try send(#"{"op":"generateMesh","name":"Finer","form":"refine","source":"Boulder","levels":1}"#)
        XCTAssertEqual(try plain.at("/triangles")?.number, triangles * 4)
        try assertSolid("Finer")
        // Displaced from the stone's height map through the form's own texture layout, two levels down.
        let rough = try send(#"{"op":"generateMesh","name":"Rough","form":"refine","source":"Boulder","levels":2,"heightMap":"Stone/height","displacement":0.01}"#)
        XCTAssertEqual(try rough.at("/triangles")?.number, triangles * 16)
        try assertSolid("Rough")
        // Against the same refinement left plain, the relief has moved the surface by millimetres.
        try send(#"{"op":"generateMesh","name":"Plain","form":"refine","source":"Boulder","levels":2}"#)
        let plainMesh = try XCTUnwrap(session.game.model("Plain")?.parts[0].mesh), relief = try XCTUnwrap(session.game.model("Rough")?.parts[0].mesh)
        XCTAssertEqual(relief.vertices.count, plainMesh.vertices.count)
        let moved = zip(relief.vertices, plainMesh.vertices).map { length($0.position - $1.position) }
        XCTAssertGreaterThan(moved.reduce(0, +) / Float(moved.count), 0.0005)
        XCTAssertLessThanOrEqual(moved.max() ?? 1, 0.0051, "at most half the displacement either way of the midpoint")
        // The file route: refineModel reads the written GLB itself.
        let refined = try send(#"{"op":"refineModel","source":"Art/Models/Boulder.glb","path":"@models/BoulderFine.glb","parts":[0],"registerAs":"BoulderFine"}"#)
        XCTAssertEqual(try refined.at("/triangles")?.number, triangles * 4)
        try assertSolid("BoulderFine")
    }

    func testDecimatesUnwrapsAndRepairsAForm() throws {
        let low = try send(#"{"op":"decimateMesh","name":"Low","source":"Boulder","ratio":0.25}"#)
        XCTAssertEqual(try low.at("/parts/0/reachedTarget"), .bool(true))
        XCTAssertLessThan(try XCTUnwrap(low.at("/parts/0/error")?.number), 0.02, "a quarter of the triangles within two centimetres")
        try assertSolid("Low")
        let layout = try send(#"{"op":"unwrapMesh","name":"LowUV","source":"Low"}"#)
        XCTAssertEqual(try layout.at("/parts/0/uv/flippedTriangles")?.number, 0)
        XCTAssertLessThan(try XCTUnwrap(layout.at("/parts/0/uv/angleDistortion")?.number), 1.1)
        try assertSolid("LowUV")
        // Nothing to mend: a form is already what repairMesh would make of it.
        let mended = try send(#"{"op":"repairMesh","name":"Mended","source":"Boulder"}"#)
        XCTAssertEqual(try mended.at("/parts/0/addedTriangles")?.number, 0)
        XCTAssertEqual(try mended.at("/parts/0/before/triangles"), try mended.at("/parts/0/topology/triangles"))
        XCTAssertEqual(try mended.at("/parts/0/flippedTriangles")?.number, 0)
        XCTAssertEqual(try mended.at("/parts/0/removedDegenerate")?.number, 0)
        // And forms combine exactly with the Boolean tool.
        try send(#"{"op":"generateForm","name":"Core","resolution":24,"form":{"kind":"cylinder","radius":0.15,"height":2}}"#)
        let bored = try send(#"{"op":"booleanMesh","name":"Bored","operation":"difference","a":"Boulder","b":"Core"}"#)
        XCTAssertGreaterThan(try XCTUnwrap(bored.at("/triangles")?.number), 0)
        try assertSolid("Bored")
    }

    func testAFormCollidesAsAHullADecompositionAndAMesh() throws {
        try send(#"{"op":"decimateMesh","name":"Low","source":"Boulder","ratio":0.25}"#)
        try send(#"{"op":"put","name":"Hull","mesh":"Boulder","position":[0,2,0],"body":"dynamic","collider":"hull"}"#)
        try send(#"{"op":"put","name":"Parts","mesh":"Low","position":[3,2,0],"body":"dynamic","collider":"decomposed"}"#)
        try send(#"{"op":"put","name":"Still","mesh":"Boulder","position":[6,2,0],"body":"kinematic","collider":"mesh"}"#)
        let solid = try XCTUnwrap(send(#"{"op":"inspectMesh","source":"Boulder"}"#).at("/parts/0/topology/volume")?.number)
        for name in ["Hull", "Parts"] {
            let report = try send(#"{"op":"colliderReport","name":"\#(name)"}"#)
            XCTAssertEqual(try XCTUnwrap(report.at("/volume")?.number), solid, accuracy: solid * 0.2, name)
        }
        let mesh = try send(#"{"op":"colliderReport","name":"Still"}"#)
        XCTAssertEqual(try mesh.at("/triangles"), try mesh.at("/sourceTriangles"), "a mesh collider keeps every triangle of the form")
        XCTAssertEqual(try XCTUnwrap(mesh.at("/sourceVolume")?.number), solid, accuracy: solid * 0.01)
        let hit = try send(#"{"op":"castRay","from":[6,5,0],"to":[6,0,0]}"#)
        XCTAssertEqual(try hit.at("/id"), .string("Still"))
        XCTAssertEqual(try hit.at("/point/1")?.number ?? 0, 2.38, accuracy: 0.03)
        // Dropped on a floor, the hull comes to rest on it instead of falling through.
        try send(#"{"op":"put","name":"Floor","mesh":"cube","position":[0,-0.5,0],"scale":[20,1,20],"solid":true}"#)
        try send(#"{"op":"step","ticks":240}"#)
        let rest = try XCTUnwrap(session.game.entities["Hull"]?.position.y)
        XCTAssertGreaterThan(rest, 0.2)
        XCTAssertLessThan(rest, 0.7)
    }
}
