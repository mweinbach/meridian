import Foundation
@testable import Meridian
@testable import MeridianAgent
import XCTest

/// Runs every `jsonl` block of the "Drawing a cage by hand" section of `Docs/Remeshing.md` on the
/// sculpted head of `Tests/Fixtures/sculpt-head.json`, and checks the numbers the page states.
/// With `MERIDIAN_RETOPOLOGY_PICTURES` naming a folder it also draws the cage over the head.
final class RetopologyDrawDocTests: XCTestCase {
    private struct Head: Decodable {
        struct Base: Decodable {
            var positions: [V3]
            var faces: [[Int]]
            var subdivide: Int
        }
        var base: Base
        var strokes: [SculptStroke]
    }

    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The head, sculpted from the fixture's strokes, as polygons.
    static func head() throws -> PolyMesh {
        let head = try JSONDecoder().decode(Head.self, from: Data(contentsOf: repository.appendingPathComponent("Tests/Fixtures/sculpt-head.json")))
        var sculpt = try Sculpt(PolyMesh(positions: head.base.positions, faces: head.base.faces), subdivide: head.base.subdivide)
        _ = try sculpt.apply(head.strokes)
        return try sculpt.polyMesh()
    }

    /// The head as an OBJ of quads, the file the page's script imports.
    static func obj(_ mesh: PolyMesh) -> String {
        var text = "# The head of Tests/Fixtures/sculpt-head.json, metres, Y up, facing +Z\n"
        text.reserveCapacity(mesh.vertexCount * 40 + mesh.faceCount * 32)
        for p in mesh.positions { text += "v \(p.x) \(p.y) \(p.z)\n" }
        for f in 0..<mesh.faceCount { text += "f" + mesh.face(f).map { " \(mesh.corners[$0] + 1)" }.joined() + "\n" }
        return text
    }

    func testWorkedExampleRunsAsDocumented() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/Remeshing.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let started = Date()
        let head = try Self.head()
        let obj = Self.obj(head)
        try obj.write(to: root.appendingPathComponent("head.obj"), atomically: true, encoding: .utf8)
        if let keep = ProcessInfo.processInfo.environment["MERIDIAN_HEAD_OBJ"] { try obj.write(toFile: keep, atomically: true, encoding: .utf8) }
        print("head: \(head.vertexCount) vertices, \(head.faceCount) faces, written in \(Date().timeIntervalSince(started)) s")

