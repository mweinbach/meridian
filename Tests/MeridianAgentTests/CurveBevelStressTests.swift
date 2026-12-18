import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

/// Stress checks for straight-skeleton narrowing bevels on random thin outlines
/// and symmetric outlines where many wavefront events coincide at one point.
final class CurveBevelStressTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws {
        session = nil
        try? FileManager.default.removeItem(at: root)
    }

    private struct Rand {
        var s: UInt64
        mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
        mutating func double() -> Double { Double(next() % 1_000_000) / 1_000_000 }
    }

    private func execute(_ line: String) throws -> (ok: Bool, text: String) {
        let reply = try session.execute(Data(line.utf8))
        return (reply.ok, String(decoding: reply.response, as: UTF8.self))
    }

    private typealias Loop = [SIMD2<Double>]

    private static func area(_ loop: Loop) -> Double {
        var s = 0.0
        for i in loop.indices {
            let p = loop[i], q = loop[(i + 1) % loop.count]
            s += p.x * q.y - q.x * p.y
        }
        return s / 2
    }

    private static func inside(_ p: SIMD2<Double>, _ loop: Loop) -> Bool {
        var c = false
        for i in loop.indices {
            let a = loop[i], b = loop[(i + 1) % loop.count]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { c.toggle() }
        }
        return c
    }

    private static func distance(_ p: SIMD2<Double>, _ loop: Loop) -> Double {
        var best = Double.infinity
        for i in loop.indices {
            let a = loop[i], b = loop[(i + 1) % loop.count], d = b - a
            let t = max(0, min(1, ((p - a) * d).sum() / max(1e-30, (d * d).sum())))
            let q = a + d * t
            best = min(best, ((p - q) * (p - q)).sum().squareRoot())
        }
        return best
    }

    private static func rotated(_ loop: Loop, by angle: Double) -> Loop {
        guard angle != 0 else { return loop }
        let c = cos(angle), s = sin(angle)
        return loop.map { SIMD2(c * $0.x - s * $0.y, s * $0.x + c * $0.y) }
    }

    private static func regularPolygon(sides: Int, radius: Double = 0.5, turn: Double = 0) -> Loop {
        (0..<sides).map { k in
            let a = turn + Double(k) * 2 * .pi / Double(sides)
            return SIMD2(radius * cos(a), radius * sin(a))
        }
    }

    private static func regularStar(points: Int, inner: Double, outer: Double = 0.5, turn: Double = 0) -> Loop {
        (0..<(2 * points)).map { k in
            let r = k % 2 == 0 ? outer : inner
            let a = turn + Double(k) * .pi / Double(points)
            return SIMD2(r * cos(a), r * sin(a))
        }
    }

    private static func starInradius(points: Int, inner: Double, outer: Double = 0.5) -> Double {
        let edge = (outer * outer + inner * inner - 2 * outer * inner * cos(.pi / Double(points))).squareRoot()
        return outer * inner * sin(.pi / Double(points)) / edge
    }

    private static func cross(halfWidth: Double, left: Double, right: Double, bottom: Double, top: Double) -> Loop {
        let a = halfWidth
        return [SIMD2(-a, -bottom), SIMD2(a, -bottom), SIMD2(a, -a), SIMD2(right, -a), SIMD2(right, a), SIMD2(a, a),
                SIMD2(a, top), SIMD2(-a, top), SIMD2(-a, a), SIMD2(-left, a), SIMD2(-left, -a), SIMD2(-a, -a)]
    }

    private static func centeredSquareFrame(outerHalf: Double = 0.5, holeHalf: Double, turn: Double = 0) -> [Loop] {
        let outer = [SIMD2(-outerHalf, -outerHalf), SIMD2(outerHalf, -outerHalf),
                     SIMD2(outerHalf, outerHalf), SIMD2(-outerHalf, outerHalf)]
        let hole = [SIMD2(-holeHalf, -holeHalf), SIMD2(-holeHalf, holeHalf),
                    SIMD2(holeHalf, holeHalf), SIMD2(holeHalf, -holeHalf)]
        return [rotated(outer, by: turn), rotated(hole, by: turn)]
    }

    private func star(_ rng: inout Rand) -> [Loop] {
        let n = 3 + rng.int(10), inner = 0.02 + rng.double() * 0.38, turn = rng.double() * 2 * .pi
        return [Self.regularStar(points: n, inner: inner, turn: turn)]
    }

    private func comb(_ rng: inout Rand) -> [Loop] {
        let teeth = 2 + rng.int(7), width = 0.004 + rng.double() * 0.08, gap = 0.01 + rng.double() * 0.06, height = 0.1 + rng.double() * 0.4
        var loop: Loop = [SIMD2(0, 0)]
        var x = 0.0
        let span = Double(teeth) * (width + gap) + gap
        loop.append(SIMD2(span, 0))
        loop.append(SIMD2(span, 0.05))
        x = span - gap
        for _ in 0..<teeth {
            loop.append(SIMD2(x, 0.05))
            loop.append(SIMD2(x, 0.05 + height))
            loop.append(SIMD2(x - width, 0.05 + height))
            loop.append(SIMD2(x - width, 0.05))
            x -= width + gap
        }
        loop.append(SIMD2(0, 0.05))
        return [loop]
    }

    private func frame(_ rng: inout Rand) -> [Loop] {
        let wall = 0.003 + rng.double() * 0.1, shift = (rng.double() * 2 - 1) * 0.05
        let outer: Loop = [SIMD2(-0.3, -0.3), SIMD2(0.3, -0.3), SIMD2(0.3, 0.3), SIMD2(-0.3, 0.3)]
        let h = 0.3 - wall - abs(shift)
        let hole: Loop = [SIMD2(-h + shift, -h), SIMD2(-h + shift, h), SIMD2(h + shift, h), SIMD2(h + shift, -h)]
        return [outer, hole]
    }

    private func blob(_ rng: inout Rand) -> [Loop] {
        let n = 20 + rng.int(41)
        return [(0..<n).map { k in
            let r = 0.1 + rng.double() * 0.4, a = Double(k) * 2 * .pi / Double(n)
            return SIMD2(r * cos(a), r * sin(a))
        }]
    }

    private func request(_ name: String, _ loops: [Loop], depth: Double, width: Double, segments: Int, round: Bool, clamp: Bool? = nil) -> String {
        let splines = loops.map { loop in
            ##"{"kind":"poly","closed":true,"points":[\##(loop.map { "[\($0.x),\($0.y),0]" }.joined(separator: ","))]}"##
        }
        let clampField = clamp.map { ##","clamp":\##($0)"## } ?? ""
        return ##"{"op":"shape","name":"\##(name)","kind":"curve","curve":{"splines":[\##(splines.joined(separator: ","))],"fill":{"depth":\##(depth),"bevel":{"width":\##(width),"segments":\##(segments),"round":\##(round)\##(clampField)}}}}"##
    }

    private struct Check { var volume = 0.0; var problems: [String] = [] }

    private static func check(_ m: PolyMesh, _ loops: [Loop], depth: Double) -> Check {
        var out = Check()
        if m.twins.contains(where: { $0 < 0 }) { out.problems.append("open edges") }
        let outer = loops[0], holes = loops.dropFirst()
        var outside = 0, wrongZ = 0, folded = 0
        for p in m.positions {
            let q = SIMD2(Double(p.x), Double(p.y))
            let tol = 1e-5
            let inOuter = inside(q, outer) || distance(q, outer) < tol
            let inHole = holes.contains { inside(q, $0) && distance(q, $0) > tol }
            if !inOuter || inHole { outside += 1 }
            if abs(Double(p.z)) > depth / 2 + 1e-6 { wrongZ += 1 }
        }
        var volume = 0.0
        for f in 0..<m.faceCount {
            let lo = m.faceStart[f], hi = m.faceStart[f + 1]
            var normal = SIMD3<Double>.zero, centroid = SIMD3<Double>.zero
            for k in lo..<hi {
                let a = SIMD3<Double>(m.positions[m.corners[k]]), b = SIMD3<Double>(m.positions[m.corners[k + 1 == hi ? lo : k + 1]])
                normal += SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
                centroid += a
            }
            centroid /= Double(hi - lo)
            let p0 = SIMD3<Double>(m.positions[m.corners[lo]])
            for k in (lo + 1)..<(hi - 1) {
                let p1 = SIMD3<Double>(m.positions[m.corners[k]]), p2 = SIMD3<Double>(m.positions[m.corners[k + 1]])
                volume += (p0 * SIMD3(p1.y * p2.z - p1.z * p2.y, p1.z * p2.x - p1.x * p2.z, p1.x * p2.y - p1.y * p2.x)).sum() / 6
            }
            let size = (normal * normal).sum().squareRoot()
            guard size > 1e-14 else { continue }
            let nz = normal.z / size
            if centroid.z > depth * 0.01, nz < -1e-3 { folded += 1 }
            if centroid.z < -depth * 0.01, nz > 1e-3 { folded += 1 }
        }
        if outside > 0 { out.problems.append("\(outside) vertices outside the outline") }
        if wrongZ > 0 { out.problems.append("\(wrongZ) vertices past the depth") }
        if folded > 0 { out.problems.append("\(folded) faces facing the wrong way") }
        let prism = (abs(area(outer)) - holes.reduce(0) { $0 + abs(area($1)) }) * depth
        if volume <= 0 || volume > prism * (1 + 1e-5) { out.problems.append("volume \(volume) of prism \(prism)") }
        out.volume = volume
        return out
    }

    func testRandomThinOutlinesBevelClosedInsideAndUnfolded() throws {
        var rng = Rand(s: 31)
        var builds = 0, narrowed = 0, refusedClamped = 0, failures: [String] = []
        let makers: [(String, (inout Rand) -> [Loop])] = [("star", star), ("comb", comb), ("frame", frame), ("blob", blob)]
        for (kind, make) in makers {
            for trial in 0..<20 {
                let loops = make(&rng)
                let segments = 1 + rng.int(4), round = rng.int(2) == 0
                let widths = [0.001 + rng.double() * 0.01, 0.01 + rng.double() * 0.04, 0.05 + rng.double() * 0.08]
                let depth = max(2.2 * widths[2], 0.05 + rng.double() * 0.25)
                var volumes: [Double] = []
                for width in widths {
                    let name = "\(kind)\(trial)"
                    let made = try execute(request(name, loops, depth: depth, width: width, segments: segments, round: round))
                    guard made.ok else { failures.append("\(name) w \(width): \(made.text.prefix(200))"); continue }
                    builds += 1
                    let first = try session.game.shapePolygons(name, upTo: nil)
                    let result = Self.check(first, loops, depth: depth)
                    for p in result.problems { failures.append("\(name) w \(width) seg \(segments) round \(round): \(p)") }
                    volumes.append(result.volume)
                    let didNarrow = made.text.contains(#""bevelNarrowed":true"#)
                    if didNarrow { narrowed += 1 }
                    _ = try execute(request(name, loops, depth: depth, width: width, segments: segments, round: round))
                    let again = try session.game.shapePolygons(name, upTo: nil)
                    if again.positions != first.positions || again.corners != first.corners { failures.append("\(name) w \(width): differs on rebuild") }
                    let strict = try execute(request(name + "s", loops, depth: depth, width: width, segments: segments, round: round, clamp: false))
                    if didNarrow {
                        if strict.ok { failures.append("\(name) w \(width): clamp false built a narrowed bevel") } else { refusedClamped += 1 }
                    } else if !strict.ok {
                        failures.append("\(name) w \(width): clamp false refused a bevel that fits: \(strict.text.prefix(160))")
                    } else if try session.game.shapePolygons(name + "s", upTo: nil).positions != first.positions {
                        failures.append("\(name) w \(width): clamp false built something else")
                    }
                }
                for k in volumes.indices.dropFirst() where volumes[k] > volumes[k - 1] * (1 + 1e-6) {
                    failures.append("\(kind)\(trial): volume grew \(volumes[k - 1]) -> \(volumes[k]) with a wider bevel")
                }
            }
        }
        print("CURVES random builds", builds, "narrowed", narrowed, "clamp false refused", refusedClamped, "failures", failures.count)
        for f in failures.prefix(25) { print("CURVES fail", f) }
        XCTAssertEqual(failures.count, 0)
        XCTAssertEqual(builds, 240)
        XCTAssertGreaterThan(narrowed, 20)
    }

    func testSymmetricOutlinesSweepAllSegmentsRoundAndStraight() throws {
        var cases: [(name: String, loops: [Loop], inradius: Double, euler: Int)] = []
        // Regular polygons with 3 to 64 sides.
        for sides in 3...64 {
            let inradius = 0.5 * cos(.pi / Double(sides))
            for turn in [0.0, 0.37] {
                cases.append(("poly\(sides)_\(turn == 0 ? 0 : 1)", [Self.regularPolygon(sides: sides, turn: turn)], inradius, 2))
            }
        }
        // Regular stars with 3 to 24 points and inner radius from 0.02 to 0.45.
        for points in 3...24 {
            for inner in [0.02, 0.08, 0.18, 0.3, 0.45] {
                let inradius = Self.starInradius(points: points, inner: inner)
                for turn in [0.0, 0.37] {
                    cases.append(("star\(points)_\(inner)_\(turn == 0 ? 0 : 1)",
                                  [Self.regularStar(points: points, inner: inner, turn: turn)], inradius, 2))
                }
            }
        }
        // Plus signs, equal and unequal arms, axis-aligned and rotated.
        for halfWidth in [0.03, 0.1, 0.2, 0.35] {
            let plus = Self.cross(halfWidth: halfWidth, left: 0.5, right: 0.5, bottom: 0.5, top: 0.5)
            for turn in [0.0, 0.37, .pi / 4] {
                cases.append(("plus_\(halfWidth)_\(Int((turn * 100).rounded()))", [Self.rotated(plus, by: turn)], halfWidth, 2))
            }
        }
        // Crosses with unequal arm lengths (mirrored across Y and both axes).
        let latin = Self.cross(halfWidth: 0.08, left: 0.3, right: 0.3, bottom: 0.5, top: 0.25)
        let wide = Self.cross(halfWidth: 0.12, left: 0.5, right: 0.5, bottom: 0.25, top: 0.25)
        for (label, loop, inr) in [("latin", latin, 0.08), ("wide", wide, 0.12)] {
            for turn in [0.0, 0.37] {
                cases.append(("cross_\(label)_\(turn == 0 ? 0 : 1)", [Self.rotated(loop, by: turn)], inr, 2))
            }
        }
        // Squares with centered square holes, axis-aligned and rotated.
        for hole in [0.05, 0.2, 0.3, 0.45] {
            let inradius = (0.5 - hole) / 2
            for turn in [0.0, 0.37, .pi / 4] {
                cases.append(("sqhole_\(hole)_\(Int((turn * 100).rounded()))",
                              Self.centeredSquareFrame(holeHalf: hole, turn: turn), inradius, 0))
            }
        }

        var builds = 0, failures: [String] = []
        for entry in cases {
            let splines = entry.loops.map { loop in
                Spline(.poly, points: loop.map { SplinePoint(V3(Float($0.x), Float($0.y), 0)) }, closed: true)
            }
            let widths = [entry.inradius * 0.5, entry.inradius, entry.inradius * 1.5]
            let depth = Float(max(2.2 * widths[2], 0.05))
            for round in [false, true] {
                for segments in 1...4 {
                    var previousVolume: Double?
                    for width in widths {
                        let bevel = PlanarBevel(width: Float(width), segments: segments, round: round)
                        let shape = CurveShape(splines: splines, fill: CurveFill(depth: depth, bevel: bevel))
                        let label = "\(entry.name) w=\(width) seg=\(segments) round=\(round)"
                        do {
                            let mesh = try shape.polygons()
                            builds += 1
                            let check = Self.check(mesh, entry.loops, depth: Double(depth))
                            for p in check.problems { failures.append("\(label): \(p)") }
                            if mesh.eulerCharacteristic != entry.euler {
                                failures.append("\(label): euler \(mesh.eulerCharacteristic) != \(entry.euler)")
                            }
                            if let prev = previousVolume, check.volume > prev * (1 + 1e-5) {
                                failures.append("\(label): volume grew \(prev) -> \(check.volume)")
                            }
                            previousVolume = check.volume
                        } catch {
                            failures.append("\(label): \(error)")
                        }
                    }
                }
            }
            // Spot-check byte-exact determinism past the inradius on every outline.
            let bevel = PlanarBevel(width: Float(widths[2]), segments: 3, round: true)
            let shape = CurveShape(splines: splines, fill: CurveFill(depth: depth, bevel: bevel))
            if let a = try? shape.polygons(), let b = try? shape.polygons() {
                if a.positions != b.positions || a.corners != b.corners {
                    failures.append("\(entry.name): differs on rebuild")
                }
            }
        }
        print("CURVES symmetric builds", builds, "cases", cases.count, "failures", failures.count)
        for f in failures.prefix(25) { print("CURVES fail", f) }
        XCTAssertEqual(failures.count, 0)
    }

    func testSymmetricOutlinesThroughAgentSession() throws {
        let samples: [(String, [Loop], Double)] = [
            ("star5", [Self.regularStar(points: 5, inner: 0.2)], Self.starInradius(points: 5, inner: 0.2)),
            ("star12", [Self.regularStar(points: 12, inner: 0.12, turn: 0.57)], Self.starInradius(points: 12, inner: 0.12)),
            ("star24", [Self.regularStar(points: 24, inner: 0.02)], Self.starInradius(points: 24, inner: 0.02)),
            ("poly64", [Self.regularPolygon(sides: 64, turn: 0.37)], 0.5 * cos(.pi / 64)),
            ("plus", [Self.cross(halfWidth: 0.1, left: 0.5, right: 0.5, bottom: 0.5, top: 0.5)], 0.1),
            ("cross", [Self.cross(halfWidth: 0.08, left: 0.3, right: 0.3, bottom: 0.5, top: 0.25)], 0.08),
            ("sqhole", Self.centeredSquareFrame(holeHalf: 0.3, turn: 0.37), 0.1),
        ]
        for (name, loops, inradius) in samples {
            let width = inradius * 1.4, depth = max(2.2 * width, 0.2)
            let reply = try execute(request(name, loops, depth: depth, width: width, segments: 3, round: true))
            XCTAssertTrue(reply.ok, "\(name): \(reply.text)")
            XCTAssertTrue(reply.text.contains(#""bevelNarrowed":true"#), "\(name): expected narrowing: \(reply.text)")
            let strict = try execute(request(name + "s", loops, depth: depth, width: width, segments: 3, round: true, clamp: false))
            XCTAssertFalse(strict.ok, "\(name): clamp false must refuse past inradius")
            XCTAssertTrue(strict.text.contains("widest that fits"), "\(name): expected actionable message: \(strict.text)")
        }
    }

    func testPainterOrderPartsTileTheDrawing() throws {
        let svg = "<svg viewBox='0 0 100 100'><style>rect{fill:#000000} #dot{fill:#ffffff} .bar{fill:#ff0000}</style><rect x='0' y='0' width='100' height='100'/><circle id='dot' cx='50' cy='50' r='30'/><rect class='bar' x='40' y='0' width='20' height='100'/></svg>"
        let made = try execute(##"{"op":"importSVG","name":"tiles","svg":"\##(svg)","size":1,"depth":0.05}"##)
        XCTAssertTrue(made.ok, made.text)
        let m = try session.game.shapePolygons("tiles", upTo: nil)
        var area: [Int: Double] = [:]
        var top = -Double.infinity
        for p in m.positions { top = max(top, Double(p.z)) }
        for f in 0..<m.faceCount {
            let lo = m.faceStart[f], hi = m.faceStart[f + 1]
            guard (lo..<hi).allSatisfy({ abs(Double(m.positions[m.corners[$0]].z) - top) < 1e-6 }) else { continue }
            var s = 0.0
            for k in lo..<hi {
                let a = m.positions[m.corners[k]], b = m.positions[m.corners[k + 1 == hi ? lo : k + 1]]
                s += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
            }
            area[Int(m.parts[f]), default: 0] += s / 2
        }
        let total = area.values.reduce(0, +)
        XCTAssertEqual(total, 1, accuracy: 1e-4, "the parts tile the square")
        XCTAssertEqual(area.count, 3)
        let bar = 0.2
        let sortedAreas = area.values.sorted()
        XCTAssertTrue(sortedAreas.contains { abs($0 - bar) < 1e-4 }, "\(sortedAreas)")
        let circle = Double.pi * 0.09
        let dotLeft = sortedAreas.first { abs($0 - bar) >= 1e-4 && $0 < 0.3 } ?? 0
        XCTAssertGreaterThan(dotLeft, circle * 0.5 * 0.97)
        XCTAssertLessThan(dotLeft, circle)
        let loop = try execute(##"{"op":"importSVG","name":"loop","svg":"<svg viewBox='0 0 10 10'><defs><g id='a'><use href='#b'/></g><g id='b'><use href='#a'/></g></defs><use href='#a'/><rect width='5' height='5'/></svg>","size":1,"depth":0.05}"##)
        XCTAssertFalse(loop.ok)
    }
}
