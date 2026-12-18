import Foundation
import XCTest
@testable import Meridian

final class DecimateScaleTests: XCTestCase {
    private struct LCG {
        var s: UInt64
        mutating func next() -> Float {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Float(s >> 40) / Float(1 << 24)
        }
        mutating func int(_ bound: Int) -> Int { min(bound - 1, Int(next() * Float(bound))) }
    }

    private func same(_ a: PolyMesh, _ b: PolyMesh) -> Bool {
        a.positions.map(\.x.bitPattern) == b.positions.map(\.x.bitPattern)
            && a.positions.map(\.y.bitPattern) == b.positions.map(\.y.bitPattern)
            && a.positions.map(\.z.bitPattern) == b.positions.map(\.z.bitPattern)
            && a.corners == b.corners && a.faceStart == b.faceStart
            && a.sharp == b.sharp && a.seams == b.seams
            && a.creases.map(\.bitPattern) == b.creases.map(\.bitPattern)
    }

    private func sameMesh(_ a: Mesh, _ b: Mesh) -> Bool {
        a.indices == b.indices && a.vertices.count == b.vertices.count && zip(a.vertices, b.vertices).allSatisfy { u, v in
            u.position.x.bitPattern == v.position.x.bitPattern
                && u.position.y.bitPattern == v.position.y.bitPattern
                && u.position.z.bitPattern == v.position.z.bitPattern
                && u.normal.x.bitPattern == v.normal.x.bitPattern
                && u.normal.y.bitPattern == v.normal.y.bitPattern
                && u.normal.z.bitPattern == v.normal.z.bitPattern
                && u.uv.x.bitPattern == v.uv.x.bitPattern
                && u.uv.y.bitPattern == v.uv.y.bitPattern
        }
    }

    private func manifoldProblems(_ m: PolyMesh) -> Int {
        var bad = 0
        for h in m.corners.indices {
            let t = m.twins[h]
            if t >= 0 && (m.twins[t] != h || m.corners[t] != m.target(h)) { bad += 1 }
        }
        var valence = 0
        for v in 0..<m.vertexCount {
            if m.vertexCorners[v] < 0 { bad += 1 } else { valence += m.outgoing(v).count }
        }
        if valence != m.cornerCount { bad += 1 }
        return bad
    }

    private func signature(_ m: PolyMesh) -> [Int] {
        [
            m.faceCount, m.triangleCount, m.edgeCount, m.vertexCount,
            m.seams.filter { $0 }.count,
            m.sharp.filter { $0 }.count,
            m.creases.filter { $0 > 0 }.count,
            Int((m.creases.reduce(0, +) * 100).rounded()),
        ]
    }

    private func maxVertexError(positions: [V3], scale s: Float, reference: [V3], extent: Double) -> Double {
        let inv = 1.0 / Double(s)
        var worst = 0.0
        for p in positions {
            let unscaled = D3(p) * inv
            var best = Double.infinity
            for q in reference {
                let d = unscaled - D3(q)
                let l2 = (d * d).sum()
                if l2 < best { best = l2 }
            }
            worst = max(worst, best.squareRoot() / extent)
        }
        return worst
    }

    private func maxIndexedVertexError(positions: [V3], scale s: Float, reference: [V3], extent: Double) -> Double {
        guard positions.count == reference.count else { return .infinity }
        let inv = 1.0 / Double(s)
        var worst = 0.0
        for i in positions.indices {
            let d = D3(positions[i]) * inv - D3(reference[i])
            worst = max(worst, (d * d).sum().squareRoot() / extent)
        }
        return worst
    }

    private struct Trial {
        enum Kind { case box, cylinder }
        var kind: Kind
        var segments: Int
        var height: Float
        var radius: Float
        var subdivisions: Int
        var smoothSubdivide: Bool
        var edgeMarks: [Int]
        var creaseWeights: [Float]
        var ratio: Float
        var quads: Bool
    }

    private static let boxEdges: [(V3, V3)] = {
        var edges: [(V3, V3)] = []
        for axis in 0..<3 {
            let others = [0, 1, 2].filter { $0 != axis }
            for s1: Float in [-0.5, 0.5] {
                for s2: Float in [-0.5, 0.5] {
                    var a = V3(0, 0, 0)
                    a[others[0]] = s1; a[others[1]] = s2
                    var b = a
                    a[axis] = -0.5; b[axis] = 0.5
                    edges.append((a, b))
                }
            }
        }
        return edges
    }()

