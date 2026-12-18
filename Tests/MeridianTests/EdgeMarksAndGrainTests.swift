import Foundation
import XCTest
@testable import Meridian

final class EdgeMarksAndGrainTests: XCTestCase {
    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void = { _ in }) -> PolyEdit {
        var e = PolyEdit(kind: kind)
        configure(&e)
        return e
    }

    private func assertBitwiseEqual(_ a: PolyMesh, _ b: PolyMesh, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.positions.map(\.x.bitPattern), b.positions.map(\.x.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.positions.map(\.y.bitPattern), b.positions.map(\.y.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.positions.map(\.z.bitPattern), b.positions.map(\.z.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.corners, b.corners, label, file: file, line: line)
        XCTAssertEqual(a.faceStart, b.faceStart, label, file: file, line: line)
        XCTAssertEqual(a.sharp, b.sharp, label, file: file, line: line)
        XCTAssertEqual(a.seams, b.seams, label, file: file, line: line)
        XCTAssertEqual(a.creases.map(\.bitPattern), b.creases.map(\.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.parts, b.parts, label, file: file, line: line)
    }

    /// Seven edges that unfold a unit box into a cross.
    private func crossSeamSelector() -> PolySelector {
        let mids = [
            V3(0, -0.5, -0.5), V3(-0.5, -0.5, 0), V3(0.5, -0.5, 0),
            V3(-0.5, 0.5, 0), V3(0.5, 0.5, 0), V3(-0.5, 0, -0.5), V3(0.5, 0, -0.5),
        ]
        return PolySelector(kind: "union", of: mids.map { .nearest(.edge, to: $0) })
    }

    /// True if both endpoints of edge `e` lie on the segment from `a` to `b` within `eps`.
    private func liesOnSegment(_ mesh: PolyMesh, edge e: Int, from a: V3, to b: V3, eps: Float = 1e-4) -> Bool {
        let (i, j) = mesh.edgeVertices(e)
        let ab = b - a, len2 = dot(ab, ab)
        func on(_ p: V3) -> Bool {
            let t = dot(p - a, ab) / max(1e-20, len2)
            guard t >= -eps && t <= 1 + eps else { return false }
            return length(p - (a + ab * t)) <= eps
        }
        return on(mesh.positions[i]) && on(mesh.positions[j])
    }

    /// Unit box with cross seams, two distinct crease weights, one cleared-sharp edge, and one marked coplanar edge.
    private func markedBox() throws -> PolyMesh {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        // Clear sharp on the front-bottom edge (0, -0.5, 0.5) so we verify cleared sharp stays smooth.
        let frontBottom = PolySelector.nearest(.edge, to: V3(0, -0.5, 0.5))
        // Crease 0.8 on right-top edge (0.5, 0.5, 0) (which is also a seam and will be cut by a cylinder).
        let rightTop = PolySelector.nearest(.edge, to: V3(0.5, 0.5, 0))
        // Crease 0.4 on front-left vertical edge (-0.5, 0, 0.5) (untouched).
        let frontLeft = PolySelector.nearest(.edge, to: V3(-0.5, 0, 0.5))
        // Also crease 0.6 on front-top edge (0, 0.5, 0.5) (not a seam; untouched).
        let frontTop = PolySelector.nearest(.edge, to: V3(0, 0.5, 0.5))
        return try box.applying([
            PolyEdit(kind: "seam", select: crossSeamSelector()),
            edit("sharp") { $0.mode = "clear"; $0.select = frontBottom },
            edit("crease") { $0.amount = 0.8; $0.select = rightTop },
            edit("crease") { $0.amount = 0.4; $0.select = frontLeft },
            edit("crease") { $0.amount = 0.6; $0.select = frontTop },
        ])
    }

    // MARK: - 1. Boolean edge marks

    func testBooleanKeepsAndSplitsSeamsCreasesAndSharpEdges() throws {
        let box = try markedBox()
        // A vertical cylinder centered on the right-top edge (0.5, 0.5, 0) of radius 0.2 splits it into two pieces.
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.2, height: 2, segments: 24).polygons()
        let inputs = PolyModifierInputs(operands: ["cyl": cyl])
        let cutEdit = edit("boolean") {
            $0.mode = "difference"
            $0.modifier.operand = "cyl"
            $0.offset = V3(0.5, 0.8, 0)
        }
        let cut = try box.applying(cutEdit, inputs: inputs)
        assertBitwiseEqual(cut, try box.applying(cutEdit, inputs: inputs), "boolean edge marks deterministic")
        assertManifold(cut, closed: true, euler: 2)

        // Both surviving halves of the cut right-top edge (0.5, 0.5, -0.5)..(0.5, 0.5, 0.5) keep seam + sharp + crease 0.8.
        let rightTopPieces = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: V3(0.5, 0.5, -0.5), to: V3(0.5, 0.5, 0.5)) }
        XCTAssertEqual(rightTopPieces.count, 2, "cut right-top edge splits into two pieces")
        for e in rightTopPieces {
            XCTAssertTrue(cut.seams[e], "half \(e) keeps seam")
            XCTAssertTrue(cut.sharp[e], "half \(e) keeps sharp")
            XCTAssertEqual(cut.creases[e], 0.8, accuracy: 1e-6, "half \(e) keeps crease 0.8")
        }

        // The six untouched cross-seam edges all survive intact with seam = true.
        let untouchedSeams: [(V3, V3)] = [
            (V3(-0.5, -0.5, -0.5), V3(0.5, -0.5, -0.5)),
            (V3(-0.5, -0.5, -0.5), V3(-0.5, -0.5, 0.5)),
            (V3(0.5, -0.5, -0.5), V3(0.5, -0.5, 0.5)),
            (V3(-0.5, 0.5, -0.5), V3(-0.5, 0.5, 0.5)),
            (V3(-0.5, -0.5, -0.5), V3(-0.5, 0.5, -0.5)),
            (V3(0.5, -0.5, -0.5), V3(0.5, 0.5, -0.5)),
        ]
        for (a, b) in untouchedSeams {
            let pieces = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: a, to: b) }
            XCTAssertFalse(pieces.isEmpty, "untouched seam \(a)-\(b) must survive")
            for e in pieces {
                XCTAssertTrue(cut.seams[e], "untouched seam \(a)-\(b) stays seam")
                XCTAssertTrue(cut.sharp[e], "untouched seam \(a)-\(b) stays sharp")
            }
        }
        // Total seam edges = 6 untouched + 2 halves = 8 (no spurious seams anywhere).
        XCTAssertEqual(cut.seams.filter { $0 }.count, 8)

        // Untouched creases keep exact weights and are not marked as seams.
        let fl = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: V3(-0.5, -0.5, 0.5), to: V3(-0.5, 0.5, 0.5)) }
        XCTAssertEqual(fl.count, 1)
        XCTAssertEqual(cut.creases[fl[0]], 0.4, accuracy: 1e-6)
        XCTAssertFalse(cut.seams[fl[0]])
        let ft = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: V3(-0.5, 0.5, 0.5), to: V3(0.5, 0.5, 0.5)) }
        XCTAssertEqual(ft.count, 1)
        XCTAssertEqual(cut.creases[ft[0]], 0.6, accuracy: 1e-6)
        XCTAssertFalse(cut.seams[ft[0]])

        // Cleared-sharp front-bottom edge stays smooth (not recomputed sharp from 90-degree dihedral!).
        let fb = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: V3(-0.5, -0.5, 0.5), to: V3(0.5, -0.5, 0.5)) }
        XCTAssertEqual(fb.count, 1)
        XCTAssertFalse(cut.sharp[fb[0]], "explicitly cleared sharp edge must stay smooth after boolean")

        // The right-front vertical edge (0.5, -0.5, 0.5)..(0.5, 0.5, 0.5) is untouched and stays sharp, no seam.
        // The cut line along the cylinder boundary (where box meets cylinder wall, x < 0.5, |z| <= 0.2) is sharp, no seam, no crease.
        let cutArc = (0..<cut.edgeCount).filter { e in
            let (i, j) = cut.edgeVertices(e), p = cut.positions[i], q = cut.positions[j]
            let onArc = { (v: V3) in abs(hypotf(v.x - 0.5, v.z) - 0.2) < 1e-3 && v.x < 0.5 - 1e-3 && (abs(v.y - 0.5) < 1e-3 || abs(v.y + 0.2) < 1e-3) }
            return abs(p.y - q.y) < 1e-4 && onArc(p) && onArc(q)
        }
        XCTAssertGreaterThan(cutArc.count, 8, "cylinder cut arcs present")
        for e in cutArc {
            XCTAssertTrue(cut.sharp[e], "cut line edge \(e) must be sharp")
            XCTAssertFalse(cut.seams[e], "cut line edge \(e) must not gain a seam")
            XCTAssertEqual(cut.creases[e], 0, "cut line edge \(e) must not gain a crease")
        }
        // Vertical cut edges where the cylinder meets the right face (x = 0.5, z = +/-0.2) are sharp too.
        for z: Float in [-0.2, 0.2] {
            let vCut = (0..<cut.edgeCount).filter { liesOnSegment(cut, edge: $0, from: V3(0.5, -0.2, z), to: V3(0.5, 0.5, z)) }
            XCTAssertFalse(vCut.isEmpty, "vertical cut at z=\(z) must exist")
            XCTAssertTrue(vCut.allSatisfy { cut.sharp[$0] && !cut.seams[$0] && cut.creases[$0] == 0 })
        }

        // Smooth vertical walls of the cylinder stay smooth.
        let cylWalls = (0..<cut.edgeCount).filter { e in
            let (i, j) = cut.edgeVertices(e), p = cut.positions[i], q = cut.positions[j]
            return abs(hypotf(p.x - 0.5, p.z) - 0.2) < 1e-3 && p.x < 0.5 - 1e-3
                && abs(p.x - q.x) < 1e-4 && abs(p.z - q.z) < 1e-4 && abs(p.y - q.y) > 0.05
        }
        XCTAssertGreaterThan(cylWalls.count, 4)
        for e in cylWalls { XCTAssertFalse(cut.sharp[e], "smooth cylinder wall edge stays smooth") }

        // Unwrapping afterwards (`uvUnwrap` and `unwrap`) cuts along the kept seams.
        let unwrapped = try cut.applying(PolyEdit(kind: "uvUnwrap"))
        let layout = try unwrapped.uvLayout()
        XCTAssertEqual(layout.seams, 8)
        XCTAssertGreaterThanOrEqual(layout.uvSeams, 8)
        XCTAssertEqual(layout.flipped, 0)
        XCTAssertEqual(layout.overlap, 0, accuracy: 1e-5)
        let unwrappedMod = try cut.applying(PolyEdit(kind: "unwrap")).uvLayout()
        XCTAssertEqual(unwrappedMod.seams, 8)
        XCTAssertGreaterThanOrEqual(unwrappedMod.uvSeams, 8)

        // Through-hole boolean: bridge edges on the flat top/bottom take NO mark.
        let drill = try box.applying(edit("boolean") {
            $0.mode = "difference"
            $0.modifier.operand = "cyl"
        }, inputs: inputs)
        let topBridges = (0..<drill.edgeCount).filter { e in
            let (i, j) = drill.edgeVertices(e), p = drill.positions[i], q = drill.positions[j]
            guard abs(p.y - 0.5) < 1e-4 && abs(q.y - 0.5) < 1e-4 else { return false }
            let onOuter = abs(p.x) > 0.499 && abs(q.x) > 0.499 && abs(p.x - q.x) < 1e-4
                || abs(p.z) > 0.499 && abs(q.z) > 0.499 && abs(p.z - q.z) < 1e-4
            let onHole = abs(hypotf(p.x, p.z) - 0.2) < 1e-3 && abs(hypotf(q.x, q.z) - 0.2) < 1e-3
            return !onOuter && !onHole
        }
        XCTAssertGreaterThanOrEqual(topBridges.count, 1)
        for e in topBridges {
            XCTAssertFalse(drill.sharp[e], "bridge edge must not be sharp")
            XCTAssertFalse(drill.seams[e], "bridge edge must not be a seam")
            XCTAssertEqual(drill.creases[e], 0, "bridge edge must not be creased")
        }

        // `merge: false` keeps all marks on split/untouched edges and leaves interior diagonals plain.
        let raw = try box.applying(edit("boolean") {
            $0.mode = "difference"; $0.modifier.operand = "cyl"; $0.offset = V3(0.5, 0.8, 0); $0.modifier.merge = false
        }, inputs: inputs)
        XCTAssertGreaterThanOrEqual(raw.seams.filter { $0 }.count, 8)
        let rawFl = (0..<raw.edgeCount).filter { liesOnSegment(raw, edge: $0, from: V3(-0.5, -0.5, 0.5), to: V3(-0.5, 0.5, 0.5)) }
        XCTAssertTrue(rawFl.allSatisfy { raw.creases[$0] == 0.4 })

        // Coplanar sharp mark (previously lost because normals agreed within 1.8 deg) survives boolean.
        let loopBox = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0, 0.5, 0.5)), count: 1),
        ]).polygons()
        let coplanarEdge = PolySelector.nearest(.edge, to: V3(0, 0.5, 0))
        let coplanarMarked = try loopBox.applying(PolyEdit(kind: "sharp", select: coplanarEdge))
        let coplanarCut = try coplanarMarked.applying(edit("boolean") {
            $0.mode = "difference"; $0.modifier.operand = "cyl"; $0.offset = V3(0.5, 0.8, 0.5)
        }, inputs: inputs)
        let keptCoplanar = (0..<coplanarCut.edgeCount).filter { liesOnSegment(coplanarCut, edge: $0, from: V3(0, 0.5, -0.5), to: V3(0, 0.5, 0.5)) }
        XCTAssertFalse(keptCoplanar.isEmpty)
        XCTAssertTrue(keptCoplanar.allSatisfy { coplanarCut.sharp[$0] }, "coplanar sharp edge must survive boolean")

        // Operand with its own marks and negative scale (reflection) transfers marks onto operand side of union.
        let markedCyl = try cyl.applying([
            PolyEdit(kind: "seam", select: .nearest(.edge, to: V3(0.2, 0, 0))),
            edit("crease") { $0.amount = 0.55; $0.select = .nearest(.edge, to: V3(-0.2, 0, 0)) },
        ])
        let joined = try box.applying(edit("boolean") {
            $0.mode = "union"; $0.modifier.operand = "mc"; $0.offset = V3(0.6, 0, 0); $0.scale = V3(-1, 1, 1)
        }, inputs: PolyModifierInputs(operands: ["mc": markedCyl]))
        XCTAssertTrue(joined.creases.contains { abs($0 - 0.55) < 1e-5 }, "reflected operand crease kept")
        XCTAssertGreaterThan(joined.seams.filter { $0 }.count, 7, "operand seam kept alongside box seams")

        // Intersection and disjoint/multi-shell and extreme scales stay deterministic.
        for scale: Float in [1e-3, 1e3] {
            let sBox = try box.applying(PolyEdit(kind: "transform", scale: V3(repeating: scale)))
            let sCyl = try cyl.applying(PolyEdit(kind: "transform", scale: V3(repeating: scale)))
            let res = try sBox.applying(edit("boolean") {
                $0.mode = "difference"; $0.modifier.operand = "c"; $0.offset = V3(0.5, 0.8, 0) * scale
            }, inputs: PolyModifierInputs(operands: ["c": sCyl]))
            XCTAssertEqual(res.seams.filter { $0 }.count, 8, "scale \(scale)")
        }
    }

    // MARK: - 2. Decimate edge marks

    func testDecimateKeepsSharpCreasesAndSeamsWithoutSpuriousPartSharps() throws {
        // Subdivided box with cross seams, two distinct crease weights on collinear edges, and cleared sharp edge.
        let base = try markedBox().applying(PolyEdit(kind: "subdivideEdges", count: 3))
        let baseSeams = base.seams.filter { $0 }.count
        XCTAssertEqual(baseSeams, 28)

        let decEdit = edit("decimate") { $0.modifier.ratio = 0.4 }
        let dec = try base.applying(decEdit)
        assertBitwiseEqual(dec, try base.applying(decEdit), "decimate marks deterministic")
        assertManifold(dec, closed: true, euler: 2)

        // Check surviving edges along the right-top (seam + sharp + crease 0.8), front-left (crease 0.4), front-bottom (cleared sharp).
        let rt = (0..<dec.edgeCount).filter { liesOnSegment(dec, edge: $0, from: V3(0.5, 0.5, -0.5), to: V3(0.5, 0.5, 0.5)) }
        XCTAssertFalse(rt.isEmpty)
        XCTAssertTrue(rt.allSatisfy { dec.seams[$0] && dec.sharp[$0] && abs(dec.creases[$0] - 0.8) < 1e-6 })
        XCTAssertEqual(rt.reduce(Float(0)) { $0 + dec.edgeLength($1) }, 1.0, accuracy: 1e-4)

        let fl = (0..<dec.edgeCount).filter { liesOnSegment(dec, edge: $0, from: V3(-0.5, -0.5, 0.5), to: V3(-0.5, 0.5, 0.5)) }
        XCTAssertFalse(fl.isEmpty)
        XCTAssertTrue(fl.allSatisfy { abs(dec.creases[$0] - 0.4) < 1e-6 && !dec.seams[$0] })

        let fb = (0..<dec.edgeCount).filter { liesOnSegment(dec, edge: $0, from: V3(-0.5, -0.5, 0.5), to: V3(0.5, -0.5, 0.5)) }
        XCTAssertFalse(fb.isEmpty)
        XCTAssertTrue(fb.allSatisfy { !dec.sharp[$0] }, "cleared sharp edge stays smooth after decimate")

        // Unwrap afterwards keeps 1 cross island.
        let unwrapped = try dec.applying(PolyEdit(kind: "uvUnwrap")).uvLayout()
        XCTAssertEqual(unwrapped.islands, 1)
        XCTAssertEqual(unwrapped.flipped, 0)

        // Crease weight change at a midpoint stays anchored; coplanar sharp survives.
        let plane = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 8).polygons()
        let leftHalf = PolySelector(kind: "box", element: .edge, low: V3(-1.1, -0.1, -0.01), high: V3(-0.01, 0.1, 0.01))
        let rightHalf = PolySelector(kind: "box", element: .edge, low: V3(0.01, -0.1, -0.01), high: V3(1.1, 0.1, 0.01))
        let markedPlane = try plane.applying([
            edit("crease") { $0.amount = 0.25; $0.select = leftHalf },
            edit("crease") { $0.amount = 0.75; $0.select = rightHalf },
            PolyEdit(kind: "sharp", select: rightHalf),
        ])
        let decPlane = try markedPlane.applying(edit("decimate") { $0.modifier.ratio = 0.3 })
        let lEdges = (0..<decPlane.edgeCount).filter { liesOnSegment(decPlane, edge: $0, from: V3(-1, 0, 0), to: V3(0, 0, 0)) }
        let rEdges = (0..<decPlane.edgeCount).filter { liesOnSegment(decPlane, edge: $0, from: V3(0, 0, 0), to: V3(1, 0, 0)) }
        XCTAssertFalse(lEdges.isEmpty)
        XCTAssertFalse(rEdges.isEmpty)
        XCTAssertTrue(lEdges.allSatisfy { abs(decPlane.creases[$0] - 0.25) < 1e-6 && !decPlane.sharp[$0] })
        XCTAssertTrue(rEdges.allSatisfy { abs(decPlane.creases[$0] - 0.75) < 1e-6 && decPlane.sharp[$0] })

        // Smooth two-part sphere keeps both parts without turning the smooth part border sharp.
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 24).polygons()
        let parted = try sphere.applying(PolyEdit(kind: "part", select: PolySelector(kind: "box", element: .face, low: V3(-2, 0, -2), high: V3(2, 2, 2)), part: 1))
        XCTAssertFalse(parted.sharp.contains(true))
        let decParted = try parted.applying(edit("decimate") { $0.modifier.ratio = 0.5; $0.modifier.quads = true })
        XCTAssertEqual(Set(decParted.parts), [0, 1])
        XCTAssertFalse(decParted.sharp.contains(true), "smooth part border must not become sharp during decimate")
    }

    // MARK: - 3. Repair edge marks

    func testRepairKeepsAndMergesEdgeMarks() throws {
        // Open box (top deleted) with marks on the open rim and sides: repair closes it and keeps every mark.
        let base = try markedBox()
        let open = try base.applying(PolyEdit(kind: "delete", select: .faces(facing: V3(0, 1, 0))))
        let closed = try open.applying(PolyEdit(kind: "repair"))
        assertBitwiseEqual(closed, try open.applying(PolyEdit(kind: "repair")), "repair deterministic")
        assertManifold(closed, closed: true, euler: 2)
        XCTAssertEqual(closed.seams.filter { $0 }.count, 7)
        let rt = (0..<closed.edgeCount).filter { liesOnSegment(closed, edge: $0, from: V3(0.5, 0.5, -0.5), to: V3(0.5, 0.5, 0.5)) }
        XCTAssertEqual(rt.count, 1)
        XCTAssertTrue(closed.seams[rt[0]] && closed.sharp[rt[0]])
        XCTAssertEqual(closed.creases[rt[0]], 0.8, accuracy: 1e-6)

        // Inside-out box keeps all marks after orienting outward.
        let flipped = try base.applying(PolyEdit(kind: "flip", select: .all(.face)))
        let oriented = try flipped.applying(PolyEdit(kind: "repair"))
        XCTAssertGreaterThan(oriented.volume, 0.99)
        XCTAssertEqual(oriented.seams.filter { $0 }.count, 7)
        XCTAssertEqual(oriented.creases.filter { $0 > 0 }.count, 3)

        // Welding two split edges with DIFFERENT marks merges them instead of overwriting.
        let positions = [
            V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1),
            V3(1.0002, 0, 0), V3(2, 0, 0), V3(2, 0, 1), V3(1.0002, 0, 1),
        ]
        var builder = PolyBuilder(positions: positions)
        let uv = [V2](repeating: .zero, count: 4)
        builder.face([0, 3, 2, 1], uv, part: 0)
        builder.face([4, 7, 6, 5], uv, part: 0)
        builder.setFlag(1, 2, EdgeFlags(crease: 0.3, sharp: false, seam: true))
        builder.setFlag(4, 7, EdgeFlags(crease: 0.7, sharp: true, seam: false))
        let cracked = try builder.build()
        let welded = try cracked.applying(edit("repair") { $0.amount = 0.001; $0.count = 0; $0.modifier.orient = false })
        XCTAssertEqual(welded.vertexCount, 6)
        XCTAssertEqual(welded.faceCount, 2)
        let seamEdge = try XCTUnwrap((0..<welded.edgeCount).first { !welded.isBoundary(edge: $0) })
        XCTAssertTrue(welded.seams[seamEdge], "merged weld edge keeps seam from first side")
        XCTAssertTrue(welded.sharp[seamEdge], "merged weld edge keeps sharp from second side")
        XCTAssertEqual(welded.creases[seamEdge], 0.7, accuracy: 1e-6, "merged weld edge keeps max crease")
    }

    // MARK: - 4. Quad remesh transfer

    func testQuadRemeshTransferCarriesUVsPartsAndEdgeMarks() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [
            PolyEdit(kind: "part", select: .faces(facing: V3(0, 1, 0)), part: 2),
            PolyEdit(kind: "seam", select: .all(.edge)),
            edit("crease") { $0.amount = 0.65; $0.select = .all(.edge) },
        ]).polygons()
        let plain = try box.quadRemeshed(QuadRemeshOptions(quads: 96, transfer: false))
        XCTAssertTrue(plain.uvs.allSatisfy { $0 == .zero })
        XCTAssertEqual(plain.seams.filter { $0 }.count, 0)
        XCTAssertEqual(plain.creases.filter { $0 > 0 }.count, 0)

        let carried = try box.quadRemeshed(QuadRemeshOptions(quads: 96, transfer: true))
        XCTAssertTrue(carried.uvs.contains { $0 != .zero })
        XCTAssertEqual(Set(carried.parts), [0, 2])
        XCTAssertGreaterThan(carried.sharp.filter { $0 }.count, 0)
        XCTAssertGreaterThan(carried.seams.filter { $0 }.count, 0)
        XCTAssertGreaterThan(carried.creases.filter { abs($0 - 0.65) < 1e-5 }.count, 0)
    }

    // MARK: - 5. Multires neck crease smoothness

    private func normalRoughness(_ sculpt: Sculpt, where include: (V3) -> Bool) -> (mean: Double, p95: Double, max: Double) {
        let top = sculpt.topology
        var vals: [Double] = []
        var worst = 0.0
        for v in 0..<sculpt.vertexCount where include(sculpt.position(v)) {
            let r = top.neighbors(v)
            guard !r.isEmpty else { continue }
            var sum = V3.zero
            for i in r { sum += sculpt.normal(Int(top.ring[i])) }
            let d = Double(length(sculpt.normal(v) - normalized(sum)))
            vals.append(d)
            if d > worst { worst = d }
        }
        guard !vals.isEmpty else { return (0, 0, 0) }
        vals.sort()
        return (vals.reduce(0, +) / Double(vals.count), vals[min(vals.count - 1, Int(Double(vals.count) * 0.95))], worst)
    }

    func testMultiresHeadReprojectEliminatesNeckCreaseGrain() throws {
        let head = try SculptHead.load().sculpt()
        let retopo = try head.retopologized(QuadRemeshOptions(quads: 1200)).mesh
        var headMR = try MultiresSculpt(cage: retopo, levels: 5)
        var opts = MultiresReprojectOptions()
        opts.includeBase = true
        let rep = try headMR.reproject(from: head, options: opts)
        XCTAssertEqual(rep.missed, 0)
        XCTAssertLessThan(rep.meanError, 1e-4)

        let s5 = try headMR.sculpt(at: 5)
        let inNeck: (V3) -> Bool = { $0.y > -0.20 && $0.y < -0.10 }
        let inPatch: (V3) -> Bool = { length($0 - V3(0.03, -0.155, 0.015)) < 0.03 }
        let neckAfter = normalRoughness(s5, where: inNeck)
        let patchAfter = normalRoughness(s5, where: inPatch)
        let neckOrig = normalRoughness(head, where: inNeck)
        print(String(format: "AFTER head L5: meanErr=%.2e maxErr=%.2e clamped=%d secs=%.3f", rep.meanError, rep.maxError, rep.clamped, rep.seconds))
        print(String(format: "AFTER neck=(%.5f, %.5f, %.5f) orig=(%.5f) patch=(%.5f, %.5f)",
                     neckAfter.mean, neckAfter.p95, neckAfter.max, neckOrig.mean, patchAfter.mean, patchAfter.p95))

        // Baseline (before smooth limit evaluation): neck mean 0.00561, p95 0.02403, patch mean 0.01921, p95 0.07333.
        XCTAssertLessThan(neckAfter.mean, 0.00561 * 0.25, "neck roughness must drop well over 2x")
        XCTAssertLessThan(neckAfter.p95, 0.02403 * 0.25)
        XCTAssertLessThan(patchAfter.mean, 0.01921 * 0.25, "neck patch roughness must drop well over 2x")
        XCTAssertLessThan(neckAfter.mean, neckOrig.mean, "finer L5 should be smoother than original coarse neck quads")

        // Round-trip through MRDNMRES preserves smoothness.
        let reloaded = try MultiresSculpt(file: headMR.fileData())
        let reloadNeck = normalRoughness(try reloaded.sculpt(at: 5), where: inNeck)
        XCTAssertEqual(reloadNeck.mean, neckAfter.mean, accuracy: 1e-6)

        // PolyMesh and Mesh target paths also reduce roughness well past half (measured at level 5).
        var mrPoly = try MultiresSculpt(cage: retopo, levels: 5)
        _ = try mrPoly.reproject(from: try head.polyMesh(), options: opts)
        let polyNeck = normalRoughness(try mrPoly.sculpt(at: 5), where: inNeck)
        print(String(format: "AFTER poly L5 neck=(%.5f, %.5f)", polyNeck.mean, polyNeck.p95))
        XCTAssertLessThan(polyNeck.mean, 0.00561 * 0.25)

        var mrMesh = try MultiresSculpt(cage: retopo, levels: 5)
        _ = try mrMesh.reproject(from: head.mesh(), options: opts)
        let meshNeck = normalRoughness(try mrMesh.sculpt(at: 5), where: inNeck)
        print(String(format: "AFTER mesh L5 neck=(%.5f, %.5f)", meshNeck.mean, meshNeck.p95))
        XCTAssertLessThan(meshNeck.mean, 0.00561 * 0.5)

        // Sharp PolyMesh target (cube) stays flat on its faces and keeps sharp corners when oversampled.
        // Use a fully creased cage so L3 starts on the exact flat faces rather than a rounded Catmull-Clark ball.
        let sharpBox = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let creasedCage = try sharpBox.applying(edit("crease") { $0.amount = 1.0; $0.select = .all(.edge) })
        var mrBox = try MultiresSculpt(cage: creasedCage, levels: 3)
        let boxRep = try mrBox.reproject(from: sharpBox, options: opts)
        XCTAssertLessThan(boxRep.maxError, 1e-5, "sharp box target must not be rounded by smooth projection")

        // Single-threaded vs multi-threaded reproject is bitwise identical.
        let small = try Sculpt(try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 12).polygons())
        let smallCage = try SculptFixtures.ball(2, radius: 0.5)
        let multi: Data = try {
            var m = try MultiresSculpt(cage: smallCage, levels: 3)
            _ = try m.reproject(from: small, options: opts)
            return m.fileData()
        }()
        let single: Data = try SculptThreads.$limit.withValue(1) {
            var m = try MultiresSculpt(cage: smallCage, levels: 3)
            _ = try m.reproject(from: small, options: opts)
            return m.fileData()
        }
        XCTAssertEqual(multi, single, "reproject must be identical on 1 and many threads")

        // Creased cage at level 4 has no normal oscillation along the crease ring after sculpting.
        var ringCage = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.5, 0, 0.5)), count: 1),
        ]).polygons()
        let eq = PolySelector(kind: "box", element: .edge, low: V3(-1, -0.01, -1), high: V3(1, 0.01, 1))
        ringCage = try ringCage.applying([
            edit("sharp") { $0.mode = "clear"; $0.select = .all(.edge) },
            edit("crease") { $0.amount = 1.0; $0.select = eq },
        ])
        let mrCrease = try MultiresSculpt(cage: ringCage, levels: 4)
        let sc = try mrCrease.sculpt(at: 4)
        let band = normalRoughness(sc, where: { abs($0.y) > 0.02 && abs($0.y) < 0.15 })
        XCTAssertLessThan(band.mean, 0.02, "surface flanking a full crease stays smooth")

        if let dirPath = ProcessInfo.processInfo.environment["MERIDIAN_EDGE_PICTURES"] {
            let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try SculptFixtures.picture(s5, yaw: 0.45, pitch: -0.08, size: 512, raking: true, plain: true)
                .write(to: dir.appendingPathComponent("head-L5-after.png"), options: .atomic)
            try SculptFixtures.picture(s5, yaw: 1.5, pitch: 0.0, size: 512, raking: true, plain: true)
                .write(to: dir.appendingPathComponent("head-ear-L5-after.png"), options: .atomic)
            try SculptFixtures.picture(s5, yaw: 0.55, pitch: -0.05, zoom: 3.0, target: V3(0.025, -0.155, 0.005), size: 512, raking: true, plain: true)
                .write(to: dir.appendingPathComponent("neck-L5-after.png"), options: .atomic)
            try SculptFixtures.relief(s5, direction: normalized(V3(-0.6, 0.0, -0.8)), center: V3(0.03, -0.155, 0.005), span: 0.07, size: 512)
                .write(to: dir.appendingPathComponent("neck-relief-L5-after.png"), options: .atomic)
            try drawEdgeMarksSheet(to: dir)
        }
    }

    private func drawMarked(_ board: inout QuadSketch, _ mesh: PolyMesh) throws {
        // Use PolyMesh.triangulate so concave n-gons (like a cylinder-notched box) fill cleanly.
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
                board.line(p, q, color: V3(0.55, 0.55, 0.58), thick: 1)
            }
        }
    }

    private func drawEdgeMarksSheet(to dir: URL) throws {
        let box = try markedBox()
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.2, height: 2, segments: 24).polygons()
        let cut = try box.applying(edit("boolean") {
            $0.mode = "difference"; $0.modifier.operand = "cyl"; $0.offset = V3(0.5, 0.8, 0)
        }, inputs: PolyModifierInputs(operands: ["cyl": cyl]))
        let looks = [QuadSketch.Look(0.75, 0.45), QuadSketch.Look(-0.65, 0.40), QuadSketch.Look(2.35, -0.35)]
        var board = QuadSketch(width: 3 * 512, height: 512)
        for (i, look) in looks.enumerated() {
            board.aim(look, at: cut.bounds, x: i * 512, y: 0, width: 512, height: 512)
            try drawMarked(&board, cut)
        }
        try board.png().write(to: dir.appendingPathComponent("cut-box-marks.png"), options: .atomic)

        let unwrapped = try cut.applying(PolyEdit(kind: "uvUnwrap"))
        try unwrapped.uvPicture(UVPictureOptions()).png().write(to: dir.appendingPathComponent("cut-box-uv.png"), options: .atomic)

        // Decimated subdivided marked box.
        let dec = try box.applying([PolyEdit(kind: "subdivideEdges", count: 3), edit("decimate") { $0.modifier.ratio = 0.4 }])
        var decBoard = QuadSketch(width: 2 * 512, height: 512)
        for (i, look) in [QuadSketch.Look(0.75, 0.45), QuadSketch.Look(-0.65, 0.40)].enumerated() {
            decBoard.aim(look, at: dec.bounds, x: i * 512, y: 0, width: 512, height: 512)
            try drawMarked(&decBoard, dec)
        }
        try decBoard.png().write(to: dir.appendingPathComponent("decimate-marks.png"), options: .atomic)

        // Through-hole drilled box (verifying bridge edges stay grey/unmarked).
        let drill = try box.applying(edit("boolean") { $0.mode = "difference"; $0.modifier.operand = "cyl" },
                                     inputs: PolyModifierInputs(operands: ["cyl": cyl]))
        var drillBoard = QuadSketch(width: 512, height: 512)
        drillBoard.aim(QuadSketch.Look(0.65, 0.65), at: drill.bounds, x: 0, y: 0, width: 512, height: 512)
        try drawMarked(&drillBoard, drill)
        try drillBoard.png().write(to: dir.appendingPathComponent("drill-box-marks.png"), options: .atomic)
    }

    func testMeasureBenchmarks() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_EDGE_BENCH"] == "1")
        let clock = ContinuousClock()
        func time(_ label: String, _ body: () throws -> Void) rethrows {
            let t0 = clock.now
            try body()
            let d = clock.now - t0
            let s = Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
            print("BENCH \(label.padding(toLength: 44, withPad: " ", startingAt: 0)) " + String(format: "%.3f s", s))
        }
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = true }

        let a = try ShapeRecipe(kind: "sphere", radius: 1, segments: 256).polygons()
        let b = try ShapeRecipe(kind: "sphere", radius: 1, segments: 256).polygons()
        let cut = edit("boolean") { $0.mode = "difference"; $0.modifier.operand = "b"; $0.offset = V3(0.9, 0.2, 0.1) }
        try time("boolean 2x\(a.triangleCount)-tri spheres (plain)") {
            _ = try a.applying(cut, inputs: PolyModifierInputs(operands: ["b": b]))
        }
        let eq = PolySelector(kind: "box", element: .edge, low: V3(-2, -0.02, -2), high: V3(2, 0.02, 2))
        let aMarked = try a.applying([PolyEdit(kind: "seam", select: eq), edit("crease") { $0.amount = 0.5; $0.select = eq }])
        try time("boolean 2x\(a.triangleCount)-tri spheres (marked)") {
            _ = try aMarked.applying(cut, inputs: PolyModifierInputs(operands: ["b": b]))
        }
        let s64 = try ShapeRecipe(kind: "sphere", radius: 1, segments: 128, edits: [
            PolyEdit(kind: "seam", select: eq),
            edit("crease") { $0.amount = 0.5; $0.select = eq },
        ]).polygons()
        try time("decimate \(s64.triangleCount)-tri sphere (marked) 50%") {
            _ = try s64.applying(edit("decimate") { $0.modifier.ratio = 0.5 })
        }
    }
}
