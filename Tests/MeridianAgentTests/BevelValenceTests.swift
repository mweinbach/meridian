import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

/// Verifies edge and vertex bevels at poles and other high-valence vertices:
/// topology, closedness, Euler characteristic, normal orientation, seam region
/// preservation, clear overlap refusals, scale invariance, and determinism.
final class BevelValenceTests: XCTestCase {
    private struct Rand {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
        mutating func float() -> Float { Float(next() % 1_000_000) / 1_000_000 }
        mutating func unit() -> V3 {
            while true {
                let v = V3(float() * 2 - 1, float() * 2 - 1, float() * 2 - 1)
                if length(v) > 0.2, length(v) < 1 { return normalized(v) }
            }
        }
    }

    private func makeSession() throws -> (URL, AgentSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return (root, try AgentSession(workspace: root))
    }

    private func edit(_ json: String) throws -> PolyEdit {
        try JSONDecoder().decode(PolyEdit.self, from: Data(json.utf8))
    }

    private func indexEdit(_ kind: String, _ element: String, _ indices: [Int], _ extra: String = "") throws -> PolyEdit {
        let list = indices.map(String.init).joined(separator: ",")
        return try edit(#"{"kind":"\#(kind)","select":{"kind":"index","element":"\#(element)","indices":[\#(list)]}\#(extra)}"#)
    }

    private func isBuilderMessage(_ message: String) -> Bool {
        message.contains("inconsistent winding")
            || message.contains("more than two faces")
            || message.contains("visits vertex")
            || message.contains("fewer than three corners")
            || message.contains("joins separate fans")
            || message.contains("missing vertex")
    }

    private func isOverlapRefusal(_ message: String) -> Bool {
        message.contains("is too wide")
    }

    private func regions(_ mesh: PolyMesh) -> Int {
        guard mesh.faceCount > 0 else { return 0 }
        var parent = Array(0..<mesh.faceCount)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        for e in 0..<mesh.edgeCount where !mesh.seams[e] {
            let h = mesh.edgeCorners[e], t = mesh.twins[h]
            guard t >= 0 else { continue }
            let a = find(mesh.cornerFaces[h]), b = find(mesh.cornerFaces[t])
            if a != b { parent[a] = b }
        }
        return Set((0..<mesh.faceCount).map(find)).count
    }

    private func randomSeams(_ mesh: PolyMesh, _ rng: inout Rand) -> [Int] {
        let n1 = rng.unit(), n2 = rng.unit()
        let (low, high) = mesh.bounds
        let span = max(1e-4, length(high - low))
        let mid = (low + high) * 0.5
        let d1 = (rng.float() * 0.4 - 0.2) * span, d2 = (rng.float() * 0.4 - 0.2) * span
        let region = (0..<mesh.faceCount).map { f -> Int in
            let c = mesh.faceCenter(f) - mid
            return (dot(c, n1) > d1 ? 1 : 0) + (dot(c, n2) > d2 ? 2 : 0)
        }
        return (0..<mesh.edgeCount).filter { e in
            let h = mesh.edgeCorners[e], t = mesh.twins[h]
            return t >= 0 && region[mesh.cornerFaces[h]] != region[mesh.cornerFaces[t]]
        }
    }

    /// Replace one face with a triangle fan around its centroid while keeping edge attributes
    /// (sharpness, creases, seams) on all remaining edges.
    private func poke(_ mesh: PolyMesh, face target: Int, centerOffset: V3 = .zero) throws -> PolyMesh {
        let range = mesh.face(target)
        let center = mesh.faceCenter(target) + centerOffset
        var uvSum = V2.zero
        for h in range { uvSum += mesh.uvs[h] }
        let centerUV = uvSum / Float(range.count)
        var builder = PolyBuilder(mesh)
        let centerIndex = builder.vertex(center)
        for f in 0..<mesh.faceCount {
            if f == target {
                let vs = mesh.faceVertices(f), cs = range.map { mesh.uvs[$0] }
                for i in 0..<vs.count {
                    builder.face([centerIndex, vs[i], vs[(i + 1) % vs.count]],
                                 [centerUV, cs[i], cs[(i + 1) % vs.count]], part: mesh.parts[f])
                }
            } else {
                builder.copy(f, of: mesh)
            }
        }
        return try builder.build()
    }

    private func openPokedFan(sides: Int, radiusX: Float = 0.5, radiusZ: Float = 0.5) throws -> PolyMesh {
        var positions = [V3.zero]
        var faces: [[Int]] = []
        var uvs: [[V2]] = []
        for i in 0..<sides {
            let angle = Float(i) * 2 * .pi / Float(sides)
            positions.append(V3(cosf(angle) * radiusX, 0, sinf(angle) * radiusZ))
        }
        // CCW seen from +Y goes +X -> -Z -> -X -> +Z, so use descending angle index.
        for i in 0..<sides {
            let a = 1 + ((sides - i) % sides), b = 1 + ((sides - i - 1) % sides)
            faces.append([0, a, b])
            uvs.append([V2(0.5, 0.5),
                        V2(0.5 + positions[a].x / max(1e-4, 2 * radiusX), 0.5 + positions[a].z / max(1e-4, 2 * radiusZ)),
                        V2(0.5 + positions[b].x / max(1e-4, 2 * radiusX), 0.5 + positions[b].z / max(1e-4, 2 * radiusZ))])
        }
        return try PolyMesh(positions: positions, faces: faces, uvs: uvs)
    }

    /// Replace a cylinder's top cap (dissolved into one n-gon first, since the primitive
    /// arrives quad-merged) with a triangle fan around its center.
    private func pokedCylinder(radius: Float = 0.5, height: Float = 1, segments: Int) throws -> PolyMesh {
        let cyl = try ShapeRecipe(kind: "cylinder", radius: radius, height: height, segments: segments).polygons()
        let dissolved = try cyl.applying(PolyEdit(kind: "dissolve", select: PolySelector.faces(facing: V3(0, 1, 0))))
        let topFace = (0..<dissolved.faceCount).max { dissolved.faceCenter($0).y < dissolved.faceCenter($1).y }!
        return try poke(dissolved, face: topFace)
    }

    private func highestValenceVertex(_ mesh: PolyMesh, preferLowestY: Bool = false) -> Int {
        var best = 0, bestValence = -1, bestY = Float.greatestFiniteMagnitude
        for v in 0..<mesh.vertexCount {
            let val = mesh.outgoing(v).count
            let y = mesh.positions[v].y
            if val > bestValence || (val == bestValence && preferLowestY && y < bestY) {
                best = v
                bestValence = val
                bestY = y
            }
        }
        return best
    }

    private func assertBitwiseEqual(_ a: PolyMesh, _ b: PolyMesh, _ label: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.positions.map(\.x.bitPattern), b.positions.map(\.x.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.positions.map(\.y.bitPattern), b.positions.map(\.y.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.positions.map(\.z.bitPattern), b.positions.map(\.z.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.corners, b.corners, label, file: file, line: line)
        XCTAssertEqual(a.faceStart, b.faceStart, label, file: file, line: line)
        XCTAssertEqual(a.seams, b.seams, label, file: file, line: line)
        XCTAssertEqual(a.sharp, b.sharp, label, file: file, line: line)
        XCTAssertEqual(a.creases.map(\.bitPattern), b.creases.map(\.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.uvs.map(\.x.bitPattern), b.uvs.map(\.x.bitPattern), label, file: file, line: line)
        XCTAssertEqual(a.uvs.map(\.y.bitPattern), b.uvs.map(\.y.bitPattern), label, file: file, line: line)
    }

    /// Returns an error string if the mesh violates manifoldness, closedness, Euler characteristic,
    /// finiteness, strip orientation, cap-patch consistency, or normal orientation relative to `base`.
    /// When `chosenEdgeCount` and `segments` are supplied (for edge bevels), faces are partitioned into
    /// shrunk originals, strip quads, and cap patches. When `surfaceNear` is supplied, every new face
    /// whose centroid lies inside `radius` of `point` (e.g. a cone apex or poked cylinder cap) must also
    /// stay within 90 degrees of `normal`.
    private func inspect(_ mesh: PolyMesh, against base: PolyMesh,
                         chosenEdges: [Int] = [], segments: Int = 1,
                         referenceNormal: ((V3) -> V3?)? = nil,
                         surfaceNear: (point: V3, radius: Float, normal: V3)? = nil,
                         checkRender: Bool = true) -> String? {
        for p in mesh.positions where !(p.x.isFinite && p.y.isFinite && p.z.isFinite) {
            return "non-finite position \(p)"
        }
        for uv in mesh.uvs where !(uv.x.isFinite && uv.y.isFinite) {
            return "non-finite uv \(uv)"
        }
        for h in mesh.corners.indices {
            let t = mesh.twins[h]
            if t >= 0 {
                if mesh.twins[t] != h { return "asymmetric twin at \(h)" }
                if mesh.corners[t] != mesh.target(h) { return "inconsistent winding at \(h)" }
                if mesh.edges[t] != mesh.edges[h] { return "mismatched edge at \(h)" }
            }
        }
        var valence = 0
        for v in 0..<mesh.vertexCount {
            if mesh.vertexCorners[v] < 0 { return "isolated vertex \(v)" }
            valence += mesh.outgoing(v).count
        }
        if valence != mesh.cornerCount { return "bowtie vertex (valence \(valence) != corners \(mesh.cornerCount))" }
        if mesh.isClosed != base.isClosed { return "closed changed \(base.isClosed) -> \(mesh.isClosed)" }
        if mesh.eulerCharacteristic != base.eulerCharacteristic {
            return "euler changed \(base.eulerCharacteristic) -> \(mesh.eulerCharacteristic)"
        }
        let (low, high) = base.bounds
        let extent = max(1e-6, length(high - low))
        let areaEps = 1e-10 * extent * extent
        let stripStart = base.faceCount
        let stripEnd = stripStart + chosenEdges.count * segments
        let sortedChosen = chosenEdges.sorted()
        let baseNormals = (0..<base.vertexCount).map { base.vertexNormal($0) }
        var capAreas: [V3] = []
        if stripEnd < mesh.faceCount {
            capAreas = (stripEnd..<mesh.faceCount).map { mesh.faceArea(vector: $0) }
        }
        for f in 0..<mesh.faceCount {
            let area = mesh.faceArea(vector: f)
            let mag = length(area)
            guard mag > areaEps else { continue }
            let n = area / mag
            if f < stripStart {
                let old = base.faceArea(vector: f), oldMag = length(old)
                if oldMag > areaEps, dot(n, old / oldMag) < -1e-3 {
                    return "original face \(f) flipped (dot \(dot(n, old / oldMag)))"
                }
            } else if f < stripEnd {
                let e = sortedChosen[(f - stripStart) / segments]
                let eh = base.edgeCorners[e], et = base.twins[eh]
                let ref = normalized(base.faceNormal(base.cornerFaces[eh]) + (et >= 0 ? base.faceNormal(base.cornerFaces[et]) : .zero))
                if ref != .zero, dot(n, ref) < -1e-3 {
                    return "strip face \(f) for edge \(e) folded (dot \(dot(n, ref)))"
                }
                if let r = referenceNormal?(mesh.faceCenter(f)), r != .zero, dot(n, r) < -1e-3 {
                    return "strip face \(f) folded against surface (dot \(dot(n, r)))"
                }
            } else {
                let c = mesh.faceCenter(f)
                if let r = referenceNormal?(c), r != .zero, dot(n, r) < -1e-3 {
                    return "cap face \(f) (k=\(mesh.face(f).count), c=\(c), n=\(n), ref=\(r)) folded against surface (dot \(dot(n, r)))"
                }
                if let near = surfaceNear, length(c - near.point) < near.radius, near.normal != .zero, dot(n, near.normal) < -1e-3 {
                    return "pole cap face \(f) (k=\(mesh.face(f).count), c=\(c), n=\(n), ref=\(near.normal)) folded against surface (dot \(dot(n, near.normal)))"
                }
            }
        }
        // Check that no cap face folds back over its own connected cap patch, and that full corner caps
        // (those not pinned to a retained original vertex) stay within 90 degrees of the original vertex normal.
        let capCount = mesh.faceCount - stripEnd
        if capCount > 0 {
            var seen = [Bool](repeating: false, count: capCount)
            var edgeToCaps: [Int: [Int]] = [:]
            for i in 0..<capCount {
                for h in mesh.face(stripEnd + i) { edgeToCaps[mesh.edges[h], default: []].append(i) }
            }
            for seed in 0..<capCount where !seen[seed] {
                var stack = [seed], patch: [Int] = []
                seen[seed] = true
                while let cur = stack.popLast() {
                    patch.append(cur)
                    for h in mesh.face(stripEnd + cur) {
                        for nxt in edgeToCaps[mesh.edges[h]] ?? [] where !seen[nxt] {
                            seen[nxt] = true
                            stack.append(nxt)
                        }
                    }
                }
                let sum = patch.reduce(V3.zero) { $0 + capAreas[$1] }
                let sumMag = length(sum)
                guard sumMag > areaEps else { continue }
                let patchN = sum / sumMag
                // Identify the nearest original vertex and whether the patch is pinned to it.
                var center = V3.zero
                for i in patch { center += mesh.faceCenter(stripEnd + i) }
                center /= Float(patch.count)
                var nearest = 0, bestDist = Float.greatestFiniteMagnitude
                for v in 0..<base.vertexCount {
                    let d = length(base.positions[v] - center)
                    if d < bestDist { bestDist = d; nearest = v }
                }
                let pinned = patch.contains { i in
                    mesh.face(stripEnd + i).contains { length(mesh.positions[mesh.corners[$0]] - base.positions[nearest]) <= 1e-6 * extent }
                }
                let ref = baseNormals[nearest]
                let axis = (ref != .zero && dot(patchN, ref) > 0.02) ? ref : patchN
                for i in patch {
                    let mag = length(capAreas[i])
                    guard mag > areaEps else { continue }
                    let d = dot(capAreas[i] / mag, axis)
                    if d < -1e-3 {
                        return "cap face \(stripEnd + i) folded against cap axis (dot \(d))"
                    }
                }
                if !pinned, referenceNormal == nil {
                    if ref != .zero, dot(patchN, ref) < -1e-3 {
                        return "unpinned cap patch at vertex \(nearest) folded (dot \(dot(patchN, ref)))"
                    }
                }
            }
        }
        if checkRender {
            do {
                let rendered = try mesh.mesh()
                for i in stride(from: 0, to: rendered.indices.count, by: 3) {
                    let a = rendered.vertices[Int(rendered.indices[i])]
                    let b = rendered.vertices[Int(rendered.indices[i + 1])]
                    let c = rendered.vertices[Int(rendered.indices[i + 2])]
                    let n = cross(b.position - a.position, c.position - a.position)
                    if dot(n, a.normal + b.normal + c.normal) < -1e-5 * extent * extent {
                        return "rendered triangle \(i / 3) inverted against vertex normals (pos=\(a.position),\(b.position),\(c.position) n=\(normalized(n)) vn=\(a.normal),\(b.normal),\(c.normal))"
                    }
                }
            } catch {
                return "render triangulation failed: \(error)"
            }
        }
        return nil
    }

    private func smallestIncidentLength(_ mesh: PolyMesh, _ v: Int) -> Float {
        var best = Float.greatestFiniteMagnitude
        for h in mesh.outgoing(v) {
            for e in [mesh.edges[h], mesh.edges[mesh.next(h)], mesh.edges[mesh.prev(h)]] {
                best = min(best, mesh.edgeLength(e))
            }
        }
        return best
    }

    private func subsetEdges(_ spokes: [Int], mask: Int) -> [Int] {
        var result: [Int] = []
        for i in 0..<spokes.count where (mask & (1 << i)) != 0 { result.append(spokes[i]) }
        return result
    }

    // MARK: 1. Exact reproduction: 24-segment sphere, spokes 0, 3 and 7

    func testSpherePoleSpokes037() throws {
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        try XCTAssertTrue(session.execute(Data(#"{"op":"shape","name":"Base","kind":"sphere","radius":0.5,"segments":24}"#.utf8)).ok)
        let base = try session.game.shapePolygons("Base", upTo: nil)
        for count in [1, 2, 3] {
            let line = #"{"op":"shape","name":"B\#(count)","kind":"sphere","radius":0.5,"segments":24,"edits":[{"kind":"bevel","select":{"kind":"union","of":[{"kind":"nearest","element":"edge","point":[0.0297,-0.499,0.0039]},{"kind":"nearest","element":"edge","point":[0.0179,-0.499,0.0240]},{"kind":"nearest","element":"edge","point":[-0.0263,-0.499,0.0141]}]},"amount":0.01,"count":\#(count)}]}"#
            let reply = try session.execute(Data(line.utf8))
            XCTAssertTrue(reply.ok, "count \(count): \(String(decoding: reply.response, as: UTF8.self))")
            guard reply.ok else { continue }
            let mesh = try session.game.shapePolygons("B\(count)", upTo: nil)
            if let problem = inspect(mesh, against: base, referenceNormal: { normalized($0) }) {
                XCTFail("count \(count): \(problem)")
            }
            // Bitwise determinism.
            let line2 = line.replacingOccurrences(of: "\"B\(count)\"", with: "\"B\(count)_dup\"")
            XCTAssertTrue(try session.execute(Data(line2.utf8)).ok)
            assertBitwiseEqual(mesh, try session.game.shapePolygons("B\(count)_dup", upTo: nil), "B\(count)")
        }
    }

    // MARK: 2. All 255 spoke subsets at 8-segment high-valence vertices

    func testAll255SubsetsAt8SegmentVertices() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 8).polygons()
        let cone = try ShapeRecipe(kind: "cone", radius: 0.5, height: 1, segments: 8).polygons()
        let pokedCyl = try pokedCylinder(segments: 8)
        let openFan = try openPokedFan(sides: 8)
        let ovalFan = try openPokedFan(sides: 8, radiusX: 0.7, radiusZ: 0.25)

        let cases: [(String, PolyMesh, Int, ((V3) -> V3?)?)] = [
            ("sphere8", sphere, highestValenceVertex(sphere, preferLowestY: true), { normalized($0) }),
            ("cone8", cone, highestValenceVertex(cone, preferLowestY: false), nil),
            ("pokedCyl8", pokedCyl, pokedCyl.vertexCount - 1, nil),
            ("openFan8", openFan, 0, { _ in V3(0, 1, 0) }),
            ("ovalFan8", ovalFan, 0, { _ in V3(0, 1, 0) }),
        ]

        var totalOK = 0, failures = 0
        var samples: [String] = []
        for (name, base, pole, refFn) in cases {
            let spokes = base.vertexEdges(pole)
            XCTAssertEqual(spokes.count, 8, "\(name) valence")
            let amount = smallestIncidentLength(base, pole) * 0.2
            let minSpoke = spokes.map { base.edgeLength($0) }.min() ?? 0
            let near: (V3, Float, V3)? = refFn == nil ? (base.positions[pole], minSpoke * 0.8, base.vertexNormal(pole)) : nil
            for count in 1...3 {
                for mask in 1..<(1 << spokes.count) {
                    let chosen = subsetEdges(spokes, mask: mask)
                    let bevel = PolyEdit(kind: "bevel", select: PolySelector(kind: "index", element: .edge, indices: chosen),
                                         amount: amount, count: count)
                    do {
                        let out = try base.applying(bevel)
                        if let problem = inspect(out, against: base, chosenEdges: chosen, segments: count,
                                                 referenceNormal: refFn, surfaceNear: near, checkRender: mask % 17 == 0) {
                            failures += 1
                            if samples.count < 12 { samples.append("\(name) c=\(count) mask=\(mask): \(problem)") }
                        } else {
                            totalOK += 1
                        }
                    } catch {
                        failures += 1
                        if samples.count < 12 { samples.append("\(name) c=\(count) mask=\(mask): threw \(error)") }
                    }
                }
            }
        }
        print("BEVEL 8-segment exhaustive: ok=\(totalOK) failures=\(failures)")
        for s in samples { print("  FAIL:", s) }
        XCTAssertEqual(failures, 0, samples.joined(separator: "\n"))
    }

    // MARK: 3. Sphere poles 8 to 64 segments, cone apex, poked fans, and cylinder caps

    func testHighValencePoles8To64() throws {
        var rng = Rand(state: 42)
        var totalOK = 0, failures = 0
        var samples: [String] = []

        func run(_ label: String, _ base: PolyMesh, pole: Int, refFn: ((V3) -> V3?)?, trials: Int) {
            let spokes = base.vertexEdges(pole)
            let n = spokes.count
            let amount = smallestIncidentLength(base, pole) * 0.2
            let minSpoke = spokes.map { base.edgeLength($0) }.min() ?? 0
            let near: (V3, Float, V3)? = refFn == nil ? (base.positions[pole], minSpoke * 0.8, base.vertexNormal(pole)) : nil
            var patterns: [[Int]] = [
                [0],
                [0, 1],
                [0, 2],
                [0, 3],
                [0, n / 2],
                [0, 3 % n, 7 % n].sorted(),
                Array(stride(from: 0, to: n, by: 2)),
                Array(0..<(n - 1)),
                Array(0..<n),
            ]
            for _ in 0..<trials {
                let p = [2, 3, 4, 6][rng.int(4)]
                let pick = (0..<n).filter { _ in rng.int(p) == 0 }
                if !pick.isEmpty { patterns.append(pick) }
            }
            for (pi, pat) in patterns.enumerated() {
                let unique = Array(Set(pat)).sorted()
                let chosen = unique.map { spokes[$0] }
                for count in 1...3 {
                    let bevel = PolyEdit(kind: "bevel", select: PolySelector(kind: "index", element: .edge, indices: chosen),
                                         amount: amount, count: count)
                    do {
                        let out = try base.applying(bevel)
                        if let problem = inspect(out, against: base, chosenEdges: chosen, segments: count,
                                                 referenceNormal: refFn, surfaceNear: near, checkRender: pi < 6) {
                            failures += 1
                            if samples.count < 12 { samples.append("\(label) pat=\(pi) (\(unique.count)/\(n)) c=\(count): \(problem)") }
                        } else {
                            totalOK += 1
                        }
                    } catch {
                        failures += 1
                        if samples.count < 12 { samples.append("\(label) pat=\(pi) (\(unique.count)/\(n)) c=\(count): threw \(error)") }
                    }
                }
            }
        }

        for segments in [8, 12, 16, 24, 32, 48, 64] {
            let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: segments).polygons()
            run("sphere\(segments)", sphere, pole: highestValenceVertex(sphere, preferLowestY: true),
                refFn: { normalized($0) }, trials: 12)
        }
        for segments in [8, 16, 24, 48] {
            let cone = try ShapeRecipe(kind: "cone", radius: 0.5, height: 1.5, segments: segments).polygons()
            run("cone\(segments)", cone, pole: highestValenceVertex(cone, preferLowestY: false), refFn: nil, trials: 10)
            let poked = try pokedCylinder(segments: segments)
            run("pokedCyl\(segments)", poked, pole: poked.vertexCount - 1, refFn: nil, trials: 10)
        }
        // Cylinder cap poked using dissolve + inset + merge(center) through PolyEdit.
        let cyl12 = try ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 12).polygons()
        let topSel = PolySelector.faces(facing: V3(0, 1, 0))
        let viaEdits = try cyl12.applying([
            PolyEdit(kind: "dissolve", select: topSel),
            PolyEdit(kind: "inset", select: topSel, amount: 0.1),
            PolyEdit(kind: "merge", select: .nearest(.face, to: V3(0, 0.5, 0)), mode: "center"),
        ])
        let viaPole = highestValenceVertex(viaEdits)
        XCTAssertEqual(viaEdits.vertexEdges(viaPole).count, 12, "insetMergeCyl12 valence")
        run("insetMergeCyl12", viaEdits, pole: viaPole, refFn: nil, trials: 10)

        print("BEVEL high-valence 8..64: ok=\(totalOK) failures=\(failures)")
        for s in samples { print("  FAIL:", s) }
        XCTAssertEqual(failures, 0, samples.joined(separator: "\n"))
    }

    // MARK: 4. Random edge sets and seam preservation (including subdivided box, torus, sphere, cylinder)

    func testRandomEdgeSetsAndSeams() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "subdivide", count: 2)]).polygons()
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).polygons()
        let torus = try ShapeRecipe(kind: "torus", radius: 0.5, thickness: 0.15, segments: 24).polygons()
        let cyl = try ShapeRecipe(kind: "cylinder", radius: 0.3, height: 1, segments: 16).polygons()
        let pokedCyl = try pokedCylinder(radius: 0.3, height: 1, segments: 16)
        let cone = try ShapeRecipe(kind: "cone", radius: 0.5, height: 1, segments: 16).polygons()

        var rng = Rand(state: 2026)
        var edgeOK = 0, edgeOverlap = 0, edgeBad = 0, edgeWrongSeam = 0
        var vertOK = 0, vertBad = 0, vertWrongSeam = 0
        var samples: [String] = []

        for (name, base) in [("box", box), ("sphere", sphere), ("torus", torus), ("cyl", cyl), ("pokedCyl", pokedCyl), ("cone", cone)] {
            for trial in 0..<16 {
                let seamEdges = randomSeams(base, &rng)
                guard !seamEdges.isEmpty else { continue }
                let seamed = try base.applying(indexEdit("seam", "edge", seamEdges))
                let before = regions(seamed)
                let count = 1 + rng.int(3)

                let picked = (0..<seamed.edgeCount).filter { _ in rng.int(4) == 0 }
                let shortest = picked.map { seamed.edgeLength($0) }.min() ?? 0.1
                // On the sphere, check both poles strictly; valence-4 latitude-ring end-caps are checked
                // by the cap-patch consistency and strip checks in `inspect`.
                let refFn: ((V3) -> V3?)? = name == "sphere" ? { c in abs(c.y) > 0.49 ? normalized(c) : nil } : nil
                do {
                    let out = try seamed.applying(indexEdit("bevel", "edge", picked, #","amount":\#(shortest * 0.2),"count":\#(count)"#))
                    if let problem = inspect(out, against: seamed, chosenEdges: picked, segments: count,
                                             referenceNormal: refFn, checkRender: trial < 2) {
                        edgeBad += 1
                        if samples.count < 12 { samples.append("edge \(name) t=\(trial) c=\(count): \(problem)") }
                    } else if regions(out) != before {
                        edgeWrongSeam += 1
                        if samples.count < 12 { samples.append("edge seam \(name) t=\(trial) c=\(count): \(before) -> \(regions(out))") }
                    } else {
                        edgeOK += 1
                    }
                } catch {
                    let msg = "\(error)"
                    if isOverlapRefusal(msg) && !isBuilderMessage(msg) {
                        edgeOverlap += 1
                    } else {
                        edgeBad += 1
                        if samples.count < 12 { samples.append("edge \(name) t=\(trial) c=\(count): threw \(msg)") }
                    }
                }

                let verts = (0..<seamed.vertexCount).filter { _ in rng.int(8) == 0 }
                let minEdge = (0..<seamed.edgeCount).map { seamed.edgeLength($0) }.min() ?? 0.1
                do {
                    let out = try seamed.applying(indexEdit("bevel", "vertex", verts, #","amount":\#(minEdge * 0.2),"count":\#(count)"#))
                    if let problem = inspect(out, against: seamed, referenceNormal: refFn, checkRender: trial < 2) {
                        vertBad += 1
                        if samples.count < 12 { samples.append("vert \(name) t=\(trial) c=\(count): \(problem)") }
                    } else if regions(out) != before {
                        vertWrongSeam += 1
                        if samples.count < 12 { samples.append("vert seam \(name) t=\(trial) c=\(count): \(before) -> \(regions(out))") }
                    } else {
                        vertOK += 1
                    }
                } catch {
                    vertBad += 1
                    if samples.count < 12 { samples.append("vert \(name) t=\(trial) c=\(count): threw \(error)") }
                }
            }
        }
        print("BEVEL random seams: edge ok=\(edgeOK) overlap=\(edgeOverlap) bad=\(edgeBad) wrongSeam=\(edgeWrongSeam); vert ok=\(vertOK) bad=\(vertBad) wrongSeam=\(vertWrongSeam)")
        for s in samples { print("  FAIL:", s) }
        XCTAssertEqual(edgeBad, 0, samples.joined(separator: "\n"))
        XCTAssertEqual(edgeWrongSeam, 0, samples.joined(separator: "\n"))
        XCTAssertEqual(vertBad, 0, samples.joined(separator: "\n"))
        XCTAssertEqual(vertWrongSeam, 0, samples.joined(separator: "\n"))
    }

    /// Mirrors the 48 random-seam bevel trials from the seams stress review (Blob, Ball, Ring, Can, seed 2026).
    func testSeamsStressReview48Trials() throws {
        let shapes: [(String, PolyMesh)] = [
            ("Blob", try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "subdivide", count: 2)]).polygons()),
            ("Ball", try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).polygons()),
            ("Ring", try ShapeRecipe(kind: "torus", radius: 0.5, thickness: 0.15, segments: 24).polygons()),
            ("Can", try ShapeRecipe(kind: "cylinder", radius: 0.3, height: 1, segments: 16).polygons()),
        ]
        var rng = Rand(state: 2026)
        var edgeOK = 0, edgeRefused = 0, edgeWrong = 0, vertOK = 0, vertRefused = 0, vertWrong = 0
        var refusals: [String] = []
        for (name, base) in shapes {
            for trial in 0..<12 {
                let n1 = rng.unit(), n2 = rng.unit()
                let d1 = rng.float() * 0.4 - 0.2, d2 = rng.float() * 0.4 - 0.2
                let reg = (0..<base.faceCount).map { f -> Int in
                    let c = base.faceCenter(f)
                    return (dot(c, n1) > d1 ? 1 : 0) + (dot(c, n2) > d2 ? 2 : 0)
                }
                let chosen = (0..<base.edgeCount).filter { e in
                    let h = base.edgeCorners[e], t = base.twins[h]
                    return t >= 0 && reg[base.cornerFaces[h]] != reg[base.cornerFaces[t]]
                }
                guard !chosen.isEmpty else { continue }
                let seamed = try base.applying(indexEdit("seam", "edge", chosen))
                let before = regions(seamed)
                let picked = (0..<seamed.edgeCount).filter { _ in rng.int(4) == 0 }
                let shortest = picked.map { seamed.edgeLength($0) }.min() ?? 0.1
                let count = 1 + rng.int(3)
                do {
                    let beveled = try seamed.applying(indexEdit("bevel", "edge", picked, #","amount":\#(shortest * 0.2),"count":\#(count)"#))
                    if regions(beveled) == before { edgeOK += 1 } else { edgeWrong += 1 }
                } catch {
                    edgeRefused += 1
                    refusals.append("edge \(name) t=\(trial): \(error)")
                }
                let vertices = (0..<seamed.vertexCount).filter { _ in rng.int(8) == 0 }
                let minimum = (0..<seamed.edgeCount).map { seamed.edgeLength($0) }.min() ?? 0.1
                do {
                    let beveled = try seamed.applying(indexEdit("bevel", "vertex", vertices, #","amount":\#(minimum * 0.2),"count":\#(count)"#))
                    if regions(beveled) == before { vertOK += 1 } else { vertWrong += 1 }
                } catch {
                    vertRefused += 1
                    refusals.append("vert \(name) t=\(trial): \(error)")
                }
            }
        }
        print("BEVEL stress48: edge kept=\(edgeOK) refused=\(edgeRefused) wrong=\(edgeWrong); vert kept=\(vertOK) refused=\(vertRefused) wrong=\(vertWrong)")
        for r in refusals { print("  REFUSAL:", r) }
        XCTAssertEqual(edgeRefused, 0, refusals.joined(separator: "\n"))
        XCTAssertEqual(edgeWrong, 0)
        XCTAssertEqual(vertRefused, 0, refusals.joined(separator: "\n"))
        XCTAssertEqual(vertWrong, 0)
    }

    // MARK: 5. Explicit multi-sector seams through poles and high-valence vertex bevels

    func testSeamsThroughPoleAllPatterns() throws {
        let sphere8 = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 8).polygons()
        let pole = highestValenceVertex(sphere8, preferLowestY: true)
        let spokes = sphere8.vertexEdges(pole)
        let amount = smallestIncidentLength(sphere8, pole) * 0.2
        // Two perpendicular planes through the origin slice the sphere into 4 quadrant regions meeting at the pole.
        var rng = Rand(state: 99)
        let seamSets: [[Int]] = (0..<8).map { _ in
            let n1 = normalized(V3(rng.float() * 2 - 1, 0, rng.float() * 2 - 1))
            let n2 = normalized(V3(rng.float() * 2 - 1, 0, rng.float() * 2 - 1))
            let reg = (0..<sphere8.faceCount).map { f -> Int in
                let c = sphere8.faceCenter(f)
                return (dot(c, n1) > 0 ? 1 : 0) + (dot(c, n2) > 0 ? 2 : 0)
            }
            return (0..<sphere8.edgeCount).filter { e in
                let h = sphere8.edgeCorners[e], t = sphere8.twins[h]
                return t >= 0 && reg[sphere8.cornerFaces[h]] != reg[sphere8.cornerFaces[t]]
            }
        }
        var ok = 0, failures = 0
        var samples: [String] = []
        for (si, seamEdges) in seamSets.enumerated() where !seamEdges.isEmpty {
            let seamed = try sphere8.applying(PolyEdit(kind: "seam", select: PolySelector(kind: "index", element: .edge, indices: seamEdges)))
            let before = regions(seamed)
            for count in 1...3 {
                for mask in stride(from: 1, to: 1 << 8, by: 3) {
                    let chosen = subsetEdges(spokes, mask: mask)
                    let out = try seamed.applying(PolyEdit(kind: "bevel",
                                                           select: PolySelector(kind: "index", element: .edge, indices: chosen),
                                                           amount: amount, count: count))
                    let after = regions(out)
                    if after != before {
                        failures += 1
                        if samples.count < 12 { samples.append("seamSet=\(si) c=\(count) mask=\(mask): \(before) -> \(after)") }
                    } else {
                        ok += 1
                    }
                }
                let vOut = try seamed.applying(PolyEdit(kind: "bevel",
                                                        select: PolySelector(kind: "index", element: .vertex, indices: [pole]),
                                                        amount: amount, count: count))
                if regions(vOut) != before {
                    failures += 1
                    if samples.count < 12 { samples.append("vbev seamSet=\(si) c=\(count): \(before) -> \(regions(vOut))") }
                } else {
                    ok += 1
                }
            }
        }
        print("BEVEL pole seams: ok=\(ok) failures=\(failures)")
        for s in samples { print("  FAIL:", s) }
        XCTAssertEqual(failures, 0, samples.joined(separator: "\n"))
    }

    // MARK: 6. Edge cases, overlap refusals, scale, offset, multiple shells, determinism, and rollback

    func testRefusalsScalesShellsAndDeterminism() throws {
        // 1. Overlapping adjacent spokes on a 24-segment sphere refuse cleanly (not a mesh-builder error).
        let sphere24 = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).polygons()
        let pole = highestValenceVertex(sphere24, preferLowestY: true)
        let spokes = sphere24.vertexEdges(pole)
        XCTAssertThrowsError(try sphere24.applying(PolyEdit(kind: "bevel",
                                                            select: PolySelector(kind: "index", element: .edge, indices: [spokes[0], spokes[1]]),
                                                            amount: 0.05, count: 1))) { error in
            let msg = "\(error)"
            XCTAssertTrue(isOverlapRefusal(msg), "expected overlap refusal, got: \(msg)")
            XCTAssertFalse(isBuilderMessage(msg), "builder message leaked: \(msg)")
        }

        // 2. Empty selection is a no-op; empty mesh is a no-op.
        let noop = try sphere24.applying(PolyEdit(kind: "bevel",
                                                  select: PolySelector(kind: "index", element: .edge, indices: []),
                                                  amount: 0.01, count: 2))
        assertBitwiseEqual(noop, sphere24, "empty edge selection")
        let vnoop = try sphere24.applying(PolyEdit(kind: "bevel",
                                                   select: PolySelector(kind: "index", element: .vertex, indices: []),
                                                   amount: 0.01, count: 2))
        assertBitwiseEqual(vnoop, sphere24, "empty vertex selection")
        let empty = try PolyMesh(positions: [], faces: [])
        XCTAssertEqual(try empty.applying(PolyEdit(kind: "bevel", amount: 0.1)).faceCount, 0)

        // 3. Open boundary edge is refused cleanly.
        let fan = try openPokedFan(sides: 8)
        let boundaryEdge = (0..<fan.edgeCount).first { fan.isBoundary(edge: $0) }!
        XCTAssertThrowsError(try fan.applying(PolyEdit(kind: "bevel",
                                                       select: PolySelector(kind: "index", element: .edge, indices: [boundaryEdge]),
                                                       amount: 0.05))) { error in
            XCTAssertTrue("\(error)".contains("open"), "\(error)")
        }

        // 4. Tiny, huge, and far-from-origin spheres (checks numerical stability).
        let pick037 = PolySelector(kind: "index", element: .edge, indices: [spokes[0], spokes[3], spokes[7]])
        for (label, scale, offset): (String, Float, V3) in [
            ("1mm", 1e-3, .zero),
            ("1km", 1e3, .zero),
            ("offset", 1.0, V3(500, -300, 200)),
        ] {
            let moved = try sphere24.applying(PolyEdit(kind: "transform", offset: offset, scale: V3(repeating: scale)))
            let a = try moved.applying(PolyEdit(kind: "bevel", select: pick037, amount: 0.01 * scale, count: 3))
            let b = try moved.applying(PolyEdit(kind: "bevel", select: pick037, amount: 0.01 * scale, count: 3))
            assertBitwiseEqual(a, b, label)
            if let problem = inspect(a, against: moved, referenceNormal: { normalized($0 - offset) }) {
                XCTFail("\(label): \(problem)")
            }
        }

        // 5. Two disjoint shells in one mesh (array of 2 spheres).
        let pair = try sphere24.applying(PolyEdit(kind: "array", count: 2, offset: V3(2, 0, 0)))
        let p0 = highestValenceVertex(pair, preferLowestY: true)
        let s0 = pair.vertexEdges(p0)
        let chosenPair = [s0[0], s0[3], s0[7]]
        let bevelPair = try pair.applying(PolyEdit(kind: "bevel",
                                                   select: PolySelector(kind: "index", element: .edge, indices: chosenPair),
                                                   amount: 0.01, count: 2))
        XCTAssertNil(inspect(bevelPair, against: pair, chosenEdges: chosenPair, segments: 2))
        XCTAssertEqual(Set(bevelPair.shells()).count, 2)

        // 6. Failed edit leaves the shape unchanged in AgentSession.
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(try session.execute(Data(#"{"op":"shape","name":"S","kind":"sphere","radius":0.5,"segments":24}"#.utf8)).ok)
        let beforeShape = try session.game.shapePolygons("S", upTo: nil)
        let bad = #"{"op":"shapeEdits","name":"S","action":"append","edits":[{"kind":"bevel","select":{"kind":"index","element":"edge","indices":[\#(spokes[0]),\#(spokes[1])]},"amount":0.5}]}"#
        let badReply = try session.execute(Data(bad.utf8))
        XCTAssertFalse(badReply.ok)
        assertBitwiseEqual(try session.game.shapePolygons("S", upTo: nil), beforeShape, "rollback")
    }

    // MARK: 7. Optional visual capture and release timing

    func testCapturePictures() throws {
        guard let outDir = ProcessInfo.processInfo.environment["BEVEL_PICTURES"] else { return }
        let tag = ProcessInfo.processInfo.environment["BEVEL_TAG"] ?? "after"
        let (root, session) = try makeSession()
        defer { try? FileManager.default.removeItem(at: root) }
        let outURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        func save(_ name: String, _ file: String) throws {
            let png = "\(tag)-\(file).png"
            let cmd = #"{"op":"previewAsset","name":"\#(name)","width":960,"height":480,"shading":"clay","wireframe":true,"views":["bottom","threeQuarter"],"png":"\#(png)"}"#
            let reply = try session.execute(Data(cmd.utf8))
            XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self))
            let dst = outURL.appendingPathComponent(png)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: root.appendingPathComponent(png), to: dst)
            print("BEVEL PNG:", dst.path)
        }

        XCTAssertTrue(try session.execute(Data(#"{"op":"shape","name":"Plain","kind":"sphere","radius":0.5,"segments":24}"#.utf8)).ok)
        try save("Plain", "sphere24-plain")

        let sel = #"{"kind":"union","of":[{"kind":"nearest","element":"edge","point":[0.0297,-0.499,0.0039]},{"kind":"nearest","element":"edge","point":[0.0179,-0.499,0.0240]},{"kind":"nearest","element":"edge","point":[-0.0263,-0.499,0.0141]}]}"#
        for count in [1, 3] {
            let name = "B\(count)"
            let cmd = #"{"op":"shape","name":"\#(name)","kind":"sphere","radius":0.5,"segments":24,"edits":[{"kind":"bevel","select":\#(sel),"amount":0.01,"count":\#(count)}]}"#
            let reply = try session.execute(Data(cmd.utf8))
            XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self))
            if reply.ok { try save(name, "sphere24-spokes037-c\(count)") }
        }
    }

    func testTimings() throws {
        guard ProcessInfo.processInfo.environment["BEVEL_TIMINGS"] == "1" else { return }
        func measure(_ label: String, _ mesh: PolyMesh, _ edit: PolyEdit, runs: Int = 5) throws {
            var best = Double.infinity
            for _ in 0..<runs {
                let t0 = Date().timeIntervalSinceReferenceDate
                _ = try mesh.applying(edit)
                best = min(best, Date().timeIntervalSinceReferenceDate - t0)
            }
            print(String(format: "BEVEL TIMING %@: %.6f s", label, best))
        }
        for segments in [24, 64, 128] {
            let sphere = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: segments).polygons()
            let pole = highestValenceVertex(sphere, preferLowestY: true)
            let spokes = sphere.vertexEdges(pole)
            let pick = [spokes[0], spokes[3], spokes[7]]
            let amount = min(0.01, smallestIncidentLength(sphere, pole) * 0.2)
            for count in [1, 3] {
                try measure("sphere\(segments) spokes037 c=\(count) (\(sphere.faceCount)f)", sphere,
                            PolyEdit(kind: "bevel", select: PolySelector(kind: "index", element: .edge, indices: pick),
                                     amount: amount, count: count))
            }
        }
    }
}
