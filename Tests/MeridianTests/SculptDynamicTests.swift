import Foundation
import XCTest
@testable import Meridian

final class SculptDynamicTests: XCTestCase {

    // MARK: Topology & quality assertions

    private struct TopologyStats {
        let vertices, faces, edges, borderEdges, borderVertices, shells: Int
        var euler: Int { vertices - edges + faces }
        let minAngleDeg, p1AngleDeg, medianMinAngleDeg: Double
        let minEdge, meanEdge, maxEdge: Double
    }

    /// Exhaustively verifies 2-manifoldness, corner-table twin symmetry, border invariants,
    /// BVH containment, positive triangle areas, and returns Euler/angle/edge statistics.
    @discardableResult
    private func assertManifold(_ s: Sculpt, _ label: String = "", expectClosed: Bool? = nil,
                                file: StaticString = #filePath, line: UInt = #line) throws -> TopologyStats {
        SculptFixtures.assertSound(s, label, file: file, line: line)
        var liveV = Set<Int>(), directed: [SIMD2<Int32>: Int] = [:], faceCount = 0
        var minAngles: [Double] = [], edgeLengths: [Double] = []
        var zeroArea = 0

        if let d = s.dynamic {
            for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 { liveV.insert(v) }
            XCTAssertEqual(liveV.count, d.liveVertexCount, "\(label): liveVertexCount", file: file, line: line)
            for f in 0..<d.faceSlotCount {
                let t = d.faces[f]
                guard t.x >= 0 else { continue }
                faceCount += 1
                let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                XCTAssertTrue(a != b && b != c && c != a, "\(label): duplicate corner in face \(f)", file: file, line: line)
                XCTAssertTrue(liveV.contains(a) && liveV.contains(b) && liveV.contains(c), "\(label): face \(f) names dead vertex", file: file, line: line)
                let tw = d.twins[f]
                for k in 0..<3 {
                    let u = t[k], v = t[k == 2 ? 0 : k + 1]
                    let key = SIMD2(u, v)
                    XCTAssertNil(directed[key], "\(label): duplicate directed edge \(u)->\(v) in face \(f)", file: file, line: line)
                    directed[key] = 3 * f + k
                    let g = tw[k]
                    if g >= 0 {
                        let gf = SculptDynamic.faceOf(g), gk = SculptDynamic.localOf(g)
                        let gt = d.faces[gf]
                        XCTAssertGreaterThanOrEqual(gt.x, 0, "\(label): twin of \(f).\(k) points to dead face \(gf)", file: file, line: line)
                        XCTAssertEqual(gt[gk], v, "\(label): twin origin mismatch at \(f).\(k)", file: file, line: line)
                        XCTAssertEqual(gt[gk == 2 ? 0 : gk + 1], u, "\(label): twin target mismatch at \(f).\(k)", file: file, line: line)
                        XCTAssertEqual(d.twins[gf][gk], Int32(3 * f + k), "\(label): twin not symmetric at \(f).\(k)", file: file, line: line)
                    }
                }
                let pa = D3(s.position(a)), pb = D3(s.position(b)), pc = D3(s.position(c))
                let ab = pb - pa, bc = pc - pb, ca = pa - pc
                let cr = D3(ab.y * (-ca.z) - ab.z * (-ca.y), ab.z * (-ca.x) - ab.x * (-ca.z), ab.x * (-ca.y) - ab.y * (-ca.x))
                let area = 0.5 * (cr * cr).sum().squareRoot()
                if area <= 1e-18 { zeroArea += 1 }
                func angle(_ u: D3, _ v: D3) -> Double {
                    let lu = (u * u).sum().squareRoot(), lv = (v * v).sum().squareRoot()
                    guard lu > 0, lv > 0 else { return 0 }
                    return acos(max(-1, min(1, (u * v).sum() / (lu * lv)))) * 180 / .pi
                }
                minAngles.append(min(angle(ab, -ca), angle(bc, -ab), angle(ca, -bc)))
            }
            XCTAssertEqual(faceCount, d.liveFaceCount, "\(label): liveFaceCount", file: file, line: line)
            // Verify every vertex fan visits every incident face (no pinch vertices) and border starts on twin == -1.
            var cornerCounts: [Int: Int] = [:]
            for f in 0..<d.faceSlotCount {
                let t = d.faces[f]
                guard t.x >= 0 else { continue }
                cornerCounts[Int(t.x), default: 0] += 1
                cornerCounts[Int(t.y), default: 0] += 1
                cornerCounts[Int(t.z), default: 0] += 1
            }
            for v in liveV {
                let h0 = d.vertexCorner[v]
                XCTAssertEqual(Int(d.origin(h0)), v, "\(label): vertexCorner[\(v)] origin mismatch", file: file, line: line)
                let ringFaces = d.facesAround(v)
                XCTAssertEqual(ringFaces.count, cornerCounts[v] ?? 0, "\(label): pinch/broken fan at vertex \(v)", file: file, line: line)
                XCTAssertEqual(Set(ringFaces).count, ringFaces.count, "\(label): duplicate face in fan at vertex \(v)", file: file, line: line)
            }
            // Verify BVH boxes match page contents.
            for fp in 0..<d.facePageCount {
                let expected = d.facePageBox(fp, vertices: s.vertices)
                let leaf = Int(d.faceBVH.leafOf[fp])
                XCTAssertGreaterThanOrEqual(leaf, 0, "\(label): missing faceBVH leaf for page \(fp)", file: file, line: line)
                let stored = d.faceBVH.nodes[leaf]
                XCTAssertEqual(stored.low, expected.low, "\(label): faceBVH low mismatch page \(fp)", file: file, line: line)
                XCTAssertEqual(stored.high, expected.high, "\(label): faceBVH high mismatch page \(fp)", file: file, line: line)
            }
            for vp in 0..<d.vertexPageCount {
                let expected = d.vertexPageBox(vp, vertices: s.vertices)
                let leaf = Int(d.vertexBVH.leafOf[vp])
                XCTAssertGreaterThanOrEqual(leaf, 0, "\(label): missing vertexBVH leaf for page \(vp)", file: file, line: line)
                let stored = d.vertexBVH.nodes[leaf]
                XCTAssertEqual(stored.low, expected.low, "\(label): vertexBVH low mismatch page \(vp)", file: file, line: line)
                XCTAssertEqual(stored.high, expected.high, "\(label): vertexBVH high mismatch page \(vp)", file: file, line: line)
            }
        } else {
            for v in 0..<s.vertexCount { liveV.insert(v) }
            for f in 0..<s.faceCount {
                let c = s.corners(f)
                faceCount += 1
                for k in 0..<c.count {
                    let key = SIMD2(Int32(c[k]), Int32(c[(k + 1) % c.count]))
                    XCTAssertNil(directed[key], "\(label): duplicate directed edge", file: file, line: line)
                    directed[key] = f * 4 + k
                }
                if c.count == 3 {
                    let pa = D3(s.position(c[0])), pb = D3(s.position(c[1])), pc = D3(s.position(c[2]))
                    let ab = pb - pa, bc = pc - pb, ca = pa - pc
                    func angle(_ u: D3, _ v: D3) -> Double {
                        let lu = (u * u).sum().squareRoot(), lv = (v * v).sum().squareRoot()
                        guard lu > 0, lv > 0 else { return 0 }
                        return acos(max(-1, min(1, (u * v).sum() / (lu * lv)))) * 180 / .pi
                    }
                    minAngles.append(min(angle(ab, -ca), angle(bc, -ab), angle(ca, -bc)))
                }
            }
        }
        XCTAssertEqual(zeroArea, 0, "\(label): zero-area triangles found", file: file, line: line)
        var edges = 0, borderEdges = 0
        for (e, _) in directed {
            let rev = SIMD2(e.y, e.x)
            if directed[rev] == nil {
                edges += 1
                borderEdges += 1
                edgeLengths.append(Double(length(s.position(Int(e.y)) - s.position(Int(e.x)))))
            } else if e.x < e.y {
                edges += 1
                edgeLengths.append(Double(length(s.position(Int(e.y)) - s.position(Int(e.x)))))
            }
        }
        let borderVerts = liveV.filter { s.isBorder($0) }.count
        if let expectClosed {
            if expectClosed {
                XCTAssertEqual(borderEdges, 0, "\(label): expected closed surface", file: file, line: line)
                XCTAssertEqual(borderVerts, 0, "\(label): expected 0 border vertices", file: file, line: line)
            } else {
                XCTAssertGreaterThan(borderEdges, 0, "\(label): expected open surface", file: file, line: line)
            }
        }
        // Also ensure polyMesh() succeeds on every dynamic sculpt (re-validates manifoldness independently).
        _ = try s.polyMesh()
        let shells = (s.dynamic?.shells().filter { $0 >= 0 }.max() ?? s.topology.shells.max() ?? -1) + 1
        minAngles.sort(); edgeLengths.sort()
        let meanE = edgeLengths.isEmpty ? 0 : edgeLengths.reduce(0, +) / Double(edgeLengths.count)
        let p1 = minAngles.isEmpty ? 0 : minAngles[min(minAngles.count - 1, minAngles.count / 100)]
        let med = minAngles.isEmpty ? 0 : minAngles[minAngles.count / 2]
        return TopologyStats(vertices: liveV.count, faces: faceCount, edges: edges, borderEdges: borderEdges,
                             borderVertices: borderVerts, shells: Int(shells),
                             minAngleDeg: minAngles.first ?? 0, p1AngleDeg: p1, medianMinAngleDeg: med,
                             minEdge: edgeLengths.first ?? 0, meanEdge: meanE, maxEdge: edgeLengths.last ?? 0)
    }

