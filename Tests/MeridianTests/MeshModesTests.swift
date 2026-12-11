import XCTest
@testable import Meridian

final class MeshModesTests: XCTestCase {
    private let steel = PhysicalMaterial.preset(.metal)

    private func sheet(width: Float = 1, depth: Float = 0.07, offset: V3 = .zero,
                       angle: Float = 0, index: [UInt32] = [0,2,1,1,2,3]) -> Mesh {
        let points = [V3(-1,0,-1), V3(1,0,-1), V3(-1,0,1), V3(1,0,1)]
        let vertices = points.map { p in
            let x = width * 0.5 * p.x, z = depth * 0.5 * p.z
            let pos = V3(x * cosf(angle), x * sinf(angle), z)
            return Vertex(position: pos + offset, normal: V3(0,1,0), uv: .zero)
        }
        return Mesh(vertices: vertices, indices: index)
    }

    func testFreeStripMatchesFirstBeamFrequencyAndHasRealNodes() throws {
        let wall = 0.01
        let part = try MeshModes.solve(sheet(), material: steel, wallThickness: wall)
        // cos(beta L) cosh(beta L) = 1 for a free-free Euler-Bernoulli
        // beam. L = 1, I/A = thickness²/12. No pinned-end assumption.
        let beta = 4.730040744862704
        let reference = beta * beta * wall * steel.waveSpeed / (2 * .pi * sqrt(12))
        let first = try XCTUnwrap(part.modes.first)
        XCTAssertEqual(first.frequencyHz / reference, 1, accuracy: 0.02)
        XCTAssertEqual(part.volume, 0.0007, accuracy: 1e-10)
        XCTAssertEqual(part.area, 0.07, accuracy: 1e-7)
        XCTAssertEqual(part.mass, 0.0007 * steel.density, accuracy: 1e-6)
        XCTAssertEqual(first.coefficients.count, 35)
        let tip = part.displacement(mode: 0, at: V3(0.5,0,0)).y
        let center = part.displacement(mode: 0, at: .zero).y
        let node = part.displacement(mode: 0, at: V3(0.276,0,0)).y
        XCTAssertLessThan(tip * center, 0)
        XCTAssertLessThan(abs(node), 0.04 * abs(tip))
        XCTAssertEqual(part.participation(at: .zero, direction: V3(0,-2,0))[0], -center, accuracy: 1e-6)
        XCTAssertEqual(part.participation(at: .zero, direction: .zero), [Float](repeating: 0, count: 8))
        XCTAssertTrue(part.isValid)
    }

    func testDensityModulusGaugeAndSizeCarryPhysicalUnits() throws {
        func solve(_ material: PhysicalMaterial, thickness: Double = 0.01, scale: Float = 1) throws -> MeshModes {
            try MeshModes.solve(sheet(), scale: V3(repeating: scale), material: material, wallThickness: thickness)
        }
        let a = try solve(steel)
        var heavy = steel
        heavy.density *= 4
        let b = try solve(heavy)
        var stiff = steel
        stiff.youngModulus *= 4
        let c = try solve(stiff), d = try solve(steel, thickness: 0.02, scale: 2)
        let thin = try solve(steel, thickness: 0.005)
        XCTAssertEqual(b.mass / a.mass, 4, accuracy: 1e-8)
        XCTAssertEqual(d.mass / a.mass, 8, accuracy: 1e-8)
        for i in a.modes.indices {
            let frequency = a.modes[i].frequencyHz
            XCTAssertEqual(b.modes[i].frequencyHz / frequency, 0.5, accuracy: 1e-7)
            XCTAssertEqual(c.modes[i].frequencyHz / frequency, 2, accuracy: 1e-7)
            XCTAssertEqual(d.modes[i].frequencyHz / frequency, 0.5, accuracy: 1e-6)
        }
        let arm = V3(0.5,0,0)
        let u = a.displacement(mode: 0, at: arm)
        XCTAssertLessThan(length(u - 2 * b.displacement(mode: 0, at: arm)), 1e-6)
        XCTAssertEqual(thin.modes[0].frequencyHz / a.modes[0].frequencyHz, 0.5, accuracy: 0.005)
    }

