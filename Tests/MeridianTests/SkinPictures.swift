import Foundation
import XCTest
@testable import Meridian

/// Extra graphs and diagnostics for the skin mesher: before/after pictures,
/// crease angles, wall ratios, and stage timings.
/// - Pictures: `SKIN_PICTURES=/tmp/skin-before swift test -c release --filter SkinDiagnostics/testRenderPictures`
/// - Timings:  `SKIN_TIMINGS=1 swift test -c release --filter SkinDiagnostics/testTimings`
final class SkinDiagnostics: XCTestCase {
    static func spider() -> SkinGraph { SkinSamples.spider() }
    static func chair() -> SkinGraph { SkinSamples.chair() }

    static func elbow(_ degrees: Double) -> SkinGraph {
        let a = Float(degrees * .pi / 180)
        return SkinGraph(points: [V3(0, -1, 0), .zero, V3(sin(a), -cos(a), 0)], radii: [0.1, 0.1, 0.1], links: [[0, 1], [1, 2]])
    }

    static func binaryTree(levels: Int = 9) -> SkinGraph {
        var points = [V3(0, 0, 0), V3(0, 1, 0)], radii: [Float] = [0.12, 0.1], links = [[0, 1]]
        var tips = [(1, V3(0, 1, 0), Float(1))]
        for level in 0..<levels {
            var next: [(Int, V3, Float)] = []
            for (k, (tip, up, size)) in tips.enumerated() {
                let side = level % 2 == 0 ? V3(1, 0, 0) : V3(0, 0, 1), turn = Float(k % 3) * 0.1
                for sign: Float in [-1, 1] {
                    let direction = normalized(up + side * (0.8 * sign) + V3(turn, 0, -turn)), length = size * 0.7
                    points.append(points[tip] + direction * length)
                    radii.append(radii[tip] * 0.72)
                    links.append([tip, points.count - 1])
                    next.append((points.count - 1, direction, length))
                }
            }
            tips = next
        }
        return SkinGraph(points: points, radii: radii, links: links)
    }

    struct CreaseEdge {
        var angle: Double
        var midpoint: V3
        var nearestPoint: Int
    }

    /// Dihedral angles (degrees) between adjacent faces of `mesh`, excluding edges near flat ends.
    static func creases(_ graph: SkinGraph, _ mesh: PolyMesh) -> [CreaseEdge] {
        let normals = (0..<mesh.faceCount).map { mesh.faceNormal($0) }
        let flats = graph.flatEnds ?? []
        var out: [CreaseEdge] = []
        out.reserveCapacity(mesh.edgeCount)
        for e in 0..<mesh.edgeCount {
            let ef = mesh.edgeFaces(e)
            guard ef.count == 2 else { continue }
            let (a, b) = mesh.edgeVertices(e)
            let mid = (mesh.positions[a] + mesh.positions[b]) * 0.5
            if flats.contains(where: { length(mid - graph.points[$0]) <= graph.radii[$0] * 1.25 }) { continue }
            let d = max(-1.0, min(1.0, Double(dot(normals[ef[0]], normals[ef[1]]))))
            let angle = acos(d) * 180.0 / .pi
            var best = 0, bestD = Float.infinity
            for (i, p) in graph.points.enumerated() {
                let dist = length(mid - p) / graph.radii[i]
                if dist < bestD { bestD = dist; best = i }
            }
            out.append(CreaseEdge(angle: angle, midpoint: mid, nearestPoint: best))
        }
        return out
    }

    static func maxCrease(in edges: [CreaseEdge], near point: Int? = nil, within radius: Float? = nil, graph: SkinGraph) -> CreaseEdge? {
        let filtered = edges.filter { e in
            if let point, let radius { return length(e.midpoint - graph.points[point]) <= radius }
            if let point { return e.nearestPoint == point }
            return true
        }
        return filtered.max { $0.angle < $1.angle }
    }

