import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class GroomCommandTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func run(_ op: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(op.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: line)
    }

    private func runContactExample(_ name: String) throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let relative = "Examples/Models"
        let models = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        for name in ["Courier.gltf", "Atlas.gltf"] {
            try FileManager.default.copyItem(at: repo.appendingPathComponent(relative).appendingPathComponent(name),
                                             to: models.appendingPathComponent(name))
        }
        let commands = try String(contentsOf: repo.appendingPathComponent("Examples/\(name).jsonl"),
                                  encoding: .utf8)
        for command in commands.split(separator: "\n") { try run(String(command)) }
    }

    func testLayeredWearablesSceneAndInvalidContactKey() throws {
        try runContactExample("LayeredWearables")
        let coat = try XCTUnwrap(session.game.entities["Coat"]?.garment)
        XCTAssertEqual(coat.contactResponse?.clearance, 0.003)
        XCTAssertEqual(session.game.entities["Scarf"]?.garment?.contactResponse?.impulseLimit, 0.01)
        XCTAssertEqual(session.game.entities["Locks"]?.hair?.contactResponse?.friction, 0.7)
        XCTAssertNotNil(session.game.wearableContacts(for: "Coat"))
        XCTAssertNotNil(session.game.wearableContacts(for: "Locks"))
        let bad = #"{"op":"put","name":"Locks","hair":{"contactResponse":{"friktion":1}}}"#
        let reply = try session.execute(Data(bad.utf8))
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(session.game.tick, 12)
    }

    func testWearableContactsSceneCommands() throws {
        try runContactExample("WearableContacts")
        let coat = try XCTUnwrap(session.game.entities["Walker"]?.garment)
        XCTAssertEqual(coat.openSeam, 0)
        XCTAssertTrue(coat.collisions && coat.selfCollision)
        XCTAssertEqual(coat.contactLayer, 1)
        XCTAssertTrue(session.game.entities["Locks"]?.hair?.clothCollisions == true)
        XCTAssertTrue(session.game.entities["Locks"]?.hair?.collisions == true)
        XCTAssertEqual(session.game.tick, 24)
    }

    func testGrowStrokesPreviewAndPictureAiming() throws {
        _ = try run(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.14,"segments":24}"#)
        _ = try run(#"{"op":"generateHairAtlas","name":"HairMap","size":512,"seed":3,"color":[0.18,0.09,0.03]}"#)

        // Grow on top of head with facing and symmetry.
        let grown = try run(#"{"op":"growGroom","name":"Mane","surface":"Head","count":80,"length":0.09,"points":8,"width":0.014,"facing":[0,1,0],"facingMin":0.35,"symmetry":{"mirror":["x"]},"seed":7}"#)
        XCTAssertGreaterThanOrEqual(try grown.at("/guides")?.number ?? 0, 60)
        XCTAssertEqual(try grown.at("/surface"), .string("Head"))

        // Render preview sheet and verify PNG file exists + pictures returned.
        let preview = try run(#"{"op":"groomPreview","name":"Mane","hairTexture":"HairMap","views":["front","right","top","threeQuarter"],"width":512,"height":512,"grid":true,"png":"mane-0.png"}"#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("mane-0.png").path))
        let pictures = try XCTUnwrap(preview.at("/pictures"))
        guard case .array(let picList) = pictures else { return XCTFail("Expected pictures array") }
        XCTAssertEqual(picList.count, 4)

        let beforeGuides = try XCTUnwrap(session.game.groom("Mane"))

        // Picture-aimed comb stroke using uv + preview name + pictureRadius, with before & after PNGs.
        let comb = try run(#"{"op":"groomStrokes","name":"Mane","strokes":[{"tool":"comb","brush":{"pictureRadius":0.22,"strength":0.9},"path":{"uv":[[0.5,0.28],[0.38,0.32],[0.26,0.42]],"preview":"right"}}],"preview":{"views":["front","right"],"width":512,"height":256,"beforePng":"before.png","png":"after.png"}}"#)
        XCTAssertGreaterThan(try comb.at("/moved")?.number ?? 0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("before.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("after.png").path))
        XCTAssertNotNil(try? comb.at("/beforePreview/png"))
        XCTAssertNotNil(try? comb.at("/preview/png"))

        let afterComb = try XCTUnwrap(session.game.groom("Mane"))
        XCTAssertNotEqual(try beforeGuides.encoded(), try afterComb.encoded())

        // Picture-aimed cut using imagePixels + sheet from groomPreview reply.
        let sheetJSON = String(decoding: try JSONEncoder().encode(pictures), as: UTF8.self)
        let cut = try run(#"{"op":"groomStrokes","name":"Mane","sheet":\#(sheetJSON),"strokes":[{"tool":"cut","brush":{"radius":0.06,"strength":1},"path":{"imagePixels":[[360,90],[360,120]],"picture":"right"}}]}"#)
        XCTAssertGreaterThanOrEqual(try cut.at("/guides")?.number ?? 0, 1)

        // previewOnly leaves groom unchanged.
        let snapshot = try XCTUnwrap(session.game.groom("Mane")).encoded()
        let dry = try run(#"{"op":"groomStrokes","name":"Mane","previewOnly":true,"strokes":[{"tool":"part","brush":{"radius":0.1,"strength":1},"path":{"points":[[0,0.14,0.08],[0,0.14,-0.08]]}}]}"#)
        XCTAssertEqual(try dry.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try XCTUnwrap(session.game.groom("Mane")).encoded(), snapshot)

        // Failed stroke (deleting everything) leaves groom and disk unchanged.
        let failReply = try session.execute(Data(#"{"op":"groomStrokes","name":"Mane","strokes":[{"tool":"delete","brush":{"radius":5,"strength":1},"path":{"points":[[0,0,0]]}}]}"#.utf8))
        XCTAssertFalse(failReply.ok)
        XCTAssertEqual(try XCTUnwrap(session.game.groom("Mane")).encoded(), snapshot)
    }

    func testGrowWithSculptMaskAndShapeSelection() throws {
        _ = try run(#"{"op":"shape","name":"Ball","kind":"sphere","radius":0.2,"segments":16}"#)
        _ = try run(#"{"op":"sculptCreate","name":"HeadSculpt","shape":"Ball","subdivide":1}"#)
        _ = try run(#"{"op":"sculptMask","name":"HeadSculpt","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6}}"#)
        let grown = try run(#"{"op":"growGroom","name":"Cap","surface":"HeadSculpt","count":32,"length":0.08,"mask":true,"seed":2}"#)
        XCTAssertEqual(try grown.at("/guides"), .integer(32))

        // Named selection on a shape.
        _ = try run(#"{"op":"shape","name":"Box","kind":"box","radius":0.2,"height":0.4,"edits":[{"kind":"selection","name":"top","select":{"kind":"normal","direction":[0,1,0]}}]}"#)
        let boxHair = try run(#"{"op":"growGroom","name":"BoxTuft","surface":"Box","selection":"top","count":16,"length":0.05,"seed":3}"#)
        XCTAssertEqual(try boxHair.at("/guides"), .integer(16))
        let groom = try XCTUnwrap(session.game.groom("BoxTuft"))
        XCTAssertTrue(groom.guides.allSatisfy { abs($0.points[0].y - 0.2) < 1e-4 })
    }

    func testMCPSchemaAndMediaTools() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let list = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: list)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        for name in ["growGroom", "groomStrokes", "groomPreview"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, "Missing \(name)")
            XCTAssertEqual(try tool.at("/inputSchema/properties/includeMedia/type"), .string("boolean"), "\(name) must support includeMedia")
        }
        let strokesTool = try XCTUnwrap(tools.first { try $0.at("/name") == .string("groomStrokes") })
        XCTAssertEqual(try strokesTool.at("/inputSchema/properties/collision/type"), .string("boolean"))
    }

    func testCollisionOptionAndFenlingHeadMirrorDensity() throws {
        // Collision flag: top-level default and per-stroke override.
        _ = try run(#"{"op":"shape","name":"Ball","kind":"sphere","radius":0.2,"segments":24}"#)
        _ = try run(#"{"op":"growGroom","name":"Hair","surface":"Ball","count":40,"length":0.1,"points":8,"facing":[0,1,0],"facingMin":0.5,"seed":3}"#)
        let start = try XCTUnwrap(session.game.groom("Hair")).encoded()
        let ballSurface = GroomSurface(try XCTUnwrap(session.game.mesh("Ball")))
        func countInside(_ groom: HairGroom) -> Int {
            groom.guides.flatMap { $0.points.dropFirst() }.filter { p in
                guard let hit = ballSurface.tree.closest(to: p) else { return false }
                return dot(p - hit.position, hit.normal) < -1e-4
            }.count
        }
        // Comb straight down through the crown.
        _ = try run(#"{"op":"groomStrokes","name":"Hair","collision":false,"strokes":[{"tool":"comb","brush":{"radius":0.25,"strength":1},"path":{"points":[[0,0.28,0],[0,0.08,0]]}}]}"#)
        let off = try XCTUnwrap(session.game.groom("Hair"))
        XCTAssertGreaterThan(countInside(off), 0, "collision: false should allow points inside the sphere")

        // Reset and run with default (collision on) and with per-stroke override over top-level false.
        try session.game.setGroom(try JSONDecoder().decode(HairGroom.self, from: start), named: "Hair")
        _ = try run(#"{"op":"groomStrokes","name":"Hair","strokes":[{"tool":"comb","brush":{"radius":0.25,"strength":1},"path":{"points":[[0,0.28,0],[0,0.08,0]]}}]}"#)
        let on = try XCTUnwrap(session.game.groom("Hair"))
        XCTAssertEqual(countInside(on), 0, "Default collision: true must keep points outside the sphere")

        try session.game.setGroom(try JSONDecoder().decode(HairGroom.self, from: start), named: "Hair")
        _ = try run(#"{"op":"groomStrokes","name":"Hair","collision":false,"strokes":[{"tool":"comb","collision":true,"brush":{"radius":0.25,"strength":1},"path":{"points":[[0,0.28,0],[0,0.08,0]]}}]}"#)
        let overrideOn = try XCTUnwrap(session.game.groom("Hair"))
        XCTAssertEqual(try on.encoded(), try overrideOn.encoded(), "Per-stroke collision: true must override top-level false")

        // Fenling head mirrored grow density across the mirror plane (exact recipe from Examples/Models/FenlingMane.jsonl).
        _ = try run(#"{"op":"generateForm","name":"fenlingHead","triangleBudget":32000,"unwrap":false,"form":{"kind":"union","blend":0.002,"children":[{"kind":"union","blend":0.024,"children":[{"kind":"ellipsoid","radii":[0.092,0.088,0.086],"position":[0,0.548,0.022],"part":"skin","color":[0.22,0.38,0.24],"roughness":0.64},{"kind":"ellipsoid","radii":[0.056,0.095,0.054],"position":[0,0.44,0.004],"pitch":0.18,"part":"skin","color":[0.22,0.38,0.24],"roughness":0.64},{"kind":"ellipsoid","radii":[0.062,0.037,0.056],"position":[0,0.516,0.084],"part":"skin","color":[0.26,0.42,0.27],"roughness":0.62},{"kind":"ellipsoid","radii":[0.038,0.024,0.042],"position":[0,0.542,0.078],"pitch":-0.35,"part":"skin","color":[0.24,0.4,0.25],"roughness":0.62},{"kind":"ellipsoid","radii":[0.046,0.023,0.038],"position":[0,0.488,0.076],"part":"skin","color":[0.38,0.44,0.3],"roughness":0.66},{"kind":"mirror","axis":"x","children":[{"kind":"ellipsoid","radii":[0.044,0.034,0.044],"position":[0.048,0.516,0.054],"part":"skin","color":[0.24,0.4,0.25],"roughness":0.64},{"kind":"ellipsoid","radii":[0.058,0.024,0.017],"position":[0.106,0.562,-0.012],"yaw":0.42,"roll":-0.12,"pitch":-0.12,"part":"skin","color":[0.22,0.38,0.24],"roughness":0.64},{"kind":"union","blend":0.018,"children":[{"kind":"capsule","from":[0.052,0.614,0.018],"to":[0.09,0.672,-0.014],"radius":0.021,"radius2":0.017,"part":"horn","color":[0.45,0.36,0.24],"roughness":0.42},{"kind":"capsule","from":[0.09,0.672,-0.014],"to":[0.122,0.722,-0.058],"radius":0.017,"radius2":0.011,"part":"horn","color":[0.3,0.22,0.14],"roughness":0.38},{"kind":"capsule","from":[0.122,0.722,-0.058],"to":[0.136,0.748,-0.096],"radius":0.011,"radius2":0.006,"part":"horn","color":[0.18,0.12,0.08],"roughness":0.35}]},{"kind":"sphere","radius":0.021,"position":[0.042,0.568,0.092],"part":"eye","color":[0.68,0.36,0.06],"roughness":0.08}]}]},{"kind":"mirror","axis":"x","children":[{"kind":"sphere","radius":0.011,"position":[0.042,0.568,0.106],"part":"pupil","color":[0.02,0.02,0.02],"roughness":0.04}]}]}}"#)
        let model = try XCTUnwrap(session.game.model("fenlingHead"))
        let surface = GroomSurface(model.parts.map(\.mesh))

        // Measure clipped triangle area in |x| <= 0.5 * s vs |x| > 0.5 * s, pooled across 8 seeds
        // so the one-spacing band has ~300 roots (low sampling variance).
        func clipX(_ a: V3, _ b: V3, _ c: V3, above plane: Double) -> Double {
            let verts = [D3(a), D3(b), D3(c)]
            let dists = verts.map { $0.x - plane }
            var out: [D3] = []
            for i in 0..<3 {
                let j = (i + 1) % 3
                let u = verts[i], v = verts[j], du = dists[i], dv = dists[j]
                if du >= 0 { out.append(u) }
                if (du >= 0) != (dv >= 0) { out.append(u + (v - u) * (du / (du - dv))) }
            }
            guard out.count >= 3 else { return 0 }
            func area(_ p: D3, _ q: D3, _ r: D3) -> Double {
                let u = q - p, v = r - p
                let cr = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                return 0.5 * (cr.x * cr.x + cr.y * cr.y + cr.z * cr.z).squareRoot()
            }
            return area(out[0], out[1], out[2]) + (out.count == 4 ? area(out[0], out[2], out[3]) : 0)
        }
        var totalArea: Double = 0
        for tri in surface.tree.triangles {
            let a = surface.tree.positions[Int(tri.x)], b = surface.tree.positions[Int(tri.y)], c = surface.tree.positions[Int(tri.z)]
            let cr = cross(b - a, c - a), l = length(cr)
            guard l > 0, (cr.y / l) >= 0.4 else { continue }
            totalArea += 0.5 * Double(l)
        }
        let s = 0.78 * (totalArea / 1800.0).squareRoot()
        let half = s * 0.5
        var bandArea: Double = 0
        for tri in surface.tree.triangles {
            let a = surface.tree.positions[Int(tri.x)], b = surface.tree.positions[Int(tri.y)], c = surface.tree.positions[Int(tri.z)]
            let cr = cross(b - a, c - a), l = length(cr)
            guard l > 0, (cr.y / l) >= 0.4 else { continue }
            bandArea += max(0, clipX(a, b, c, above: -half) - clipX(a, b, c, above: half))
        }
        let outerArea = totalArea - bandArea
        var pooledBand = 0, pooledOuter = 0, pooledOnPlane = 0
        var ratios: [Double] = []
        var sample: HairGroom?
        for seed in 1...8 {
            let g = try HairGroom.grow(GroomGrowth(count: 1800, length: 0.04, points: 4, width: 0.003,
                                                   facing: V3(0, 1, 0), facingMin: 0.4,
                                                   symmetry: BrushSymmetry(mirror: ["x"]), seed: UInt64(seed)),
                                       on: surface)
            try g.validate()
            let bc = g.guides.filter { abs(Double($0.points[0].x)) <= half }.count
            let oc = g.guides.count - bc
            pooledBand += bc
            pooledOuter += oc
            pooledOnPlane += g.guides.filter { $0.points[0].x == 0 }.count
            ratios.append((Double(bc) / bandArea) / (Double(oc) / outerArea))
            if seed == 1 { sample = g }
        }
        let fenling = try XCTUnwrap(sample)
        let pooledRatio = (Double(pooledBand) / (bandArea * 8)) / (Double(pooledOuter) / (outerArea * 8))
        let onPlane = fenling.guides.filter { $0.points[0].x == 0 }.count
        // Every self-mirrored guide has exact x == 0 and sits on the surface.
        for g in fenling.guides where g.points[0].x == 0 {
            XCTAssertTrue(g.points.allSatisfy { $0.x == 0 })
            let hit = try XCTUnwrap(surface.tree.closest(to: g.points[0]))
            XCTAssertLessThan(hit.distance, 1e-4)
        }
        // Check surface asymmetry vs groom mirror error.
        let b = try XCTUnwrap(fenling.bounds)
        let size = length(b.high - b.low)
        var surfAsym: Float = 0
        for g in fenling.guides {
            let r = g.points[0], mr = V3(-r.x, r.y, r.z)
            if let hit = surface.tree.closest(to: mr) { surfAsym = max(surfAsym, hit.distance) }
        }
        print(String(format: "MIRROR fenling n=%d s=%.5f onPlane=%d (pooled %d) pooledRatio=%.3f (min %.3f max %.3f) surfAsym=%.3e (%.3e of size)",
                     fenling.guides.count, s, onPlane, pooledOnPlane, pooledRatio, ratios.min() ?? 0, ratios.max() ?? 0, surfAsym, surfAsym / size))
        XCTAssertGreaterThan(onPlane, 15)
        XCTAssertGreaterThanOrEqual(pooledRatio, 0.85, "Fenling band density too low: \(pooledRatio)")
        XCTAssertLessThanOrEqual(pooledRatio, 1.15, "Fenling band density too high: \(pooledRatio)")
    }
}