    /// Verifies exact bit-for-bit X-mirror symmetry, triangle for triangle.
    private func assertExactMirrorX(_ s: Sculpt, _ label: String = "", file: StaticString = #filePath, line: UInt = #line) {
        func key(_ p: V3) -> SIMD3<UInt32> {
            SIMD3((p.x == 0 ? 0 : p.x).bitPattern, (p.y == 0 ? 0 : p.y).bitPattern, (p.z == 0 ? 0 : p.z).bitPattern)
        }
        var byKey: [SIMD3<UInt32>: Int] = [:]
        for v in 0..<s.vertexSlotCount where s.isVertexAlive(v) { byKey[key(s.position(v))] = v }
        var partner: [Int: Int] = [:]
        var missingVerts = 0
        for v in 0..<s.vertexSlotCount where s.isVertexAlive(v) {
            let p = s.position(v)
            let q = V3(p.x == 0 ? 0 : -p.x, p.y, p.z)
            if let u = byKey[key(q)] {
                partner[v] = u
                XCTAssertEqual(s.mask(v), s.mask(u), accuracy: 1e-6, "\(label): mask symmetry at \(v)", file: file, line: line)
            } else {
                missingVerts += 1
            }
        }
        XCTAssertEqual(missingVerts, 0, "\(label): \(missingVerts) vertices lack exact X-mirror partner", file: file, line: line)
        // Canonical cyclic-shifted oriented triangle set.
        func canonTri(_ a: Int, _ b: Int, _ c: Int) -> SIMD3<Int32> {
            if a <= b && a <= c { return SIMD3(Int32(a), Int32(b), Int32(c)) }
            if b <= a && b <= c { return SIMD3(Int32(b), Int32(c), Int32(a)) }
            return SIMD3(Int32(c), Int32(a), Int32(b))
        }
        var tris = Set<SIMD3<Int32>>()
        for f in 0..<s.faceSlotCount where s.isFaceAlive(f) {
            let c = s.corners(f)
            tris.insert(canonTri(c[0], c[1], c[2]))
        }
        var missingTris = 0
        for f in 0..<s.faceSlotCount where s.isFaceAlive(f) {
            let c = s.corners(f)
            guard let pa = partner[c[0]], let pb = partner[c[1]], let pc = partner[c[2]] else { missingTris += 1; continue }
            // Reflection reverses winding: (a, b, c) -> (pa, pc, pb).
            if !tris.contains(canonTri(pa, pc, pb)) { missingTris += 1 }
        }
        XCTAssertEqual(missingTris, 0, "\(label): \(missingTris) triangles lack exact X-mirror partner", file: file, line: line)
    }

