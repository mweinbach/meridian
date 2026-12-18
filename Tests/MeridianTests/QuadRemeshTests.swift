import XCTest
@testable import Meridian

/// Shapes the quad retopology tests share.
enum QuadRemeshForms {
    static func shape(_ kind: String, radius: Float = 1, height: Float = 2, thickness: Float = 0.3, segments: Int = 48) throws -> PolyMesh {
        try ShapeRecipe(kind: kind, radius: radius, height: height, thickness: thickness, segments: segments).polygons()
    }

    /// A blocky figure of unit cells, legs apart and arms out, rounded by subdivision.
    static func figure(levels: Int = 3, lean: Float = 0) throws -> PolyMesh {
        var cells: [SIMD3<Int>] = []
        for y in 0...1 { cells += [SIMD3(-1, y, 0), SIMD3(1, y, 0)] }
        cells += [SIMD3(-1, 2, 0), SIMD3(0, 2, 0), SIMD3(1, 2, 0), SIMD3(0, 3, 0), SIMD3(0, 4, 0), SIMD3(0, 5, 0)]
        cells += [SIMD3(-1, 4, 0), SIMD3(-2, 4, 0), SIMD3(1, 4, 0), SIMD3(2, 4, 0)]
        let filled = Set(cells)
        var index: [SIMD3<Int>: Int] = [:], positions: [V3] = [], faces: [[Int]] = []
        func vertex(_ p: SIMD3<Int>) -> Int {
            if let i = index[p] { return i }
            index[p] = positions.count
            // Cells are a third of a meter; the lean breaks the mirror symmetry on purpose.
            positions.append(V3(Float(p.x) - 0.5 + lean * Float(p.y * p.y) * 0.02, Float(p.y) - 3, Float(p.z) - 0.5) / 3)
            return positions.count - 1
        }
        let sides: [(SIMD3<Int>, [SIMD3<Int>])] = [
            (SIMD3(1, 0, 0), [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(1, 1, 1), SIMD3(1, 0, 1)]),
            (SIMD3(-1, 0, 0), [SIMD3(0, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 1), SIMD3(0, 1, 0)]),
            (SIMD3(0, 1, 0), [SIMD3(0, 1, 0), SIMD3(0, 1, 1), SIMD3(1, 1, 1), SIMD3(1, 1, 0)]),
            (SIMD3(0, -1, 0), [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 0, 1), SIMD3(0, 0, 1)]),
            (SIMD3(0, 0, 1), [SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(1, 1, 1), SIMD3(0, 1, 1)]),
            (SIMD3(0, 0, -1), [SIMD3(0, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0), SIMD3(1, 0, 0)]),
        ]
        for cell in cells { for (step, corners) in sides where !filled.contains(cell &+ step) { faces.append(corners.map { vertex(cell &+ $0) }) } }
        return try PolyMesh(positions: positions, faces: faces).subdivided(levels: levels)
    }

    /// An L-shaped bracket: flat faces, twelve straight creases at right angles and one inner corner line.
    static func bracket() throws -> PolyMesh {
        let outline: [V2] = [V2(0, 0), V2(2, 0), V2(2, 0.6), V2(0.6, 0.6), V2(0.6, 2), V2(0, 2)]
        var positions: [V3] = []
        for z: Float in [0, 0.8] { positions += outline.map { V3($0.x - 1, $0.y - 1, z - 0.4) } }
        var faces: [[Int]] = [Array((0..<6).reversed()), Array(6..<12)]
        for i in 0..<6 { faces.append([i, (i + 1) % 6, 6 + (i + 1) % 6, 6 + i]) }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// A closed outline in (radius, height) turned about the y axis, in the long thin strips a lathe tool leaves.
    static func lathe(_ outline: [V2], segments: Int) throws -> PolyMesh {
        var positions: [V3] = [], rings: [[Int]] = []
        for point in outline {
            // A point on the axis is one vertex for every strip.
            guard point.x > 0 else {
                rings.append([Int](repeating: positions.count, count: segments))
                positions.append(V3(0, point.y, 0))
                continue
            }
            rings.append((0..<segments).map { positions.count + $0 })
            for i in 0..<segments {
                let angle = 2 * Float.pi * Float(i) / Float(segments)
                positions.append(V3(point.x * cos(angle), point.y, point.x * sin(angle)))
            }
        }
        var faces: [[Int]] = []
        for k in outline.indices {
            let next = (k + 1) % outline.count
            for i in 0..<segments {
                let j = (i + 1) % segments
                var face: [Int] = []
                for v in [rings[k][i], rings[next][i], rings[next][j], rings[k][j]] where !face.contains(v) { face.append(v) }
                if face.count >= 3 { faces.append(face) }
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// Several meshes as one, shells apart.
    static func joined(_ meshes: [(PolyMesh, V3)]) throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        for (mesh, offset) in meshes {
            let base = positions.count
            positions += mesh.positions.map { $0 + offset }
            for f in 0..<mesh.faceCount { faces.append(mesh.faceVertices(f).map { $0 + base }) }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    static func moved(_ mesh: PolyMesh, _ change: (Int, V3) -> V3) throws -> PolyMesh {
        try mesh.moving(mesh.positions.enumerated().map { change($0.offset, $0.element) })
    }

    /// A repeatable number in 0..<1 per index.
    static func scatter(_ i: Int, _ salt: UInt64) -> Float {
        var x = UInt64(truncatingIfNeeded: i) &* 0x9E37_79B9_7F4A_7C15 &+ salt
        x ^= x >> 31
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 29
        return Float(x >> 40) / Float(1 << 24)
    }
}

final class QuadRemeshTests: XCTestCase {
    private typealias Forms = QuadRemeshForms

    private func boundaryEdges(_ mesh: PolyMesh) -> Int { (0..<mesh.edgeCount).filter { mesh.isBoundary(edge: $0) }.count }

    /// The checks the brief sets for every standard form.
    @discardableResult
    private func expectQuality(_ source: PolyMesh, quads: Int, _ name: String, options: QuadRemeshOptions? = nil, irregular: Int? = nil,
                               file: StaticString = #filePath, line: UInt = #line) throws -> (mesh: PolyMesh, report: QuadRemeshReport) {
        let (mesh, report) = try source.quadRemeshedReporting(options ?? QuadRemeshOptions(quads: quads))
        let edge = (source.area / Float(quads)).squareRoot()
        print("QUAD \(name): \(report.quads) quads, \(report.triangles) triangles, \(report.irregularVertices) irregular, "
            + "\(report.repairedFaces) repaired, angle \(report.angleErrorMean)° / \(report.angleError95)°, "
            + "distance \(report.distance / edge) edges")
        XCTAssertEqual(report.triangles, 0, "\(name): pure quads", file: file, line: line)
        XCTAssertEqual(report.quads, mesh.faceCount, name, file: file, line: line)
        XCTAssertEqual(Double(report.quads), Double(quads), accuracy: 0.1 * Double(quads), "\(name): count", file: file, line: line)
        XCTAssertEqual(mesh.isClosed, source.isClosed, name, file: file, line: line)
        XCTAssertEqual(report.flippedFaces, 0, name, file: file, line: line)
        XCTAssertLessThan(report.angleErrorMean, 8, "\(name): mean angle error", file: file, line: line)
        XCTAssertLessThan(report.angleError95, 25, "\(name): 95th percentile angle error", file: file, line: line)
        XCTAssertLessThan(report.distance, edge / 2, "\(name): distance to the source", file: file, line: line)
        XCTAssertGreaterThan((0..<mesh.faceCount).map { mesh.faceArea($0) }.min() ?? 0, 0.02 * edge * edge, "\(name): no collapsed quad",
                             file: file, line: line)
        if let irregular { XCTAssertLessThanOrEqual(report.irregularVertices, irregular, "\(name): irregular vertices", file: file, line: line) }
        if source.isClosed { XCTAssertEqual(mesh.eulerCharacteristic, source.eulerCharacteristic, name, file: file, line: line) }
        return (mesh, report)
    }

    func testSphereTorusCapsuleAndRoundedBoxMeetTheQualityBar() throws {
        try expectQuality(Forms.shape("sphere"), quads: 600, "sphere", irregular: 24)
        try expectQuality(Forms.shape("torus", thickness: 0.35), quads: 600, "torus", irregular: 0)
        try expectQuality(Forms.shape("capsule", radius: 0.5, height: 3), quads: 600, "capsule", irregular: 24)
        try expectQuality(Forms.shape("roundedBox", radius: 1, height: 1.4, thickness: 0.3), quads: 800, "rounded box", irregular: 24)
    }

    func testCharacterFormMeetsTheQualityBar() throws {
        let figure = try Forms.figure()
        XCTAssertTrue(figure.isClosed)
        for quads in [1200, 3000] { try expectQuality(figure, quads: quads, "figure \(quads)") }
    }

    /// The fallback where an opening left by the grid has an odd number of sides is a triangle. The sweep measures how
    /// often a closed form needs one across quad counts, the rate the documentation states.
    func testClosedFormsComeOutInQuadsAloneAcrossCounts() throws {
        let forms: [(String, PolyMesh)] = [
            ("sphere", try Forms.shape("sphere")), ("torus", try Forms.shape("torus", thickness: 0.35)),
            ("capsule", try Forms.shape("capsule", radius: 0.5, height: 3)),
            ("rounded box", try Forms.shape("roundedBox", radius: 1, height: 1.4, thickness: 0.3)),
            ("figure", try Forms.figure()), ("bracket", try Forms.bracket()),
        ]
        var runs = 0, withTriangles = 0, withRepairs = 0
        for (name, form) in forms {
            for quads in [100, 200, 300, 500, 800, 1300, 2100, 3400] {
                let (mesh, report) = try form.quadRemeshedReporting(QuadRemeshOptions(quads: quads))
                runs += 1
                withTriangles += report.triangles > 0 ? 1 : 0
                withRepairs += report.repairedFaces > 0 ? 1 : 0
                XCTAssertTrue(mesh.isClosed, "\(name) \(quads)")
                XCTAssertEqual(mesh.eulerCharacteristic, form.eulerCharacteristic, "\(name) \(quads)")
                XCTAssertEqual(report.flippedFaces, 0, "\(name) \(quads)")
                XCTAssertLessThanOrEqual(report.triangles, 4, "\(name) \(quads)")
            }
        }
        print("QUAD sweep: \(runs) runs, \(withTriangles) with triangles, \(withRepairs) with repaired faces")
        XCTAssertLessThanOrEqual(withTriangles * 10, runs, "triangles are the rare fallback")
    }

    func testMechanicalPartKeepsItsCreasesAsEdgeLines() throws {
        let bracket = try Forms.bracket()
        let (mesh, report) = try expectQuality(bracket, quads: 1500, "bracket", irregular: 16)
        XCTAssertEqual(report.repairedFaces, 0)
        // Every crease of the source is a run of sharp edges of the same total length.
        var sharp: Float = 0, creases: Float = 0
        for e in 0..<mesh.edgeCount where mesh.sharp[e] { sharp += mesh.edgeLength(e) }
        for e in 0..<bracket.edgeCount { creases += bracket.edgeLength(e) }
        XCTAssertEqual(sharp, creases, accuracy: 1e-3 * creases)
        // Each corner of the bracket is a vertex of the result, and the flat faces stay flat.
        for corner in bracket.positions {
            XCTAssertLessThan(mesh.positions.map { length($0 - corner) }.min()!, 1e-4)
        }
        XCTAssertLessThan(report.distance, 1e-4)
        // With sharp off the same part is one smooth surface: no line is kept.
        let smooth = try bracket.quadRemeshedReporting(QuadRemeshOptions(quads: 1500, sharp: false))
        XCTAssertFalse(smooth.mesh.sharp.contains(true))
        XCTAssertGreaterThan(smooth.report.distance, 0.01, "corners round off without their lines")
    }

    func testCylinderLoopsRunAroundAndAlongIt() throws {
        let cylinder = try Forms.shape("cylinder", radius: 0.5, height: 3, segments: 64)
        let (mesh, _) = try expectQuality(cylinder, quads: 800, "cylinder", irregular: 16)
        var along = 0, around = 0, other = 0
        for e in 0..<mesh.edgeCount {
            let (a, b) = mesh.edgeVertices(e), p = mesh.positions[a], q = mesh.positions[b]
            // Edges of the wall only, not of the caps.
            guard abs(p.y) < 1.45 || abs(q.y) < 1.45 else { continue }
            let d = normalized(q - p)
            if abs(d.y) > 0.98 { along += 1 } else if abs(d.y) < 0.05 { around += 1 } else { other += 1 }
        }
        XCTAssertGreaterThan(along, 100)
        XCTAssertGreaterThan(around, 100)
        XCTAssertLessThanOrEqual(other * 50, along + around, "\(other) wall edges run askew, \(along) along and \(around) around")
    }

    func testOpenBordersStayWhereTheyAre() throws {
        let tube = try Forms.shape("cylinder", radius: 0.5, height: 2, segments: 48)
        let open = try PolyMesh(positions: tube.positions, faces: (0..<tube.faceCount).filter { abs(tube.faceNormal($0).y) < 0.5 }.map { tube.faceVertices($0) })
        XCTAssertFalse(open.isClosed)
        let (mesh, report) = try expectQuality(open, quads: 600, "open tube", irregular: 0)
        XCTAssertEqual(mesh.boundaryLoops().count, 2)
        for v in 0..<mesh.vertexCount where mesh.isBoundary(vertex: v) {
            let p = mesh.positions[v]
            XCTAssertEqual(abs(p.y), 1, accuracy: 1e-4)
            XCTAssertEqual((p.x * p.x + p.z * p.z).squareRoot(), 0.5, accuracy: 2e-3, "on the rim, between its corners at most")
        }
        XCTAssertEqual(report.filledHoles, 0)
        // A flat sheet becomes a plain grid with its four corners kept.
        let sheet = try Forms.shape("plane", radius: 1, height: 3, segments: 20)
        let grid = try expectQuality(sheet, quads: 300, "sheet", irregular: 0)
        for corner in [V3(-1, 0, -1.5), V3(1, 0, -1.5), V3(1, 0, 1.5), V3(-1, 0, 1.5)] {
            XCTAssertLessThan(grid.mesh.positions.map { length($0 - corner) }.min()!, 1e-4)
        }
        XCTAssertLessThan(grid.report.angleErrorMean, 0.5)
    }

    func testSeveralShellsShareTheQuadsByArea() throws {
        let big = try Forms.shape("sphere"), small = try Forms.shape("sphere", radius: 0.5)
        let both = try Forms.joined([(big, .zero), (small, V3(3, 0, 0))])
        let (mesh, report) = try expectQuality(both, quads: 1000, "two spheres")
        XCTAssertEqual(report.shells, 2)
        XCTAssertEqual(Set(mesh.shells()).count, 2)
        let near = (0..<mesh.faceCount).filter { mesh.faceCenter($0).x < 1.5 }.count
        XCTAssertEqual(Double(near), 800, accuracy: 80, "four fifths of the area")
        // A piece smaller than two quads is left out and counted.
        let speck = try Forms.shape("sphere", radius: 0.01, segments: 8)
        let dusty = try Forms.joined([(big, .zero), (speck, V3(3, 0, 0))]).quadRemeshedReporting(QuadRemeshOptions(quads: 600))
        XCTAssertEqual(dusty.report.droppedShells, 1)
        XCTAssertEqual(dusty.report.shells, 1)
        XCTAssertLessThan(dusty.mesh.bounds.high.x, 1.1)
    }

    func testThinPartsStayClosedAndNearTheSource() throws {
        // A rod sixty times longer than thick, and a plate a fiftieth as thick as wide.
        let rod = try Forms.shape("capsule", radius: 0.05, height: 3, segments: 24)
        let (round, report) = try rod.quadRemeshedReporting(QuadRemeshOptions(quads: 300))
        XCTAssertTrue(round.isClosed)
        XCTAssertEqual(report.triangles, 0)
        XCTAssertEqual(report.flippedFaces, 0)
        XCTAssertLessThan(report.distance, 0.02, "a rod stays a rod: at least four quads around")
        XCTAssertEqual(round.volume, rod.volume, accuracy: 0.25 * rod.volume)
        let plate = try Forms.shape("box", radius: 1, height: 0.04).quadRemeshedReporting(QuadRemeshOptions(quads: 400))
        XCTAssertTrue(plate.mesh.isClosed)
        XCTAssertEqual(plate.report.flippedFaces, 0)
        XCTAssertLessThan(plate.report.distance, 0.02)
        XCTAssertEqual(plate.mesh.bounds.high.y - plate.mesh.bounds.low.y, 0.04, accuracy: 1e-4)
    }

    func testLathedSurfacesInLongThinStripsComeOutEven() throws {
        // A tube whose inner wall is cut in strips three hundred times longer than wide.
        let tube = try Forms.lathe([V2(0.1, -1), V2(0.5, -1), V2(0.5, 1), V2(0.1, 1)], segments: 96)
        XCTAssertTrue(tube.isClosed)
        let (_, report) = try expectQuality(tube, quads: 600, "lathed tube", irregular: 24)
        XCTAssertLessThanOrEqual(report.repairedFaces, 4)
        // A groove half a quad wide is bridged, and no face turns over in it.
        let grooved = try Forms.lathe([V2(0, -1), V2(0.5, -1), V2(0.5, -0.03), V2(0.3, 0), V2(0.5, 0.03), V2(0.5, 1), V2(0, 1)], segments: 96)
        let bridged = try grooved.quadRemeshedReporting(QuadRemeshOptions(quads: 600))
        print("QUAD grooved rod: \(bridged.report.quads) quads, \(bridged.report.irregularVertices) irregular, "
            + "\(bridged.report.repairedFaces) repaired, \(bridged.report.flippedFaces) flipped")
        XCTAssertTrue(bridged.mesh.isClosed)
        XCTAssertEqual(bridged.mesh.eulerCharacteristic, 2)
        XCTAssertEqual(bridged.report.triangles, 0)
        XCTAssertEqual(bridged.report.flippedFaces, 0)
        XCTAssertEqual(Double(bridged.report.quads), 600, accuracy: 60)
        XCTAssertLessThanOrEqual(bridged.report.irregularVertices, 16)
    }

    func testFacesTurnedAgainstTheSurfaceAreTurnedBack() {
        // Four quads on the floor, the middle vertex dragged out past a corner so the quad there faces down.
        var cage = QuadCage()
        for z in 0...2 { for x in 0...2 { cage.position.append(D3(Double(x), 0, Double(z))) } }
        cage.position[4] = D3(2.6, 0, 2.6)
        cage.hold = [QuadCage.Hold](repeating: .point, count: 9)
        cage.hold[4] = .free
        cage.triangle = [Int32](repeating: 0, count: 9)
        cage.quads = [SIMD4(0, 3, 4, 1), SIMD4(1, 4, 5, 2), SIMD4(3, 6, 7, 4), SIMD4(4, 7, 8, 5)]
        cage.lines = [0, 0, 0, 0]
        func floor(_ points: [D3]) -> [(point: D3, normal: D3)] { points.map { (D3($0.x, 0, $0.z), D3(0, 1, 0)) } }
        var untouched = cage
        XCTAssertGreaterThan(untouched.unfold(rounds: 0, nearest: floor), 0)
        XCTAssertEqual(cage.unfold(rounds: 8, nearest: floor), 0)
        XCTAssertEqual(cage.position[4].x, 1, accuracy: 1e-9)
        XCTAssertEqual(cage.position[4].z, 1, accuracy: 1e-9)
        XCTAssertEqual(cage.position[0], D3(0, 0, 0), "held vertices stay")
    }

    func testPartBordersAndMarkedEdgesBecomeEdgeLines() throws {
        let sphere = try Forms.shape("sphere")
        let halves = try PolyMesh(positions: sphere.positions, faces: (0..<sphere.faceCount).map { sphere.faceVertices($0) },
                                  parts: (0..<sphere.faceCount).map { sphere.faceCenter($0).y > 0 ? 3 : 7 })
        let (mesh, _) = try expectQuality(halves, quads: 600, "two-part sphere", irregular: 24)
        XCTAssertEqual(Set(mesh.parts), [3, 7])
        for f in 0..<mesh.faceCount {
            let heights = mesh.faceVertices(f).map { mesh.positions[$0].y }
            XCTAssertTrue(heights.allSatisfy { $0 > -1e-3 } || heights.allSatisfy { $0 < 1e-3 }, "face \(f) straddles the part border")
            XCTAssertEqual(mesh.parts[f], mesh.faceCenter(f).y > 0 ? 3 : 7)
        }
        // The equator is one loop of sharp edges.
        let line = (0..<mesh.edgeCount).filter { mesh.sharp[$0] }
        XCTAssertGreaterThan(line.count, 20)
        for e in line {
            let (a, b) = mesh.edgeVertices(e)
            XCTAssertEqual(mesh.positions[a].y, 0, accuracy: 1e-3)
            XCTAssertEqual(mesh.positions[b].y, 0, accuracy: 1e-3)
        }
        // With sharp off the border is not a line, and one part still covers each side.
        let free = try halves.quadRemeshed(QuadRemeshOptions(quads: 600, sharp: false))
        XCTAssertFalse(free.sharp.contains(true))
        XCTAssertEqual(Set(free.parts), [3, 7])
    }

    func testDegenerateFacesNoiseAndSmallHolesAreAbsorbed() throws {
        let sphere = try Forms.shape("sphere", segments: 32)
        // Put a vertex in the middle of every eighth edge, so both faces beside it triangulate with a sliver of no area.
        var positions = sphere.positions, middle = [Int](repeating: -1, count: sphere.edgeCount)
        for e in stride(from: 0, to: sphere.edgeCount, by: 8) {
            middle[e] = positions.count
            positions.append(sphere.edgeMidpoint(e))
        }
        var faces: [[Int]] = []
        for f in 0..<sphere.faceCount {
            var face: [Int] = []
            for h in sphere.face(f) {
                face.append(sphere.corners[h])
                if middle[sphere.edges[h]] >= 0 { face.append(middle[sphere.edges[h]]) }
            }
            faces.append(face)
        }
        let slivered = try PolyMesh(positions: positions, faces: faces)
        XCTAssertGreaterThan(slivered.vertexCount, sphere.vertexCount + 50)
        try expectQuality(slivered, quads: 500, "sphere with slivers", irregular: 24)

        // Half a percent of noise on every vertex.
        let rough = try Forms.moved(try Forms.shape("sphere", segments: 96)) { i, p in p * (1 + 0.01 * (Forms.scatter(i, 7) - 0.5)) }
        let (_, noisy) = try rough.quadRemeshedReporting(QuadRemeshOptions(quads: 600, sharp: false))
        XCTAssertEqual(noisy.triangles, 0)
        XCTAssertLessThanOrEqual(noisy.irregularVertices, 24)
        XCTAssertLessThan(noisy.angleErrorMean, 8)

        // One missing face is a hole smaller than a quad of the result: it is closed. Half a sphere stays open.
        let pierced = try PolyMesh(positions: sphere.positions, faces: (0..<sphere.faceCount).filter { $0 != 400 }.map { sphere.faceVertices($0) })
        XCTAssertFalse(pierced.isClosed)
        let mended = try pierced.quadRemeshedReporting(QuadRemeshOptions(quads: 200))
        XCTAssertEqual(mended.report.filledHoles, 1)
        XCTAssertTrue(mended.mesh.isClosed)
        let dome = try PolyMesh(positions: sphere.positions, faces: (0..<sphere.faceCount).filter { sphere.faceCenter($0).y > 0 }.map { sphere.faceVertices($0) })
        let half = try dome.quadRemeshedReporting(QuadRemeshOptions(quads: 300))
        XCTAssertEqual(half.report.filledHoles, 0)
        XCTAssertEqual(half.mesh.boundaryLoops().count, 1)
    }

    func testInsideOutShellsKeepTheirWinding() throws {
        let sphere = try Forms.shape("sphere")
        let inward = try PolyMesh(positions: sphere.positions, faces: (0..<sphere.faceCount).map { sphere.faceVertices($0).reversed() })
        XCTAssertLessThan(inward.volume, 0)
        let (mesh, report) = try inward.quadRemeshedReporting(QuadRemeshOptions(quads: 600))
        XCTAssertLessThan(mesh.volume, 0)
        XCTAssertEqual(report.flippedFaces, 0)
        XCTAssertLessThanOrEqual(report.irregularVertices, 24)
    }

    func testVerySmallAndVeryLargeObjectsGiveTheSameQuads() throws {
        let unit = try Forms.shape("torus", thickness: 0.35)
        let (plain, measured) = try unit.quadRemeshedReporting(QuadRemeshOptions(quads: 400))
        // A power of two scales every float exactly, so the layout is the same quad for quad.
        let doubled = try Forms.moved(unit) { _, p in p * 1024 }.quadRemeshed(QuadRemeshOptions(quads: 400))
        XCTAssertEqual(doubled.corners, plain.corners)
        for v in 0..<plain.vertexCount { XCTAssertLessThan(length(doubled.positions[v] - plain.positions[v] * 1024), 1e-2, "vertex \(v)") }
        // A millimeter across or forty kilometers across and away from the origin, the result is the same in its own units.
        for scale: Float in [1e-3, 4e4] {
            let scaled = try Forms.moved(unit) { _, p in p * scale + V3(scale, 0, 0) }
            let (mesh, report) = try scaled.quadRemeshedReporting(QuadRemeshOptions(quads: 400))
            XCTAssertEqual(mesh.faceCount, plain.faceCount, "scale \(scale)")
            XCTAssertTrue(mesh.isClosed, "scale \(scale)")
            XCTAssertEqual(report.triangles, 0, "scale \(scale)")
            XCTAssertEqual(report.irregularVertices, 0, "scale \(scale)")
            XCTAssertEqual(report.flippedFaces, 0, "scale \(scale)")
            XCTAssertEqual(report.edgeLengthMean / scale, measured.edgeLengthMean, accuracy: 0.01 * measured.edgeLengthMean, "scale \(scale)")
            XCTAssertEqual(report.angleErrorMean, measured.angleErrorMean, accuracy: 0.5, "scale \(scale)")
            XCTAssertLessThan(report.distance / scale, 0.5 * measured.edgeLengthMean, "scale \(scale)")
            XCTAssertEqual(mesh.area / (scale * scale), plain.area, accuracy: 0.01 * plain.area, "scale \(scale)")
        }
        let byEdge = try unit.quadRemeshedReporting(QuadRemeshOptions(edgeLength: 0.12))
        XCTAssertEqual(byEdge.report.edgeLengthMean, 0.12, accuracy: 0.015)
        XCTAssertEqual(byEdge.report.triangles, 0)
    }

    func testEmptyInputAndLimitsAreRefusedWithReasons() throws {
        let sphere = try Forms.shape("sphere", segments: 16)
        func refused(_ options: QuadRemeshOptions, _ words: String, on mesh: PolyMesh? = nil, line: UInt = #line) {
            XCTAssertThrowsError(try (mesh ?? sphere).quadRemeshed(options), line: line) { error in
                XCTAssertTrue("\(error)".contains(words), "\(error)", line: line)
            }
        }
        refused(QuadRemeshOptions(quads: 100), "no faces", on: try PolyMesh(positions: [], faces: []))
        refused(QuadRemeshOptions(), "quads or edgeLength")
        refused(QuadRemeshOptions(quads: 100, edgeLength: 0.1), "quads or edgeLength")
        refused(QuadRemeshOptions(quads: 5), "6...120000")
        refused(QuadRemeshOptions(quads: 120_001), "6...120000")
        refused(QuadRemeshOptions(edgeLength: 0), "edgeLength must be")
        refused(QuadRemeshOptions(edgeLength: 0.001), "at most 120000")
        refused(QuadRemeshOptions(edgeLength: 50), "smaller than two quads")
        refused(QuadRemeshOptions(quads: 100, adaptive: 1.5), "adaptive must be 0...1")
        refused(QuadRemeshOptions(quads: 100, sharpAngle: 0), "sharpAngle")
        refused(QuadRemeshOptions(quads: 100, symmetry: "w"), "x, y or z")
        refused(QuadRemeshOptions(quads: 100, guides: [QuadRemeshGuide(points: [V3(0, 1, 0)])]), "Guide 0 needs 2...4096 points")
        refused(QuadRemeshOptions(quads: 100, guides: [QuadRemeshGuide(points: [V3(0, 1, 0), V3(1, 0, 0)], strength: 2)]), "strength must be 0...1")
        refused(QuadRemeshOptions(quads: 100, density: [1, 2]), "one value per vertex")
        refused(QuadRemeshOptions(quads: 100, density: [Float](repeating: 20, count: sphere.vertexCount)), "0.1...10")
        refused(QuadRemeshOptions(quads: 100, symmetry: "x"), "positive side", on: try Forms.moved(sphere) { _, p in p - V3(5, 0, 0) })
        // Options decode strictly and save only what differs from the defaults.
        let decoder = JSONDecoder()
        XCTAssertThrowsError(try decoder.decode(QuadRemeshOptions.self, from: Data(#"{"quads":100,"quadz":1}"#.utf8)))
        let saved = QuadRemeshOptions(quads: 100, adaptive: 0.5, symmetry: "x")
        let text = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        XCTAssertFalse(text.contains("sharp") || text.contains("guides") || text.contains("density"), text)
        XCTAssertEqual(try decoder.decode(QuadRemeshOptions.self, from: Data(text.utf8)), saved)
        // The fewest and a large number of quads both work.
        let cube = try sphere.quadRemeshedReporting(QuadRemeshOptions(quads: 6))
        XCTAssertTrue(cube.mesh.isClosed)
        XCTAssertLessThanOrEqual(cube.report.quads, 24)
    }

    func testTheSameBytesComeOutForAnyThreadCountAndEveryRun() throws {
        let figure = try Forms.figure(levels: 2)
        var options = QuadRemeshOptions(quads: 900, adaptive: 0.5, symmetry: "x")
        options.guides = [QuadRemeshGuide(points: [V3(0, 0.6, 0.2), V3(0.1, 0.7, 0.2), V3(0.2, 0.6, 0.2)], strength: 0.8)]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var bytes: [Data] = []
        for threads in [1, 3, 36, 36] {
            let (mesh, report) = try figure.quadRemeshedReporting(options, threads: threads)
            bytes.append(try encoder.encode(mesh) + encoder.encode(report))
        }
        XCTAssertTrue(bytes.allSatisfy { $0 == bytes[0] })
        XCTAssertGreaterThan(bytes[0].count, 10_000)
    }

    func testSymmetryGivesAnExactMirrorWithALoopOnThePlane() throws {
        // The source leans to one side; the result does not.
        let figure = try Forms.figure(lean: 1)
        for axis in ["x", "z"] {
            let (mesh, report) = try figure.quadRemeshedReporting(QuadRemeshOptions(quads: 1600, symmetry: axis))
            let k = axis == "x" ? 0 : 2
            XCTAssertTrue(mesh.isClosed, axis)
            XCTAssertEqual(report.triangles, 0, axis)
            XCTAssertEqual(Double(report.quads), 1600, accuracy: 160, axis)
            XCTAssertEqual(report.quads % 2, 0)
            XCTAssertEqual(report.flippedFaces, 0, axis)
            XCTAssertLessThan(report.angleErrorMean, 8, axis)
            let points = Set(mesh.positions.map { [$0.x.bitPattern, $0.y.bitPattern, $0.z.bitPattern] })
            var onPlane = 0
            for p in mesh.positions {
                var q = p
                q[k] = -q[k]
                if p[k] == 0 { onPlane += 1 } else { XCTAssertTrue(points.contains([q.x.bitPattern, q.y.bitPattern, q.z.bitPattern]), "\(p) has no mirror image") }
            }
            XCTAssertGreaterThan(onPlane, 8, axis)
            // No edge crosses the plane, so the vertices on it are whole edge loops.
            var loop = 0
            for e in 0..<mesh.edgeCount {
                let (a, b) = mesh.edgeVertices(e), s = mesh.positions[a][k], t = mesh.positions[b][k]
                XCTAssertGreaterThanOrEqual(s * t, 0, "edge \(e) crosses the plane")
                if s == 0 && t == 0 { loop += 1 }
            }
            XCTAssertEqual(loop, onPlane, "\(axis): as many edges as vertices on the plane")
            XCTAssertFalse(mesh.sharp.contains(true), "the mirror seam is not a hard edge")
        }
    }

    func testAdaptiveShrinksQuadsWhereTheSurfaceBends() throws {
        // A lens: nearly flat in the middle and tightly rounded along its rim.
        let lens = try Forms.moved(try Forms.shape("sphere", segments: 96)) { _, p in V3(p.x, 0.3 * p.y, p.z) }
        func lengths(_ mesh: PolyMesh) -> (flat: Float, bent: Float) {
            var flat: [Float] = [], bent: [Float] = []
            for e in 0..<mesh.edgeCount {
                let p = mesh.edgeMidpoint(e), reach = (p.x * p.x + p.z * p.z).squareRoot()
                if reach > 0.9 { bent.append(mesh.edgeLength(e)) } else if reach < 0.5 { flat.append(mesh.edgeLength(e)) }
            }
            return (flat.reduce(0, +) / Float(flat.count), bent.reduce(0, +) / Float(bent.count))
        }
        let even = try lens.quadRemeshedReporting(QuadRemeshOptions(quads: 1500, sharp: false))
        let adaptive = try lens.quadRemeshedReporting(QuadRemeshOptions(quads: 1500, adaptive: 1, sharp: false))
        let (a, b) = (lengths(even.mesh), lengths(adaptive.mesh))
        print("QUAD adaptive: even flat \(a.flat) bent \(a.bent); adaptive flat \(b.flat) bent \(b.bent)")
        XCTAssertLessThan(b.bent / b.flat, 0.85 * a.bent / a.flat)
        // Sizes change through irregular vertices, never through a T-junction: still closed, still only quads.
        XCTAssertEqual(adaptive.report.triangles, 0)
        XCTAssertTrue(adaptive.mesh.isClosed)
        XCTAssertEqual(Double(adaptive.report.quads), 1500, accuracy: 150)
        XCTAssertLessThan(adaptive.report.distance, 0.5 * (lens.area / 1500).squareRoot())
    }

    func testDensityMakesQuadsFinerWhereAsked() throws {
        let sphere = try Forms.shape("sphere")
        let options = QuadRemeshOptions(quads: 1200, density: sphere.positions.map { $0.y > 0.2 ? 3 : 1 })
        let (mesh, report) = try sphere.quadRemeshedReporting(options)
        var upper: [Float] = [], lower: [Float] = []
        for e in 0..<mesh.edgeCount {
            let y = mesh.edgeMidpoint(e).y
            if y > 0.5 { upper.append(mesh.edgeLength(e)) } else if y < -0.3 { lower.append(mesh.edgeLength(e)) }
        }
        let fine = upper.reduce(0, +) / Float(upper.count), coarse = lower.reduce(0, +) / Float(lower.count)
        print("QUAD density: fine \(fine), coarse \(coarse), \(report.quads) quads, \(report.irregularVertices) irregular")
        XCTAssertLessThan(fine, 0.6 * coarse)
        XCTAssertEqual(report.triangles, 0)
        XCTAssertEqual(Double(report.quads), 1200, accuracy: 120)
    }

    func testGuidesTurnTheQuadsToRunAlongThem() throws {
        let sphere = try Forms.shape("sphere")
        // A great circle tilted away from every direction the sphere would pick by itself.
        let normal = normalized(V3(0.35, 0.8, 0.48)), u = normalized(cross(normal, V3(0, 0, 1))), w = cross(normal, u)
        let circle = (0...96).map { i -> V3 in
            let t = Float(i) / 96 * 2 * .pi
            return u * cos(t) + w * sin(t)
        }
        func askew(_ mesh: PolyMesh) -> Float {
            var total: Float = 0, count: Float = 0
            for e in 0..<mesh.edgeCount {
                let (a, b) = mesh.edgeVertices(e), p = mesh.edgeMidpoint(e)
                guard abs(dot(p, normal)) < 0.06 else { continue }
                let d = normalized(mesh.positions[b] - mesh.positions[a]), along = abs(dot(d, normalized(cross(normal, p))))
                // 0 when the edge runs along or straight across the guide, 1 at 45°.
                total += 1 - abs(2 * along * along - 1)
                count += 1
            }
            return total / count
        }
        let free = try sphere.quadRemeshed(QuadRemeshOptions(quads: 800))
        let guided = try sphere.quadRemeshedReporting(QuadRemeshOptions(quads: 800, guides: [QuadRemeshGuide(points: circle)]))
        print("QUAD guide: askew \(askew(free)) free, \(askew(guided.mesh)) guided")
        XCTAssertLessThan(askew(guided.mesh), 0.08)
        XCTAssertGreaterThan(askew(free), 3 * askew(guided.mesh))
        XCTAssertEqual(guided.report.triangles, 0)
        XCTAssertLessThanOrEqual(guided.report.irregularVertices, 24)
        // A guide of no strength changes nothing.
        XCTAssertEqual(try sphere.quadRemeshed(QuadRemeshOptions(quads: 800, guides: [QuadRemeshGuide(points: circle, strength: 0)])), free)
    }
}