        let session = try AgentSession(workspace: root)
        // The page's shell lines create the project the same way before running the script.
        XCTAssertTrue(try session.execute(Data(#"{"op":"createProject","path":"Clay","folders":{"models":"Art/Models"}}"#.utf8)).ok)
        var results: [JSON] = [], inSection = false, inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            if !inBlock, line.hasPrefix("## ") { inSection = line == "## Drawing a cage by hand"; continue }
            guard inSection, inBlock else { continue }
            let clock = Date()
            let response = try session.execute(Data(line.utf8))
            let reply = String(decoding: response.response, as: UTF8.self)
            print("\(String(format: "%.2f", Date().timeIntervalSince(clock))) s  \(line.prefix(90))\n    \(reply.prefix(1500))")
            XCTAssertTrue(response.ok, reply)
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertGreaterThan(results.count, 0)
        try checkNumbers(results)
        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_RETOPOLOGY_PICTURES"] {
            try pictures(session, target: head, folder: URL(fileURLWithPath: folder, isDirectory: true))
        }
        if ProcessInfo.processInfo.environment["MERIDIAN_RETOPOLOGY_BENCHMARK"] != nil { try benchmark(session, head: head) }
    }

    /// Release timings of the drawing kinds against the head, the median of five runs each.
    private func benchmark(_ session: AgentSession, head: PolyMesh) throws {
        func median(_ runs: Int = 5, _ work: () throws -> Void) rethrows -> Double {
            var times: [Double] = []
            for _ in 0..<runs {
                let clock = Date()
                try work()
                times.append(Date().timeIntervalSince(clock))
            }
            return times.sorted()[runs / 2]
        }
        func edit(_ json: String) throws -> PolyEdit { try JSONDecoder().decode(PolyEdit.self, from: Data(json.utf8)) }
        let settings = RetopologyTarget(target: "Head", symmetry: "x")
        print("benchmark: target \(head.faceCount) quads, preparing the surface \(String(format: "%.3f", try median(3) { _ = try RetopologySurface(head, settings) })) s")
        var inputs = PolyModifierInputs()
        inputs.retopology = RetopologyContext(settings, target: head)
        let surface = try XCTUnwrap(try inputs.retopology?.surface())
        let empty = try PolyMesh(positions: [], faces: [])
        let cage = try session.game.shapePolygons("HeadCage")
        let cases: [(String, PolyMesh, String)] = [
            ("drawFace on an empty cage", empty, #"{"kind":"drawFace","points":[[0.02,0.06,0.1],[0.04,0.06,0.1],[0.04,0.08,0.1],[0.02,0.08,0.1]]}"#),
            ("drawStrip of 16 quads", empty, #"{"kind":"drawStrip","points":[[0.01,0.05,0.12],[0.05,0.05,0.11],[0.09,0.04,0.06]],"amount":0.01,"count":16}"#),
            ("extendLoop, one row from the neck", cage, #"{"kind":"extendLoop","select":{"kind":"boundary"},"amount":0.008}"#),
            ("fillPatch of the neck", cage, #"{"kind":"fillPatch","point":[0,-0.2,0]}"#),
            ("relaxOnSurface, whole cage, 10 rounds", cage, #"{"kind":"relaxOnSurface","count":10}"#),
            ("transform of every vertex", cage, #"{"kind":"transform","select":{"kind":"all","element":"vertex"},"offset":[0,0.001,0]}"#),
        ]
        for (label, start, json) in cases {
            let entry = try edit(json)
            var faces = 0
            let time = try median { faces = try start.applying(entry, inputs: inputs).faceCount }
            print("benchmark: \(label), \(start.faceCount) to \(faces) faces: \(String(format: "%.3f", time * 1000)) ms")
        }
        print("benchmark: checks of \(cage.faceCount) faces: \(String(format: "%.3f", 1000 * median { _ = cage.retopologyReport(on: surface) })) ms")
        let recipe = try XCTUnwrap(session.game.shapes["HeadCage"])
        let stack = recipe.edits ?? []
        let startMesh = try recipe.base!.settledStart(inputs)
        var stepMesh = startMesh
        for (i, entry) in stack.enumerated() {
            let before = stepMesh
            var after = before
            let dt = try median { after = try before.applying(entry, inputs: inputs) }
            print(String(format: "benchmark: step %2d (%@) %d -> %d faces: %.3f ms", i, entry.kind, before.faceCount, after.faceCount, dt * 1000))
            if entry.kind == "fillPatch" {
                let loops = before.boundaryLoops()
                let pt = entry.point ?? .zero
                let loop = loops.min { a, b in
                    a.map { length(before.positions[before.corners[$0]] - pt) }.min()! < b.map { length(before.positions[before.corners[$0]] - pt) }.min()!
                } ?? []
                let raw = try before.fillingPatch(nil, entry, surface: surface)
                let oldKeys = Set(before.positions.map(PositionKey.init))
                let rawNew = (before.faceCount..<raw.faceCount).map { f in Array(raw.face(f).map { raw.corners[$0] }) }
                let rq = evaluatePatchQuality3D(faces: rawNew, positions: raw.positions,
                                                isBorder: { oldKeys.contains(PositionKey(raw.positions[$0])) }, surface: surface)
                let oldCenters = (0..<before.faceCount).map { before.faceCenter($0) }
                let mirroredNew = (0..<after.faceCount).compactMap { f -> [Int]? in
                    let c = after.faceCenter(f)
                    if oldCenters.contains(where: { length($0 - c) < 1e-4 }) { return nil }
                    return Array(after.face(f).map { after.corners[$0] })
                }
                let mq = evaluatePatchQuality3D(faces: mirroredNew, positions: after.positions,
                                                isBorder: { oldKeys.contains(PositionKey(after.positions[$0])) }, surface: surface)
                print(String(format: "head-fill[%d] (loop=%d): raw q=%d minA=%.2f meanA=%.2f maxA=%.1f maxR=%.2f meanR=%.2f fan=%d poles=%d | mirrored q=%d minA=%.2f meanA=%.2f maxR=%.2f meanR=%.2f",
                             i, loop.count, rq.quadCount, rq.minAngle, rq.meanMinAngle, rq.maxAngle, rq.maxEdgeRatio, rq.meanEdgeRatio, rq.maxBoundaryFan, rq.innerPoles,
                             mq.quadCount, mq.minAngle, mq.meanMinAngle, mq.maxEdgeRatio, mq.meanEdgeRatio))
            }
            stepMesh = after
        }
        let rebuild = try median { _ = try recipe.base!.settledStart(inputs).applying(stack, inputs: inputs) }
        print("benchmark: the whole stack of \(stack.count) entries from its start: \(String(format: "%.3f", rebuild * 1000)) ms")
    }

    /// The numbers the page states about the example.
    /// The checks the page quotes: the automatic cage, then the redrawn one.
    private func checkNumbers(_ results: [JSON]) throws {
        let infos = try results.filter { try $0.at("/allQuads") != nil }
        XCTAssertEqual(infos.count, 2)
        let before = try XCTUnwrap(infos.first), after = try XCTUnwrap(infos.last)
        func number(_ reply: JSON, _ key: String) throws -> Double { try XCTUnwrap(reply.at("/" + key)?.number, key) }
        print("checks before: faces \(try number(before, "faces")), poles \(try before.at("/poles").map { if case .array(let a) = $0 { a.count } else { -1 } } ?? -1), open \(try number(before, "openEdges"))")
        print("checks after: faces \(try number(after, "faces")), poles \(try after.at("/poles").map { if case .array(let a) = $0 { a.count } else { -1 } } ?? -1), open \(try number(after, "openEdges")), flipped \(try number(after, "flippedCount")), vertexDistance \(try number(after, "vertexDistance")), distance \(try number(after, "distance"))")
        XCTAssertEqual(try after.at("/allQuads"), .bool(true))
        XCTAssertEqual(try number(after, "triangles"), 0)
        XCTAssertEqual(try number(after, "ngons"), 0)
        XCTAssertEqual(try number(after, "flippedCount"), 0)
        XCTAssertEqual(try after.at("/symmetric"), .bool(true))
        XCTAssertLessThan(try number(after, "vertexDistance"), 1e-4)
        XCTAssertLessThan(try number(after, "distance"), 0.01)
        // The page's numbers: about 1,160 quads with no opening, then about 50 faces more (balanced
        // seam-aligned fill across the mouth), the neck's open loop of 30 edges, and more poles where new rings meet the old grid.
        XCTAssertEqual(try number(before, "faces"), 1160, accuracy: 60)
        XCTAssertEqual(try number(before, "openEdges"), 0)
        XCTAssertEqual(try number(after, "faces"), try number(before, "faces") + 50, accuracy: 12)
        XCTAssertEqual(try number(after, "openEdges"), 30, accuracy: 4)
        XCTAssertLessThan(try number(before, "distance"), 0.006)
    }

    // MARK: Pictures

    /// The cage's edges over the head in clay, as Studio shows them in edit mode: from the front, from three
    /// quarters, and close on the eye and the mouth. Poles are marked: three edges blue, five or more red.
    private func pictures(_ session: AgentSession, target: PolyMesh, folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cage = try session.game.shapePolygons("HeadCage")
        let report = cage.retopologyReport()
        let views: [(String, Float, Float, Float, V3?)] = [
            ("head-cage-front", 0, -0.03, 1, nil), ("head-cage-three-quarter", 0.6, -0.12, 1, nil),
            ("head-cage-eye-mouth", 0.25, -0.05, 2.1, V3(0.012, -0.045, 0.08)), ("head-cage-neck", 1.2, 0.25, 1.4, V3(0, -0.12, 0)),
        ]
        let size = 900
        let base = try target.mesh()
        let tree = SurfaceTree(target)
        let (lo, hi) = target.bounds
        for (name, yaw, pitch, zoom, aim) in views {
            var view = InspectionView(framing: lo, hi, yaw: yaw, pitch: pitch, zoom: zoom, width: size, height: size)
            if let aim { view.target = aim }
            let extent = (hi - lo).max(), scale = V3(repeating: 1 / extent), camera = view.camera
            let offset = -view.target * scale - V3(camera.position)
            var draws = [Draw(mesh: base, material: Material(color: V3(0.62, 0.58, 0.54), roughness: 0.6), offset: offset, scale: scale)]
            var wall = Material(color: .zero, roughness: 1, emission: V3(0.034, 0.043, 0.06))
            wall.emissionLight = false
            draws.append(Draw(mesh: Mesh.cube(), material: wall, offset: camera.forward * 10, scale: V3(25, 25, 0.01), yaw: view.yaw))
            let sun = normalized(camera.right * -0.6 + camera.up * 0.7 + camera.forward * -0.5)
            var stage = RenderScene(camera: camera, draws: draws, sunDirection: sun, sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0,
                                    lights: [PointLight(position: D3(1.7, 1.24, -0.77), color: V3(0.61, 0.77, 1), intensity: 12, radius: 6)])
            stage.shadowRadius = 2.8
            let settings = try RenderSettings(width: size, height: size)
            let frame = SoftwareRenderer().render(stage, settings: settings)
            var pixels = frame.pixels
            func plot(_ x: Int, _ y: Int, _ color: V3, _ alpha: Float) {
                guard x >= 0, y >= 0, x < size, y < size else { return }
                let i = y * size + x
                pixels[i] = pixels[i] * (1 - alpha) + color * alpha
            }
            func line(_ a: V2, _ b: V2, _ color: V3, width: Float) {
                let steps = Int(max(abs(b.x - a.x), abs(b.y - a.y)) * 2) + 1
                for s in 0...steps {
                    let p = a + (b - a) * (Float(s) / Float(steps))
                    let r = Int(width.rounded(.up))
                    for dy in -r...r { for dx in -r...r {
                        let ox = Float(dx) + p.x.rounded() - p.x, oy = Float(dy) + p.y.rounded() - p.y
                        let d = (ox * ox + oy * oy).squareRoot()
                        if d <= width { plot(Int(p.x.rounded()) + dx, Int(p.y.rounded()) + dy, color, min(1, width + 0.5 - d)) }
                    } }
                }
            }
            func screen(_ p: V3) -> V2? { view.project(p).map { $0.uv * Float(size) } }
            // An edge shows when a face beside it looks toward the eye, piece by piece where the head does not hide it.
            let facing = (0..<cage.faceCount).map { dot(cage.faceNormal($0), view.eye - cage.faceCenter($0)) > 0 }
            func seen(_ p: V3) -> Bool {
                let d = p - view.eye, reach = length(d)
                guard let hit = tree.raycast(from: view.eye, direction: d / reach) else { return true }
                return hit.distance >= reach - 0.002
            }
            let wire = V3(0.05, 0.75, 1.1) * 1.6
            for e in 0..<cage.edgeCount {
                guard cage.edgeFaces(e).contains(where: { facing[$0] }) else { continue }
                let (a, b) = cage.edgeVertices(e)
                for k in 0..<4 {
                    let p = mix(cage.positions[a], cage.positions[b], Float(k) / 4), q = mix(cage.positions[a], cage.positions[b], Float(k + 1) / 4)
                    guard seen((p + q) / 2), let pa = screen(p), let pb = screen(q) else { continue }
                    line(pa, pb, wire, width: zoom > 1.5 ? 1.4 : 1.0)
                }
            }
            for pole in report.poles {
                guard seen(pole.position), let p = screen(pole.position) else { continue }
                let near = (0..<cage.faceCount).contains { facing[$0] && length(cage.faceCenter($0) - pole.position) < 0.02 }
                guard near else { continue }
                line(p, p, pole.valence == 3 ? V3(0.2, 0.45, 2.4) : V3(2.4, 0.25, 0.2), width: zoom > 1.5 ? 4.5 : 3.5)
            }
            let url = folder.appendingPathComponent(name + ".png")
            try HDRFrame(width: size, height: size, pixels: pixels).png(settings: settings).write(to: url, options: .atomic)
            print("picture: \(url.path)")
        }
    }
}
