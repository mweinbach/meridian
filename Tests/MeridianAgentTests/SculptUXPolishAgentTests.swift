import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SculptUXPolishAgentTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let decoded = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(decoded.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func errorMessage(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .string(let text)? = try send(json, ok: false, file: file, line: line).at("/message") else { return "" }
        return text
    }

    private func registerTwoPartModel(as name: String = "prop") throws {
        let left = try ShapeRecipe(kind: "box", radius: 0.4, height: 0.8).build()
        let right = Mesh(vertices: left.vertices.map { Vertex(position: $0.position + V3(1.4, 0, 0), normal: $0.normal, uv: $0.uv) },
                         indices: left.indices)
        let model = Model(parts: [
            Model.Part(mesh: left, material: Material(color: V3(0.95, 0.1, 0.1), roughness: 0.3), materialName: "Red"),
            Model.Part(mesh: right, material: Material(color: V3(0.1, 0.2, 0.95), metallic: 0.9, roughness: 0.2), materialName: "Blue"),
        ])
        _ = session.game.register(model: model, as: name)
    }

    func testSculptCreateAndMultiresCreateKeepModelMaterials() throws {
        try registerTwoPartModel()
        try send(#"{"op":"sculptCreate","name":"s","model":"prop","subdivide":1}"#)
        XCTAssertEqual(session.game.sculptMaterials("s").count, 2)
        XCTAssertEqual(session.game.sculptMaterials("s")[0].name, "Red")
        XCTAssertEqual(session.game.sculptMaterials("s")[1].name, "Blue")

        // Preview in scene shading succeeds using the carried parts.
        var rendered: HDRFrame?
        session.onRender = { frame, _, _ in rendered = frame }
        try send(#"{"op":"sculptInfo","name":"s","preview":{"views":["front"],"width":128,"height":128,"shading":"scene"}}"#)
        session.onRender = nil
        XCTAssertNotNil(rendered)

        // multiresCreate also keeps materials, and multiresExport(kind: shape) keeps them too.
        try send(#"{"op":"multiresCreate","name":"mr","model":"prop","levels":1}"#)
        XCTAssertEqual(session.game.sculptMaterials("mr").count, 2)
        try send(#"{"op":"multiresExport","name":"mr","as":"mrShape","kind":"shape","level":0}"#)
        XCTAssertEqual(session.game.sculptMaterials("mrShape").count, 2)

        // previewAsset succeeds with carried parts.
        try send(#"{"op":"previewAsset","name":"s","width":64,"height":64}"#)
    }

    func testSculptStrokesAcceptTiltAndRotationAndMatchEngine() throws {
        try send(#"{"op":"sculptCreate","name":"ball","mesh":"sphere","subdivide":2}"#)
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","tiltStrength":0.8,"stroke":{"radius":0.3,"strength":0.9,"samples":[{"position":[0,0,1],"pressure":1,"tilt":[0.7,-0.2],"rotation":0.4}]}}]}"#)
        var direct = try Sculpt(Mesh.sphere()).subdivided(levels: 2)
        var stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0, 1), pressure: 1, tilt: V2(0.7, -0.2), rotation: 0.4)], radius: 0.3, strength: 0.9))
        stroke.tiltStrength = 0.8
        try direct.apply(stroke)
        var fromAgent = try XCTUnwrap(session.game.sculpt("ball"))
        XCTAssertEqual(fromAgent.contentKey(), direct.contentKey())

        // Path-level tilt and rotation arrays also work.
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"clay","stroke":{"radius":0.25,"strength":0.6},"path":{"points":[[0,0,1],[0.3,0,0.95]],"tilt":[[0.5,0],[-0.5,0]],"rotation":[0.1,0.5]}}]}"#)
    }

    func testSculptProbeAndPathReportPerRayMisses() throws {
        try send(#"{"op":"sculptCreate","name":"ball","mesh":"sphere","subdivide":2}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6}}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","combine":"add","direction":[0,-1,0],"angle":0.6}}"#)
        try send(#"{"op":"sculptGroups","name":"ball","groups":{"kind":"mask","group":2}}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        try send(#"{"op":"sculptGroups","name":"ball","hide":[2]}"#)

        // Mixed probe: hit (0), outside (1), hidden (2), behind (3), hit (4).
        let probe = try send(#"""
        {"op":"sculptProbe","name":"ball","points":[
            {"from":[0,0,3],"direction":[0,0,-1]},
            {"from":[4,0,3],"direction":[0,0,-1]},
            {"from":[0,3,0],"direction":[0,-1,0]},
            {"from":[0,0,3],"direction":[0,0,1]},
            {"from":[3,0,0],"direction":[-1,0,0]}
        ]}
        """#)
        XCTAssertEqual(try probe.at("/points/0/hit"), .bool(true))
        XCTAssertNotNil(try probe.at("/points/0/position"))
        XCTAssertEqual(try probe.at("/points/1/hit"), .bool(false))
        XCTAssertEqual(try probe.at("/points/1/miss"), .string("outside"))
        XCTAssertNotNil(try probe.at("/points/1/nearest"))
        XCTAssertEqual(try probe.at("/points/2/hit"), .bool(false))
        XCTAssertEqual(try probe.at("/points/2/miss"), .string("hidden"))
        XCTAssertEqual(try probe.at("/points/3/hit"), .bool(false))
        XCTAssertEqual(try probe.at("/points/3/miss"), .string("behind"))
        XCTAssertEqual(try probe.at("/points/4/hit"), .bool(true))
        // Pair indices remap back to original input indices 0 and 4.
        XCTAssertEqual(try probe.at("/pairs/0/from"), .integer(0))
        XCTAssertEqual(try probe.at("/pairs/0/to"), .integer(4))

        // All-miss still refuses with "meets nothing".
        let err = try errorMessage(#"{"op":"sculptProbe","name":"ball","points":[{"from":[4,0,3],"direction":[0,0,-1]}]}"#)
        XCTAssertTrue(err.contains("meets nothing"), err)

        // Mixed-ray stroke path keeps hits and reports miss.
        let stroke = try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.25,"strength":0.5},"path":{"points":[{"from":[4,0,3],"direction":[0,0,-1]},{"from":[0,0,3],"direction":[0,0,-1]}],"pressure":[0.2,0.8]}}]}"#)
        XCTAssertEqual(try stroke.at("/strokes/0/misses/0/index"), .integer(0))
        XCTAssertEqual(try stroke.at("/strokes/0/misses/0/reason"), .string("outside"))

        // Partial-miss landmarks sets valid ones and reports missed ones.
        let lm = try send(#"{"op":"sculptLandmarks","name":"ball","set":{"good":{"from":[0,0,3],"direction":[0,0,-1]},"bad":{"from":[4,0,3],"direction":[0,0,-1]}}}"#)
        XCTAssertNotNil(try lm.at("/landmarks/good"))
        XCTAssertEqual(try lm.at("/missed/0/name"), .string("bad"))
        XCTAssertEqual(try lm.at("/missed/0/reason"), .string("outside"))

        // Gradient mask with one missed endpoint snaps to nearest and reports missed.
        let mask = try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"gradient","from":{"from":[0,0,3],"direction":[0,0,-1]},"to":{"from":[4,0,3],"direction":[0,0,-1]}}}"#)
        XCTAssertEqual(try mask.at("/missed/0/name"), .string("to"))
    }

    func testUnknownEnumValuesNameFieldSayUnknownAndListAllowed() throws {
        try send(#"{"op":"sculptCreate","name":"ball","mesh":"sphere","subdivide":1}"#)
        let cases: [(json: String, field: String, allowed: String)] = [
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"bogus","stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#, "brush", "draw"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"falloff":"bogus"},"path":{"points":[[0,0,1]]}}]}"#, "falloff", "smooth"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"symmetry":{"mirror":["q"]}},"path":{"points":[[0,0,1]]}}]}"#, "mirror", "x, y, z"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"symmetry":{"axis":"q"}},"path":{"points":[[0,0,1]]}}]}"#, "axis", "x, y, z"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","alpha":{"texture":"t","rotation":"spin"},"stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#, "rotation", "tilt"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","detail":{"sizing":"bogus","size":0.05},"stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#, "sizing", "constant"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","detail":{"mode":"bogus","size":0.05},"stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#, "mode", "refine"),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","detail":{"timing":"bogus","size":0.05},"stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#, "timing", "before"),
            (#"{"op":"sculptFilter","name":"ball","filter":{"kind":"bogus"}}"#, "filter", "smooth"),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"bogus"}}"#, "mask", "lasso"),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear","combine":"bogus"}}"#, "combine", "replace"),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"select","selector":{"kind":"bogus"}}}"#, "selector", "all"),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"select","selector":{"kind":"all","element":"bogus"}}}"#, "element", "face"),
            (#"{"op":"sculptGroups","name":"ball","groups":{"kind":"bogus"}}"#, "group", "parts"),
            (#"{"op":"sculptSymmetrize","name":"ball","axis":"q"}"#, "axis", "x, y, z"),
            (#"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"bogus"}"#, "side", "positive"),
            (#"{"op":"sculptForm","name":"ball","mode":"bogus","form":{"kind":"sphere","radius":0.2}}"#, "mode", "carve"),
            (#"{"op":"sculptForm","name":"ball","mode":"add","symmetry":"q","form":{"kind":"sphere","radius":0.2}}"#, "symmetry", "x, y, z"),
            (#"{"op":"sculptDetailFlood","name":"ball","size":0.08,"mode":"bogus"}"#, "mode", "refine"),
            (#"{"op":"sculptTrim","name":"ball","box":[[0.1,0.1],[0.9,0.9]],"view":"front","mode":"bogus"}"#, "mode", "remove"),
            (#"{"op":"sculptInfo","name":"ball","preview":{"views":["front"],"show":"bogus"}}"#, "show", "mask"),
            (#"{"op":"sculptInfo","name":"ball","preview":{"views":["front"],"backend":"bogus"}}"#, "backend", "software"),
            (#"{"op":"sculptInfo","name":"ball","preview":{"views":["front"],"shading":"bogus"}}"#, "shading", "clay"),
            (#"{"op":"sculptInfo","name":"ball","preview":{"views":["front"],"matcap":"bogus"}}"#, "matcap", "redWax"),
            (#"{"op":"sculptInfo","name":"ball","preview":{"views":["bogus"]}}"#, "view", "front"),
        ]
        for item in cases {
            let msg = try errorMessage(item.json)
            XCTAssertFalse(msg.contains("Cannot initialize"), "Raw decode error: \(msg)")
            XCTAssertTrue(msg.localizedCaseInsensitiveContains("unknown"), "Missing 'unknown' in: \(msg)")
            XCTAssertTrue(msg.localizedCaseInsensitiveContains(item.field), "Missing field '\(item.field)' in: \(msg)")
            XCTAssertTrue(msg.contains(item.allowed), "Missing allowed '\(item.allowed)' in: \(msg)")
        }

        // Multires enum checks.
        try send(#"{"op":"multiresCreate","name":"mr","mesh":"sphere","levels":1}"#)
        let badKind = try errorMessage(#"{"op":"multiresExport","name":"mr","as":"x","kind":"bogus"}"#)
        XCTAssertTrue(badKind.contains("Unknown") && badKind.contains("kind") && badKind.contains("mesh") && badKind.contains("shape"), badKind)
        let badExr = try errorMessage(#"{"op":"multiresBake","name":"mr","as":"b","exr":["bogus"]}"#)
        XCTAssertTrue(badExr.contains("Unknown") && badExr.contains("exr") && badExr.contains("height"), badExr)
    }

    func testSculptingDocPreviewImagesAreSmallAndBounded() throws {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Docs/Previews/Sculpting")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "png" }
        XCTAssertGreaterThanOrEqual(files.count, 5)
        for url in files {
            let data = try Data(contentsOf: url)
            XCTAssertLessThan(data.count, 350_000, "\(url.lastPathComponent) is \(data.count) bytes")
            XCTAssertGreaterThanOrEqual(data.count, 24)
            let width = data.withUnsafeBytes { raw -> UInt32 in
                raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self).bigEndian
            }
            XCTAssertLessThanOrEqual(width, 1024, "\(url.lastPathComponent) width \(width) > 1024")
        }
    }
}