    private func reportGraph(_ name: String, _ graph: SkinGraph) throws {
        do {
            let cage = try graph.polygons()
            let smooth = try cage.subdivided(levels: 2)
            let smooth3 = try smooth.subdivided(levels: 1)
            let wCage = SkinWallTests.walls(graph, cage)
            let w = SkinWallTests.walls(graph, smooth)
            let bulge = SkinWallTests.bulge(graph, smooth)
            let minIdx = w.indices.min { w[$0] < w[$1] }!
            let maxIdx = w.indices.max { w[$0] < w[$1] }!
            let c2 = Self.creases(graph, smooth)
            let c3 = Self.creases(graph, smooth3)
            let top2 = c2.sorted { $0.angle > $1.angle }.prefix(5)
            let top3 = c3.sorted { $0.angle > $1.angle }.prefix(5)
            let nonQuads = (0..<cage.faceCount).filter { cage.face($0).count != 4 }.count
            let pad = name.padding(toLength: 14, withPad: " ", startingAt: 0)
            print("DIAG \(pad) pts=\(graph.points.count) quads=\(cage.faceCount) (nonQ=\(nonQuads))"
                  + " cage=\(String(format: "%.3f", wCage.min()!))..\(String(format: "%.3f", wCage.max()!))"
                  + " wall=\(String(format: "%.3f", w[minIdx]))(p\(minIdx))..\(String(format: "%.3f", w[maxIdx]))(p\(maxIdx))"
                  + " bulge=\(String(format: "%.3f", bulge))"
                  + " maxC2=\(String(format: "%.1f", top2.first?.angle ?? 0))°(p\(top2.first?.nearestPoint ?? -1))"
                  + " maxC3=\(String(format: "%.1f", top3.first?.angle ?? 0))°(p\(top3.first?.nearestPoint ?? -1))")
            let lowPts = w.enumerated().filter { $0.element < 0.88 }.map { "p\($0.offset)=\(String(format: "%.3f", $0.element))" }
            if !lowPts.isEmpty { print("  low walls: \(lowPts.joined(separator: ", "))") }
            print("  top C2: " + top2.map { String(format: "%.1f°@p%d(%.2f,%.2f,%.2f)", $0.angle, $0.nearestPoint, $0.midpoint.x, $0.midpoint.y, $0.midpoint.z) }.joined(separator: " | "))
            print("  top C3: " + top3.map { String(format: "%.1f°@p%d(%.2f,%.2f,%.2f)", $0.angle, $0.nearestPoint, $0.midpoint.x, $0.midpoint.y, $0.midpoint.z) }.joined(separator: " | "))
        } catch {
            print("DIAG \(name) FAILED: \(error)")
        }
    }