    private static func makeTrials() -> [Trial] {
        var rng = LCG(s: 4242)
        var trials: [Trial] = []
        for _ in 0..<40 {
            let isBox = rng.next() < 0.5
            let segments = [12, 16, 24, 32][rng.int(4)]
            let radius: Float = 0.3 + rng.next() * 0.4
            let height: Float = 0.4 + rng.next() * 1.2
            let subdivisions = isBox ? [1, 2][rng.int(2)] : [1, 2, 3][rng.int(3)]
            let smoothSubdivide = isBox && rng.next() < 0.5
            let markCount = isBox ? 12 : 6
            var marks: [Int] = [], weights: [Float] = []
            for _ in 0..<markCount {
                let r = rng.next()
                marks.append(r < 0.3 ? 1 : r < 0.55 ? 2 : r < 0.7 ? 3 : r < 0.8 ? 4 : 0)
                weights.append([0.25, 0.5, 0.75, 1.0][rng.int(4)])
            }
            let ratio: Float = 0.2 + rng.next() * 0.6
            let quads = rng.next() < 0.25
            trials.append(Trial(kind: isBox ? .box : .cylinder, segments: segments, height: height, radius: radius,
                                subdivisions: subdivisions, smoothSubdivide: smoothSubdivide,
                                edgeMarks: marks, creaseWeights: weights, ratio: ratio, quads: quads))
        }
        return trials
    }

    private func buildMarked(_ t: Trial, scale s: Float) throws -> PolyMesh {
        switch t.kind {
        case .box:
            var edits: [PolyEdit] = []
            for (i, (a, b)) in Self.boxEdges.enumerated() {
                let mid = (a + b) * 0.5
                let pt = V3(mid.x * 2 * t.radius, mid.y * t.height, mid.z * 2 * t.radius) * s
                let sel = PolySelector.nearest(.edge, to: pt)
                let m = t.edgeMarks[i]
                if m == 1 || m == 4 { edits.append(PolyEdit(kind: "seam", select: sel)) }
                if m == 2 || m == 4 { var e = PolyEdit(kind: "crease", select: sel); e.amount = t.creaseWeights[i]; edits.append(e) }
                if m == 3 { var e = PolyEdit(kind: "sharp", select: sel); e.mode = "clear"; edits.append(e) }
            }
            if t.smoothSubdivide {
                edits.append(PolyEdit(kind: "subdivide", count: t.subdivisions))
            } else {
                edits.append(PolyEdit(kind: "subdivideEdges", count: t.subdivisions + 1))
            }
            return try ShapeRecipe(kind: "box", radius: t.radius * s, height: t.height * s).polygons().applying(edits)
        case .cylinder:
            let r = t.radius * s, h = t.height * s
            var clear = PolyEdit(kind: "seam", select: .all(.edge)); clear.mode = "clear"
            var cyl = try ShapeRecipe(kind: "cylinder", radius: r, height: h, segments: t.segments).polygons().applying([clear])
            if t.subdivisions > 0 {
                let side = PolySelector.nearest(.edge, to: V3(r, 0, 0))
                cyl = try cyl.applying(PolyEdit(kind: "loopCut", select: side, count: t.subdivisions))
            }
            var edits: [PolyEdit] = []
            let ringCount = t.subdivisions + 2
            for k in 0..<min(ringCount, t.edgeMarks.count - 1) {
                let y = (-0.5 + Float(k) / Float(ringCount - 1)) * h
                let eps = 0.02 * h / Float(ringCount)
                let band = PolySelector(kind: "box", element: .edge, low: V3(-2 * r, y - eps, -2 * r), high: V3(2 * r, y + eps, 2 * r))
                let m = t.edgeMarks[k]
                if m == 1 || m == 4 { edits.append(PolyEdit(kind: "seam", select: band)) }
                if m == 2 || m == 4 { var e = PolyEdit(kind: "crease", select: band); e.amount = t.creaseWeights[k]; edits.append(e) }
                if m == 3 && (k == 0 || k == ringCount - 1) { var e = PolyEdit(kind: "sharp", select: band); e.mode = "clear"; edits.append(e) }
            }
            // Optional vertical seam along +X (or nearest side edge).
            let vert = PolySelector.nearest(.edge, to: V3(r, 0, 0))
            if t.edgeMarks[t.edgeMarks.count - 1] % 2 == 1 {
                edits.append(PolyEdit(kind: "seam", select: vert))
            }
            return edits.isEmpty ? cyl : try cyl.applying(edits)
        }
    }