    func testHigherOrderRefinesTheFreeBeamAndBoundsExtrapolation() throws {
        let beam = sheet()
        let a = try MeshModes.solve(beam, material: steel, wallThickness: 0.01)
        let b = try MeshModes.solve(beam, material: steel, wallThickness: 0.01, order: 5)
        let c = try MeshModes.solve(beam, material: steel, wallThickness: 0.01, order: 6)
        let beta = 4.730040744862704
        let expected = beta * beta * 0.01 * steel.waveSpeed / (2 * .pi * sqrt(12))
        XCTAssertEqual(c.modes[0].frequencyHz / expected, 1, accuracy: 0.001)
        XCTAssertLessThan(c.modes[0].frequencyHz, a.modes[0].frequencyHz)
        XCTAssertLessThan(b.modes[1].frequencyHz, a.modes[1].frequencyHz)
        XCTAssertEqual(c.modes.first?.coefficients.count, 84)
        let near = c.displacement(mode: 0, at: V3(1,0,0))
        let far = c.displacement(mode: 0, at: V3(1e11,0,0))
        XCTAssertTrue(far.y.isFinite)
        XCTAssertLessThan(length(far - near), 0.0001)
        XCTAssertGreaterThan(abs(near.y), abs(c.displacement(mode: 0, at: .zero).y))
    }

    func testReportedRefinementMatchesAnIndependentSolveOnAnAsymmetricPart() throws {
        let part = sheet(depth: 0.29, index: [0,2,1])
        let a = try MeshModes.solve(part, material: steel, wallThickness: 0.012, order: 3)
        let b = try MeshModes.solve(part, material: steel, wallThickness: 0.012, order: 5)
        XCTAssertNil(a.refinement)
        let check = try XCTUnwrap(b.refinement)
        XCTAssertEqual(check.referenceOrder, 3)
        XCTAssertEqual(check.relativeFrequencyChanges.count, 8)
        for i in b.modes.indices {
            let change = b.modes[i].frequencyHz / a.modes[i].frequencyHz - 1
            XCTAssertEqual(check.relativeFrequencyChanges[i], change, accuracy: 1e-8)
            XCTAssertLessThanOrEqual(change, 1e-8)
        }
        let roundTrip = try JSONDecoder().decode(MeshModes.self, from: JSONEncoder().encode(b))
        XCTAssertEqual(roundTrip, b)
    }

    func testHighOrderResolutionKeepsTheLowBendingModesOfAThinBody() throws {
        // Exercise the maximum matrix in release and the first new
        // polynomial order in slower unoptimized builds.
        #if DEBUG
        let order = 7
        #else
        let order = MeshModes.maximumOrder
        #endif
        let wall = 0.0008
        let part = try MeshModes.solve(sheet(depth: 0.018), material: steel, wallThickness: wall, order: order)
        let check = try XCTUnwrap(part.refinement)
        XCTAssertEqual(check.referenceOrder, order - 2)
        let beta = 4.730040744862704
        let reference = beta * beta * wall * steel.waveSpeed / (2 * .pi * sqrt(12))
        XCTAssertEqual(part.modes[0].frequencyHz / reference, 1, accuracy: 0.001)
        XCTAssertLessThan(abs(check.relativeFrequencyChanges[0]), 0.01)
        XCTAssertTrue(part.isValid)
    }

    func testDenseEigensystemPreservesResidualsAndRepeatedRootsAcrossTruncation() throws {
        // Rotate a diagonal matrix by the orthogonal reflector I - 2uuᵀ.
        // The repeated roots straddle both requested cutoffs.
        let d = [1.0, 1, 1, 2, 4, 5, 7, 7]
        let n = d.count
        let u = (1...n).map { Double($0) / sqrt(204) }
        let s = d.indices.reduce(0.0) { $0 + d[$1] * u[$1] * u[$1] }
        var a = RitzMatrix(n)
        for i in 0..<n {
            for j in 0..<n {
                a[i,j] = (i == j ? d[i] : 0) + 2 * u[i] * u[j] * (2*s - d[i] - d[j])
            }
        }
        var full = a, low = a, high = a
        let roots = try full.eigenvectors()
        let first = try low.eigenvectors(count: 2)
        let last = try high.eigenvectors(count: 1, largest: true)
        XCTAssertEqual(first.map(\.vector), roots.prefix(2).map(\.vector))
        XCTAssertEqual(last[0].value, 7, accuracy: 1e-12)
        for (index, root) in roots.enumerated() {
            XCTAssertEqual(root.value, d[index], accuracy: 1e-12)
            for i in 0..<n {
                let x = (0..<n).reduce(0.0) { $0 + a[i,$1] * root.vector[$1] }
                XCTAssertEqual(x, root.value * root.vector[i], accuracy: 1e-12)
                let inner = (0..<n).reduce(0.0) { $0 + roots[i].vector[$1] * root.vector[$1] }
                XCTAssertEqual(inner, i == index ? 1 : 0, accuracy: 1e-12)
            }
        }
    }

