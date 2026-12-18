import Foundation
import XCTest
@testable import Meridian

final class BooleanScaleTests: XCTestCase {
    private struct Flags: Equatable, CustomStringConvertible {
        var seam: Bool, sharp: Bool, crease: Float
        var description: String { "seam=\(seam) sharp=\(sharp) crease=\(crease)" }
        static let plain = Flags(seam: false, sharp: false, crease: 0)
    }

    private struct LCG {
        var s: UInt64
        mutating func next() -> Float {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Float(s >> 40) / Float(1 << 24)
        }
    }

    private struct Trial {
        var marks: [Int]
        var weights: [Float]
        var kind: String
        var radius: Float
        var offset: V3
        var mode: String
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
        var rng = LCG(s: 2027)
        var trials: [Trial] = []
        for _ in 0..<48 {
            var marks: [Int] = [], weights: [Float] = []
            for _ in boxEdges.indices {
                let r = rng.next()
                marks.append(r < 0.3 ? 1 : r < 0.55 ? 2 : r < 0.7 ? 3 : r < 0.8 ? 4 : 0)
                weights.append([0.25, 0.5, 1][min(2, Int(rng.next() * 3))])
            }
            let kind = rng.next() < 0.5 ? "sphere" : "cylinder"
            let radius = 0.15 + rng.next() * 0.3
            let offset = V3(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * 1.4
            let mode = ["difference", "union", "intersection"][min(2, Int(rng.next() * 3))]
            trials.append(Trial(marks: marks, weights: weights, kind: kind, radius: radius, offset: offset, mode: mode))
        }
        return trials
    }

    private func flags(_ m: PolyMesh, _ e: Int) -> Flags {
        Flags(seam: m.seams[e], sharp: m.sharp[e], crease: m.creases[e])
    }

    private func onSegment(_ p: V3, _ a: V3, _ b: V3, eps: Float) -> Bool {
        let ab = b - a, l2 = dot(ab, ab)
        let t = dot(p - a, ab) / max(1e-30, l2)
        guard t >= -1e-4, t <= 1 + 1e-4 else { return false }
        return length(p - (a + ab * t)) <= eps
    }

    private func edgeOn(_ m: PolyMesh, _ e: Int, _ a: V3, _ b: V3, eps: Float) -> Bool {
        let (i, j) = m.edgeVertices(e)
        let d = m.positions[j] - m.positions[i], len = length(d)
        if len > 0 && abs(dot(d / len, (b - a) / length(b - a))) < 0.999 { return false }
        return onSegment(m.positions[i], a, b, eps: eps) && onSegment(m.positions[j], a, b, eps: eps)
    }

