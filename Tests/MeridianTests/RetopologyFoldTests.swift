import XCTest
@testable import Meridian

/// Regression checks ensuring manual retopology patches, loop extensions, strips and faces
/// never return flipped or folded quads, and refuse clearly when no fold-free fill exists.
final class RetopologyFoldTests: XCTestCase {
    private struct Rand {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 11 }
        mutating func float(_ a: Float, _ b: Float) -> Float { a + (b - a) * Float(next() % 1_000_000) / 1_000_000 }
        mutating func int(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.count)) }
    }

    private func edit(_ json: String) throws -> PolyEdit { try JSONDecoder().decode(PolyEdit.self, from: Data(json.utf8)) }
    private let empty = try! PolyMesh(positions: [], faces: [])

    private func ball(_ radius: Float = 1) throws -> PolyMesh {
        var r = ShapeRecipe(kind: "sphere")
        r.radius = radius
        r.segments = 64
        return try r.polygons()
    }

    private func floor(scale: Float = 1) throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        for i in 0...8 { for j in 0...8 { positions.append(V3(Float(i) - 4, 0, Float(j) - 4) * scale) } }
        for i in 0..<8 { for j in 0..<8 { let a = i * 9 + j; faces.append([a, a + 1, a + 10, a + 9]) } }
        return try PolyMesh(positions: positions, faces: faces)
    }

    private func inputs(_ target: PolyMesh, _ settings: RetopologyTarget = RetopologyTarget(target: "Target")) -> PolyModifierInputs {
        var inputs = PolyModifierInputs()
        inputs.retopology = RetopologyContext(settings, target: target)
        return inputs
    }

    /// Nil when every edge has at most two faces winding against each other, no face repeats a vertex,
    /// and every position is finite.
    private func manifoldProblem(_ mesh: PolyMesh) -> String? {
        var directed = Set<[Int]>()
        for f in 0..<mesh.faceCount {
            let corners = Array(mesh.corners[mesh.faceStart[f]..<mesh.faceStart[f + 1]])
            if Set(corners).count != corners.count { return "face \(f) repeats a vertex \(corners)" }
            for i in corners.indices {
                let e = [corners[i], corners[(i + 1) % corners.count]]
                if !directed.insert(e).inserted { return "edge \(e) used twice the same way (face \(f))" }
            }
        }
        if mesh.positions.contains(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) { return "non-finite position" }
        return nil
    }

    /// A ring of quads on the front of the unit ball around a hole with the given 2D border, scaled
    /// outward from the hole's centroid so the outer ring never flips when a triangle misses the origin.
    private func ballRing(corners: [V2], edges: [Int], scale: Float) throws -> PolyMesh {
        var inner: [V2] = []
        for (k, a) in corners.enumerated() {
            let b = corners[(k + 1) % corners.count]
            for i in 0..<edges[k] { inner.append(a + (b - a) * (Float(i) / Float(edges[k]))) }
        }
        let n = inner.count
        let pivot = inner.reduce(.zero, +) / Float(n)
        func lay(_ p: V2) -> V3 { let q = p * scale; return V3(q.x, q.y, max(0, 1 - q.x * q.x - q.y * q.y).squareRoot()) }
        let positions = inner.map(lay) + inner.map { lay(pivot + ($0 - pivot) * 1.5) }
        let faces = (0..<n).map { [$0, ($0 + 1) % n, n + ($0 + 1) % n, n + $0] }
        var mesh = try PolyMesh(positions: positions, faces: faces)
        if dot(mesh.faceNormal(0), mesh.faceCenter(0)) < 0 { mesh = try PolyMesh(positions: positions, faces: faces.map { $0.reversed() }) }
        return mesh
    }

    private func convex(_ sides: Int, _ rng: inout Rand) -> [V2] {
        var angles = (0..<sides).map { k in (Float(k) + rng.float(-0.3, 0.3)) * 2 * .pi / Float(sides) }
        angles.sort()
        return angles.map { a in V2(cosf(a), sinf(a)) * rng.float(0.8, 1.2) }
    }

    private func floorRing(corners: [V2], edges: [Int], scale: Float = 1, margin: Float = 0.3) throws -> (PolyMesh, V3) {
        var inner: [V3] = []
        for (k, a) in corners.enumerated() {
            let b = corners[(k + 1) % corners.count]
            for i in 0..<edges[k] { let p = (a + (b - a) * (Float(i) / Float(edges[k]))) * scale; inner.append(V3(p.x, 0, p.y)) }
        }
        let n = inner.count
        var outer: [V3] = []
        for i in 0..<n {
            let prev = inner[(i + n - 1) % n], next = inner[(i + 1) % n]
            let t = normalized(next - prev)
            outer.append(inner[i] + V3(t.z, 0, -t.x) * (margin * scale))
        }
        var ringFaces = (0..<n).map { [$0, ($0 + 1) % n, n + ($0 + 1) % n, n + $0] }
        var ring = try PolyMesh(positions: inner + outer, faces: ringFaces)
        if ring.faceNormal(0).y < 0 { ringFaces = ringFaces.map { $0.reversed() }; ring = try PolyMesh(positions: inner + outer, faces: ringFaces) }
        return (ring, inner.reduce(.zero, +) / Float(n))
    }

    private func measureNewQuads(_ filled: PolyMesh, before border: PolyMesh, surface: RetopologySurface?) -> PatchQuality {
        let oldKeys = Set(border.positions.map(PositionKey.init))
        let isOld = (0..<filled.vertexCount).map { oldKeys.contains(PositionKey(filled.positions[$0])) }
        let newFaces = (border.faceCount..<filled.faceCount).map { f in Array(filled.face(f).map { filled.corners[$0] }) }
        return evaluatePatchQuality3D(faces: newFaces, positions: filled.positions, isBorder: { isOld[$0] }, surface: surface)
    }

    private func renderPatch(_ poly: PolyMesh, name: String, yaw: Float, pitch: Float, to folder: String) throws {
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let mesh = try poly.mesh()
        let (lo, hi) = poly.bounds
        let size = 768
        let view = InspectionView(framing: lo, hi, yaw: yaw, pitch: pitch, zoom: 1, width: size, height: size)
        let scale = V3(repeating: 1 / view.size), camera = view.camera
        let offset = -view.target * scale - V3(camera.position)
        var draw = Draw(mesh: mesh, material: Material(color: V3(repeating: 0.52)), offset: offset, scale: scale)
        draw.display = ModelingDisplay(ModelingView(shading: .normals, wireframe: true, flat: true))
        var wall = Material(color: .zero, roughness: 1, emission: V3(0.034, 0.043, 0.06))
        wall.emissionLight = false
        let wallDistance = max(Float(10), Float(-dot(V3(camera.position), camera.forward)) + 2)
        let wallSpan = 25 * (wallDistance / 10)
        let wallDraw = Draw(mesh: Mesh.cube(), material: wall, offset: camera.forward * wallDistance,
                            scale: abs(pitch) > .pi / 4 ? V3(wallSpan, 0.01, wallSpan) : V3(wallSpan, wallSpan, 0.01), yaw: yaw)
        let stage = RenderScene(camera: camera, draws: [draw, wallDraw])
        let settings = try RenderSettings(width: size, height: size)
        let frame = SoftwareRenderer().render(stage, settings: settings)
        let url = dir.appendingPathComponent(name + ".png")
        try frame.png(settings: settings).write(to: url, options: .atomic)
        print("patch-picture: \(url.path)")
    }

    // MARK: Permanent stress checks

    func testFillPatchOnTheBallWithRandomBordersNeverFlips() throws {
        let target = try ball()
        let settings = RetopologyTarget(target: "Target")
        let given = inputs(target, settings)
        let surface = try RetopologySurface(target, settings)
        var rng = Rand(state: 77)
        var built = 0, bad: [String] = []
        var totalQuads = 0, worstA = 180.0, sumA = 0.0, worstR = 1.0, sumR = 0.0
        var sumFillWorstA = 0.0, sumFillWorstR = 0.0, maxFan = 0
        var under30 = 0, over4 = 0, fanOver2 = 0
        let picDir = ProcessInfo.processInfo.environment["MERIDIAN_RETOPO_PATCH_PICTURES"]
        let verbose = picDir != nil || ProcessInfo.processInfo.environment["MERIDIAN_RETOPO_VERBOSE"] != nil
        for trial in 0..<160 {
            let sides = rng.int(3...5)
            var edges = (0..<sides).map { _ in rng.int(1...6) }
            if edges.reduce(0, +) % 2 == 1 { edges[0] += 1 }
            let corners = convex(sides, &rng)
            let scale = rng.float(0.15, 0.45)
            let askFour = rng.int(0...2) == 0
            let ask = askFour ? #","count":4"# : ""
            let border = try ballRing(corners: corners, edges: edges, scale: scale)
            let borderKeys = Set(border.positions.map(PositionKey.init))
            let mid = (0..<edges.reduce(0, +)).reduce(V3.zero) { $0 + border.positions[$1] } / Float(edges.reduce(0, +))
            let filled = try border.applying(edit(#"{"kind":"fillPatch","point":[\#(mid.x),\#(mid.y),\#(mid.z)]\#(ask)}"#), inputs: given)
            built += 1
            let st = measureNewQuads(filled, before: border, surface: surface)
            totalQuads += st.quadCount
            worstA = min(worstA, st.minAngle); sumA += st.meanMinAngle * Double(st.quadCount)
            worstR = max(worstR, st.maxEdgeRatio); sumR += st.meanEdgeRatio * Double(st.quadCount)
            sumFillWorstA += st.minAngle; sumFillWorstR += st.maxEdgeRatio
            maxFan = max(maxFan, st.maxBoundaryFan)
            if st.minAngle < 30 { under30 += 1 }
            if st.maxEdgeRatio > 4 { over4 += 1 }
            if st.maxBoundaryFan > 2 { fanOver2 += 1 }
            if verbose && (st.minAngle < 30 || st.maxEdgeRatio > 4 || edges == [7, 2, 1, 2]) {
                print(String(format: "sphere[%3d] sides=%d edges=%@ ask4=%d q=%d minA=%.1f meanA=%.1f maxA=%.1f maxR=%.2f fan=%d poles=%d",
                             trial, sides, "\(edges)", askFour ? 1 : 0, st.quadCount, st.minAngle, st.meanMinAngle, st.maxAngle, st.maxEdgeRatio, st.maxBoundaryFan, st.innerPoles))
            }
            if edges == [7, 2, 1, 2] {
                XCTAssertGreaterThanOrEqual(st.minAngle, PatchQuality.targetMinAngle, "sphere [7,2,1,2] trial \(trial) minAngle")
                XCTAssertLessThanOrEqual(st.maxEdgeRatio, PatchQuality.targetMaxEdgeRatio, "sphere [7,2,1,2] trial \(trial) maxEdgeRatio")
                XCTAssertLessThanOrEqual(st.maxBoundaryFan, PatchQuality.targetMaxBoundaryFan, "sphere [7,2,1,2] trial \(trial) maxFan")
                if let picDir {
                    try renderPatch(filled, name: "sphere-7-2-1-2-t\(trial)", yaw: 0, pitch: 0, to: picDir)
                }
            }
            let report = filled.retopologyReport(on: surface)
            var problems: [String] = []
            if !report.allQuads { problems.append("not all quads \(report.notQuads.prefix(4))") }
            if (report.flippedCount ?? 0) > 0 { problems.append("\(report.flippedCount!) flipped") }
            let added = filled.positions.filter { !borderKeys.contains(PositionKey($0)) }
            let worst = added.map { length(surface.nearest($0).position - $0) }.max() ?? 0
            if worst > 1e-4 { problems.append("new vertex off surface by \(worst)") }
            if report.openEdges != border.retopologyReport().openEdges / 2 { problems.append("open edges \(report.openEdges)") }
            if let m = manifoldProblem(filled) { problems.append(m) }
            if !(0..<filled.faceCount).allSatisfy({ dot(filled.faceNormal($0), filled.faceCenter($0)) > 0 }) { problems.append("face points into ball") }
            if askFour && sides == 4 && edges[0] == edges[2] && edges[1] == edges[3] {
                let innerPoles = report.poles.filter { !borderKeys.contains(PositionKey($0.position)) }
                if !innerPoles.isEmpty { problems.append("even 4-sided grid added inner pole(s): \(innerPoles.count)") }
            }
            if !problems.isEmpty { bad.append("trial \(trial) sides \(sides) edges \(edges)\(ask): \(problems.joined(separator: "; "))") }
        }
        let meanA = sumA / Double(totalQuads), meanR = sumR / Double(totalQuads)
        if verbose {
            print(String(format: "SPHERE-SUMMARY fills=%d quads=%d worstMinA=%.2f meanMinA=%.2f fillMeanWorstA=%.2f worstR=%.2f meanR=%.2f fillMeanWorstR=%.2f maxFan=%d under30=%d over4=%d fanOver2=%d",
                         built, totalQuads, worstA, meanA, sumFillWorstA / Double(built), worstR, meanR, sumFillWorstR / Double(built), maxFan, under30, over4, fanOver2))
        }
        XCTAssertEqual(built, 160, "every random border on the sphere must still build")
        XCTAssertTrue(bad.isEmpty, bad.prefix(12).joined(separator: "\n"))
        XCTAssertEqual(fanOver2, 0, "no fill may fan more than 2 quads into a boundary vertex")
        XCTAssertGreaterThanOrEqual(worstA, 14.0, "sphere worst min corner angle")
        XCTAssertGreaterThanOrEqual(meanA, 62.0, "sphere mean min corner angle")
        XCTAssertLessThanOrEqual(worstR, 7.0, "sphere worst edge-length ratio")
        XCTAssertLessThanOrEqual(meanR, 2.1, "sphere mean edge-length ratio")
        XCTAssertLessThanOrEqual(under30, 32, "sphere fills under 30 deg")
        XCTAssertLessThanOrEqual(over4, 28, "sphere fills over 4:1 ratio")
    }

    func testConcaveBordersOnTheFloorFillCleanlyWithoutFolds() throws {
        let target = try floor()
        let given = inputs(target)
        let surface = try RetopologySurface(target)
        let shapes: [(String, [V2])] = [
            ("L", [V2(-1, -1), V2(1, -1), V2(1, 0), V2(0, 0), V2(0, 1), V2(-1, 1)]),
            ("arrow", [V2(-1, -1), V2(0, -0.4), V2(1, -1), V2(0, 1)]),
            ("star", (0..<10).map { k in let a = Float(k) * .pi / 5; return V2(cosf(a), sinf(a)) * (k % 2 == 0 ? 1 : 0.55) }),
            ("thin", [V2(-1.5, -0.1), V2(1.5, -0.1), V2(1.5, 0.1), V2(-1.5, 0.1)]),
        ]
        var rng = Rand(state: 5)
        var built = 0, refused = 0, bad: [String] = []
        var totalQuads = 0, worstA = 180.0, sumA = 0.0, worstR = 1.0, sumR = 0.0
        var sumFillWorstA = 0.0, sumFillWorstR = 0.0, maxFan = 0
        var under30 = 0, over4 = 0, fanOver2 = 0
        let picDir = ProcessInfo.processInfo.environment["MERIDIAN_RETOPO_PATCH_PICTURES"]
        let verbose = picDir != nil || ProcessInfo.processInfo.environment["MERIDIAN_RETOPO_VERBOSE"] != nil
        var lWorstA = 180.0, lWorstR = 1.0
        for (name, corners) in shapes {
            for idx in 0..<6 {
                var edges = corners.map { _ in rng.int(1...4) }
                if edges.reduce(0, +) % 2 == 1 { edges[0] += 1 }
                let (ring, centre) = try floorRing(corners: corners, edges: edges)
                guard (0..<ring.faceCount).allSatisfy({ ring.faceNormal($0).y > 0 }) else { continue }
                do {
                    let filled = try ring.applying(edit(#"{"kind":"fillPatch","point":[\#(centre.x),0,\#(centre.z)]}"#), inputs: given)
                    built += 1
                    let st = measureNewQuads(filled, before: ring, surface: surface)
                    totalQuads += st.quadCount
                    worstA = min(worstA, st.minAngle); sumA += st.meanMinAngle * Double(st.quadCount)
                    worstR = max(worstR, st.maxEdgeRatio); sumR += st.meanEdgeRatio * Double(st.quadCount)
                    sumFillWorstA += st.minAngle; sumFillWorstR += st.maxEdgeRatio
                    maxFan = max(maxFan, st.maxBoundaryFan)
                    if st.minAngle < 30 { under30 += 1 }
                    if st.maxEdgeRatio > 4 { over4 += 1 }
                    if st.maxBoundaryFan > 2 { fanOver2 += 1 }
                    if name == "L" {
                        lWorstA = min(lWorstA, st.minAngle)
                        lWorstR = max(lWorstR, st.maxEdgeRatio)
                    }
                    if verbose {
                        print(String(format: "concave[%@-%d] edges=%@ q=%d minA=%.1f meanA=%.1f maxA=%.1f maxR=%.2f fan=%d poles=%d",
                                     name, idx, "\(edges)", st.quadCount, st.minAngle, st.meanMinAngle, st.maxAngle, st.maxEdgeRatio, st.maxBoundaryFan, st.innerPoles))
                    }
                    if let picDir {
                        let tag = edges.map(String.init).joined(separator: "-")
                        try renderPatch(filled, name: "concave-\(name.lowercased())-\(idx)-\(tag)", yaw: 0, pitch: -.pi / 2, to: picDir)
                    }
                    let r = filled.retopologyReport(on: surface)
                    let flipped = (0..<filled.faceCount).filter { filled.faceNormal($0).y <= 0 }.count
                    if !r.allQuads || flipped > 0 || (r.flippedCount ?? 0) > 0 || manifoldProblem(filled) != nil {
                        bad.append("\(name) \(edges): quads=\(r.allQuads) flipped=\(flipped) manifold=\(manifoldProblem(filled) ?? "ok")")
                    }
                    // Every new vertex stays on the floor.
                    let off = filled.positions.map { abs($0.y) }.max() ?? 0
                    if off > 1e-6 { bad.append("\(name) \(edges): off floor by \(off)") }
                } catch {
                    refused += 1
                    let text = "\(error)"
                    XCTAssertTrue(text.contains("points") && text.contains("strip"), "unclear refusal: \(text)")
                }
            }
        }
        let meanA = sumA / Double(totalQuads), meanR = sumR / Double(totalQuads)
        if verbose {
            print(String(format: "CONCAVE-SUMMARY fills=%d quads=%d worstMinA=%.2f meanMinA=%.2f fillMeanWorstA=%.2f worstR=%.2f meanR=%.2f fillMeanWorstR=%.2f maxFan=%d under30=%d over4=%d fanOver2=%d",
                         built, totalQuads, worstA, meanA, sumFillWorstA / Double(built), worstR, meanR, sumFillWorstR / Double(built), maxFan, under30, over4, fanOver2))
        }
        XCTAssertTrue(bad.isEmpty, bad.joined(separator: "\n"))
        XCTAssertEqual(built, 24, "all 24 concave borders must build fold-free")
        XCTAssertEqual(refused, 0)
        XCTAssertEqual(fanOver2, 0, "no concave fill may fan more than 2 quads into a boundary vertex")
        XCTAssertGreaterThanOrEqual(worstA, 6.0, "concave worst min corner angle")
        XCTAssertGreaterThanOrEqual(meanA, 50.0, "concave mean min corner angle")
        XCTAssertLessThanOrEqual(worstR, 16.0, "concave worst edge-length ratio")
        XCTAssertLessThanOrEqual(meanR, 3.0, "concave mean edge-length ratio")
        // L-1 [1, 4, 4, 3, 2, 4] has an 8:1 adjacent boundary edge ratio; pillowing pulls ratio under 4:1 at ~23 deg.
        XCTAssertGreaterThanOrEqual(lWorstA, 22.0, "L-hole worst min corner angle")
        XCTAssertLessThanOrEqual(lWorstR, 5.2, "L-hole worst edge-length ratio")
    }

    func testRandomMirroredStacksStayOnTheBallSymmetricAndUnflipped() throws {
        let target = try ball()
        var rng = Rand(state: 123)
        var applied = 0, bad: [String] = []
        for run in 0..<24 {
            let offset: Float = run % 3 == 0 ? rng.float(0.001, 0.03) : 0
            let settings = RetopologyTarget(target: "Target", offset: offset == 0 ? nil : offset, symmetry: "x")
            let given = inputs(target, settings)
            let surface = try RetopologySurface(target, settings)
            var cage = empty
            var stack: [PolyEdit] = []
            for step in 0..<10 {
                let json: String
                switch rng.int(0...5) {
                case 0, 1:
                    let cx = rng.float(-0.6, 0.6), cy = rng.float(-0.6, 0.6), s = rng.float(0.05, 0.2)
                    json = #"{"kind":"drawFace","points":[[\#(cx),\#(cy),1],[\#(cx + s),\#(cy),1],[\#(cx + s),\#(cy + s),1],[\#(cx),\#(cy + s),1]]}"#
                case 2:
                    let y = rng.float(-0.6, 0.6), x0 = rng.float(-0.7, 0.2), x1 = x0 + rng.float(0.2, 0.7)
                    json = #"{"kind":"drawStrip","points":[[\#(x0),\#(y),1.1],[\#(x1),\#(y + rng.float(-0.2, 0.2)),1.1]],"amount":\#(rng.float(0.05, 0.2)),"count":\#(rng.int(1...8))}"#
                case 3:
                    json = #"{"kind":"extendLoop","select":{"kind":"boundary"},"amount":\#(rng.float(0.02, 0.15)),"count":\#(rng.int(1...3))}"#
                case 4:
                    json = #"{"kind":"relaxOnSurface","count":\#(rng.int(1...20))}"#
                default:
                    json = #"{"kind":"transform","select":{"kind":"nearest","element":"vertex","point":[\#(rng.float(-0.5, 0.5)),0,1],"count":3},"offset":[\#(rng.float(-0.05, 0.05)),\#(rng.float(-0.05, 0.05)),0]}"#
                }
                let e = try edit(json)
                let before = cage
                do {
                    cage = try cage.applying(e, inputs: given)
                    stack.append(e)
                    applied += 1
                } catch {
                    XCTAssertEqual(cage, before, "failed edit must leave the cage untouched")
                    continue
                }
                let r = cage.retopologyReport(on: surface)
                var problems: [String] = []
                if cage.faceCount > 0 && r.symmetric != true { problems.append("not symmetric") }
                if (r.vertexDistance ?? 0) > 2e-4 { problems.append("vertexDistance \(r.vertexDistance!)") }
                if let m = manifoldProblem(cage) { problems.append(m) }
                if (r.flippedCount ?? 0) > 0 { problems.append("\(r.flippedCount!) flipped") }
                if !problems.isEmpty { bad.append("run \(run) step \(step) \(e.kind): \(problems.joined(separator: "; "))") }
            }
            let again = try empty.applying(stack, inputs: inputs(target, settings))
            XCTAssertEqual(again.positions.map(PositionKey.init), cage.positions.map(PositionKey.init), "run \(run) positions deterministic")
            XCTAssertEqual(again.corners, cage.corners, "run \(run) topology deterministic")
        }
        XCTAssertTrue(bad.isEmpty, bad.prefix(12).joined(separator: "\n"))
        XCTAssertGreaterThan(applied, 150)
    }

    // MARK: Targeted refusals, edge cases and determinism

    func testFillPatchRefusesImpossibleChosenCornersWithGuidance() throws {
        let given = inputs(try floor())
        // 6-edge L with explicit corners [0, 1, 3, 4] forces a 1x2 grid whose diagonal cuts across the reflex corner.
        let corners = [V2(-1, -1), V2(1, -1), V2(1, 0), V2(0, 0), V2(0, 1), V2(-1, 1)]
        let (ring, centre) = try floorRing(corners: corners, edges: [1, 1, 1, 1, 1, 1])
        let req = #"{"kind":"fillPatch","point":[\#(centre.x),0,\#(centre.z)],"points":[[-1,0,-1],[1,0,-1],[0,0,0],[0,0,1]]}"#
        XCTAssertThrowsError(try ring.applying(edit(req), inputs: given)) { error in
            let msg = "\(error)"
            XCTAssertTrue(msg.contains("points"), msg)
            XCTAssertTrue(msg.contains("strip"), msg)
            XCTAssertTrue(msg.contains("sides"), msg)
        }
        // Without explicit corners, fillPatch shifts to corners [1, 2, 4, 5] (or a clean pattern) and builds fold-free.
        let auto = try ring.applying(edit(#"{"kind":"fillPatch","point":[\#(centre.x),0,\#(centre.z)]}"#), inputs: given)
        XCTAssertEqual(auto.retopologyReport(on: try given.retopologySurface()).flippedCount, 0)
        XCTAssertNil(manifoldProblem(auto))
    }

    func testFillPatchHandlesDartQuadScalesAndDeterminism() throws {
        // 4-edge arrowhead is a valid single concave dart quad (0 flipped, simple along diagonal 1-3).
        let arrow = [V2(-1, -1), V2(0, -0.4), V2(1, -1), V2(0, 1)]
        let fl = try floor()
        let (arrowRing, ac) = try floorRing(corners: arrow, edges: [1, 1, 1, 1])
        let arrowFilled = try arrowRing.applying(edit(#"{"kind":"fillPatch","point":[\#(ac.x),0,\#(ac.z)]}"#), inputs: inputs(fl))
        XCTAssertEqual(arrowFilled.faceCount, arrowRing.faceCount + 1)
        XCTAssertEqual(arrowFilled.retopologyReport(on: try RetopologySurface(fl)).flippedCount, 0)

        // Very small and very large concave L holes both fill cleanly and produce identical bytes on repeat.
        let lCorners = [V2(-1, -1), V2(1, -1), V2(1, 0), V2(0, 0), V2(0, 1), V2(-1, 1)]
        for scale: Float in [1e-3, 1, 1e3] {
            let target = try floor(scale: scale)
            let given = inputs(target)
            let (ring, c) = try floorRing(corners: lCorners, edges: [3, 1, 4, 2, 4, 2], scale: scale)
            let op = try edit(#"{"kind":"fillPatch","point":[\#(c.x),0,\#(c.z)]}"#)
            let first = try ring.applying(op, inputs: given)
            if scale == 1, let picDir = ProcessInfo.processInfo.environment["MERIDIAN_RETOPO_PATCH_PICTURES"] {
                let st = measureNewQuads(first, before: ring, surface: try RetopologySurface(target))
                print(String(format: "L-ref[3,1,4,2,4,2] q=%d minA=%.1f meanA=%.1f maxA=%.1f maxR=%.2f fan=%d poles=%d",
                             st.quadCount, st.minAngle, st.meanMinAngle, st.maxAngle, st.maxEdgeRatio, st.maxBoundaryFan, st.innerPoles))
                try renderPatch(first, name: "l-3-1-4-2-4-2", yaw: 0, pitch: -.pi / 2, to: picDir)
            }
            let second = try ring.applying(op, inputs: given)
            XCTAssertEqual(first.retopologyReport(on: try RetopologySurface(target)).flippedCount, 0, "scale \(scale)")
            XCTAssertEqual(first.positions.map(PositionKey.init), second.positions.map(PositionKey.init), "scale \(scale)")
            XCTAssertEqual(first.corners, second.corners, "scale \(scale)")
        }
    }

    func testExtendLoopStopsShortOrRefusesWhenRowsWouldCrossOrFold() throws {
        let target = try floor()
        let given = inputs(target)
        let surface = try RetopologySurface(target)

        // A small square hole [-0.2, 0.2]^2; extending inward by 0.5 (more than half-width) stops short without flipping.
        let (hole, _) = try floorRing(corners: [V2(-0.2, -0.2), V2(0.2, -0.2), V2(0.2, 0.2), V2(-0.2, 0.2)], edges: [1, 1, 1, 1])
        let inner = try edit(#"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-0.21,-1,-0.21],"high":[0.21,1,0.21]},"amount":0.5,"count":3,"limit":0.000001}"#)
        do {
            let grown = try hole.applying(inner, inputs: given)
            let r = grown.retopologyReport(on: surface)
            XCTAssertEqual(r.flippedCount, 0)
            XCTAssertNil(manifoldProblem(grown))
            XCTAssertTrue((0..<grown.faceCount).allSatisfy { grown.faceNormal($0).y > 0.99 })
        } catch {
            XCTAssertTrue("\(error)".contains("edge"), "\(error)")
        }

        // Two opposite edges across a narrow 0.2 m gap extending by 0.5 m toward each other.
        var pair = try empty.applying(edit(#"{"kind":"drawFace","points":[[-1,0,-0.5],[-0.1,0,-0.5],[-0.1,0,0.5],[-1,0,0.5]]}"#), inputs: given)
        pair = try pair.applying(edit(#"{"kind":"drawFace","points":[[0.1,0,-0.5],[1,0,-0.5],[1,0,0.5],[0.1,0,0.5]]}"#), inputs: given)
        let collide = try edit(#"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-0.12,-1,-0.6],"high":[0.12,1,0.6]},"amount":0.5,"limit":0.000001}"#)
        do {
            let grown = try pair.applying(collide, inputs: given)
            XCTAssertEqual(grown.retopologyReport(on: surface).flippedCount, 0)
            XCTAssertNil(manifoldProblem(grown))
        } catch {
            XCTAssertTrue("\(error)".contains("edge"), "\(error)")
        }

        // A nearly touching wall directly facing the selected edge cannot even advance 1% without crossing, so it refuses naming the edge.
        let closePair = try PolyMesh(
            positions: [
                V3(-1, 0, -1), V3(0, 0, -1), V3(0, 0, 1), V3(-1, 0, 1),
                V3(1e-4, 0, -1.5), V3(1, 0, -1.5), V3(1, 0, 1.5), V3(1e-4, 0, 1.5),
            ],
            faces: [[0, 3, 2, 1], [4, 7, 6, 5]]
        )
        let blocked = try edit(#"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-0.01,-1,-1.1],"high":[0.00005,1,1.1]},"amount":10.0,"limit":0.000001}"#)
        XCTAssertThrowsError(try closePair.applying(blocked, inputs: given)) { error in
            XCTAssertTrue("\(error)".contains("edge"), "expected edge number in refusal: \(error)")
        }
    }

    func testDrawFaceAndDrawStripRefuseFoldsAndBowties() throws {
        let given = inputs(try floor())
        // Bowtie quad.
        XCTAssertThrowsError(try empty.applying(edit(#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[0,0,1],[1,0,1]]}"#), inputs: given)) {
            XCTAssertTrue("\($0)".contains("fold"), "\($0)")
        }
        // Collinear degenerate quad.
        XCTAssertThrowsError(try empty.applying(edit(#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[2,0,0],[3,0,0]]}"#), inputs: given))
        // Face folded straight back over an existing shared edge.
        let quad = try empty.applying(edit(#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[1,0,1],[0,0,1]]}"#), inputs: given)
        XCTAssertThrowsError(try quad.applying(edit(#"{"kind":"drawFace","points":[[1,0,0],[1,0,1],[0.2,0,0.8],[0.2,0,0.2]]}"#), inputs: given)) {
            XCTAssertTrue("\($0)".contains("fold"), "\($0)")
        }
        // Without a target, a 90-degree wall sharing an edge is still allowed.
        let wall = try quad.applying(edit(#"{"kind":"drawFace","points":[[1,0,0],[1,0,1],[1,1,1],[1,1,0]]}"#))
        XCTAssertEqual(wall.faceCount, 2)
        // Sharp U-turn strip wider than its turn radius folds back over itself and is refused.
        let hairpin = try edit(#"{"kind":"drawStrip","points":[[0,0,0],[1,0,0],[1,0,0.02],[0,0,0.02]],"amount":0.6,"count":6}"#)
        XCTAssertThrowsError(try empty.applying(hairpin, inputs: given)) {
            XCTAssertTrue("\($0)".contains("fold"), "\($0)")
        }
        // Strip sharing one open edge and extending back over the existing quad is refused.
        let backStrip = try edit(#"{"kind":"drawStrip","points":[[0.7,0,0],[0.7,0,1]],"amount":0.6,"count":1}"#)
        XCTAssertThrowsError(try quad.applying(backStrip, inputs: given)) {
            XCTAssertTrue("\($0)".contains("fold"), "\($0)")
        }
    }

    func testFillPatchClosesSymmetricHoleAcrossMirrorPlane() throws {
        let target = try ball()
        let settings = RetopologyTarget(target: "Target", symmetry: "x")
        let given = inputs(target, settings)
        let surface = try RetopologySurface(target, settings)
        // A 22-edge symmetric oval hole centered on x = 0 (like the mouth in Docs/Remeshing.md).
        let n = 22
        let corners = (0..<n).map { k -> V2 in
            let a = Float(k) * 2 * .pi / Float(n)
            return V2(sinf(a) * 0.3, cosf(a) * 0.15)
        }
        let ring = try ballRing(corners: corners, edges: [Int](repeating: 1, count: n), scale: 1).settledStart(given)
        let filled = try ring.applying(edit(#"{"kind":"fillPatch","point":[0,0,1],"count":4}"#), inputs: given)
        let report = filled.retopologyReport(on: surface)
        XCTAssertEqual(report.openEdges, n, "symmetric hole must close completely with no seam gap on x = 0")
        XCTAssertEqual(report.flippedCount, 0)
        XCTAssertEqual(report.symmetric, true)
        XCTAssertNil(manifoldProblem(filled))
    }

    func testRelaxOnSurfaceDoesNotFlipAConcavePatch() throws {
        let target = try floor()
        let given = inputs(target)
        let lCorners = [V2(-1, -1), V2(1, -1), V2(1, 0), V2(0, 0), V2(0, 1), V2(-1, 1)]
        let (ring, c) = try floorRing(corners: lCorners, edges: [3, 1, 4, 2, 4, 2])
        let filled = try ring.applying(edit(#"{"kind":"fillPatch","point":[\#(c.x),0,\#(c.z)]}"#), inputs: given)
        let relaxed = try filled.applying(edit(#"{"kind":"relaxOnSurface","count":40,"amount":0.8}"#), inputs: given)
        XCTAssertEqual(relaxed.retopologyReport(on: try RetopologySurface(target)).flippedCount, 0)
    }

    func testPatchQualityMetricStepDownsAndConcaveSplits() throws {
        // Empty input produces zero quads cleanly without division by zero.
        let emptyQ = evaluatePatchQuality3D(faces: [], positions: [], isBorder: { _ in false }, surface: nil)
        XCTAssertEqual(emptyQ.quadCount, 0)

        // Verify strict weak ordering of PatchQuality.isBetter across a diverse set of scores.
        let samples = [
            PatchQuality(minAngle: 45, meanMinAngle: 60, maxAngle: 130, maxEdgeRatio: 2.0, meanEdgeRatio: 1.5, maxBoundaryFan: 2, innerPoles: 0, poleDefect: 0, quadCount: 9, freeConvex: true, cornerCost: 0),
            PatchQuality(minAngle: 45.2, meanMinAngle: 60.1, maxAngle: 130, maxEdgeRatio: 2.01, meanEdgeRatio: 1.5, maxBoundaryFan: 2, innerPoles: 2, poleDefect: 2, quadCount: 11, freeConvex: true, cornerCost: 0),
            PatchQuality(minAngle: 20.0, meanMinAngle: 40, maxAngle: 170, maxEdgeRatio: 3.5, meanEdgeRatio: 2.0, maxBoundaryFan: 2, innerPoles: 1, poleDefect: 1, quadCount: 8, freeConvex: true, cornerCost: 1),
            PatchQuality(minAngle: 20.2, meanMinAngle: 40, maxAngle: 170, maxEdgeRatio: 3.5, meanEdgeRatio: 2.0, maxBoundaryFan: 2, innerPoles: 1, poleDefect: 1, quadCount: 8, freeConvex: true, cornerCost: 0),
            PatchQuality(minAngle: 20.4, meanMinAngle: 40, maxAngle: 170, maxEdgeRatio: 3.5, meanEdgeRatio: 2.0, maxBoundaryFan: 2, innerPoles: 2, poleDefect: 2, quadCount: 8, freeConvex: true, cornerCost: 2),
            PatchQuality(minAngle: 50, meanMinAngle: 70, maxAngle: 120, maxEdgeRatio: 1.5, meanEdgeRatio: 1.2, maxBoundaryFan: 3, innerPoles: 0, poleDefect: 0, quadCount: 6, freeConvex: true, cornerCost: 0),
            PatchQuality(minAngle: 0.5, meanMinAngle: 45, maxAngle: 277, maxEdgeRatio: 14.0, meanEdgeRatio: 4.0, maxBoundaryFan: 2, innerPoles: 1, poleDefect: 1, quadCount: 16, freeConvex: true, cornerCost: 0),
            PatchQuality(minAngle: 28.0, meanMinAngle: 54, maxAngle: 150, maxEdgeRatio: 21.0, meanEdgeRatio: 4.0, maxBoundaryFan: 3, innerPoles: 3, poleDefect: 3, quadCount: 22, freeConvex: true, cornerCost: 0, reflexFanOnly: true),
            PatchQuality(minAngle: 12.0, meanMinAngle: 40, maxAngle: 160, maxEdgeRatio: 10.0, meanEdgeRatio: 3.0, maxBoundaryFan: 3, innerPoles: 2, poleDefect: 2, quadCount: 18, freeConvex: true, cornerCost: 0, reflexFanOnly: true),
        ]
        XCTAssertTrue(samples[7].isBetter(than: samples[6]), "reflex-only fan 3 (>= 15 deg) beats pinched fan <= 2 (< 10 deg)")
        XCTAssertTrue(samples[2].isBetter(than: samples[7]), "fan <= 2 (>= 10 deg) still beats reflex-only fan 3")
        XCTAssertTrue(samples[6].isBetter(than: samples[5]), "non-reflex fan 3 never beats fan <= 2")
        XCTAssertTrue(samples[6].isBetter(than: samples[8]), "reflex-only fan 3 under 15 deg never beats fan <= 2")
        for a in samples {
            XCTAssertFalse(a.isBetter(than: a), "irreflexivity")
            for b in samples where a.isBetter(than: b) {
                XCTAssertFalse(b.isBetter(than: a), "asymmetry")
                for c in samples where b.isBetter(than: c) {
                    XCTAssertTrue(a.isBetter(than: c), "transitivity")
                }
            }
        }

        let fl = try floor()
        let given = inputs(fl)
        let surface = try RetopologySurface(fl)
        let square = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)]

        // Equal opposite sides stay pole-free regular grids with exact p*q face counts.
        for (p, q) in [(3, 3), (2, 4), (4, 2)] {
            let (ring, c) = try floorRing(corners: square, edges: [p, q, p, q])
            let filled = try ring.applying(edit(#"{"kind":"fillPatch","point":[\#(c.x),0,\#(c.z)],"count":4}"#), inputs: given)
            XCTAssertEqual(filled.faceCount - ring.faceCount, p * q)
            let st = measureNewQuads(filled, before: ring, surface: surface)
            XCTAssertEqual(st.innerPoles, 0)
            XCTAssertGreaterThan(st.minAngle, 89.0)
        }

        // Uneven 4-sided borders step down cleanly through interior poles with fan <= 2 and determinism.
        for edges in [[5, 2, 1, 2], [4, 2, 2, 2], [5, 2, 3, 2], [5, 3, 2, 2], [7, 2, 1, 2], [6, 3, 2, 3]] {
            let (ring, c) = try floorRing(corners: square, edges: edges)
            for ask in ["", #","count":4"#] {
                let op = try edit(#"{"kind":"fillPatch","point":[\#(c.x),0,\#(c.z)]\#(ask)}"#)
                let filled = try ring.applying(op, inputs: given)
                let repeatFilled = try ring.applying(op, inputs: given)
                XCTAssertEqual(filled.positions.map(PositionKey.init), repeatFilled.positions.map(PositionKey.init), "\(edges)\(ask)")
                XCTAssertEqual(filled.corners, repeatFilled.corners, "\(edges)\(ask)")
                XCTAssertNil(manifoldProblem(filled), "\(edges)\(ask)")
                XCTAssertEqual(filled.retopologyReport(on: surface).flippedCount, 0, "\(edges)\(ask)")
                let st = measureNewQuads(filled, before: ring, surface: surface)
                XCTAssertLessThanOrEqual(st.maxBoundaryFan, 2, "\(edges)\(ask)")
                XCTAssertGreaterThanOrEqual(st.minAngle, 25.0, "\(edges)\(ask) minAngle=\(st.minAngle)")
            }
        }

        // Reference L-hole turns around the reflex corner with >= 30 deg, <= 4:1, and fan <= 2.
        let lCorners = [V2(-1, -1), V2(1, -1), V2(1, 0), V2(0, 0), V2(0, 1), V2(-1, 1)]
        let (lRing, lc) = try floorRing(corners: lCorners, edges: [3, 1, 4, 2, 4, 2])
        let lFilled = try lRing.applying(edit(#"{"kind":"fillPatch","point":[\#(lc.x),0,\#(lc.z)]}"#), inputs: given)
        let lStats = measureNewQuads(lFilled, before: lRing, surface: surface)
        XCTAssertGreaterThanOrEqual(lStats.minAngle, 30.0)
        XCTAssertLessThanOrEqual(lStats.maxEdgeRatio, 4.0)
        XCTAssertLessThanOrEqual(lStats.maxBoundaryFan, 2)
        XCTAssertNil(manifoldProblem(lFilled))

        // Multi-shell mesh with two open rings: filling near one leaves the other shell open.
        let (r1, c1) = try floorRing(corners: square.map { $0 * 0.4 + V2(-1.2, 0) }, edges: [2, 2, 2, 2], margin: 0.1)
        let (r2, _) = try floorRing(corners: square.map { $0 * 0.4 + V2(1.2, 0) }, edges: [2, 2, 2, 2], margin: 0.1)
        let combined = PolyMesh.gathering([r1, r2])
        let oneFilled = try combined.applying(edit(#"{"kind":"fillPatch","point":[\#(c1.x),0,\#(c1.z)]}"#), inputs: given)
        XCTAssertEqual(oneFilled.faceCount, combined.faceCount + 4)
        XCTAssertEqual(oneFilled.boundaryLoops().count, 3)
        XCTAssertNil(manifoldProblem(oneFilled))
    }
}