    func testSymmetryPartnersHaveAStableDirectionalBasisAfterRetessellation() throws {
        func ring(_ n: Int) throws -> MeshModes {
            let mesh = try ShapeRecipe(kind: "tube", radius: 0.4, height: 0.06,
                                       thickness: 0.03, segments: n).build()
            return try MeshModes.solve(mesh, material: steel)
        }
        let a = try ring(64), b = try ring(128)
        XCTAssertEqual(a.modes[0].frequencyHz, a.modes[1].frequencyHz, accuracy: 1e-7)
        XCTAssertEqual(b.modes[0].frequencyHz, b.modes[1].frequencyHz, accuracy: 1e-7)
        let p = V3(0,0,0.4), direction = V3(0,0,1)
        let u = a.participation(at: p, direction: direction)
        let v = b.participation(at: p, direction: direction)
        XCTAssertGreaterThan(abs(u[0]) + abs(u[1]), 0.1)
        for i in 0..<2 { XCTAssertEqual(u[i], v[i], accuracy: 0.001) }
    }

    func testExtrudedSheetMatchesClosedSolidAndIgnoresSeamVertices() throws {
        let dims = V3(1, 0.02, 0.09)
        let solid = try MeshModes.solve(.cube(), scale: dims, material: steel)
        let shell = try MeshModes.solve(sheet(depth: dims.z), material: steel, wallThickness: Double(dims.y))
        XCTAssertEqual(solid.volume, shell.volume, accuracy: 1e-10)
        for i in shell.modes.indices {
            XCTAssertEqual(solid.modes[i].frequencyHz / shell.modes[i].frequencyHz, 1, accuracy: 1e-6)
        }
        let reversed = Mesh(vertices: Mesh.cube().vertices, indices: Array(Mesh.cube().indices.reversed()))
        let inverted = try MeshModes.solve(reversed, scale: dims, material: steel)
        XCTAssertEqual(inverted.modes[0].frequencyHz / solid.modes[0].frequencyHz, 1, accuracy: 1e-6)
    }

    func testShiftAndRotationDoNotChangeTheModesOrStrikeFrame() throws {
        let offset = V3(8192,-2048,4096)
        let plain = try MeshModes.solve(sheet(depth: 0.125), material: steel, wallThickness: 0.012)
        let moved = try MeshModes.solve(sheet(depth: 0.125, offset: offset), material: steel, wallThickness: 0.012)
        let rotated = try MeshModes.solve(sheet(depth: 0.125, angle: 0.7), material: steel, wallThickness: 0.012)
        XCTAssertEqual(moved.center, D3(offset))
        XCTAssertEqual(moved.displacement(mode: 0, at: offset), plain.displacement(mode: 0, at: .zero))
        for i in plain.modes.indices {
            XCTAssertEqual(moved.modes[i].frequencyHz / plain.modes[i].frequencyHz, 1, accuracy: 1e-6)
            XCTAssertEqual(rotated.modes[i].frequencyHz / plain.modes[i].frequencyHz, 1, accuracy: 0.0001)
        }
        let normal = V3(-sinf(0.7), cosf(0.7), 0)
        let projected = rotated.participation(at: .zero, direction: normal)
        XCTAssertEqual(abs(projected[0]), abs(plain.displacement(mode: 0, at: .zero).y), accuracy: 1e-4)
    }

    func testEqualBoundsDifferentShapeChangesFrequencyAndNodalParticipation() throws {
        let sheet = sheet(depth: 0.5)
        let triangle = Mesh(vertices: sheet.vertices, indices: [0,2,1])
        let a = try MeshModes.solve(sheet, material: steel, wallThickness: 0.018)
        let b = try MeshModes.solve(triangle, material: steel, wallThickness: 0.018)
        XCTAssertEqual(a.size, b.size)
        XCTAssertEqual(a.mass, 2 * b.mass, accuracy: 1e-5)
        XCTAssertGreaterThan(abs(a.modes[0].frequencyHz / b.modes[0].frequencyHz - 1), 0.03)
        let p = V3(-0.25,0,-0.125), n = V3(0,1,0)
        XCTAssertNotEqual(a.participation(at: p, direction: n), b.participation(at: p, direction: n))
    }

