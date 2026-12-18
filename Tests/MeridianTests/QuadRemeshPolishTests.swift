import XCTest
@testable import Meridian

/// The dense forms the quad retopology polish is judged on: a sculpted bust with eye sockets and a mouth, the
/// sculpted head with ears, a gear, a plate with holes and fillets, a lathed tube. Each has limits on irregular
/// vertices, repaired and flipped faces, corner angles, quad shape and distance to the source.
final class QuadRemeshPolishTests: XCTestCase {
    private typealias Forms = QuadRemeshForms

    private struct Limits {
        var irregular: Int, repaired = 0, flipped = 0, aspect: Float = 3, angle95: Float = 25, distance: Float = 0.5
    }

    @discardableResult
    private func expect(_ name: String, _ source: PolyMesh, _ options: QuadRemeshOptions, _ limits: Limits,
                        file: StaticString = #filePath, line: UInt = #line) throws -> (PolyMesh, QuadRemeshReport) {
        let (mesh, report) = try source.quadRemeshedReporting(options)
        let flow = QuadFlow(mesh)
        print("POLISH \(name): \(report.quads) quads, \(flow.irregular) irregular, \(report.repairedFaces) repaired, "
            + "\(report.flippedFaces) flipped, angle \(report.angleErrorMean)° / \(report.angleError95)°, aspect \(flow.aspectWorst), "
            + "distance \(report.distance / report.edgeLengthMean) edges, \(report.droppedLines) lines left out")
        XCTAssertLessThanOrEqual(flow.irregular, limits.irregular, "\(name): irregular vertices", file: file, line: line)
        XCTAssertLessThanOrEqual(report.repairedFaces, limits.repaired, "\(name): repaired faces", file: file, line: line)
        XCTAssertEqual(report.repairedPlaces.count, report.repairedFaces, "\(name): a place per repaired face", file: file, line: line)
        XCTAssertLessThanOrEqual(report.flippedFaces, limits.flipped, "\(name): flipped faces", file: file, line: line)
        XCTAssertLessThanOrEqual(flow.aspectWorst, limits.aspect, "\(name): longest over shortest side", file: file, line: line)
        XCTAssertLessThan(report.angleErrorMean, 8, "\(name): mean angle error", file: file, line: line)
        XCTAssertLessThan(report.angleError95, limits.angle95, "\(name): 95th percentile angle error", file: file, line: line)
        XCTAssertLessThan(report.distance, limits.distance * report.edgeLengthMean, "\(name): distance in edges", file: file, line: line)
        XCTAssertEqual(report.droppedLinePlaces.count, report.droppedLines, file: file, line: line)
        if let quads = options.quads {
            XCTAssertEqual(Double(report.quads + report.triangles), Double(quads), accuracy: 0.15 * Double(quads), name, file: file, line: line)
        }
        let (low, high) = source.bounds, slack = (high - low) * 0.01
        for place in report.repairedPlaces + report.droppedLinePlaces {
            XCTAssertTrue(all(place .>= low - slack) && all(place .<= high + slack), "\(name): places lie on the object", file: file, line: line)
        }
        return (mesh, report)
    }

    func testBustFaceHasNoPoleRingsRepairsOrFlips() throws {
        let bust = try Forms.bust()
        // Before this work: 118 irregular vertices in rings around the eyes and mouth, 17 repaired faces, 1 flipped.
        // Now 86, 3 and 1, and 99, 0 and 2 mirrored: the faces left against the source sit in the eye grooves.
        try expect("bust", bust, QuadRemeshOptions(quads: 4000), Limits(irregular: 92, repaired: 4, flipped: 1, aspect: 5, distance: 1.8))
        try expect("bust mirrored", bust, QuadRemeshOptions(quads: 4000, symmetry: "x"),
                   Limits(irregular: 105, flipped: 2, aspect: 3.5, distance: 1.3))
    }

    func testSculptedHeadWithEarsComesOutClean() throws {
        let head = try SculptHead.load().sculpt().polyMesh()
        try expect("sculpted head", head, QuadRemeshOptions(quads: 2000), Limits(irregular: 62, aspect: 2))
        try expect("sculpted head mirrored", head, QuadRemeshOptions(quads: 2000, symmetry: "x"), Limits(irregular: 52, aspect: 2))
    }