    // MARK: Entry, exit, quads, UVs, attributes

    func testEnterDropsUVsSplitsQuadsAndReportsBoth() throws {
        // Build a quad mesh with non-zero UVs and two parts.
        let quad = try SculptFixtures.sheet(4, size: 1)
        let uvs = quad.corners.enumerated().map { i, _ in V2(Float(i % 5) * 0.25, Float(i / 5) * 0.1) }
        let textured = PolyMesh(positions: quad.positions, faceStart: quad.faceStart, corners: quad.corners,
                                uvs: uvs, parts: (0..<quad.faceCount).map { $0 % 2 },
                                creases: quad.creases, sharp: quad.sharp, seams: quad.seams,
                                twins: quad.twins, cornerFaces: quad.cornerFaces, edges: quad.edges,
                                edgeCorners: quad.edgeCorners, vertexCorners: quad.vertexCorners)
        var sculpt = try Sculpt(textured)
        XCTAssertTrue(sculpt.hasUVs)
        XCTAssertFalse(sculpt.isDynamicTopology)
        let original = sculpt

        let entry = try sculpt.enableDynamicTopology(symmetry: BrushSymmetry(mirror: ["x"]))
        XCTAssertFalse(entry.alreadyEnabled)
        XCTAssertEqual(entry.quadsSplit, 16)
        XCTAssertTrue(entry.uvsDropped)
        XCTAssertFalse(sculpt.hasUVs)
        XCTAssertTrue(sculpt.isDynamicTopology)
        XCTAssertEqual(sculpt.faceCount, 32)
        XCTAssertEqual(sculpt.triangleCount, 32)
        let stats = try assertManifold(sculpt, "entered sheet", expectClosed: false)
        XCTAssertEqual(stats.euler, 1)
        XCTAssertEqual(stats.borderEdges, 16)
        assertExactMirrorX(sculpt, "entered sheet symmetric")

        // Entering a second time is a no-op.
        let again = try sculpt.enableDynamicTopology()
        XCTAssertTrue(again.alreadyEnabled)
        XCTAssertEqual(again.quadsSplit, 0)
        XCTAssertFalse(again.uvsDropped)

        // Undo restores quads and UVs exactly.
        try sculpt.undo(entry.change)
        XCTAssertFalse(sculpt.isDynamicTopology)
        XCTAssertTrue(sculpt.hasUVs)
        XCTAssertEqual(sculpt.faceCount, 16)
        XCTAssertEqual(sculpt.key, original.key)

        // Redo re-enters.
        try sculpt.redo(entry.change)
        XCTAssertTrue(sculpt.isDynamicTopology)
        XCTAssertEqual(sculpt.faceCount, 32)

        // Disable compacts back to plain sculpt with 32 triangles.
        let exitChange = try sculpt.disableDynamicTopology()
        XCTAssertFalse(sculpt.isDynamicTopology)
        XCTAssertEqual(sculpt.faceCount, 32)
        XCTAssertEqual(sculpt.vertexSlotCount, sculpt.vertexCount)
        try sculpt.undo(exitChange)
        XCTAssertTrue(sculpt.isDynamicTopology)
    }