    private func onBoxFace(_ m: PolyMesh, _ f: Int, half h: Float, eps: Float) -> Bool {
        let vs = m.faceVertices(f).map { m.positions[$0] }
        for k in 0..<3 {
            for sign: Float in [-1, 1] where vs.allSatisfy({ abs($0[k] - sign * h) <= eps }) { return true }
        }
        return false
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

    private func same(_ a: PolyMesh, _ b: PolyMesh) -> Bool {
        a.positions.map(\.x.bitPattern) == b.positions.map(\.x.bitPattern)
            && a.positions.map(\.y.bitPattern) == b.positions.map(\.y.bitPattern)
            && a.positions.map(\.z.bitPattern) == b.positions.map(\.z.bitPattern)
            && a.corners == b.corners && a.sharp == b.sharp && a.seams == b.seams
            && a.creases.map(\.bitPattern) == b.creases.map(\.bitPattern)
    }

    private func buildOperands(_ t: Trial, scale s: Float) throws -> (box: PolyMesh, cut: PolyEdit, inputs: PolyModifierInputs, cutter: PolyMesh) {
        var edits: [PolyEdit] = []
        for (i, (a, b)) in Self.boxEdges.enumerated() {
            let sel = PolySelector.nearest(.edge, to: (a + b) * 0.5 * s)
            let m = t.marks[i]
            if m == 1 || m == 4 { edits.append(PolyEdit(kind: "seam", select: sel)) }
            if m == 2 || m == 4 { var e = PolyEdit(kind: "crease", select: sel); e.amount = t.weights[i]; edits.append(e) }
            if m == 3 { var e = PolyEdit(kind: "sharp", select: sel); e.mode = "clear"; edits.append(e) }
        }
        let box = try ShapeRecipe(kind: "box", radius: 0.5 * s, height: s).polygons().applying(edits)
        var clear = PolyEdit(kind: "seam", select: .all(.edge)); clear.mode = "clear"
        let cutterRecipe = t.kind == "sphere"
            ? ShapeRecipe(kind: "sphere", radius: t.radius * s, segments: 16)
            : ShapeRecipe(kind: "cylinder", radius: t.radius * s, height: 2 * t.radius * s, segments: 16)
        let cutter = try cutterRecipe.polygons().applying([clear])
        var cut = PolyEdit(kind: "boolean")
        cut.mode = t.mode
        cut.modifier.operand = "c"
        cut.offset = t.offset * s
        return (box, cut, PolyModifierInputs(operands: ["c": cutter]), cutter)
    }

    func testRandomBooleansMatchAcrossScales() throws {
        let wasCached = PolyStackCache.shared.isEnabled
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = wasCached }

        let trials = Self.makeTrials()
        let scales: [Float] = [1, 0.001, 0.37, 3.7, 1000, 1.0 / 64, 64]
        var violations: [String] = []
        var scaleGaps: [String] = []
        var vertexGaps: [String] = []
        var slowest = 0.0
        var slowestInfo = ""
        var worstVertexError: Double = 0

        for (n, t) in trials.enumerated() {
            var refSig: [Int] = []
            var refFaceSizes: [Int] = []
            var refPositions: [V3] = []
            var refExtent: Double = 1

            for s in scales {
                let (box, cut, inputs, cutter) = try buildOperands(t, scale: s)
                let start = Date()
                let out = try box.applying(cut, inputs: inputs)
                let dt = Date().timeIntervalSince(start)
                if dt > slowest { slowest = dt; slowestInfo = "trial \(n) \(t.mode) \(t.kind) s=\(s)" }
                if !same(out, try box.applying(cut, inputs: inputs)) {
                    violations.append("trial \(n) s=\(s): not deterministic")
                }
                if out.faceCount > 0 {
                    if !out.isClosed { violations.append("trial \(n) s=\(s): open result") }
                    if manifoldProblems(out) > 0 { violations.append("trial \(n) s=\(s): manifold problems") }
                }
                let sig = [out.faceCount, out.edgeCount, out.vertexCount,
                           out.seams.filter { $0 }.count, out.sharp.filter { $0 }.count,
                           Int(out.creases.reduce(0, +) * 4)]
                let faceSizes = (0..<out.faceCount).map { out.face($0).count }.sorted()

                if s == 1 {
                    refSig = sig
                    refFaceSizes = faceSizes
                    refPositions = out.positions
                    let b = out.bounds
                    refExtent = max(1e-12, Double(length(b.high - b.low)))
                } else {
                    if sig != refSig || faceSizes != refFaceSizes {
                        scaleGaps.append("trial \(n) \(t.mode) \(t.kind) s=\(s): sig \(sig) vs \(refSig)")
                    }
                    let inv = 1.0 / Double(s)
                    var maxErr = 0.0
                    for p in out.positions {
                        let unscaled = D3(p) * inv
                        var best = Double.infinity
                        for q in refPositions {
                            let d = unscaled - D3(q)
                            let l2 = (d * d).sum()
                            if l2 < best { best = l2 }
                        }
                        maxErr = max(maxErr, best.squareRoot() / refExtent)
                    }
                    worstVertexError = max(worstVertexError, maxErr)
                    if maxErr > 1e-5 {
                        vertexGaps.append(String(format: "trial %d %@ %@ s=%g: maxVertexErr=%.3e", n, t.mode, t.kind, s, maxErr))
                    }
                }

                // Verify edge marks at every scale.
                let eps: Float = 1e-4 * s
                let boxFlags: [Flags] = Self.boxEdges.map { seg in
                    let e = (0..<box.edgeCount).first { edgeOn(box, $0, seg.0 * s, seg.1 * s, eps: eps) }!
                    return flags(box, e)
                }
                let cutterEdges: [(V3, V3, Flags)] = (0..<cutter.edgeCount).map { e in
                    let (i, j) = cutter.edgeVertices(e)
                    return (cutter.positions[i] + t.offset * s, cutter.positions[j] + t.offset * s, flags(cutter, e))
                }
                for e in 0..<out.edgeCount {
                    let got = flags(out, e)
                    if let k = Self.boxEdges.indices.first(where: { edgeOn(out, e, Self.boxEdges[$0].0 * s, Self.boxEdges[$0].1 * s, eps: eps) }) {
                        let want = boxFlags[k]
                        if got.seam != want.seam || got.sharp != want.sharp || abs(got.crease - want.crease) > 1e-6 {
                            violations.append("trial \(n) s=\(s) box edge \(k): got \(got), want \(want)")
                        }
                        continue
                    }
                    let faces = out.edgeFaces(e)
                    let fromBox = faces.map { onBoxFace(out, $0, half: 0.5 * s, eps: eps) }
                    if fromBox.count == 2 && fromBox[0] != fromBox[1] {
                        if !got.sharp || got.seam || got.crease != 0 {
                            violations.append("trial \(n) s=\(s): cut line edge has \(got)")
                        }
                    } else if fromBox.allSatisfy({ $0 }) {
                        if got != .plain {
                            violations.append("trial \(n) s=\(s): interior box edge has \(got)")
                        }
                    } else if let c = cutterEdges.first(where: { edgeOn(out, e, $0.0, $0.1, eps: eps) }) {
                        if got.seam || got.crease != 0 || got.sharp != c.2.sharp {
                            violations.append("trial \(n) s=\(s): cutter edge has \(got), want \(c.2)")
                        }
                    } else if got != .plain {
                        violations.append("trial \(n) s=\(s): interior cutter edge has \(got)")
                    }
                }
            }
        }

        if ProcessInfo.processInfo.environment["MERIDIAN_BOOL_DIAG"] == "1" {
            print(String(format: "BOOL_SCALE gaps=%d vertexGaps=%d violations=%d worstVertexErr=%.3e slowest=%.6fs (%@)",
                         scaleGaps.count, vertexGaps.count, violations.count, worstVertexError, slowest, slowestInfo))
            for g in scaleGaps.prefix(20) { print("  GAP:", g) }
            for g in vertexGaps.prefix(20) { print("  VTX:", g) }
            for v in violations.prefix(20) { print("  VIO:", v) }
        }
        XCTAssertTrue(violations.isEmpty, violations.prefix(5).joined(separator: "\n"))
        XCTAssertTrue(scaleGaps.isEmpty, "\(scaleGaps.count) scale gaps:\n" + scaleGaps.prefix(10).joined(separator: "\n"))
        XCTAssertTrue(vertexGaps.isEmpty, "\(vertexGaps.count) vertex gaps:\n" + vertexGaps.prefix(10).joined(separator: "\n"))
        XCTAssertLessThanOrEqual(worstVertexError, 1e-5)
    }