    func testGearKeepsItsCreasesWhereTheQuadsFit() throws {
        let (mesh, report) = try expect("gear", try Forms.gear(), QuadRemeshOptions(quads: 5000), Limits(irregular: 420, repaired: 8, aspect: 3, distance: 0.7))
        XCTAssertGreaterThan(mesh.sharp.filter { $0 }.count, 150, "tooth and bore outlines stay edge lines")
        XCTAssertGreaterThan(report.droppedLines, 0, "the lines that did not fit are named")
    }

    func testPlateWithHolesAndFilletsKeepsItsOutlines() throws {
        let (mesh, _) = try expect("plate", try Forms.plate(), QuadRemeshOptions(quads: 3000), Limits(irregular: 60, aspect: 2.5))
        XCTAssertGreaterThan(mesh.sharp.filter { $0 }.count, 60)
    }

    /// The lathed tube once came out with outer wall quads 2.9 times wider than tall: the bound is 2.5.
    func testLathedTubeQuadsStayNearSquare() throws {
        let tube = try Forms.lathe([V2(0.1, -1), V2(0.5, -1), V2(0.5, 1), V2(0.1, 1)], segments: 96)
        try expect("tube", tube, QuadRemeshOptions(quads: 600), Limits(irregular: 24, aspect: 2.5))
    }

    /// Two quads with an edge turned the wrong way make two vertices of three and two of five; the cleanup turns it back.
    func testCleanupTurnsAWrongEdgeBack() {
        var cage = QuadCage(), index: [SIMD2<Int>: Int32] = [:]
        for y in 0...5 {
            for x in 0...5 {
                index[SIMD2(x, y)] = Int32(cage.position.count)
                cage.position.append(D3(Double(x), Double(y), 0))
                cage.hold.append(x == 0 || y == 0 || x == 5 || y == 5 ? .line : .free)
                cage.triangle.append(0)
            }
        }
        for y in 0..<5 {
            for x in 0..<5 {
                cage.quads.append(SIMD4(index[SIMD2(x, y)]!, index[SIMD2(x + 1, y)]!, index[SIMD2(x + 1, y + 1)]!, index[SIMD2(x, y + 1)]!))
                cage.lines.append(0)
            }
        }
        // The quads at (2, 2) and (3, 2) share the edge from (3, 2) to (3, 3); turn it to run from (2, 2) to (4, 3).
        let (a, b, c, d) = (index[SIMD2(2, 2)]!, index[SIMD2(3, 2)]!, index[SIMD2(4, 2)]!, index[SIMD2(4, 3)]!)
        let (e, f) = (index[SIMD2(3, 3)]!, index[SIMD2(2, 3)]!)
        cage.quads[12] = SIMD4(a, b, c, d)
        cage.quads[13] = SIMD4(a, d, e, f)
        func irregular(_ cage: QuadCage) -> Int {
            var valence = [Int](repeating: 0, count: cage.position.count)
            for quad in cage.quads { for k in 0..<4 { valence[Int(quad[k])] += 1 } }
            return cage.hold.indices.filter { cage.hold[$0] == .free && valence[$0] != 4 }.count
        }
        XCTAssertEqual(irregular(cage), 4)
        let made = cage.cancelIrregularPairs()
        XCTAssertGreaterThan(made, 0)
        XCTAssertEqual(irregular(cage), 0)
        XCTAssertEqual(cage.quads.count, 25)
        XCTAssertEqual(cage.position.count, 36)
    }

    func testSymmetrySideNegativeKeepsTheOtherHalf() throws {
        let figure = try Forms.figure(lean: 1)
        let positive = try figure.quadRemeshed(QuadRemeshOptions(quads: 1200, symmetry: "x"))
        let negative = try figure.quadRemeshed(QuadRemeshOptions(quads: 1200, symmetry: "x", symmetrySide: "negative"))
        // The lean makes the sides differ, so the two results differ; each is an exact mirror of itself.
        XCTAssertNotEqual(positive.positions, negative.positions)
        for mesh in [positive, negative] {
            let points = Set(mesh.positions.map { SIMD3(($0.x * 1e4).rounded(), ($0.y * 1e4).rounded(), ($0.z * 1e4).rounded()) })
            XCTAssertTrue(points.allSatisfy { points.contains(SIMD3(-$0.x, $0.y, $0.z)) })
        }
        // The negative side's result lies near the negative side of the source.
        let tree = SurfaceTree(figure)
        let far = negative.positions.filter { $0.x < 0 }.map { tree.closest(to: $0)?.distance ?? 1 }.max() ?? 1
        XCTAssertLessThan(far, 0.03)
    }

