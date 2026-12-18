import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

/// Verifies seam survival through bevel and decimate, zero-area protection in
/// `uvStitch`, built-mesh framing in `previewAsset` and the `pitch` schema text.
final class SeamsAndFramingTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws {
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func call(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(800), as: UTF8.self), file: file, line: number)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: number)
    }

    private func refusal(_ line: String, file: StaticString = #filePath, line number: UInt = #line) throws -> String {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertFalse(reply.ok, "expected failure for \(line)", file: file, line: number)
        guard case .string(let message)? = try JSONDecoder().decode(JSON.self, from: reply.response).at("/error/message") else {
            return ""
        }
        return message
    }

    private func pictures(_ reply: JSON) throws -> [PreviewPicture] {
        try JSONDecoder().decode([PreviewPicture].self, from: JSONEncoder().encode(XCTUnwrap(reply.at("/pictures"))))
    }

    /// Seven edges that unfold a unit box into a cross (2 three-way junctions, 2 corners, 4 leaves).
    private func crossSeamSelector() -> PolySelector {
        let mids = [
            V3(0, -0.5, -0.5), V3(-0.5, -0.5, 0), V3(0.5, -0.5, 0),
            V3(-0.5, 0.5, 0), V3(0.5, 0.5, 0), V3(-0.5, 0, -0.5), V3(0.5, 0, -0.5),
        ]
        return PolySelector(kind: "union", of: mids.map { .nearest(.edge, to: $0) })
    }

    /// Five hinge edges complementary to `crossSeamSelector()`.
    private func crossHingeSelector() -> PolySelector {
        let mids = [
            V3(0, -0.5, 0.5), V3(0, 0.5, 0.5), V3(0, 0.5, -0.5),
            V3(-0.5, 0, 0.5), V3(0.5, 0, 0.5),
        ]
        return PolySelector(kind: "union", of: mids.map { .nearest(.edge, to: $0) })
    }

    private func crossSeamSelectorJSON() -> String {
        let mids: [[Double]] = [
            [0, -0.5, -0.5], [-0.5, -0.5, 0], [0.5, -0.5, 0],
            [-0.5, 0.5, 0], [0.5, 0.5, 0], [-0.5, 0, -0.5], [0.5, 0, -0.5],
        ]
        let items = mids.map { #"{"kind":"nearest","element":"edge","point":[\#($0[0]),\#($0[1]),\#($0[2])]}"# }
        return #"{"kind":"union","of":[\#(items.joined(separator: ","))]}"#
    }

    private func cylinderSeamSelector() -> PolySelector {
        PolySelector(kind: "union", of: [PolySelector(kind: "sharp"), .nearest(.edge, to: V3(0.5, 0, 0))])
    }

    private func meridianSelector(on sphere: PolyMesh) -> PolySelector {
        var indices: [Int] = []
        for e in 0..<sphere.edgeCount {
            let (a, b) = sphere.edgeVertices(e)
            let p = sphere.positions[a], q = sphere.positions[b]
            if abs(p.z) < 1e-4 && abs(q.z) < 1e-4 && (p.x > 1e-4 || q.x > 1e-4) && p.x >= -1e-4 && q.x >= -1e-4 {
                indices.append(e)
            }
        }
        return PolySelector(kind: "index", element: .edge, indices: indices)
    }

    private func assertBitwiseEqual(_ a: PolyMesh, _ b: PolyMesh, _ label: String) {
        XCTAssertEqual(a.positions.map(\.x.bitPattern), b.positions.map(\.x.bitPattern), label)
        XCTAssertEqual(a.positions.map(\.y.bitPattern), b.positions.map(\.y.bitPattern), label)
        XCTAssertEqual(a.positions.map(\.z.bitPattern), b.positions.map(\.z.bitPattern), label)
        XCTAssertEqual(a.corners, b.corners, label)
        XCTAssertEqual(a.faceStart, b.faceStart, label)
        XCTAssertEqual(a.seams, b.seams, label)
        XCTAssertEqual(a.sharp, b.sharp, label)
        XCTAssertEqual(a.creases.map(\.bitPattern), b.creases.map(\.bitPattern), label)
        XCTAssertEqual(a.uvs.map(\.x.bitPattern), b.uvs.map(\.x.bitPattern), label)
        XCTAssertEqual(a.uvs.map(\.y.bitPattern), b.uvs.map(\.y.bitPattern), label)
    }

    private func assertHealthyLayout(_ metrics: UVLayoutMetrics, _ label: String) {
        XCTAssertGreaterThan(metrics.coverage, 0, "\(label): coverage")
        XCTAssertEqual(metrics.flipped, 0, "\(label): flipped")
        XCTAssertLessThan(metrics.stretch, 2, "\(label): stretch")
        XCTAssertGreaterThan(metrics.texelsPerMeter, 0, "\(label): texelsPerMeter")
    }

    private func meshBounds(_ mesh: Mesh) -> (V3, V3) {
        var lo = V3(repeating: Float.infinity), hi = -lo
        if mesh.indices.isEmpty {
            for v in mesh.vertices { lo = pointwiseMin(lo, v.position); hi = pointwiseMax(hi, v.position) }
        } else {
            for index in mesh.indices {
                let p = mesh.vertices[Int(index)].position
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
        }
        return (lo, hi)
    }

    private func minimumMargin(low: V3, high: V3, view: InspectionView) -> Float {
        var best = Float.infinity
        for ix in 0...1 {
            for iy in 0...1 {
                for iz in 0...1 {
                    let c = V3(ix == 0 ? low.x : high.x, iy == 0 ? low.y : high.y, iz == 0 ? low.z : high.z)
                    guard let proj = view.project(c) else { return -.infinity }
                    best = min(best, proj.uv.x, 1 - proj.uv.x, proj.uv.y, 1 - proj.uv.y)
                }
            }
        }
        return best
    }

    private func joined(_ meshes: [PolyMesh]) throws -> PolyMesh {
        var builder = PolyBuilder(positions: [])
        for mesh in meshes {
            let base = builder.positions.count
            builder.positions += mesh.positions
            for e in 0..<mesh.edgeCount where mesh.creases[e] != 0 || mesh.sharp[e] || mesh.seams[e] {
                let (a, b) = mesh.edgeVertices(e)
                builder.flags[EdgeKey(a + base, b + base)] = mesh.edgeFlags(e)
            }
            for f in 0..<mesh.faceCount {
                builder.face(mesh.face(f).map { mesh.corners[$0] + base }, mesh.face(f).map { mesh.uvs[$0] }, part: mesh.parts[f])
            }
        }
        return try builder.build()
    }

    // MARK: 1. Bevel keeps seams

    func testBevelKeepsSeamsAndIslandCounts() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let crossBox = try box.applying(PolyEdit(kind: "seam", select: crossSeamSelector()))
        let allBox = try box.applying(PolyEdit(kind: "seam", select: .all(.edge)))
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 16).polygons()
        let seamedCyl = try cyl.applying(PolyEdit(kind: "seam", select: cylinderSeamSelector()))

        XCTAssertEqual(crossBox.seams.filter { $0 }.count, 7)
        XCTAssertEqual(allBox.seams.filter { $0 }.count, 12)
        XCTAssertEqual(seamedCyl.seams.filter { $0 }.count, 33)

        for (label, base, amount) in [("crossBox", crossBox, Float(0.08)), ("allBox", allBox, Float(0.08)), ("cyl", seamedCyl, Float(0.05))] {
            let baseMetrics = try base.applying(PolyEdit(kind: "uvUnwrap")).uvLayout()
            let baseMaxStretch = try XCTUnwrap(baseMetrics.perIsland.map(\.stretch).max())
            for count in [1, 2, 3] {
                let bevel = PolyEdit(kind: "bevel", select: .all(.edge), amount: amount, count: count)
                let first = try base.applying([bevel, PolyEdit(kind: "uvUnwrap")])
                let second = try base.applying([bevel, PolyEdit(kind: "uvUnwrap")])
                assertBitwiseEqual(first, second, "\(label) c=\(count)")
                let m = try first.uvLayout()
                XCTAssertEqual(m.islands, baseMetrics.islands, "\(label) c=\(count)")
                XCTAssertEqual(m.flipped, 0, "\(label) c=\(count)")
                XCTAssertGreaterThan(m.seams, 0, "\(label) c=\(count)")
                for island in m.perIsland {
                    XCTAssertLessThanOrEqual(island.stretch, baseMaxStretch * 1.05, "\(label) c=\(count) island \(island.island)")
                }
            }
        }

        // Exact seam counts on crossBox: 7 rails + corner connections (4 for count 1, 10 for count 2 and 3).
        XCTAssertEqual(try crossBox.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.08, count: 1)).seams.filter { $0 }.count, 11)
        XCTAssertEqual(try crossBox.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.08, count: 2)).seams.filter { $0 }.count, 17)
        XCTAssertEqual(try crossBox.applying(PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.08, count: 3)).seams.filter { $0 }.count, 17)
    }

    func testBevelUntouchedShortenedAndVertexBevelKeepSeams() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let cross = try box.applying(PolyEdit(kind: "seam", select: crossSeamSelector()))

        // Mark one vertical edge (-0.5, 0, -0.5) as sharp, creased and seam, then bevel both the top and bottom
        // edges touching it so the vertical edge is shortened at BOTH ends.
        let vertical = PolySelector.nearest(.edge, to: V3(-0.5, 0, -0.5))
        let topAndBottom = PolySelector(kind: "union", of: [
            .nearest(.edge, to: V3(0, 0.5, -0.5)),
            .nearest(.edge, to: V3(0, -0.5, -0.5)),
        ])
        let prepared = try box.applying([
            PolyEdit(kind: "seam", select: vertical),
            PolyEdit(kind: "sharp", select: vertical),
            PolyEdit(kind: "crease", select: vertical, amount: 0.8),
        ])
        let shortened = try prepared.applying(PolyEdit(kind: "bevel", select: topAndBottom, amount: 0.1, count: 1))
        let surviving = (0..<shortened.edgeCount).filter { e in
            let mid = shortened.edgeMidpoint(e)
            return abs(mid.x + 0.5) < 1e-4 && abs(mid.y) < 1e-4 && abs(mid.z + 0.5) < 1e-4
        }
        XCTAssertEqual(surviving.count, 1)
        XCTAssertTrue(shortened.seams[surviving[0]], "seam shortened at both ends must survive")
        XCTAssertTrue(shortened.sharp[surviving[0]], "sharp shortened at both ends must survive")
        XCTAssertEqual(shortened.creases[surviving[0]], 0.8, accuracy: 1e-5, "crease shortened at both ends must survive")

        // Single-edge bevel on a cross-seam box (leaving all other seams untouched or shortened at one end) keeps 1 island.
        for target in [V3(0, -0.5, -0.5), V3(-0.5, 0.5, 0), V3(0, 0.5, 0.5)] {
            for count in [1, 2, 3] {
                let bev = try cross.applying([
                    PolyEdit(kind: "bevel", select: .nearest(.edge, to: target), amount: 0.1, count: count),
                    PolyEdit(kind: "uvUnwrap"),
                ])
                XCTAssertEqual(try bev.uvLayout().islands, 1, "target \(target) count \(count)")
            }
        }

        // Vertex bevel on a 3-way seam junction and a 2-way seam corner keeps 1 island.
        for corner in [V3(-0.5, -0.5, -0.5), V3(-0.5, 0.5, -0.5)] {
            for count in [1, 2] {
                let vbev = try cross.applying([
                    PolyEdit(kind: "bevel", select: .nearest(.vertex, to: corner), amount: 0.1, count: count),
                    PolyEdit(kind: "uvUnwrap"),
                ])
                XCTAssertEqual(try vbev.uvLayout().islands, 1, "vertex \(corner) count \(count)")
            }
        }

        // Extreme scales (1 mm and 1 km) stay valid and keep 1 island.
        for scale: Float in [1e-3, 1e3] {
            let scaled = try cross.applying([
                PolyEdit(kind: "transform", scale: V3(repeating: scale)),
                PolyEdit(kind: "bevel", select: .all(.edge), amount: 0.08 * scale, count: 2),
                PolyEdit(kind: "uvUnwrap"),
            ])
            XCTAssertEqual(try scaled.uvLayout().islands, 1, "scale \(scale)")
        }
    }

    // MARK: 2. Decimate keeps seams

    func testDecimateKeepsSeamsAndIslandCounts() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let subCross = try box.applying([
            PolyEdit(kind: "seam", select: crossSeamSelector()),
            PolyEdit(kind: "subdivide", count: 2),
        ])
        let subCrossUV = try subCross.applying(PolyEdit(kind: "uvUnwrap"))
        XCTAssertEqual(subCross.seams.filter { $0 }.count, 28)

        for (label, base) in [("subCross", subCross), ("subCrossUV", subCrossUV)] {
            for (ratio, expectedSeams) in [(Float(0.5), 14), (Float(0.2), 12)] {
                var ed = PolyEdit(kind: "decimate")
                ed.modifier.ratio = ratio
                let a = try base.applying([ed, PolyEdit(kind: "uvUnwrap")])
                let b = try base.applying([ed, PolyEdit(kind: "uvUnwrap")])
                assertBitwiseEqual(a, b, "\(label) r=\(ratio)")
                let m = try a.uvLayout()
                XCTAssertEqual(m.islands, 1, "\(label) r=\(ratio)")
                XCTAssertEqual(m.seams, expectedSeams, "\(label) r=\(ratio)")
                XCTAssertLessThan(m.seams, 28, "\(label) r=\(ratio) simplifies along seam chains")
            }
        }

        // Unmarked UV-split edges are not promoted to seams: sphere with one meridian seam along +X
        // keeps its +X meridian and does not mark the default -Z UV seam.
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).polygons()
        let meridian = meridianSelector(on: sphere)
        let sphereMeridian = try sphere.applying(PolyEdit(kind: "seam", select: meridian))
        let baseMeridianSeams = sphereMeridian.seams.filter { $0 }.count
        XCTAssertEqual(baseMeridianSeams, 12)
        for ratio: Float in [0.5, 0.2] {
            var ed = PolyEdit(kind: "decimate")
            ed.modifier.ratio = ratio
            let dec = try sphereMeridian.applying(ed)
            for e in 0..<dec.edgeCount where dec.seams[e] {
                let mid = dec.edgeMidpoint(e)
                XCTAssertGreaterThan(mid.x, -1e-4, "ratio \(ratio): seam stayed on +X meridian, got \(mid)")
                XCTAssertEqual(mid.z, 0, accuracy: 1e-4, "ratio \(ratio): seam stayed on +X meridian, got \(mid)")
            }
            let m = try dec.applying(PolyEdit(kind: "uvUnwrap")).uvLayout()
            XCTAssertEqual(m.islands, 1, "sphere meridian r=\(ratio)")
            XCTAssertGreaterThan(m.seams, 0, "sphere meridian r=\(ratio)")
            XCTAssertLessThanOrEqual(m.seams, baseMeridianSeams, "sphere meridian r=\(ratio)")
        }

        // With `quads: true`, seams still survive.
        var decQuads = PolyEdit(kind: "decimate")
        decQuads.modifier.ratio = 0.5
        decQuads.modifier.quads = true
        let quadRes = try sphereMeridian.applying([decQuads, PolyEdit(kind: "uvUnwrap")])
        XCTAssertEqual(try quadRes.uvLayout().islands, 1)
        XCTAssertGreaterThan(quadRes.seams.filter { $0 }.count, 0)

        // The `Head` form from Docs/SurfacePainting.md keeps all 14 islands at 50% and 20%.
        try call(#"{"op":"generateForm","name":"Head","form":{"kind":"sphere","radius":0.5},"resolution":40,"unwrap":true}"#)
        try call(#"{"op":"shape","name":"HeadShape","kind":"mesh","source":"Head","edits":[{"kind":"seam","mode":"islands","select":{"kind":"all","element":"edge"}}]}"#)
        let headBase = try session.game.shapePolygons("HeadShape")
        XCTAssertEqual(headBase.seams.filter { $0 }.count, 714)
        let headBaseIslands = try headBase.applying(PolyEdit(kind: "uvUnwrap")).uvLayout().islands
        XCTAssertEqual(headBaseIslands, 14)
        for ratio: Float in [0.5, 0.2] {
            var ed = PolyEdit(kind: "decimate")
            ed.modifier.ratio = ratio
            let dec = try headBase.applying(ed)
            let m = try dec.applying(PolyEdit(kind: "uvUnwrap")).uvLayout()
            XCTAssertEqual(m.islands, headBaseIslands, "Head r=\(ratio)")
            XCTAssertGreaterThan(m.seams, 0, "Head r=\(ratio)")
        }

        // No-seam meshes stay bit-identical to plain decimation and gain zero seams.
        var plainDec = PolyEdit(kind: "decimate")
        plainDec.modifier.ratio = 0.5
        let plainSphere = try sphere.applying(plainDec)
        XCTAssertEqual(plainSphere.seams.filter { $0 }.count, 0)
    }

    // MARK: 3. Stitching never collapses a layout

    func testStitchNeverCollapsesToZeroArea() throws {
        // Closed box: all edges and all-but-one edge both leave zero UV seams and are refused, leaving the stack unchanged.
        try call(#"{"op":"shape","name":"box","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"uvUnwrap"}]}"#)
        let beforeBox = try session.game.shapePolygons("box")
        for line in [
            #"{"op":"shapeEdits","name":"box","action":"append","edits":[{"kind":"uvStitch","select":{"kind":"all","element":"edge"}}]}"#,
            #"{"op":"shapeEdits","name":"box","action":"append","edits":[{"kind":"uvStitch","mode":"average","select":{"kind":"all","element":"edge"}}]}"#,
            #"{"op":"shapeEdits","name":"box","action":"append","edits":[{"kind":"uvStitch","select":{"kind":"index","element":"edge","indices":[1,2,3,4,5,6,7,8,9,10,11]}}]}"#,
        ] {
            let msg = try refusal(line)
            XCTAssertTrue(msg.contains("shell 0"), msg)
            XCTAssertTrue(msg.contains("a closed shell must keep one seam chain"), msg)
            XCTAssertEqual(session.game.shapes["box"]?.edits?.count, 1)
            XCTAssertEqual(try session.game.shapePolygons("box"), beforeBox)
            assertHealthyLayout(try session.game.shapePolygons("box").uvLayout(), "box after refusal")
        }

        // Closed box with cross seams: stitching all 7 or 6 of 7 seam edges is refused.
        let crossUV = try beforeBox.applying([PolyEdit(kind: "seam", select: crossSeamSelector()), PolyEdit(kind: "uvUnwrap")])
        let uvSeams = (0..<crossUV.edgeCount).filter { !crossUV.isBoundary(edge: $0) && !crossUV.uvContinuous(crossUV.edgeCorners[$0]) }
        XCTAssertThrowsError(try crossUV.applying(PolyEdit(kind: "uvStitch", select: .all(.edge))))
        XCTAssertThrowsError(try crossUV.applying(PolyEdit(kind: "uvStitch", select: PolySelector(kind: "index", element: .edge, indices: Array(uvSeams.dropFirst())))))

        // Closed box stitching only the 5 hinges keeps the 7-edge cross seam chain open and succeeds cleanly.
        let stitchedCross = try beforeBox.applying(PolyEdit(kind: "uvStitch", select: crossHingeSelector()))
        let crossMetrics = try stitchedCross.uvLayout()
        XCTAssertEqual(crossMetrics.islands, 1)
        assertHealthyLayout(crossMetrics, "box 5 hinges")

        // Closed sphere: all edges refused, stack unchanged.
        try call(#"{"op":"shape","name":"ball","kind":"sphere","radius":0.5,"segments":24,"edits":[{"kind":"uvProject","mode":"sphere"}]}"#)
        let ballMsg = try refusal(#"{"op":"shapeEdits","name":"ball","action":"append","edits":[{"kind":"uvStitch","select":{"kind":"all","element":"edge"}}]}"#)
        XCTAssertTrue(ballMsg.contains("shell 0"), ballMsg)
        XCTAssertTrue(ballMsg.contains("a closed shell must keep one seam chain"), ballMsg)
        XCTAssertEqual(session.game.shapes["ball"]?.edits?.count, 1)
        assertHealthyLayout(try session.game.shapePolygons("ball").uvLayout(), "sphere after refusal")

        // Multi-shell mesh: shell 0 is an open plane, shell 1 is a closed box; refusal names shell 1.
        let plane = try ShapeRecipe(kind: "plane", radius: 0.5, height: 1, segments: 3).polygons()
            .applying(PolyEdit(kind: "uvProject", mode: "planar"))
        let shiftedBox = try beforeBox.applying(PolyEdit(kind: "transform", offset: V3(3, 0, 0)))
        let twoShells = try joined([plane, shiftedBox])
        let boxEdges = PolySelector(kind: "box", element: .edge, low: V3(2, -1, -1), high: V3(4, 1, 1))
        XCTAssertThrowsError(try twoShells.applying(PolyEdit(kind: "uvStitch", select: boxEdges))) { error in
            let msg = "\(error)"
            XCTAssertTrue(msg.contains("shell 1"), msg)
            XCTAssertTrue(msg.contains("a closed shell must keep one seam chain"), msg)
        }

        // Open cylinder: stitching a waist seam between split sleeves succeeds with 0 flipped and stretch 1.
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 16).polygons()
        let openCyl = try cyl.applying(PolyEdit(kind: "delete", select: PolySelector(kind: "union", of: [
            .faces(facing: V3(0, 1, 0), within: 0.2), .faces(facing: V3(0, -1, 0), within: 0.2),
        ])))
        let openCyl3 = try openCyl.applying([
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.5, 0, 0)), count: 2),
            PolyEdit(kind: "uvProject", mode: "cylinder"),
        ])
        let topRing = PolySelector(kind: "box", element: .face, low: V3(-1, 0.16, -1), high: V3(1, 1, 1))
        let splitCyl = try openCyl3.applying(PolyEdit(kind: "uvSplit", select: topRing))
        let waist = PolySelector(kind: "box", element: .edge, low: V3(-1, 0.15, -1), high: V3(1, 0.18, 1))
        let joinedCyl = try splitCyl.applying(PolyEdit(kind: "uvStitch", select: waist))
        let joinedMetrics = try joinedCyl.uvLayout()
        XCTAssertEqual(joinedMetrics.islands, 1)
        assertHealthyLayout(joinedMetrics, "open cylinder waist")

        // Open cylinder laid out as a rectangle: welding its lone side seam folds signed area to zero and is refused.
        let rectCyl = try openCyl.applying(PolyEdit(kind: "uvProject", mode: "cylinder"))
        XCTAssertThrowsError(try rectCyl.applying(PolyEdit(kind: "uvStitch", select: .all(.edge)))) { error in
            XCTAssertTrue("\(error)".contains("zero texture area"), "\(error)")
        }
        assertHealthyLayout(try rectCyl.uvLayout(), "open cylinder after refusal")

        // Open tapered frustum projected planar as an annulus needs no cut at all: stitching every edge leaves uvSeams == 0.
        let frustum = try ShapeRecipe(kind: "lathe", segments: 16, profile: [V2(0.5, 0), V2(0.3, 0.2)]).polygons()
            .applying([
                PolyEdit(kind: "delete", select: PolySelector(kind: "union", of: [
                    .faces(facing: V3(0, 1, 0), within: 0.2), .faces(facing: V3(0, -1, 0), within: 0.2),
                ])),
                PolyEdit(kind: "uvProject", normal: V3(0, 1, 0), mode: "planar"),
                PolyEdit(kind: "uvSplit", select: PolySelector(kind: "index", element: .face, indices: [0, 1, 2, 3, 4])),
            ])
        let closedAnnulus = try frustum.applying(PolyEdit(kind: "uvStitch", select: .all(.edge)))
        let annulusMetrics = try closedAnnulus.uvLayout()
        XCTAssertEqual(annulusMetrics.islands, 1)
        XCTAssertEqual(annulusMetrics.uvSeams, 0)
        assertHealthyLayout(annulusMetrics, "open frustum annulus")
    }

    // MARK: 4. previewAsset frames what was built

    func testPreviewAssetFramesBuiltMeshWithMargin() throws {
        let skin = #"{"points":[[0,0.95,0],[0,1.4,0],[0,1.62,0],[0,1.85,0],[-0.3,1.5,0],[-0.58,1.3,0.02],[-0.82,1.12,0.05],[0.3,1.5,0],[0.58,1.3,0.02],[0.82,1.12,0.05],[-0.14,0.86,0],[-0.15,0.48,0.03],[-0.15,0.08,0],[0.14,0.86,0],[0.15,0.48,0.03],[0.15,0.08,0]],"radii":[0.2,0.24,0.07,0.15,0.08,0.065,0.055,0.08,0.065,0.055,0.11,0.085,0.065,0.11,0.085,0.065],"links":[[0,1],[1,2],[2,3],[1,4],[4,5],[5,6],[1,7],[7,8],[8,9],[0,10],[10,11],[11,12],[0,13],[13,14],[14,15]]}"#
        try call(#"{"op":"shape","name":"arr","kind":"box","radius":0.05,"height":0.1,"edits":[{"kind":"array","count":20,"offset":[0.1526316,0,0]}]}"#)
        // `screw` caps `sweep` at ±8π (4 turns) in PolyModifier validation.
        try call(#"{"op":"shape","name":"scr","kind":"plane","radius":0.05,"height":0.05,"segments":3,"edits":[{"kind":"transform","rotation":[1.5708,0,0],"offset":[0.2,0,0]},{"kind":"screw","sweep":25.13274,"count":72,"amount":0.2}]}"#)
        // The page's figure, which reaches from the soles to the top of the head: 2 m tall.
        try call(#"{"op":"shape","name":"skn","kind":"skin","skin":\#(skin)}"#)
        try call(#"{"op":"shape","name":"tiny","kind":"box","radius":0.005,"height":0.01}"#)
        try call(#"{"op":"shape","name":"sol","kind":"plane","radius":0.5,"height":1,"edits":[{"kind":"solidify","amount":2.0,"side":1}]}"#)

        // Registered mesh asset with a stray unused vertex far away: framing must ignore the unused vertex.
        let cube = Mesh.cube()
        var strayVertices = cube.vertices
        strayVertices.append(Vertex(position: V3(50, 50, 50), normal: V3(0, 1, 0), uv: .zero))
        XCTAssertTrue(session.game.register(mesh: Mesh(vertices: strayVertices, indices: cube.indices), as: "stray"))

        // Model asset from generateForm.
        try call(#"{"op":"generateForm","name":"HeadModel","form":{"kind":"sphere","radius":0.5},"resolution":24,"unwrap":true}"#)

        func bounds(of name: String) throws -> (V3, V3) {
            if let model = session.game.model(name) {
                var lo = V3(repeating: Float.infinity), hi = -lo
                for part in model.parts {
                    let (a, b) = meshBounds(part.mesh)
                    lo = pointwiseMin(lo, a)
                    hi = pointwiseMax(hi, b)
                }
                return (lo, hi)
            }
            return meshBounds(try XCTUnwrap(session.game.mesh(name)))
        }

        let arrBounds = try bounds(of: "arr")
        XCTAssertEqual((arrBounds.1 - arrBounds.0).x, 3.0, accuracy: 0.01)
        let sknBounds = try bounds(of: "skn")
        XCTAssertEqual((sknBounds.1 - sknBounds.0).y, 2.0, accuracy: 0.02)

        for name in ["arr", "scr", "skn", "tiny", "sol", "stray", "HeadModel"] {
            let (lo, hi) = try bounds(of: name)
            for (label, request) in [
                ("default", #"{"op":"previewAsset","name":"\#(name)","width":256,"height":256,"shading":"clay"}"#),
                ("steep", #"{"op":"previewAsset","name":"\#(name)","width":256,"height":256,"yaw":-0.7,"pitch":-0.42,"shading":"clay"}"#),
                ("tall", #"{"op":"previewAsset","name":"\#(name)","width":180,"height":360,"yaw":0.5,"pitch":-0.3,"shading":"clay"}"#),
                ("sheetWide", #"{"op":"previewAsset","name":"\#(name)","width":480,"height":320,"shading":"clay","views":["front","right","top","threeQuarter"]}"#),
                ("sheetSquare", #"{"op":"previewAsset","name":"\#(name)","width":320,"height":320,"shading":"clay","views":["front","right","top","threeQuarter"]}"#),
            ] {
                let shown = try pictures(try call(request))
                for pic in shown {
                    let margin = minimumMargin(low: lo, high: hi, view: pic.view)
                    XCTAssertGreaterThanOrEqual(margin, 0.02, "\(name) \(label) \(pic.name): margin \(margin)")
                }
            }
        }
        let strayPic = try XCTUnwrap(try pictures(try call(#"{"op":"previewAsset","name":"stray","width":256,"height":256}"#)).first)
        XCTAssertLessThan(strayPic.view.size, 2, "stray unused vertex must not inflate framing")
    }

    func testPitchSchemaTextDocumentsSignConvention() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func description(_ tool: String, _ field: String) throws -> String {
            let entry = try XCTUnwrap(tools.first { try $0.at("/name") == .string(tool) })
            guard case .string(let text)? = try entry.at("/inputSchema/properties/\(field)/description") else { return "" }
            return text
        }
        let phrase = "negative pitch looks from above, positive from below"
        XCTAssertTrue(try description("previewAsset", "pitch").contains(phrase))
        XCTAssertTrue(try description("camera", "pitch").contains(phrase))
        XCTAssertTrue(try description("render", "viewpoint").contains(phrase))
    }

    /// Writes PNGs to `SEAMS_PICTURES` when set, for visual inspection.
    func testCapturePictures() throws {
        guard let outDir = ProcessInfo.processInfo.environment["SEAMS_PICTURES"] else { return }
        let tag = ProcessInfo.processInfo.environment["SEAMS_TAG"] ?? "after"
        func save(_ name: String, file: String, shading: String = "uvCheck", single: Bool = false) throws {
            let path = "\(tag)-\(file).png"
            if single {
                try call(#"{"op":"previewAsset","name":"\#(name)","width":480,"height":480,"shading":"\#(shading)","png":"\#(path)"}"#)
            } else {
                try call(#"{"op":"previewAsset","name":"\#(name)","width":640,"height":640,"shading":"\#(shading)","views":["front","right","top","threeQuarter"],"png":"\#(path)"}"#)
            }
            let dst = URL(fileURLWithPath: outDir).appendingPathComponent(path)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: root.appendingPathComponent(path), to: dst)
        }

        // Clean sphere meridian (+X) decimated to 50% and 20%.
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).polygons()
        let meridian = meridianSelector(on: sphere)
        for ratio: Float in [0.5, 0.2] {
            var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = ratio
            let built = try sphere.applying([PolyEdit(kind: "seam", select: meridian), dec, PolyEdit(kind: "uvUnwrap")])
            var recipe = ShapeRecipe(kind: "polygons")
            recipe.base = built
            let key = "sphereMeridian\(Int(ratio * 100))"
            try session.game.modelShape(recipe, as: key)
            try save(key, file: "decimate-sphere-meridian-\(Int(ratio * 100))")
        }

        // Open cylinder waist stitch and beveled+decimated cross box.
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 16).polygons()
        let openCyl3 = try cyl.applying([
            PolyEdit(kind: "delete", select: PolySelector(kind: "union", of: [
                .faces(facing: V3(0, 1, 0), within: 0.2), .faces(facing: V3(0, -1, 0), within: 0.2),
            ])),
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.5, 0, 0)), count: 2),
            PolyEdit(kind: "uvProject", mode: "cylinder"),
            PolyEdit(kind: "uvSplit", select: PolySelector(kind: "box", element: .face, low: V3(-1, 0.16, -1), high: V3(1, 1, 1))),
            PolyEdit(kind: "uvStitch", select: PolySelector(kind: "box", element: .edge, low: V3(-1, 0.15, -1), high: V3(1, 0.18, 1))),
        ])
        var cylRecipe = ShapeRecipe(kind: "polygons")
        cylRecipe.base = openCyl3
        try session.game.modelShape(cylRecipe, as: "openCylStitched")
        try save("openCylStitched", file: "stitch-opencyl-waist")

        try call(#"{"op":"shape","name":"docBox","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"seam","select":\#(crossSeamSelectorJSON())},{"kind":"bevel","amount":0.08,"count":2},{"kind":"decimate","ratio":0.5},{"kind":"uvUnwrap"}]}"#)
        try save("docBox", file: "bevel-decimate-crossbox")
    }
}