    func testRandomMarkedMeshesMatchAcrossScales() throws {
        let wasCached = PolyStackCache.shared.isEnabled
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = wasCached }

        let trials = Self.makeTrials()
        let scales: [Float] = [1, 0.001, 0.37, 3.7, 1000, 1.0 / 64, 64]
        var scaleGaps: [String] = []
        var vertexGaps: [String] = []
        var violations: [String] = []
        var worstVertexError = 0.0
        var worstIndexedError = 0.0
        var slowest = 0.0

        for (n, t) in trials.enumerated() {
            var refSig: [Int] = []
            var refFaceSizes: [Int] = []
            var refPositions: [V3] = []
            var refExtent = 1.0

            for s in scales {
                let mesh = try buildMarked(t, scale: s)
                var dec = PolyEdit(kind: "decimate")
                dec.modifier.ratio = t.ratio
                if t.quads { dec.modifier.quads = true }

                let start = DispatchTime.now().uptimeNanoseconds
                let out = try mesh.applying(dec)
                slowest = max(slowest, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)

                if !same(out, try mesh.applying(dec)) {
                    violations.append("trial \(n) s=\(s): not deterministic")
                }
                if !out.isClosed { violations.append("trial \(n) s=\(s): open result") }
                if manifoldProblems(out) > 0 { violations.append("trial \(n) s=\(s): manifold problems") }
                if out.eulerCharacteristic != 2 { violations.append("trial \(n) s=\(s): euler \(out.eulerCharacteristic)") }
                if out.faceCount > 0 && out.volume <= 0 { violations.append("trial \(n) s=\(s): non-positive volume") }

                let sig = signature(out)
                let faceSizes = (0..<out.faceCount).map { out.face($0).count }.sorted()
                if s == 1 {
                    refSig = sig
                    refFaceSizes = faceSizes
                    refPositions = out.positions
                    let b = out.bounds
                    refExtent = max(1e-12, Double(length(b.high - b.low)))
                } else {
                    if sig != refSig || faceSizes != refFaceSizes {
                        scaleGaps.append("trial \(n) \(t.kind) seg=\(t.segments) sub=\(t.subdivisions) r=\(String(format: "%.2f", t.ratio)) q=\(t.quads) s=\(s): \(sig) vs \(refSig)")
                    }
                    let err = maxVertexError(positions: out.positions, scale: s, reference: refPositions, extent: refExtent)
                    worstVertexError = max(worstVertexError, err)
                    if sig == refSig {
                        let idxErr = maxIndexedVertexError(positions: out.positions, scale: s, reference: refPositions, extent: refExtent)
                        worstIndexedError = max(worstIndexedError, idxErr)
                    }
                    if err > 1e-5 {
                        vertexGaps.append(String(format: "trial %d %@ s=%g: maxErr=%.3e", n, "\(t.kind)", s, err))
                    }
                }
            }
        }