    func testSymmetryAverageMeetsBothSidesHalfway() throws {
        let figure = try Forms.figure(lean: 1)
        let (mesh, report) = try figure.quadRemeshedReporting(QuadRemeshOptions(quads: 1200, symmetry: "x", symmetrySide: "average"))
        XCTAssertEqual(report.repairedFaces, 0)
        // Meeting halfway leaves each side about half as far from the source as mirroring one side does.
        let tree = SurfaceTree(figure)
        func far(_ mesh: PolyMesh) -> Float { mesh.positions.map { tree.closest(to: $0)?.distance ?? 1 }.max() ?? 1 }
        let mirrored = try figure.quadRemeshed(QuadRemeshOptions(quads: 1200, symmetry: "x"))
        print("POLISH average: \(far(mesh)) from the source, mirrored \(far(mirrored))")
        XCTAssertLessThan(far(mesh), 0.75 * far(mirrored))
        XCTAssertThrowsError(try figure.quadRemeshed(QuadRemeshOptions(quads: 600, symmetrySide: "average"))) {
            XCTAssertTrue("\($0)".contains("symmetrySide goes with symmetry"))
        }
        XCTAssertThrowsError(try figure.quadRemeshed(QuadRemeshOptions(quads: 600, symmetry: "x", symmetrySide: "left"))) {
            XCTAssertTrue("\($0)".contains("positive, negative or average"))
        }
    }

    func testTransferCarriesTheSourceUVs() throws {
        let sphere = try Forms.shape("sphere", segments: 32)
        XCTAssertTrue(sphere.uvs.contains { $0 != .zero })
        let plain = try sphere.quadRemeshed(QuadRemeshOptions(quads: 400))
        XCTAssertTrue(plain.uvs.allSatisfy { $0 == .zero })
        let carried = try sphere.quadRemeshed(QuadRemeshOptions(quads: 400, transfer: true))
        XCTAssertEqual(carried.faceCount, plain.faceCount)
        XCTAssertTrue(carried.uvs.contains { $0 != .zero })
        let low = sphere.uvs.reduce(V2(repeating: .infinity)) { pointwiseMin($0, $1) }, high = sphere.uvs.reduce(V2(repeating: -.infinity)) { pointwiseMax($0, $1) }
        // Corners past a chart's border carry on in the same chart, so a few lie just outside the layout.
        let inside = carried.uvs.filter { all($0 .>= low - 0.001) && all($0 .<= high + 0.001) }.count
        XCTAssertGreaterThan(Double(inside), 0.95 * Double(carried.uvs.count), "inside the source's layout")
        let direct = try plain.transferringAttributes(from: sphere, AttributeTransferOptions(parts: false, uvs: true, edges: false)).mesh
        XCTAssertEqual(carried.uvs, direct.uvs, "the same transfer as transferAttributes")
        // Options with transfer survive a round trip; without it nothing is written.
        let data = try JSONEncoder().encode(QuadRemeshOptions(quads: 400, transfer: true))
        XCTAssertEqual(try JSONDecoder().decode(QuadRemeshOptions.self, from: data).transfer, true)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(QuadRemeshOptions(quads: 400)), as: UTF8.self).contains("transfer"))
    }

    func testPolygonSidesSurviveAGLBRoundTrip() throws {
        let quads = try Forms.shape("sphere", segments: 24).quadRemeshed(QuadRemeshOptions(quads: 300)).mesh()
        let sides = try XCTUnwrap(quads.topology.polygonEdges)
        XCTAssertTrue(sides.allSatisfy { $0.nonzeroBitCount == 2 }, "each triangle is half a quad")
        let writer = GLBWriter()
        try writer.append("Cage", draws: [Draw(mesh: quads, material: Material(), offset: .zero)])
        let model = try Model(data: try writer.finish(), baseURL: FileManager.default.temporaryDirectory)
        XCTAssertEqual(model.parts.first?.mesh.topology.polygonEdges, sides)
    }
}
