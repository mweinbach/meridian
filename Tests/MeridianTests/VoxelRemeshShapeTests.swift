import XCTest
@testable import Meridian

/// Remeshing awkward inputs: soups, holes, sheets, cavities, flipped
/// windings, extreme sizes, and every option.
final class VoxelRemeshShapeTests: XCTestCase {
    private func soup(_ positions: [V3], _ triangles: [SIMD3<Int32>]) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for t in triangles {
            for i in 0..<3 {
                indices.append(UInt32(vertices.count))
                vertices.append(Vertex(position: positions[Int(t[i])], normal: V3(0, 1, 0), uv: .zero))
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    private func triangles(_ mesh: Mesh) -> ([V3], [SIMD3<Int32>]) { VoxelSoup.triangles(mesh) }

    private func torus(major: Float, minor: Float, segments: Int) -> Mesh {
        var positions: [V3] = [], faces: [SIMD3<Int32>] = []
        let ring = segments / 2
        for i in 0..<segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            for j in 0..<ring {
                let b = Float(j) / Float(ring) * 2 * .pi
                let r = major + minor * cosf(b)
                positions.append(V3(r * cosf(a), minor * sinf(b), r * sinf(a)))
            }
        }
        for i in 0..<segments {
            for j in 0..<ring {
                let p = Int32(i * ring + j), q = Int32((i + 1) % segments * ring + j)
                let p1 = Int32(i * ring + (j + 1) % ring), q1 = Int32((i + 1) % segments * ring + (j + 1) % ring)
                faces += [SIMD3(p, p1, q1), SIMD3(p, q1, q)]
            }
        }
        return soup(positions, faces)
    }

    /// Largest distance from any of `points` to the surface of `mesh`.
    private func farthest(_ points: [V3], from mesh: PolyMesh) -> Float {
        let tree = SurfaceTree(mesh)
        return points.reduce(0) { max($0, tree.closest(to: $1)?.distance ?? .infinity) }
    }

    func testCubeKeepsItsEdgesAndCornersWhenSharp() throws {
        let cube = try Mesh.cube().transformed(scale: V3(repeating: 2))
        let sharp = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 32, sharpAngle: 0.5))
        assertCleanSkin(sharp.mesh)
        XCTAssertEqual(sharp.mesh.eulerCharacteristic, 2)
        XCTAssertEqual(sharp.mesh.volume, 8, accuracy: 0.08)
        // Every vertex lies on the cube, and each corner has a vertex on it.
        let h = sharp.size
        for p in sharp.mesh.positions { XCTAssertEqual(max(abs(p.x), abs(p.y), abs(p.z)), 1, accuracy: 0.05 * h) }
        for corner in [V3(1, 1, 1), V3(-1, 1, 1), V3(1, -1, -1), V3(-1, -1, -1)] {
            XCTAssertLessThan(sharp.mesh.positions.map { length($0 - corner) }.min()!, 0.05 * h)
        }
        XCTAssertGreaterThan(sharp.mesh.sharp.filter { $0 }.count, 12 * 30)
        // Smooth rounds the edges off by less than a voxel.
        let smooth = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 32))
        assertCleanSkin(smooth.mesh)
        XCTAssertEqual(smooth.mesh.volume, 8, accuracy: 0.25)
        XCTAssertFalse(smooth.mesh.sharp.contains(true))
    }

    func testOverlappingShellsFuseIntoOne() throws {
        let ball = Mesh.sphere(segments: 64)
        let pair = try [ball.transformed(translation: V3(-0.5, 0, 0)), ball.transformed(translation: V3(0.5, 0, 0))]
        let result = try PolyMesh.voxelRemeshed(pair, VoxelRemeshOptions(resolution: 48))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        // Two unit balls a radius apart: twice the ball less the lens they share.
        let union = 2 * 4 / 3 * Float.pi - Float.pi * 5 / 12
        XCTAssertEqual(result.mesh.volume, union, accuracy: union * 0.02)
        XCTAssertNil(result.shell)
    }

    func testSoupAndFlippedFacesGiveTheSameSkinAsTheCleanMesh() throws {
        let (positions, faces) = triangles(Mesh.sphere(segments: 40))
        let options = VoxelRemeshOptions(resolution: 24)
        let clean = try PolyMesh.voxelRemeshed([soup(positions, faces)], options).mesh
        // Every third triangle wound the wrong way.
        let flipped = faces.enumerated().map { $0.offset % 3 == 0 ? SIMD3($0.element.x, $0.element.z, $0.element.y) : $0.element }
        XCTAssertEqual(try PolyMesh.voxelRemeshed([soup(positions, flipped)], options).mesh, clean)
        // The whole shell inside out still has the same inside.
        let inverted = faces.map { SIMD3($0.x, $0.z, $0.y) }
        let turned = try PolyMesh.voxelRemeshed([soup(positions, inverted)], options).mesh
        assertCleanSkin(turned)
        XCTAssertEqual(turned.volume, clean.volume, accuracy: clean.volume * 0.01)
    }

    func testSmallHoleClosesWithoutFlooding() throws {
        let (positions, faces) = triangles(Mesh.sphere(segments: 64))
        // Drop the triangles within 0.1 of the top: a hole about two voxels across.
        let kept = faces.filter { t in (0..<3).contains { positions[Int(t[$0])].y < 0.995 } }
        XCTAssertLessThan(kept.count, faces.count)
        let result = try PolyMesh.voxelRemeshed([soup(positions, kept)], VoxelRemeshOptions(resolution: 40))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        XCTAssertEqual(result.mesh.volume, 4 / 3 * .pi, accuracy: 0.1)
        XCTAssertNil(result.shell)
    }

    func testOpenSheetGetsAThicknessAndSaysSo() throws {
        let square = soup([V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1)], [SIMD3(0, 2, 1), SIMD3(0, 3, 2)])
        let result = try square.voxelRemeshed(VoxelRemeshOptions(resolution: 32))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        let shell = try XCTUnwrap(result.shell)
        XCTAssertEqual(shell, 1.5 * result.size, accuracy: 1e-6)
        XCTAssertEqual(result.mesh.volume, 4 * shell, accuracy: 4 * shell * 0.15)
        let ys = result.mesh.positions.map(\.y)
        XCTAssertGreaterThanOrEqual(ys.max()! - ys.min()!, 1.4 * result.size)
        // A thicker shell when asked; a thinner one is raised to the least.
        let thick = try square.voxelRemeshed(VoxelRemeshOptions(resolution: 32, shell: 0.25))
        XCTAssertEqual(thick.shell, 0.25)
        // A slab with a half-round rim along the square's eight metres of edge.
        XCTAssertEqual(thick.mesh.volume, 4 * 0.25 + 8 * .pi * 0.125 * 0.125 / 2, accuracy: 0.05)
        XCTAssertEqual(try square.voxelRemeshed(VoxelRemeshOptions(resolution: 32, shell: 0.001)).shell, 1.5 * result.size)
        // Without a shell nothing is left.
        XCTAssertThrowsError(try square.voxelRemeshed(VoxelRemeshOptions(resolution: 32, shell: 0)))
    }

    func testFoldedSheetAndOpenBowlGetAShellAndNoFill() throws {
        // Seen from the hollow of a fold or a bowl the winding number passes
        // one half; neither may be filled, and neither may tear.
        for (rise, resolution) in [(Float(0.4), 40), (2, 80)] {
            let folded = soup([V3(-1, 0, -1), V3(1, 0, -1), V3(1, rise, 1), V3(-1, 0, 1)], [SIMD3(0, 2, 1), SIMD3(0, 3, 2)])
            for shell: Float? in [nil, 0.2] {
                let result = try folded.voxelRemeshed(VoxelRemeshOptions(resolution: resolution, shell: shell))
                assertCleanSkin(result.mesh)
                XCTAssertEqual(result.mesh.eulerCharacteristic, 2, "rise \(rise), shell \(String(describing: shell))")
                // About the sheet's area times the shell, the rims rounding off a little.
                let area = 2 * length(cross(V3(2, rise, 2), V3(2, 0, 0))) / 2
                XCTAssertEqual(result.mesh.volume, area * result.shell!, accuracy: 0.15 * area * result.shell!)
            }
        }
        let sphere = Mesh.sphere(segments: 32)
        var lower: [UInt32] = []
        for t in stride(from: 0, to: sphere.indices.count, by: 3) {
            let corners = sphere.indices[t..<t + 3]
            if corners.reduce(Float(0), { $0 + sphere.vertices[Int($1)].position.y }) < 0 { lower += corners }
        }
        let bowl = try Mesh(vertices: sphere.vertices, indices: lower).voxelRemeshed(VoxelRemeshOptions(resolution: 40))
        assertCleanSkin(bowl.mesh)
        XCTAssertEqual(bowl.mesh.eulerCharacteristic, 2)
        // A shell over the half sphere's 2π m², not a filled half ball of 2.09 m³.
        XCTAssertEqual(bowl.mesh.volume, 2 * .pi * bowl.shell!, accuracy: 0.05 * 2 * .pi * bowl.shell!)
    }

    func testHollowBallKeepsItsCavityWhenTheInnerShellFacesIn() throws {
        let outer = Mesh.sphere(segments: 64)
        let (positions, faces) = triangles(Mesh.sphere(segments: 48))
        let inward = soup(positions.map { $0 * 0.5 }, faces.map { SIMD3($0.x, $0.z, $0.y) })
        let hollow = try PolyMesh.voxelRemeshed([outer, inward], VoxelRemeshOptions(resolution: 48))
        assertCleanSkin(hollow.mesh)
        XCTAssertEqual(hollow.mesh.eulerCharacteristic, 4)
        XCTAssertEqual(hollow.mesh.volume, 4 / 3 * .pi * (1 - 0.125), accuracy: 0.08)
        // Nested shells both facing out fill the cavity.
        let outward = soup(positions.map { $0 * 0.5 }, faces)
        let filled = try PolyMesh.voxelRemeshed([outer, outward], VoxelRemeshOptions(resolution: 48))
        assertCleanSkin(filled.mesh)
        XCTAssertEqual(filled.mesh.eulerCharacteristic, 2)
    }

    func testTorusKeepsItsHole() throws {
        let result = try torus(major: 1, minor: 0.35, segments: 96).voxelRemeshed(VoxelRemeshOptions(resolution: 48))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 0)
        let volume = 2 * Float.pi * Float.pi * 0.35 * 0.35
        XCTAssertEqual(result.mesh.volume, volume, accuracy: volume * 0.03)
    }

    func testThinWallNeedsVoxelsThinnerThanItself() throws {
        // A closed slab 0.02 thick: a third of a voxel at resolution 32 holds no lattice point.
        let slab = try Mesh.cube().transformed(scale: V3(2, 0.02, 2))
        XCTAssertThrowsError(try slab.voxelRemeshed(VoxelRemeshOptions(resolution: 32))) { error in
            XCTAssertTrue("\(error)".contains("smaller voxels"), "\(error)")
        }
        let result = try slab.voxelRemeshed(VoxelRemeshOptions(size: 0.008))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        XCTAssertEqual(result.mesh.volume, 0.08, accuracy: 0.008)
    }

    func testTinyAndHugeObjectsScaleTheSame() throws {
        let ball = Mesh.sphere(segments: 48)
        let unit = try ball.voxelRemeshed(VoxelRemeshOptions(resolution: 24)).mesh
        for scale: Float in [0.001, 1000] {
            let result = try ball.transformed(scale: V3(repeating: scale)).voxelRemeshed(VoxelRemeshOptions(resolution: 24))
            assertCleanSkin(result.mesh)
            XCTAssertEqual(result.mesh.faceCount, unit.faceCount)
            XCTAssertEqual(result.mesh.volume / (scale * scale * scale), unit.volume, accuracy: unit.volume * 1e-3)
        }
    }

    func testEmptyInputAndBadOptionsAreRefused() throws {
        XCTAssertThrowsError(try PolyMesh.voxelRemeshed([], VoxelRemeshOptions()))
        XCTAssertThrowsError(try Mesh(vertices: [], indices: []).voxelRemeshed())
        let ball = Mesh.sphere(segments: 16)
        for options in [VoxelRemeshOptions(size: 0.1, resolution: 8), VoxelRemeshOptions(resolution: 3),
                        VoxelRemeshOptions(resolution: 4096), VoxelRemeshOptions(size: 0), VoxelRemeshOptions(faces: 2),
                        VoxelRemeshOptions(sharpAngle: 4), VoxelRemeshOptions(project: 1.5), VoxelRemeshOptions(smooth: 101),
                        VoxelRemeshOptions(adaptivity: -0.1), VoxelRemeshOptions(symmetry: "w"), VoxelRemeshOptions(shell: -1),
                        VoxelRemeshOptions(threads: 0), VoxelRemeshOptions(project: .nan)] {
            XCTAssertThrowsError(try ball.voxelRemeshed(options), "\(options)")
        }
        // Too many voxels for the bounds.
        XCTAssertThrowsError(try ball.voxelRemeshed(VoxelRemeshOptions(size: 0.0001))) { error in
            XCTAssertTrue("\(error)".contains("voxel"), "\(error)")
        }
    }

    func testSymmetryMirrorsExactly() throws {
        // Two balls, one off to the side: the skin mirrors the positive side across x = 0.
        let ball = Mesh.sphere(segments: 48)
        let parts = try [ball.transformed(translation: V3(0.3, 0, 0)), ball.transformed(translation: V3(1.2, 0.4, 0), scale: V3(repeating: 0.5))]
        for sharp: Float? in [nil, 0.6] {
            let result = try PolyMesh.voxelRemeshed(parts, VoxelRemeshOptions(resolution: 40, sharpAngle: sharp, smooth: 2, symmetry: "x"))
            let mesh = result.mesh
            assertCleanSkin(mesh)
            var points = Set<[UInt32]>()
            for p in mesh.positions { points.insert([p.x.bitPattern, p.y.bitPattern, p.z.bitPattern]) }
            for p in mesh.positions where p.x != 0 {
                XCTAssertTrue(points.contains([(-p.x).bitPattern, p.y.bitPattern, p.z.bitPattern]), "\(p) has no mirror")
            }
            XCTAssertGreaterThan(mesh.positions.map(\.x).min()!, -1.8)
            XCTAssertLessThan(mesh.positions.map(\.x).max()!, 1.8)
        }
    }

    func testProjectingPullsTheSkinOntoTheInputWithoutFolds() throws {
        let cube = try Mesh.cube().transformed(scale: V3(repeating: 2))
        let cubeTree = SurfaceTree(cube)
        func error(_ mesh: PolyMesh) -> Float {
            mesh.positions.reduce(0) { $0 + cubeTree.closest(to: $1)!.distance } / Float(mesh.vertexCount)
        }
        let loose = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 24, smooth: 4))
        let pulled = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 24, project: 1, smooth: 4))
        assertCleanSkin(pulled.mesh)
        XCTAssertLessThan(error(pulled.mesh), 0.5 * error(loose.mesh))
        XCTAssertEqual(pulled.mesh.volume, 8, accuracy: 0.2)
    }

    func testSmoothingKeepsVolumeAndClosure() throws {
        let ball = Mesh.sphere(segments: 64)
        let result = try ball.voxelRemeshed(VoxelRemeshOptions(resolution: 32, smooth: 10))
        assertCleanSkin(result.mesh)
        XCTAssertEqual(result.mesh.volume, 4 / 3 * .pi, accuracy: 0.08)
    }

    func testAdaptivityMergesFlatAreas() throws {
        let cube = try Mesh.cube().transformed(scale: V3(repeating: 2))
        let even = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 32, sharpAngle: 0.5))
        let merged = try cube.voxelRemeshed(VoxelRemeshOptions(resolution: 32, sharpAngle: 0.5, adaptivity: 1))
        assertCleanSkin(merged.mesh)
        XCTAssertEqual(merged.mesh.eulerCharacteristic, 2)
        XCTAssertLessThan(merged.mesh.faceCount, even.mesh.faceCount / 2)
        XCTAssertEqual(merged.mergedFaces, even.mesh.faceCount - merged.mesh.faceCount)
        XCTAssertEqual(merged.mesh.volume, 8, accuracy: 0.1)
        // Curved areas merge less than flat ones.
        let ball = try Mesh.sphere(segments: 64).voxelRemeshed(VoxelRemeshOptions(resolution: 32, adaptivity: 0.3))
        assertCleanSkin(ball.mesh)
        XCTAssertEqual(ball.mesh.volume, 4 / 3 * .pi, accuracy: 0.08)
    }

    func testFaceTargetAndPlan() throws {
        let ball = try PolyMesh(Mesh.sphere(segments: 64))
        for target in [2000, 20000] {
            let options = VoxelRemeshOptions(faces: target)
            let plan = try ball.voxelRemeshPlan(options)
            let result = try ball.voxelRemeshed(options)
            XCTAssertEqual(Float(result.mesh.faceCount), Float(target), accuracy: Float(target) * 0.1)
            XCTAssertEqual(plan.size, result.size)
            XCTAssertEqual(plan.cells, result.cells)
            XCTAssertEqual(Float(plan.faces), Float(result.mesh.faceCount), accuracy: Float(target) * 0.1)
            XCTAssertGreaterThan(plan.meshBytes, 0)
            XCTAssertGreaterThan(plan.polygonBytes, 0)
        }
    }

    func testOneSidedDistancesToTheInputStayUnderAVoxel() throws {
        let parts = try [Mesh.sphere(segments: 64), Mesh.cube().transformed(translation: V3(0.8, 0.2, 0), scale: V3(repeating: 1.2))]
        let result = try PolyMesh.voxelRemeshed(parts, VoxelRemeshOptions(resolution: 48, sharpAngle: 0.6))
        assertCleanSkin(result.mesh)
        // From the skin to the input, and from the input's outer surface to the skin.
        let input = SurfaceTree(positions: try Mesh.merged(parts).vertices.map(\.position), triangles: try Mesh.merged(parts).indices.chunked())
        let toInput = result.mesh.positions.reduce(Float(0)) { max($0, input.closest(to: $1)!.distance) }
        XCTAssertLessThan(toInput, 0.3 * result.size)
        let ballOutside = triangles(Mesh.sphere(segments: 64)).0.filter { p in
            let q = p - V3(0.8, 0.2, 0)
            return max(abs(q.x), abs(q.y), abs(q.z)) > 0.6 + result.size
        }
        XCTAssertLessThan(farthest(ballOutside, from: result.mesh), 0.3 * result.size)
    }
}

private extension Array where Element == UInt32 {
    func chunked() -> [SIMD3<Int32>] {
        stride(from: 0, to: count, by: 3).map { SIMD3(Int32(self[$0]), Int32(self[$0 + 1]), Int32(self[$0 + 2])) }
    }
}