        if ProcessInfo.processInfo.environment["MERIDIAN_DECIMATE_DIAG"] == "1" {
            print(String(format: "DEC_SCALE trials=%d gaps=%d vertexGaps=%d violations=%d worstErr=%.3e worstIdxErr=%.3e slowest=%.6fs",
                         trials.count, scaleGaps.count, vertexGaps.count, violations.count, worstVertexError, worstIndexedError, slowest))
            for g in scaleGaps.prefix(30) { print("  GAP:", g) }
            for g in vertexGaps.prefix(20) { print("  VTX:", g) }
            for v in violations.prefix(20) { print("  VIO:", v) }
        }
        XCTAssertTrue(violations.isEmpty, violations.prefix(5).joined(separator: "\n"))
        XCTAssertTrue(scaleGaps.isEmpty, "\(scaleGaps.count) scale gaps:\n" + scaleGaps.prefix(10).joined(separator: "\n"))
        XCTAssertTrue(vertexGaps.isEmpty, "\(vertexGaps.count) vertex gaps:\n" + vertexGaps.prefix(10).joined(separator: "\n"))
        XCTAssertLessThanOrEqual(worstVertexError, 1e-5)
    }

    func testMarkedSphereLoopsMatchAcrossAllScales() throws {
        let wasCached = PolyStackCache.shared.isEnabled
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = wasCached }

        let scales: [Float] = [1, 1.0 / 64, 64, 0.001, 0.37, 3.7, 1000]
        var worstErr = 0.0
        for ratio: Float in [0.5, 0.25] {
            var refSig: [Int] = [], refPositions: [V3] = [], refExtent = 1.0
            for s in scales {
                var clear = PolyEdit(kind: "seam", select: .all(.edge)); clear.mode = "clear"
                let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5 * s, segments: 32).polygons().applying([clear])
                let ys = Set(sphere.positions.map { ($0.y / s * 1e4).rounded() / 1e4 }).sorted()
                let ring = ys.min { abs($0 - 0.25) < abs($1 - 0.25) }!
                func band(_ y: Float) -> PolySelector {
                    PolySelector(kind: "box", element: .edge, low: V3(-s, (y - 1e-3) * s, -s), high: V3(s, (y + 1e-3) * s, s))
                }
                var crease = PolyEdit(kind: "crease", select: band(ring)); crease.amount = 0.5
                let marked = try sphere.applying([PolyEdit(kind: "seam", select: band(0)), crease])
                var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = ratio
                let out = try marked.applying(dec)
                XCTAssertTrue(same(out, try marked.applying(dec)))
                XCTAssertEqual(manifoldProblems(out), 0)
                XCTAssertTrue(out.isClosed)
                XCTAssertEqual(out.eulerCharacteristic, 2)

                let sig = signature(out)
                if s == 1 {
                    refSig = sig; refPositions = out.positions
                    let b = out.bounds
                    refExtent = max(1e-12, Double(length(b.high - b.low)))
                } else {
                    XCTAssertEqual(sig, refSig, "ratio=\(ratio) s=\(s)")
                    let err = maxVertexError(positions: out.positions, scale: s, reference: refPositions, extent: refExtent)
                    worstErr = max(worstErr, err)
                    XCTAssertLessThanOrEqual(err, 1e-5, "ratio=\(ratio) s=\(s) err=\(err)")
                }
            }
        }
        if ProcessInfo.processInfo.environment["MERIDIAN_DECIMATE_DIAG"] == "1" {
            print(String(format: "DEC_SPHERE worstErr=%.3e", worstErr))
        }
    }

    func testDirectMeshDecimateHardCasesAcrossScales() throws {
        let scales: [Float] = [1, 1e-6, 0.001, 0.37, 3.7, 1000, 1e6, 1.0 / 64, 64]

        func scaled(_ mesh: Mesh, by s: Float) -> Mesh {
            Mesh(vertices: mesh.vertices.map {
                var v = $0; v.position *= s; return v
            }, indices: mesh.indices)
        }

        // Open boundary plane (flat, tilted) with maximumError = 0 and with targetTriangles.
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 1.5, segments: 12).build()
        let tilted = try plane.transformed(translation: V3(0.3, -0.2, 0.7), yaw: 0.4, pitch: 0.3, roll: -0.2)
        for s in scales {
            let m = scaled(tilted, by: s)
            let byTarget = try m.decimated(MeshDecimateOptions(targetTriangles: 2))
            XCTAssertEqual(byTarget.trianglesAfter, 2, "tilted plane target s=\(s)")
            XCTAssertTrue(sameMesh(byTarget.mesh, try m.decimated(MeshDecimateOptions(targetTriangles: 2)).mesh))
            let byBound = try m.decimated(MeshDecimateOptions(maximumError: 0))
            XCTAssertEqual(byBound.trianglesAfter, 2, "tilted plane zero bound s=\(s)")
            XCTAssertEqual(byBound.error, 0, "tilted plane zero error s=\(s)")
            let locked = try m.decimated(MeshDecimateOptions(targetTriangles: 2, lockBoundaries: true))
            XCTAssertEqual(try locked.mesh.topologyReport().boundaryEdges, 48, "locked plane s=\(s)")
        }

        // Open cylinder with locked and unlocked boundaries.
        let tube = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1.2, segments: 24).build()
        let openTris = (0..<tube.indices.count / 3).filter { t in
            let y0 = tube.vertices[Int(tube.indices[t * 3])].position.y
            let y1 = tube.vertices[Int(tube.indices[t * 3 + 1])].position.y
            let y2 = tube.vertices[Int(tube.indices[t * 3 + 2])].position.y
            return !(abs(y0 - 0.6) < 1e-4 && abs(y1 - 0.6) < 1e-4 && abs(y2 - 0.6) < 1e-4)
        }
        let cup = Mesh(vertices: tube.vertices, indices: openTris.flatMap { [tube.indices[$0 * 3], tube.indices[$0 * 3 + 1], tube.indices[$0 * 3 + 2]] })
        var refCupTris = 0, refCupVerts = 0, refCupBounds = 0, refCupPos: [V3] = []
        for s in scales {
            let m = scaled(cup, by: s)
            let res = try m.decimated(MeshDecimateOptions(targetTriangles: openTris.count / 3, lockBoundaries: true))
            let rep = try res.mesh.topologyReport()
            XCTAssertTrue(rep.isManifold, "cup s=\(s)")
            XCTAssertEqual(rep.boundaryEdges, 24, "cup rim s=\(s)")
            if s == 1 {
                refCupTris = res.trianglesAfter; refCupVerts = res.verticesAfter; refCupBounds = rep.boundaryEdges
                refCupPos = res.mesh.vertices.map(\.position)
            } else {
                XCTAssertEqual(res.trianglesAfter, refCupTris, "cup tris s=\(s)")
                XCTAssertEqual(res.verticesAfter, refCupVerts, "cup verts s=\(s)")
                XCTAssertEqual(rep.boundaryEdges, refCupBounds, "cup rim s=\(s)")
                XCTAssertLessThanOrEqual(maxVertexError(positions: res.mesh.vertices.map(\.position), scale: s, reference: refCupPos, extent: 1.5), 1e-5, "cup pos s=\(s)")
            }
        }

        // Several shells + thin part + degenerate face + sharpAngle + scaled maximumError.
        let left = try ShapeRecipe(kind: "sphere", radius: 0.4, segments: 24).build().transformed(translation: V3(-0.6, 0, 0))
        let right = try ShapeRecipe(kind: "sphere", radius: 0.3, segments: 24).build().transformed(translation: V3(0.6, 0, 0), scale: V3(1, 0.05, 1))
        var combined = try Mesh.merged([left, right])
        // Append one degenerate triangle (repeated index).
        combined = Mesh(vertices: combined.vertices, indices: combined.indices + [0, 0, 1])
        let validBefore = (combined.indices.count / 3) - 1
        var refMultiTris = 0, refMultiPos: [V3] = []
        for s: Float in [1, 0.001, 0.37, 3.7, 1000, 1.0 / 64, 64] {
            let m = scaled(combined, by: s)
            let res = try m.decimated(MeshDecimateOptions(targetTriangles: validBefore / 2))
            let rep = try res.mesh.topologyReport()
            XCTAssertTrue(rep.isSolid, "multi s=\(s)")
            XCTAssertTrue(rep.isManifold, "multi s=\(s)")
            XCTAssertEqual(rep.shells, 2, "multi shells s=\(s)")
            if s == 1 {
                refMultiTris = res.trianglesAfter; refMultiPos = res.mesh.vertices.map(\.position)
            } else {
                XCTAssertEqual(res.trianglesAfter, refMultiTris, "multi tris s=\(s)")
                XCTAssertLessThanOrEqual(maxVertexError(positions: res.mesh.vertices.map(\.position), scale: s, reference: refMultiPos, extent: 2.0), 1e-5, "multi pos s=\(s)")
            }
        }

        // Proportional maximumError stays strictly bounded and matches across scales.
        let sphere = Mesh.sphere(segments: 32)
        var refBoundTris = 0
        for s: Float in [1, 0.001, 1000, 1.0 / 64, 64] {
            let m = scaled(sphere, by: s)
            let bound: Float = 0.008 * s
            let res = try m.decimated(MeshDecimateOptions(maximumError: bound))
            XCTAssertLessThanOrEqual(res.error, bound, "bound s=\(s)")
            if s == 1 { refBoundTris = res.trianglesAfter }
            else { XCTAssertEqual(res.trianglesAfter, refBoundTris, "bound tris s=\(s)") }
        }

        // Empty and single-point meshes.
        let empty = try Mesh(vertices: [], indices: []).decimated(MeshDecimateOptions(targetTriangles: 0))
        XCTAssertEqual(empty.trianglesAfter, 0)
        XCTAssertEqual(empty.collapses, 0)
        let zeroSpan = Mesh(vertices: [
            Vertex(position: V3(5, 5, 5), normal: V3(0, 1, 0), uv: .zero),
            Vertex(position: V3(5, 5, 5), normal: V3(0, 1, 0), uv: .zero),
            Vertex(position: V3(5, 5, 5), normal: V3(0, 1, 0), uv: .zero),
        ], indices: [0, 1, 2])
        let zeroRes = try zeroSpan.decimated(MeshDecimateOptions(targetTriangles: 0))
        XCTAssertEqual(zeroRes.trianglesAfter, 0)
    }

    func testWriteSideBySidePictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_DECIMATE_PICTURES"] else { return }
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func drawMarked(_ board: inout QuadSketch, _ mesh: PolyMesh) {
            for f in 0..<mesh.faceCount {
                var tri: [V3] = []
                mesh.triangulate(f, normal: mesh.faceNormal(f)) { h in
                    tri.append(mesh.positions[mesh.corners[h]])
                    if tri.count == 3 {
                        board.fill(tri[0], tri[1], tri[2], color: QuadSketch.clay)
                        tri.removeAll(keepingCapacity: true)
                    }
                }
            }
            for e in 0..<mesh.edgeCount {
                let (a, b) = mesh.edgeVertices(e)
                let p = mesh.positions[a], q = mesh.positions[b]
                if mesh.seams[e] && mesh.creases[e] > 0 {
                    board.line(p, q, color: QuadSketch.magenta, thick: 4)
                } else if mesh.seams[e] {
                    board.line(p, q, color: QuadSketch.orange, thick: 4)
                } else if mesh.creases[e] > 0 {
                    board.line(p, q, color: QuadSketch.green, thick: 4)
                } else if mesh.sharp[e] {
                    board.line(p, q, color: QuadSketch.blue, thick: 3)
                } else {
                    board.line(p, q, color: V3(0.45, 0.45, 0.48), thick: 1)
                }
            }
        }

        func markedSphere(scale s: Float, ratio: Float) throws -> PolyMesh {
            var clear = PolyEdit(kind: "seam", select: .all(.edge)); clear.mode = "clear"
            let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5 * s, segments: 32).polygons().applying([clear])
            let ys = Set(sphere.positions.map { ($0.y / s * 1e4).rounded() / 1e4 }).sorted()
            let ring = ys.min { abs($0 - 0.25) < abs($1 - 0.25) }!
            func band(_ y: Float) -> PolySelector {
                PolySelector(kind: "box", element: .edge, low: V3(-s, (y - 1e-3) * s, -s), high: V3(s, (y + 1e-3) * s, s))
            }
            var crease = PolyEdit(kind: "crease", select: band(ring)); crease.amount = 0.5
            let marked = try sphere.applying([PolyEdit(kind: "seam", select: band(0)), crease])
            var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = ratio
            return try marked.applying(dec)
        }

        let s1 = try markedSphere(scale: 1, ratio: 0.25)
        let s1000Raw = try markedSphere(scale: 1000, ratio: 0.25)
        let s1000 = try s1000Raw.placed(offset: nil, rotation: nil, scale: V3(repeating: 0.001))
        var board = QuadSketch(width: 2 * 512, height: 512)
        let look = QuadSketch.Look(0.65, 0.35)
        board.aim(look, at: s1.bounds, x: 0, y: 0, width: 512, height: 512)
        drawMarked(&board, s1)
        board.aim(look, at: s1.bounds, x: 512, y: 0, width: 512, height: 512)
        drawMarked(&board, s1000)
        try board.png().write(to: outDir.appendingPathComponent("sphere-scale-1-vs-1000.png"), options: .atomic)

        // Also a marked subdivided box and marked cylinder side by side (scale 1 vs 1000 scaled back).
        let trials = Self.makeTrials()
        for (idx, name) in [(0, "trial0-cyl"), (4, "trial4-box"), (9, "trial9-cyl")] {
            let trial = trials[idx]
            var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = trial.ratio
            if trial.quads { dec.modifier.quads = true }
            let m1 = try buildMarked(trial, scale: 1).applying(dec)
            let m1000 = try buildMarked(trial, scale: 1000).applying(dec).placed(offset: nil, rotation: nil, scale: V3(repeating: 0.001))
            var b = QuadSketch(width: 2 * 512, height: 512)
            b.aim(look, at: m1.bounds, x: 0, y: 0, width: 512, height: 512)
            drawMarked(&b, m1)
            b.aim(look, at: m1.bounds, x: 512, y: 0, width: 512, height: 512)
            drawMarked(&b, m1000)
            try b.png().write(to: outDir.appendingPathComponent("\(name)-scale-1-vs-1000.png"), options: .atomic)
        }

        // Curved quad patch from PolyDecimateQuadTests: plain decimate (left) vs quads: true (right).
        func bend(_ axis: String) -> PolyEdit {
            var e = PolyEdit(kind: "deform", normal: V3(0, 1, 0), axis: axis, mode: "bend")
            e.modifier.sweep = 1.5
            return e
        }
        let patch = try ShapeRecipe(kind: "plane", radius: 2, height: 4, segments: 24, edits: [bend("x"), bend("z")]).polygons()
        var decPlain = PolyEdit(kind: "decimate"); decPlain.modifier.ratio = 0.5
        var decQuads = decPlain; decQuads.modifier.quads = true
        let pPlain = try patch.applying(decPlain)
        let pQuads = try patch.applying(decQuads)
        var pBoard = QuadSketch(width: 2 * 512, height: 512)
        let pLook = QuadSketch.Look(0.8, 0.55)
        pBoard.aim(pLook, at: pPlain.bounds, x: 0, y: 0, width: 512, height: 512)
        drawMarked(&pBoard, pPlain)
        pBoard.aim(pLook, at: pPlain.bounds, x: 512, y: 0, width: 512, height: 512)
        drawMarked(&pBoard, pQuads)
        try pBoard.png().write(to: outDir.appendingPathComponent("curved-patch-plain-vs-quads.png"), options: .atomic)
        let rawPatch = try patch.mesh()
        let rawRes = try rawPatch.decimated(MeshDecimateOptions(targetTriangles: rawPatch.indices.count / 6))
        print(String(format: "PATCH plain faces=%d quads=%d tris=%d | quads faces=%d quads=%d tris=%d | rawErr=%.5f",
                     pPlain.faceCount, (0..<pPlain.faceCount).filter { pPlain.face($0).count == 4 }.count, pPlain.triangleCount,
                     pQuads.faceCount, (0..<pQuads.faceCount).filter { pQuads.face($0).count == 4 }.count, pQuads.triangleCount,
                     rawRes.error))
    }

    func testAdditionalShapesMatchAcrossScales() throws {
        let wasCached = PolyStackCache.shared.isEnabled
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = wasCached }

        let scales: [Float] = [1, 0.001, 0.37, 3.7, 1000, 1.0 / 64, 64]

        // Cross-seam subdivided box at 0.5 and 0.2.
        let crossMids = [
            V3(0, -0.5, -0.5), V3(-0.5, -0.5, 0), V3(0.5, -0.5, 0),
            V3(-0.5, 0.5, 0), V3(0.5, 0.5, 0), V3(-0.5, 0, -0.5), V3(0.5, 0, -0.5),
        ]
        for ratio: Float in [0.5, 0.2] {
            var refSig: [Int] = [], refPos: [V3] = []
            for s in scales {
                let sel = PolySelector(kind: "union", of: crossMids.map { .nearest(.edge, to: $0 * s) })
                var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = ratio
                let out = try ShapeRecipe(kind: "box", radius: 0.5 * s, height: s).polygons().applying([
                    PolyEdit(kind: "seam", select: sel),
                    PolyEdit(kind: "subdivide", count: 2),
                    dec,
                ])
                let sig = signature(out)
                if s == 1 { refSig = sig; refPos = out.positions }
                else {
                    XCTAssertEqual(sig, refSig, "subCross r=\(ratio) s=\(s)")
                    XCTAssertLessThanOrEqual(maxIndexedVertexError(positions: out.positions, scale: s, reference: refPos, extent: 1.0), 1e-5, "subCross pos r=\(ratio) s=\(s)")
                }
            }
        }

        // Beveled cross-seam box (both pre-scaled input and scaled bevel edit).
        var refBevInSig: [Int] = [], refBevSig: [Int] = [], refBevPos: [V3] = []
        for s in scales {
            let sel = PolySelector(kind: "union", of: crossMids.map { .nearest(.edge, to: $0 * s) })
            var bev = PolyEdit(kind: "bevel"); bev.amount = 0.08 * s; bev.count = 2
            var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = 0.5
            let beveled = try ShapeRecipe(kind: "box", radius: 0.5 * s, height: s).polygons().applying([
                PolyEdit(kind: "seam", select: sel), bev,
            ])
            let out = try beveled.applying(dec)
            let inSig = signature(beveled), sig = signature(out)
            if s == 1 { refBevInSig = inSig; refBevSig = sig; refBevPos = out.positions }
            else {
                XCTAssertEqual(inSig, refBevInSig, "beveledCross input s=\(s)")
                XCTAssertEqual(sig, refBevSig, "beveledCross s=\(s)")
                XCTAssertLessThanOrEqual(maxIndexedVertexError(positions: out.positions, scale: s, reference: refBevPos, extent: 1.5), 1e-5, "beveledCross pos s=\(s)")
            }
        }

        // Curved quad patch (plain and quads: true).
        for quads in [false, true] {
            var refSig: [Int] = [], refPos: [V3] = [], refExt = 1.0
            for s in scales {
                func bend(_ axis: String) -> PolyEdit {
                    var e = PolyEdit(kind: "deform", normal: V3(0, 1, 0), axis: axis, mode: "bend")
                    e.modifier.sweep = 1.5
                    return e
                }
                var dec = PolyEdit(kind: "decimate"); dec.modifier.ratio = 0.5
                if quads { dec.modifier.quads = true }
                let out = try ShapeRecipe(kind: "plane", radius: 2 * s, height: 4 * s, segments: 24,
                                          edits: [bend("x"), bend("z"), dec]).polygons()
                let sig = signature(out)
                if s == 1 {
                    refSig = sig; refPos = out.positions
                    refExt = Double(length(out.bounds.high - out.bounds.low))
                } else {
                    XCTAssertEqual(sig, refSig, "patch q=\(quads) s=\(s)")
                    XCTAssertLessThanOrEqual(maxIndexedVertexError(positions: out.positions, scale: s, reference: refPos, extent: refExt), 1e-5, "patch pos q=\(quads) s=\(s)")
                }
            }
        }

        // Torus and 64-segment sphere (direct Mesh.decimated).
        func scaled(_ mesh: Mesh, by s: Float) -> Mesh {
            Mesh(vertices: mesh.vertices.map { var v = $0; v.position *= s; return v }, indices: mesh.indices)
        }
        let torus = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 32).build()
        let torus64 = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 64).build()
        let sphere64 = Mesh.sphere(segments: 64)
        let sphere128 = Mesh.sphere(segments: 128)
        for (label, mesh, target, ext) in [
            ("torus", torus, 250, 2.6), ("torus64", torus64, 600, 2.6),
            ("sphere64", sphere64, 600, 2.0), ("sphere128", sphere128, 1600, 2.0),
        ] {
            var refTris = 0, refVerts = 0, refPos: [V3] = []
            for s in scales {
                let res = try scaled(mesh, by: s).decimated(MeshDecimateOptions(targetTriangles: target))
                if s == 1 {
                    refTris = res.trianglesAfter; refVerts = res.verticesAfter; refPos = res.mesh.vertices.map(\.position)
                } else {
                    XCTAssertEqual(res.trianglesAfter, refTris, "\(label) tris s=\(s)")
                    XCTAssertEqual(res.verticesAfter, refVerts, "\(label) verts s=\(s)")
                    XCTAssertLessThanOrEqual(maxIndexedVertexError(positions: res.mesh.vertices.map(\.position), scale: s, reference: refPos, extent: ext), 1e-5, "\(label) pos s=\(s)")
                }
            }
        }

        // sharpAngle at 30 and 90 degrees on a tent and cylinder.
        var builder = MeshBuilder(vertices: 0, triangles: 0)
        let n = 8
        for row in 0...n {
            for col in 0...n {
                let x = Float(col) / Float(n) * 2 - 1
                builder.vertices.append(Vertex(position: V3(x, 1 - abs(x), Float(row) / Float(n)), normal: V3(0, 1, 0),
                                               uv: V2(Float(col) / Float(n), Float(row) / Float(n))))
                if row > 0 && col > 0 {
                    let i = UInt32(builder.vertices.count - 1), prev = i - UInt32(n + 1)
                    builder.quad(prev - 1, i - 1, i, prev)
                }
            }
        }
        let tent = builder.build()
        for angle: Float in [30, 90] {
            var refTris = 0
            for s in scales {
                let res = try scaled(tent, by: s).decimated(MeshDecimateOptions(targetTriangles: 4, sharpAngle: angle))
                if s == 1 { refTris = res.trianglesAfter }
                else { XCTAssertEqual(res.trianglesAfter, refTris, "tent angle=\(angle) s=\(s)") }
            }
            XCTAssertEqual(refTris, 4, "tent angle=\(angle)")
        }
    }
}