    func testCoplanarAndThroughHoleBooleansMatchAcrossScales() throws {
        let wasCached = PolyStackCache.shared.isEnabled
        PolyStackCache.shared.isEnabled = false
        defer { PolyStackCache.shared.isEnabled = wasCached }

        var refNotch: [Int] = [], refSlot: [Int] = []
        for s: Float in [1, 0.001, 0.37, 3.7, 1000] {
            let cube = try ShapeRecipe(kind: "box", radius: 0.5 * s, height: s).polygons()
            let inputs = PolyModifierInputs(operands: ["c": cube])
            var notchEdit = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5) * s, mode: "difference")
            notchEdit.modifier.operand = "c"
            let notch = try cube.applying(notchEdit, inputs: inputs)
            assertManifold(notch, closed: true, euler: 2)
            let notchSig = [notch.faceCount, notch.edgeCount, notch.vertexCount]

            var slotEdit = PolyEdit(kind: "boolean", offset: .zero, scale: V3(0.4, 2, 0.4), mode: "difference")
            slotEdit.modifier.operand = "c"
            let slot = try cube.applying(slotEdit, inputs: inputs)
            assertManifold(slot, closed: true, euler: 0)
            let slotSig = [slot.faceCount, slot.edgeCount, slot.vertexCount]

            if s == 1 { refNotch = notchSig; refSlot = slotSig }
            else {
                XCTAssertEqual(notchSig, refNotch, "notch s=\(s)")
                XCTAssertEqual(slotSig, refSlot, "slot s=\(s)")
            }
        }
    }
}