    func testManifoldChecksAndSizeLimitsPrecedeTheSolve() throws {
        XCTAssertThrowsError(try MeshModes.solve(sheet(), material: steel))
        XCTAssertThrowsError(try MeshModes.solve(sheet(), material: steel, wallThickness: 0))
        XCTAssertThrowsError(try MeshModes.solve(sheet(), material: steel, wallThickness: 0.01, order: MeshModes.maximumOrder+1))
        XCTAssertThrowsError(try MeshModes.solve(sheet(), material: steel, wallThickness: 0.01, count: 25))
        XCTAssertThrowsError(try MeshModes.solve(sheet(index: [0,2,1,0,2,1]), material: steel, wallThickness: 0.01))
        let split = [sheet(), sheet(offset: V3(3,0,0))]
        XCTAssertThrowsError(try MeshModes.solve(split, material: steel, wallThickness: 0.01))
        let extra = Vertex(position: V3(0,1,0), normal: V3(0,0,1), uv: .zero)
        let joined = Mesh(vertices: sheet().vertices + [extra], indices: [0,2,1,1,2,3,4,1,2])
        XCTAssertThrowsError(try MeshModes.solve(joined, material: steel, wallThickness: 0.01))
        let oversized = Mesh(vertices: sheet().vertices, indices: [UInt32](repeating: 0, count: 3*(MeshModes.maximumTriangles+1)))
        XCTAssertThrowsError(try MeshModes.solve(oversized, material: steel, wallThickness: 0.01))
    }

    func testRepeatedEigenvaluesHaveDeterministicFieldsAndValidatedSerialization() throws {
        let input = Mesh.cube()
        let a = try MeshModes.solve(input, material: steel, order: 2, count: 24)
        let b = try MeshModes.solve(input, material: steel, order: 2, count: 24)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.modes.count, 3*10 - 6)
        XCTAssertTrue(a.modes.allSatisfy { $0.frequencyHz > 10 })
        let bytes = try JSONEncoder().encode(a)
        let decoded = try JSONDecoder().decode(MeshModes.self, from: bytes)
        XCTAssertEqual(decoded, a)
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        data["volume"] = 0
        let corrupt = try JSONDecoder().decode(MeshModes.self, from: JSONSerialization.data(withJSONObject: data))
        XCTAssertFalse(corrupt.isValid)
    }

    func testIndependentGaussRuleVerifiesMassOrthogonalityAndRigidProjection() throws {
        // Five-point quadrature is exact for products of fourth-degree
        // fields. This check shares no simplex moments with the solver.
        let basis = try MeshModes.solve(sheet(depth: 0.25), material: steel, wallThickness: 0.02)
        let nodes = [-0.906179845938664, -0.538469310105683, 0, 0.538469310105683, 0.906179845938664]
        let weights = [0.236926885056189, 0.478628670499366, 0.568888888888889, 0.478628670499366, 0.236926885056189]
        let count = basis.modes.count
        var translation = [D3](repeating: .zero, count: count), rotation = translation
        var gram = [Double](repeating: 0, count: count * count)
        for i in nodes.indices {
            for j in nodes.indices {
                for k in nodes.indices {
                    let p = D3(nodes[i] * 0.5, nodes[j] * 0.01, nodes[k] * 0.125)
                    let dm = weights[i] * weights[j] * weights[k] * basis.mass / 8
                    let values = (0..<count).map { D3(basis.displacement(mode: $0, at: V3(p))) }
                    for m in 0..<count {
                        translation[m] += values[m] * dm
                        rotation[m] += p.crossed(with: values[m]) * dm
                        for n in 0...m { gram[m * count+n] += values[m].projected(on: values[n]) * dm }
                    }
                }
            }
        }
        for m in 0..<count {
            XCTAssertLessThan(translation[m].norm, 0.00001)
            XCTAssertLessThan(rotation[m].norm, 0.00001)
            for n in 0...m { XCTAssertEqual(gram[m * count+n], m == n ? 1.0 : 0.0, accuracy: 0.00001) }
        }
    }
}