    func testMetricsReport() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_DIAG"] == "1", "Set SKIN_DIAG=1")
        let all: [(String, SkinGraph)] = [
            ("figure", SkinGraph.figure),
            ("figureFingers", SkinSamples.figure(fingers: true)),
            ("hand", SkinSamples.hand()),
            ("animal", SkinSamples.animal()),
            ("tree", SkinWallTests.tree()),
            ("spider", Self.spider()),
            ("chair", Self.chair()),
            ("elbow15", Self.elbow(15)),
            ("elbow30", Self.elbow(30)),
            ("elbow45", Self.elbow(45)),
            ("elbow90", Self.elbow(90)),
            ("elbow150", Self.elbow(150)),
        ]
        for (name, g) in all { try reportGraph(name, g) }
        // Specific regions called out in the brief:
        // figure shoulders (around chest p1 (0,1.4,0), upperArms p4/p7 (±0.3,1.5,0))
        // animal hips (around hip p0 (0,1,-0.7))
        // hand palm (around palm p1 (0,0.35,0))
        for (label, g, pt, rad) in [
            ("figure.shoulders", SkinGraph.figure, 1, Float(0.42)),
            ("figure.pelvis", SkinGraph.figure, 0, Float(0.35)),
            ("animal.hips", SkinSamples.animal(), 0, Float(0.48)),
            ("animal.shoulders", SkinSamples.animal(), 2, Float(0.48)),
            ("hand.palm", SkinSamples.hand(), 1, Float(0.32)),
        ] {
            let cage = try g.polygons()
            let s2 = try cage.subdivided(levels: 2)
            let s3 = try s2.subdivided(levels: 1)
            let m2 = Self.maxCrease(in: Self.creases(g, s2), near: pt, within: rad, graph: g)
            let m3 = Self.maxCrease(in: Self.creases(g, s3), near: pt, within: rad, graph: g)
            let c2Near = Self.creases(g, s2).filter { length($0.midpoint - g.points[pt]) <= rad }.map(\.angle).sorted(by: >)
            let p95 = c2Near.isEmpty ? 0 : c2Near[c2Near.count / 20]
            let lpad = label.padding(toLength: 16, withPad: " ", startingAt: 0)
            print("REGION \(lpad) C2max=\(String(format: "%.1f", m2?.angle ?? 0))° (p95=\(String(format: "%.1f", p95))°)"
                  + " C3max=\(String(format: "%.1f", m3?.angle ?? 0))°"
                  + " at (\(String(format: "%.2f", m2?.midpoint.x ?? 0)),\(String(format: "%.2f", m2?.midpoint.y ?? 0)),\(String(format: "%.2f", m2?.midpoint.z ?? 0)))")
        }
        // Check palm thickness/width
        let handSmooth = try SkinSamples.hand().polygons().subdivided(levels: 2)
        let palmSlice = handSmooth.positions.filter { abs($0.y - 0.35) < 0.03 }
        if !palmSlice.isEmpty {
            let wX = palmSlice.map(\.x).max()! - palmSlice.map(\.x).min()!
            let tZ = palmSlice.map(\.z).max()! - palmSlice.map(\.z).min()!
            print(String(format: "PALM slice y=0.35: width(x)=%.3f thick(z)=%.3f", wX, tZ))
        }
    }

    private func now() -> ContinuousClock.Instant { ContinuousClock.now }
    private func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Double {
        let c = from.duration(to: to).components
        return Double(c.seconds) * 1e3 + Double(c.attoseconds) / 1e15
    }

    func testTimings() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_TIMINGS"] == "1", "Set SKIN_TIMINGS=1")
        let cases: [(String, SkinGraph, Int)] = [
            ("figure", SkinGraph.figure, 10),
            ("figureFingers", SkinSamples.figure(fingers: true), 5),
            ("hand", SkinSamples.hand(), 10),
            ("animal", SkinSamples.animal(), 10),
            ("tree", SkinWallTests.tree(), 10),
            ("spider", Self.spider(), 5),
            ("chair", Self.chair(), 10),
            ("elbow90", Self.elbow(90), 20),
            ("elbow150", Self.elbow(150), 20),
            ("binaryTree1024", Self.binaryTree(levels: 9), 3),
        ]
        for (name, graph, reps) in cases {
            // Warmup
            _ = try graph.polygons()
            var times: [Double] = []
            var lastFaces = 0
            for _ in 0..<reps {
                let t0 = now()
                let m = try graph.polygons()
                let t1 = now()
                times.append(ms(t0, t1))
                lastFaces = m.faceCount
            }
            times.sort()
            let med = times[times.count / 2]
            let best = times[0]
            let pad = name.padding(toLength: 16, withPad: " ", startingAt: 0)
            print("TIME \(pad) pts=\(graph.points.count) quads=\(lastFaces)"
                  + " median=\(String(format: "%.2f", med)) ms (min=\(String(format: "%.2f", best)) ms, \(String(format: "%.4f", med / 1000.0)) s)")
            if timedHere {
                if name == "binaryTree1024" {
                    XCTAssertLessThanOrEqual(best, 150.0, "1,024-point binary tree exceeded 0.15 s")
                } else if ["figure", "figureFingers", "hand", "animal", "tree", "elbow90", "elbow150"].contains(name) {
                    XCTAssertLessThanOrEqual(best, 5.0, "\(name) exceeded 0.005 s")
                }
            }
        }
        // Stage profile on binaryTree1024 and figure
        for (name, graph) in [("figure", SkinGraph.figure), ("hand", SkinSamples.hand()), ("binaryTree1024", Self.binaryTree(levels: 9))] {
            let t0 = now()
            let mesher = SkinMesher(graph)
            let t1 = now()
            var jointCount = 0
            for j in 0..<mesher.p.count where mesher.neighbours[j].count >= 3 {
                if let m = mesher.mirror, m.map[j] < j { continue }
                _ = try mesher.joint(j)
                jointCount += 1
            }
            let t2 = now()
            let cage = try mesher.build()
            let t3 = now()
            let sub2 = try cage.subdivided(levels: 2)
            let t4 = now()
            let st = SurfaceTree(sub2)
            let t5 = now()
            for j in 0..<mesher.p.count where mesher.neighbours[j].count >= 3 {
                _ = st.closest(to: V3(mesher.p[j]))
            }
            let t6 = now()
            let pad = name.padding(toLength: 14, withPad: " ", startingAt: 0)
            print("PROFILE \(pad) init=\(String(format: "%.2f", ms(t0, t1)))ms"
                  + " joints(\(jointCount))=\(String(format: "%.2f", ms(t1, t2)))ms"
                  + " build=\(String(format: "%.2f", ms(t2, t3)))ms"
                  + " [1x sub2=\(String(format: "%.2f", ms(t3, t4)))ms"
                  + " tree=\(String(format: "%.2f", ms(t4, t5)))ms"
                  + " closest=\(String(format: "%.2f", ms(t5, t6)))ms]")
        }
    }

    func testRenderPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SKIN_PICTURES"] else {
            throw XCTSkip("Set SKIN_PICTURES to a folder")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["SKIN_PREFIX"] ?? ""
        let graphs: [(String, SkinGraph, [QuadSketch.Look])] = [
            ("figure", SkinGraph.figure, [QuadSketch.Look(0, 0.05), QuadSketch.Look(.pi / 2, 0.05), QuadSketch.Look(0.65, 0.25)]),
            ("hand", SkinSamples.hand(), [QuadSketch.Look(0, 0.05), QuadSketch.Look(.pi / 2, 0.05), QuadSketch.Look(0.65, 0.35)]),
            ("animal", SkinSamples.animal(), [QuadSketch.Look(.pi / 2, 0.05), QuadSketch.Look(0, 0.05), QuadSketch.Look(0.95, 0.25)]),
            ("tree", SkinWallTests.tree(), [QuadSketch.Look(0, 0.1), QuadSketch.Look(.pi / 2, 0.1), QuadSketch.Look(0.7, 0.35)]),
            ("spider", Self.spider(), [QuadSketch.Look(0, 0.15), QuadSketch.Look(.pi / 2, 0.15), QuadSketch.Look(0.65, 0.55)]),
            ("chair", Self.chair(), [QuadSketch.Look(0, 0.1), QuadSketch.Look(.pi / 2, 0.1), QuadSketch.Look(0.65, 0.32)]),
        ]
        let tile = 480
        for (name, graph, looks) in graphs {
            guard let cage = try? graph.polygons(), let smooth = try? cage.subdivided(levels: 2) else {
                print("RENDER \(name) skipped (failed to build)")
                continue
            }
            let cageOut = folder.appendingPathComponent("\(prefix)\(name)-cage.png")
            try QuadSketch.sheet(cage, looks: looks, tile: tile, edges: true).write(to: cageOut)
            let raw = renderSmoothClay(smooth, looks: looks, bounds: cage.bounds, tile: tile)
            let clayOut = folder.appendingPathComponent("\(prefix)\(name)-clay.png")
            try HDRFrame.png(width: 3 * tile, height: tile, rgb: raw, compress: true).write(to: clayOut)
            print("RENDER \(cageOut.path)")
            print("RENDER \(clayOut.path)")
        }
        // Close-ups of figure shoulders, animal hips, hand palm
        var close = QuadSketch(width: 3 * tile, height: tile)
        let figCage = try SkinGraph.figure.polygons(), figSmooth = try figCage.subdivided(levels: 2)
        let aniCage = try SkinSamples.animal().polygons(), aniSmooth = try aniCage.subdivided(levels: 2)
        let hndCage = try SkinSamples.hand().polygons(), hndSmooth = try hndCage.subdivided(levels: 2)
        let closeItems: [(PolyMesh, PolyMesh, QuadSketch.Look)] = [
            (figCage, figSmooth, QuadSketch.Look(0.45, 0.35, target: V3(0, 1.48, 0), span: 0.95)),
            (aniCage, aniSmooth, QuadSketch.Look(2.35, 0.35, target: V3(0, 0.98, -0.7), span: 1.05)),
            (hndCage, hndSmooth, QuadSketch.Look(1.15, 0.15, target: V3(0, 0.42, 0), span: 0.85)),
        ]
        var clayClose = [UInt8](repeating: 247, count: 3 * tile * tile * 3)
        for (i, (c, s, look)) in closeItems.enumerated() {
            close.aim(look, at: c.bounds, x: i * tile, y: 0, width: tile, height: tile)
            close.draw(c, edges: true)
            let panel = renderSmoothClayTile(s, look: look, bounds: c.bounds, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3
                    let dst = (y * 3 * tile + i * tile + x) * 3
                    clayClose[dst] = panel[src]; clayClose[dst + 1] = panel[src + 1]; clayClose[dst + 2] = panel[src + 2]
                }
            }
        }
        let closeCageOut = folder.appendingPathComponent("\(prefix)closeups-cage.png")
        try close.png().write(to: closeCageOut)
        let closeClayOut = folder.appendingPathComponent("\(prefix)closeups-clay.png")
        try HDRFrame.png(width: 3 * tile, height: tile, rgb: clayClose, compress: true).write(to: closeClayOut)
        print("RENDER \(closeCageOut.path)")
        print("RENDER \(closeClayOut.path)")
    }

    private func renderSmoothClayTile(_ mesh: PolyMesh, look: QuadSketch.Look, bounds: (low: V3, high: V3), tile: Int) -> [UInt8] {
        let fine = 2, w = tile * fine, h = tile * fine
        var rgb = [V3](repeating: V3(0.96, 0.96, 0.96), count: w * h)
        var depth = [Float](repeating: -.infinity, count: w * h)
        // Area-weighted vertex normals
        var vnorm = [V3](repeating: .zero, count: mesh.vertexCount)
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            let an = mesh.faceArea(vector: f)
            for v in fv { vnorm[v] += an }
        }
        for v in vnorm.indices { vnorm[v] = normalized(vnorm[v]) }
        let toward = V3(sin(look.yaw) * cos(look.pitch), sin(look.pitch), cos(look.yaw) * cos(look.pitch))
        let right = V3(cos(look.yaw), 0, -sin(look.yaw))
        let up = cross(toward, right)
        let target = look.target ?? (bounds.low + bounds.high) / 2
        let span = look.span ?? length(bounds.high - bounds.low) * 1.02
        let scale = Float(w) / span
        let key = normalized(toward * 0.65 + up * 0.6 + right * 0.45)
        let fill = normalized(toward * 0.3 + up * 0.1 - right * 0.85)
        let clay = V3(0.82, 0.78, 0.74)
        func place(_ p: V3) -> V3 {
            let d = p - target
            return V3(Float(w) * 0.5 + dot(d, right) * scale, Float(h) * 0.5 - dot(d, up) * scale, dot(d, toward))
        }
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            for k in 1..<(fv.count - 1) {
                let i0 = fv[0], i1 = fv[k], i2 = fv[k + 1]
                let p = place(mesh.positions[i0]), q = place(mesh.positions[i1]), r = place(mesh.positions[i2])
                let area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
                guard area != 0 else { continue }
                let x0 = max(0, Int(min(p.x, q.x, r.x).rounded(.down))), x1 = min(w - 1, Int(max(p.x, q.x, r.x).rounded(.up)))
                let y0 = max(0, Int(min(p.y, q.y, r.y).rounded(.down))), y1 = min(h - 1, Int(max(p.y, q.y, r.y).rounded(.up)))
                guard x0 <= x1, y0 <= y1 else { continue }
                let n0 = vnorm[i0], n1 = vnorm[i1], n2 = vnorm[i2]
                for y in y0...y1 {
                    for x in x0...x1 {
                        let sx = Float(x) + 0.5, sy = Float(y) + 0.5
                        let u = ((q.x - sx) * (r.y - sy) - (q.y - sy) * (r.x - sx)) / area
                        let v = ((r.x - sx) * (p.y - sy) - (r.y - sy) * (p.x - sx)) / area
                        let b = 1 - u - v
                        guard u >= 0, v >= 0, b >= 0 else { continue }
                        let z = u * p.z + v * q.z + b * r.z, idx = y * w + x
                        if z > depth[idx] {
                            depth[idx] = z
                            let n = normalized(n0 * u + n1 * v + n2 * b)
                            let diff = max(0, dot(n, key)) * 0.65 + max(0, dot(n, fill)) * 0.20 + 0.15
                            let half = normalized(key + toward)
                            let spec = pow(max(0, dot(n, half)), 24) * 0.14
                            rgb[idx] = clay * diff + V3(spec, spec, spec)
                        }
                    }
                }
            }
        }
        var out = [UInt8](repeating: 0, count: tile * tile * 3)
        for y in 0..<tile {
            for x in 0..<tile {
                var sum = V3.zero
                for dy in 0..<fine { for dx in 0..<fine { sum += rgb[(y * fine + dy) * w + x * fine + dx] } }
                sum /= Float(fine * fine)
                for c in 0..<3 { out[(y * tile + x) * 3 + c] = UInt8(max(0, min(255, (sum[c] * 255).rounded()))) }
            }
        }
        return out
    }

    private func renderSmoothClay(_ mesh: PolyMesh, looks: [QuadSketch.Look], bounds: (low: V3, high: V3), tile: Int) -> [UInt8] {
        var row = [UInt8](repeating: 245, count: looks.count * tile * tile * 3)
        for (i, look) in looks.enumerated() {
            let panel = renderSmoothClayTile(mesh, look: look, bounds: bounds, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3
                    let dst = (y * looks.count * tile + i * tile + x) * 3
                    row[dst] = panel[src]; row[dst + 1] = panel[src + 1]; row[dst + 2] = panel[src + 2]
                }
            }
        }
        return row
    }

}