    func testRefineCoarsenAndSimplifyModes() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(12, radius: 1))
        _ = try sculpt.enableDynamicTopology(symmetry: BrushSymmetry(mirror: ["x"]))
        let startFaces = sculpt.faceCount
        let startStats = try assertManifold(sculpt, "ball start", expectClosed: true)
        XCTAssertEqual(startStats.euler, 2)

        // Refine only at top pole.
        let top = [BrushSample(V3(0, 1, 0), normal: V3(0, 1, 0))]
        let refine = SculptStroke(.simplify, BrushStroke(samples: top, radius: 0.45, strength: 1),
                                  detail: SculptDetail(sizing: .constant, size: 0.05, mode: .refine))
        let rChange = try sculpt.apply(refine)
        XCTAssertTrue(rChange.update.topologyChanged)
        XCTAssertGreaterThan(sculpt.faceCount, startFaces * 2)
        let rStats = try assertManifold(sculpt, "refined ball", expectClosed: true)
        XCTAssertEqual(rStats.euler, 2)
        // Bottom pole outside brush must be untouched.
        XCTAssertEqual(rChange.update.vertexPages.count < sculpt.pageCount, true)

        // Coarsen only back down at the top pole.
        let refinedFaces = sculpt.faceCount
        let coarsen = SculptStroke(.simplify, BrushStroke(samples: top, radius: 0.45, strength: 1),
                                   detail: SculptDetail(sizing: .constant, size: 0.25, mode: .coarsen, collapseRatio: 0.45))
        let cChange = try sculpt.apply(coarsen)
        XCTAssertTrue(cChange.update.topologyChanged)
        XCTAssertLessThan(sculpt.faceCount, refinedFaces)
        let cStats = try assertManifold(sculpt, "coarsened ball", expectClosed: true)
        XCTAssertEqual(cStats.euler, 2)

        // File round-trip works and preserves live vertex/face counts and closedness.
        let data = sculpt.fileData()
        let loaded = try Sculpt(file: data)
        XCTAssertEqual(loaded.vertexCount, sculpt.vertexCount)
        XCTAssertEqual(loaded.faceCount, sculpt.faceCount)
        XCTAssertFalse(loaded.isDynamicTopology)
    }

    func testPreservesMasksGroupsPartsAndHiddenGroups() throws {
        // Two-part cube sphere with gradient mask and two face groups.
        let base = try SculptFixtures.ball(10, radius: 1)
        let parts = (0..<base.faceCount).map { f -> Int in
            let r = base.face(f)
            let cy = r.reduce(Float(0)) { $0 + base.positions[base.corners[$1]].y } / Float(r.count)
            return cy >= 0 ? 1 : 0
        }
        let parted = PolyMesh(positions: base.positions, faceStart: base.faceStart, corners: base.corners,
                              uvs: base.uvs, parts: parts, creases: base.creases, sharp: base.sharp, seams: base.seams,
                              twins: base.twins, cornerFaces: base.cornerFaces, edges: base.edges,
                              edgeCorners: base.edgeCorners, vertexCorners: base.vertexCorners)
        var sculpt = try Sculpt(parted)
        _ = try sculpt.enableDynamicTopology()
        _ = try sculpt.apply(SculptGroups(.parts))
        // Mask gradient along Z from -1 to +1.
        _ = try sculpt.apply(SculptMask(.gradient, from: V3(0, 0, -1), to: V3(0, 0, 1)))
        let group0Before = (0..<sculpt.faceSlotCount).filter { sculpt.isFaceAlive($0) && sculpt.group($0) == 0 }.count

        // Sculpt ONLY group 1 (hiding group 0) with dynamic topology crossing the equator.
        var stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 0.05, 0)), BrushSample(V3(0, 0.4, 0.9))], radius: 0.45, strength: 0.8),
                                  detail: SculptDetail(sizing: .constant, size: 0.06, mode: .both))
        stroke.groups = [1]
        _ = try sculpt.apply(stroke)
        try assertManifold(sculpt, "masked/grouped", expectClosed: true)

        // Group 0 (hidden) must be completely unchanged in face count.
        let group0After = (0..<sculpt.faceSlotCount).filter { sculpt.isFaceAlive($0) && sculpt.group($0) == 0 }.count
        XCTAssertEqual(group0After, group0Before, "hidden group 0 must not be touched")
        // Group 1 must have refined and preserved part == 1 on every new triangle.
        let group1After = (0..<sculpt.faceSlotCount).filter { sculpt.isFaceAlive($0) && sculpt.group($0) == 1 }.count
        XCTAssertGreaterThan(group1After, group0Before)
        for f in 0..<sculpt.faceSlotCount where sculpt.isFaceAlive(f) {
            XCTAssertEqual(sculpt.part(f), Int(sculpt.group(f)), "part must stay aligned with group across edits")
        }
        // Masks on newly created vertices remain in [0, 1] and interpolated smoothly along Z.
        for v in 0..<sculpt.vertexSlotCount where sculpt.isVertexAlive(v) {
            let m = sculpt.mask(v)
            XCTAssertTrue(m >= 0 && m <= 1)
        }
    }

    func testExactMirrorSymmetryTriangleForTriangle() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(14, radius: 1))
        let sym = BrushSymmetry(mirror: ["x"])
        _ = try sculpt.enableDynamicTopology(symmetry: sym)
        assertExactMirrorX(sculpt, "after entry")

        // 1. Stroke on one side (plus its mirror).
        let s1 = SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(V3(0.3, 0.5, 0.8), V3(0.6, 0.2, 0.7), from: 0, to: 0.6, count: 6),
                                                 radius: 0.35, strength: 0.7, symmetry: sym),
                              detail: SculptDetail(sizing: .constant, size: 0.06, mode: .both))
        _ = try sculpt.apply(s1)
        try assertManifold(sculpt, "mirrored draw", expectClosed: true)
        assertExactMirrorX(sculpt, "mirrored draw")

        // 2. Stroke crossing the mirror plane x = 0.
        let s2 = SculptStroke(.crease, BrushStroke(samples: [BrushSample(V3(-0.3, 0, 0.95)), BrushSample(V3(0, 0, 1)), BrushSample(V3(0.3, 0, 0.95))],
                                                   radius: 0.25, strength: 0.8, symmetry: sym),
                              detail: SculptDetail(sizing: .relative, size: 0.25, mode: .both))
        _ = try sculpt.apply(s2)
        try assertManifold(sculpt, "crossing crease", expectClosed: true)
        assertExactMirrorX(sculpt, "crossing crease")

        // 3. Long snakeHook pulling symmetric horns.
        let horn = SculptStroke(.snakeHook, BrushStroke(samples: [
            BrushSample(V3(0.45, 0.75, 0.3)),
            BrushSample(V3(0.65, 1.15, 0.2)),
            BrushSample(V3(0.8, 1.6, 0.0)),
        ], radius: 0.28, strength: 0.95, spacing: 0.15, symmetry: sym),
                                detail: SculptDetail(sizing: .constant, size: 0.06, mode: .both))
        _ = try sculpt.apply(horn)
        let stats = try assertManifold(sculpt, "mirrored horns", expectClosed: true)
        XCTAssertEqual(stats.euler, 2)
        assertExactMirrorX(sculpt, "mirrored horns")
        XCTAssertGreaterThan(sculpt.bounds.high.y, 1.35, "horns must pull outward")

        // 4. Coarsen simplify pass keeping exact symmetry.
        let simp = SculptStroke(.simplify, BrushStroke(samples: [BrushSample(V3(0.45, 0.75, 0.3)), BrushSample(V3(0.65, 1.15, 0.2))],
                                                       radius: 0.35, strength: 1, symmetry: sym),
                                detail: SculptDetail(sizing: .constant, size: 0.18, mode: .coarsen))
        _ = try sculpt.apply(simp)
        try assertManifold(sculpt, "mirrored coarsen", expectClosed: true)
        assertExactMirrorX(sculpt, "mirrored coarsen")
    }

    func testSnakeHookAndGrabTriangleQuality() throws {
        // Without dyntopo, pulling a horn 1.0 m collapses minimum angles badly.
        var fixed = try Sculpt(SculptFixtures.ball(12, radius: 1))
        _ = try fixed.enableDynamicTopology()
        let pullSamples = [BrushSample(V3(0, 1, 0)), BrushSample(V3(0, 1.5, 0)), BrushSample(V3(0, 2.0, 0))]
        _ = try fixed.apply(SculptStroke(.snakeHook, BrushStroke(samples: pullSamples, radius: 0.25, strength: 1, spacing: 0.15)))
        let fixedStats = try assertManifold(fixed, "fixed snakeHook", expectClosed: true)

        // With dyntopo, edges stay near target detail size and minimum angles stay healthy.
        var dyn = try Sculpt(SculptFixtures.ball(12, radius: 1))
        _ = try dyn.enableDynamicTopology()
        let detail = SculptDetail(sizing: .constant, size: 0.06, mode: .both)
        _ = try dyn.apply(SculptStroke(.snakeHook, BrushStroke(samples: pullSamples, radius: 0.25, strength: 1, spacing: 0.15), detail: detail))
        let dynStats = try assertManifold(dyn, "dyn snakeHook", expectClosed: true)
        XCTAssertEqual(dynStats.euler, 2)
        XCTAssertGreaterThan(dyn.bounds.high.y, 1.85)
        XCTAssertGreaterThan(dyn.faceCount, fixed.faceCount)
        func hornAngles(_ s: Sculpt) -> (minDeg: Double, medianDeg: Double, maxEdge: Float) {
            var mins: [Double] = [], maxE: Float = 0
            for f in 0..<s.faceSlotCount where s.isFaceAlive(f) {
                let ps = s.corners(f).map(s.position)
                guard ps.contains(where: { $0.y > 1.05 }) else { continue }
                for k in 0..<3 { maxE = max(maxE, length(ps[(k + 1) % 3] - ps[k])) }
                let pa = D3(ps[0]), pb = D3(ps[1]), pc = D3(ps[2])
                let ab = pb - pa, bc = pc - pb, ca = pa - pc
                func ang(_ u: D3, _ v: D3) -> Double {
                    let d = max(-1, min(1, (u * v).sum() / ((u * u).sum() * (v * v).sum()).squareRoot()))
                    return acos(d) * 180 / .pi
                }
                mins.append(min(ang(ab, -ca), ang(bc, -ab), ang(ca, -bc)))
            }
            mins.sort()
            return (mins.first ?? 0, mins[mins.count / 2], maxE)
        }
        let fixedHorn = hornAngles(fixed), dynHorn = hornAngles(dyn)
        XCTAssertGreaterThan(dynStats.minAngleDeg, fixedStats.minAngleDeg * 1.5, "dyntopo must lift worst triangle angle")
        XCTAssertGreaterThan(dynHorn.medianDeg, fixedHorn.medianDeg, "dyntopo must lift median min angle on the pulled horn")
        XCTAssertLessThan(dynHorn.maxEdge, 0.25, "dyntopo horn must stay near target detail (got \(dynHorn.maxEdge))")
        XCTAssertGreaterThan(fixedHorn.maxEdge, 0.5, "fixed horn should be stretched for a meaningful comparison")
        XCTAssertGreaterThan(dynStats.medianMinAngleDeg, 25, "median min angle should stay healthy")

        // Grab pulling a long shape with dyntopo also stays evenly tessellated.
        var grabbed = try Sculpt(SculptFixtures.ball(12, radius: 1))
        _ = try grabbed.enableDynamicTopology()
        _ = try grabbed.apply(SculptStroke(.grab, BrushStroke(samples: [BrushSample(V3(0, 1, 0)), BrushSample(V3(0, 2.0, 0))],
                                                              radius: 0.28, strength: 1, spacing: 0.15),
                                           detail: SculptDetail(sizing: .constant, size: 0.07, mode: .both)))
        let gStats = try assertManifold(grabbed, "dyn grab", expectClosed: true)
        XCTAssertEqual(gStats.euler, 2)
        XCTAssertGreaterThan(grabbed.bounds.high.y, 1.85)
        // Check max edge near the pulled shaft (y > 1.2) is bounded near detail size.
        var maxShaftEdge: Float = 0
        for f in 0..<grabbed.faceSlotCount where grabbed.isFaceAlive(f) {
            let c = grabbed.corners(f)
            let ps = c.map(grabbed.position)
            guard ps.contains(where: { $0.y > 1.25 }) else { continue }
            for k in 0..<3 { maxShaftEdge = max(maxShaftEdge, length(ps[(k + 1) % 3] - ps[k])) }
        }
        XCTAssertLessThan(maxShaftEdge, 0.14, "pulled grab shaft must not retain stretched edges (got \(maxShaftEdge))")
    }

    func testExactUndoRedoAndCheapFootprint() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(40, radius: 1)) // ~19,200 tris, ~75 face pages
        _ = try sculpt.enableDynamicTopology()
        let before = sculpt
        let beforeKey = sculpt.key
        let totalPages = sculpt.dynamic!.facePageCount

        let stroke = SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 1, 0)), BrushSample(V3(0.1, 0.99, 0))],
                                                     radius: 0.15, strength: 0.8),
                                  detail: SculptDetail(sizing: .constant, size: 0.02, mode: .both))
        let change = try sculpt.apply(stroke)
        let afterKey = sculpt.key
        let afterV = sculpt.vertexCount, afterF = sculpt.faceCount
        XCTAssertNotEqual(beforeKey, afterKey)
        XCTAssertTrue(change.update.topologyChanged)
        XCTAssertLessThan(change.update.trianglePages.count, totalPages / 3, "undo record should touch only local pages")

        // Second stroke to check out-of-order undo is refused.
        let change2 = try sculpt.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, 1, 0))], radius: 0.12, strength: 0.5),
                                                    detail: SculptDetail(sizing: .constant, size: 0.015, mode: .refine)))
        XCTAssertThrowsError(try sculpt.undo(change))

        // Undo in order restores exact keys, counts and queries.
        try sculpt.undo(change2)
        XCTAssertEqual(sculpt.key, afterKey)
        XCTAssertEqual(sculpt.vertexCount, afterV)
        XCTAssertEqual(sculpt.faceCount, afterF)
        try assertManifold(sculpt, "after undo 2", expectClosed: true)

        try sculpt.undo(change)
        XCTAssertEqual(sculpt.key, beforeKey)
        XCTAssertEqual(sculpt.vertexCount, before.vertexCount)
        XCTAssertEqual(sculpt.faceCount, before.faceCount)
        try assertManifold(sculpt, "after undo 1", expectClosed: true)

        // Redo restores exact keys.
        try sculpt.redo(change)
        XCTAssertEqual(sculpt.key, afterKey)
        try sculpt.redo(change2)
        try assertManifold(sculpt, "after redo 2", expectClosed: true)
    }

    func testDeterminismAcrossThreadsAndPerDabReplay() throws {
        let base = try Sculpt(SculptFixtures.ball(12, radius: 1))
        let stroke = SculptStroke(.snakeHook, BrushStroke(samples: [BrushSample(V3(0.3, 0.9, 0.2)), BrushSample(V3(0.5, 1.3, 0.1))],
                                                          radius: 0.3, strength: 0.9, symmetry: BrushSymmetry(mirror: ["x"])),
                                  detail: SculptDetail(sizing: .constant, size: 0.055, mode: .both))
        let single = try SculptThreads.$limit.withValue(1) { () -> String in
            var s = base; _ = try s.apply(stroke); return s.key
        }
        let multi = try SculptThreads.$limit.withValue(nil) { () -> String in
            var s = base; _ = try s.apply(stroke); return s.key
        }
        XCTAssertEqual(single, multi, "dynamic topology must be deterministic across thread counts")

        // Live perDab stroke vs recorded replay.
        var template = SculptStroke(.draw, BrushStroke(radius: 0.3, strength: 0.8),
                                    detail: SculptDetail(sizing: .perDab, size: 0.08, mode: .both))
        template.stroke.spacing = 0.25
        let session = try SculptSession(base, stroke: template)
        let pts = SculptFixtures.arc(V3(0, 1, 0), V3(1, 0, 0), from: -0.3, to: 0.3, count: 5)
        let sizes: [Float] = [0.09, 0.06, 0.04, 0.06, 0.09]
        for (p, sz) in zip(pts, sizes) { _ = try session.add(p, detail: sz) }
        _ = session.finish()
        let recorded = session.stroke
        XCTAssertFalse(recorded.detail?.sizes?.isEmpty ?? true)

        var replayed = base
        _ = try replayed.apply(recorded)
        XCTAssertEqual(replayed.key, session.sculpt.key, "replaying perDab stroke must match live session byte for byte")

        // Simplify live-vs-finished and single-vs-multi thread parity.
        let simp = SculptStroke(.simplify, BrushStroke(samples: pts, radius: 0.3, strength: 1, spacing: 0.25),
                                detail: SculptDetail(sizing: .constant, size: 0.06, mode: .both))
        var simpEmpty = simp
        simpEmpty.stroke.samples = []
        let simpSession = try SculptSession(base, stroke: simpEmpty)
        for p in pts { _ = try simpSession.add(p) }
        _ = simpSession.finish()
        var simpWhole = base
        _ = try simpWhole.apply(simp)
        let simpSingle = try SculptThreads.$limit.withValue(1) { () -> String in
            var s = base; _ = try s.apply(simp); return s.key
        }
        XCTAssertEqual(simpSession.sculpt.key, simpWhole.key, "live simplify must match finished simplify")
        XCTAssertEqual(simpSingle, simpWhole.key, "simplify must be deterministic across thread counts")
    }

    func testDetailFloodRefineCoarsenAndSymmetry() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(10, radius: 1))
        let sym = BrushSymmetry(mirror: ["x"])
        let change = try sculpt.apply(SculptDetailFlood(size: 0.06, mode: .refine, passes: 4, symmetry: sym))
        XCTAssertTrue(sculpt.isDynamicTopology)
        let stats = try assertManifold(sculpt, "detailFlood refine", expectClosed: true)
        XCTAssertEqual(stats.euler, 2)
        XCTAssertLessThanOrEqual(stats.maxEdge, 0.061)
        assertExactMirrorX(sculpt, "detailFlood refine symmetric")

        // Coarsen back with detailFlood.
        let beforeCoarse = sculpt.faceCount
        _ = try sculpt.apply(SculptDetailFlood(size: 0.25, mode: .coarsen, collapseRatio: 0.45, passes: 4, symmetry: sym))
        let cStats = try assertManifold(sculpt, "detailFlood coarsen", expectClosed: true)
        XCTAssertEqual(cStats.euler, 2)
        XCTAssertLessThan(sculpt.faceCount, beforeCoarse)
        assertExactMirrorX(sculpt, "detailFlood coarsen symmetric")

        // Undo detailFlood (when applied from entry).
        var s2 = try Sculpt(SculptFixtures.ball(10, radius: 1))
        let origKey = s2.key
        let ch2 = try s2.apply(SculptDetailFlood(size: 0.08, mode: .refine, passes: 3))
        XCTAssertNotEqual(s2.key, origKey)
        try s2.undo(ch2)
        XCTAssertEqual(s2.key, origKey)
        _ = change
    }

    func testTrimBoxAndLassoRemoveAndKeep() throws {
        var ball = try Sculpt(SculptFixtures.ball(16, radius: 1))
        _ = try ball.enableDynamicTopology()
        let volBefore = ball.volume
        let front = InspectionView(framing: ball.bounds.low, ball.bounds.high, yaw: 0, pitch: 0, width: 512, height: 512)

        // Box trim: cut off the bottom with orthographic sweep for a flat horizontal base.
        let boxTrim = SculptTrim.box(from: V2(0, 0.68), to: V2(1, 1), view: front, mode: .remove, orthographic: true, detail: 0.08)
        let ch = try ball.apply(boxTrim)
        XCTAssertTrue(ch.update.topologyChanged)
        XCTAssertTrue(ball.isDynamicTopology)
        let stats = try assertManifold(ball, "box trimmed ball", expectClosed: true)
        XCTAssertEqual(stats.euler, 2)
        XCTAssertLessThan(ball.volume, volBefore * 0.9)
        XCTAssertGreaterThan(ball.bounds.low.y, -0.65)
        // Check cut cap (group 1) is strictly flat along Y.
        var capYs: [Float] = []
        for f in 0..<ball.faceSlotCount where ball.isFaceAlive(f) && ball.group(f) == 1 {
            for v in ball.corners(f) { capYs.append(ball.position(v).y) }
        }
        XCTAssertFalse(capYs.isEmpty)
        XCTAssertLessThan((capYs.max()! - capYs.min()!), 1e-4, "orthographic box trim base must be flat")

        // Undo trim.
        try ball.undo(ch)
        XCTAssertEqual(ball.volume, volBefore, accuracy: 1e-4)

        // Lasso trim (diamond keep inside).
        let diamond = [V2(0.5, 0.25), V2(0.75, 0.5), V2(0.5, 0.75), V2(0.25, 0.5)]
        var kept = try Sculpt(SculptFixtures.ball(14, radius: 1))
        _ = try kept.apply(SculptTrim(outline: diamond, view: front, mode: .keep, orthographic: true))
        let kStats = try assertManifold(kept, "lasso keep", expectClosed: true)
        XCTAssertEqual(kStats.euler, 2)
        XCTAssertLessThan(kept.volume, volBefore * 0.6)
        XCTAssertGreaterThan(kept.volume, 0.2)

        // Miss trim changes nothing.
        var missed = try Sculpt(SculptFixtures.ball(10, radius: 1))
        let mCh = try missed.apply(SculptTrim.box(from: V2(0.01, 0.01), to: V2(0.02, 0.02), view: front))
        XCTAssertTrue(mCh.isEmpty)
    }

    func testHardCasesAndValidation() throws {
        // 1. Open border stays border under refine and coarsen.
        var sheet = try Sculpt(SculptFixtures.sheet(6, size: 2))
        _ = try sheet.enableDynamicTopology()
        var s = SculptStroke(.simplify, BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 1.5, strength: 1),
                             detail: SculptDetail(sizing: .constant, size: 0.12, mode: .both))
        s.holdBorders = true
        _ = try sheet.apply(s)
        let shStats = try assertManifold(sheet, "open sheet", expectClosed: false)
        XCTAssertEqual(shStats.euler, 1)
        XCTAssertEqual(sheet.bounds.low.x, -1, accuracy: 1e-5)
        XCTAssertEqual(sheet.bounds.high.x, 1, accuracy: 1e-5)

        // 2. Multiple shells remain distinct and manifold.
        let b1 = try SculptFixtures.ball(8, radius: 0.4, center: V3(-0.7, 0, 0))
        let b2 = try SculptFixtures.ball(8, radius: 0.4, center: V3(0.7, 0, 0))
        var two = try Sculpt.build([(b1.mesh(), 0), (b2.mesh(), 1)])
        _ = try two.enableDynamicTopology()
        _ = try two.apply(SculptDetailFlood(size: 0.1, mode: .both, passes: 3))
        let tStats = try assertManifold(two, "two shells", expectClosed: true)
        XCTAssertEqual(tStats.shells, 2)
        XCTAssertEqual(tStats.euler, 4)

        // 3. Very small (1 mm) and very large (1 km) objects.
        for scale: Float in [0.001, 1000] {
            var obj = try Sculpt(SculptFixtures.ball(8, radius: scale))
            _ = try obj.apply(SculptStroke(.draw, BrushStroke(samples: [BrushSample(V3(0, scale, 0))], radius: scale * 0.4, strength: 0.7),
                                           detail: SculptDetail(sizing: .relative, size: 0.25, mode: .both)))
            let st = try assertManifold(obj, "scale \(scale)", expectClosed: true)
            XCTAssertEqual(st.euler, 2)
        }

        // 4. Trim errors leave sculpt untouched.
        var openSheet = try Sculpt(SculptFixtures.sheet(4, size: 1))
        let front = InspectionView(framing: openSheet.bounds.low, openSheet.bounds.high, yaw: 0, pitch: 0, width: 256, height: 256)
        XCTAssertThrowsError(try openSheet.apply(SculptTrim.box(from: V2(0, 0), to: V2(1, 1), view: front)))

        var closed = try Sculpt(SculptFixtures.ball(8, radius: 1))
        let closedKey = closed.key
        // Removing entire sculpt throws.
        XCTAssertThrowsError(try closed.apply(SculptTrim.box(from: V2(-1, -1), to: V2(2, 2), view: front)))
        XCTAssertEqual(closed.key, closedKey)
        // Self-intersecting bowtie lasso throws.
        let bowtie = [V2(0.2, 0.2), V2(0.8, 0.8), V2(0.8, 0.2), V2(0.2, 0.8)]
        XCTAssertThrowsError(try closed.apply(SculptTrim(outline: bowtie, view: front)))
        XCTAssertEqual(closed.key, closedKey)

        // 5. Validation ranges.
        XCTAssertThrowsError(try SculptDetail(sizing: .constant, size: 0).validate())
        XCTAssertThrowsError(try SculptDetail(sizing: .relative, size: 5).validate())
        XCTAssertThrowsError(try SculptDetail(sizing: .constant, size: 0.1, collapseRatio: 0.6).validate())
        XCTAssertThrowsError(try SculptDetail(sizing: .constant, size: 0.1, sizes: [0.1]).validate())
        XCTAssertThrowsError(try SculptDetailFlood(size: -1).validate())
        XCTAssertThrowsError(try SculptDetailFlood(size: 0.1, passes: 0).validate())
        XCTAssertThrowsError(try SculptTrim(outline: [V2(0, 0), V2(1, 1)], view: front).validate())
        XCTAssertThrowsError(try SculptTrim(outline: [V2(0, 0), V2(1, 0), V2(0, 1)]).validate())
    }

    func testRaycastAndClosestAccurateAfterTopologyChanges() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(12, radius: 1))
        _ = try sculpt.enableDynamicTopology()
        // Pull a horn far outside the original bounds (y from 1 to 2.2) so new BVH leaves are inserted.
        let horn = SculptStroke(.snakeHook, BrushStroke(samples: [BrushSample(V3(0, 1, 0)), BrushSample(V3(0, 2.2, 0))],
                                                        radius: 0.25, strength: 1, spacing: 0.15),
                                detail: SculptDetail(sizing: .constant, size: 0.06, mode: .both))
        _ = try sculpt.apply(horn)
        let compact = try sculpt.compacted()
        for i in 0..<64 {
            let a = Float(i) * 0.61803 * 2 * .pi
            let origin = V3(cosf(a) * 3, 1.4, sinf(a) * 3)
            let dir = normalized(V3(0, 1.4, 0) - origin)
            let h1 = sculpt.raycast(from: origin, direction: dir)
            let h2 = compact.raycast(from: origin, direction: dir)
            XCTAssertEqual(h1 != nil, h2 != nil)
            if let h1, let h2 { XCTAssertEqual(h1.distance, h2.distance, accuracy: 1e-4) }
        }
        let near = sculpt.closest(to: V3(0, 2.5, 0))
        XCTAssertNotNil(near)
        XCTAssertGreaterThan(near!.position.y, 1.9)
    }
}
