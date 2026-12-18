import XCTest
@testable import Meridian

extension VoxelRemeshShapeTests {
    /// Separate patches as one triangle soup, each with its own vertices.
    private func patches(_ list: [[V3]], _ triangles: [[SIMD3<UInt32>]]) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for (points, tris) in zip(list, triangles) {
            let base = UInt32(vertices.count)
            vertices += points.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }
            for t in tris { indices += [t.x + base, t.y + base, t.z + base] }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// A unit cube of six loose faces, each pulled in from its edges so that neighbouring faces' edges stand `gap` apart.
    private func gappedCube(gap: Float) -> Mesh {
        let inset = gap / Float(2).squareRoot()
        var faces: [[V3]] = []
        for axis in 0..<3 {
            for side: Float in [-0.5, 0.5] {
                let u = (axis + 1) % 3, w = (axis + 2) % 3
                var quad: [V3] = []
                for (a, b): (Float, Float) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] {
                    var p = V3.zero
                    p[axis] = side
                    p[u] = a * (0.5 - inset)
                    p[w] = b * (0.5 - inset)
                    quad.append(p)
                }
                faces.append(side > 0 ? quad : quad.reversed())
            }
        }
        return patches(faces, Array(repeating: [SIMD3(0, 1, 2), SIMD3(0, 2, 3)], count: 6))
    }

    func testCubeOfFacesWithHairlineGapsIsASolid() throws {
        // At resolution 32 a voxel is 1/32 of the cube; faces whose edges are within one voxel join.
        let voxel: Float = 1.0 / 32
        for fraction: Float in [0.01, 0.3, 0.6, 0.95] {
            let result = try gappedCube(gap: fraction * voxel).voxelRemeshed(VoxelRemeshOptions(resolution: 32))
            XCTAssertEqual(result.joinedPieces, 6, "gap \(fraction) voxel")
            XCTAssertNil(result.shell, "gap \(fraction) voxel")
            XCTAssertTrue(result.mesh.isClosed)
            XCTAssertEqual(result.mesh.eulerCharacteristic, 2, "gap \(fraction) voxel")
            XCTAssertEqual(result.mesh.volume, 1, accuracy: 0.02, "gap \(fraction) voxel")
        }
        // Just past a voxel the faces stay loose sheets and get a wall each: a hollow box.
        let apart = try gappedCube(gap: 1.2 * voxel).voxelRemeshed(VoxelRemeshOptions(resolution: 32))
        XCTAssertEqual(apart.joinedPieces, 0)
        XCTAssertNotNil(apart.shell)
        XCTAssertLessThan(apart.mesh.volume, 0.5)
        // The same holds when the voxel comes from a face target or a size.
        let sized = try gappedCube(gap: 0.5 * voxel).voxelRemeshed(VoxelRemeshOptions(size: voxel))
        XCTAssertEqual(sized.joinedPieces, 6)
        XCTAssertEqual(sized.mesh.volume, 1, accuracy: 0.02)
        let targeted = try gappedCube(gap: 0.002).voxelRemeshed(VoxelRemeshOptions(faces: 6000))
        XCTAssertEqual(targeted.joinedPieces, 6)
        XCTAssertEqual(targeted.mesh.volume, 1, accuracy: 0.02)
    }

    func testBallCutIntoEightLooseOctantsIsASolid() throws {
        // Each octant moves out along its diagonal, opening a gap of half a voxel across every cut.
        let voxel: Float = 1.0 / 48, steps = 12
        var list: [[V3]] = [], tris: [[SIMD3<UInt32>]] = []
        for octant in 0..<8 {
            let sign = V3(octant & 1 == 0 ? 1 : -1, octant & 2 == 0 ? 1 : -1, octant & 4 == 0 ? 1 : -1)
            var points: [V3] = [], index: [[UInt32]] = []
            for i in 0...steps {
                var row: [UInt32] = []
                for j in 0...(steps - i) {
                    let k = steps - i - j
                    let p = normalized(V3(Float(i), Float(j), Float(k))) * 0.5 * sign + sign * (0.25 * voxel)
                    row.append(UInt32(points.count))
                    points.append(p)
                }
                index.append(row)
            }
            var faces: [SIMD3<UInt32>] = []
            for i in 0..<steps {
                for j in 0..<(steps - i) {
                    faces.append(SIMD3(index[i][j], index[i + 1][j], index[i][j + 1]))
                    if j + 1 < steps - i { faces.append(SIMD3(index[i + 1][j], index[i + 1][j + 1], index[i][j + 1])) }
                }
            }
            // Wind each patch outward.
            let t = faces[0], n = cross(points[Int(t.y)] - points[Int(t.x)], points[Int(t.z)] - points[Int(t.x)])
            if dot(n, points[Int(t.x)]) < 0 { faces = faces.map { SIMD3($0.x, $0.z, $0.y) } }
            list.append(points)
            tris.append(faces)
        }
        let result = try patches(list, tris).voxelRemeshed(VoxelRemeshOptions(resolution: 48))
        XCTAssertEqual(result.joinedPieces, 8)
        XCTAssertNil(result.shell)
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        // Between the ball of radius 0.5 and one grown by the octants' move of up to 0.43 voxel.
        XCTAssertGreaterThan(result.mesh.volume, 0.98 * 4 / 3 * .pi * 0.125)
        XCTAssertLessThan(result.mesh.volume, 1.01 * 4 / 3 * .pi * powf(0.5 + 0.433 * voxel, 3))
    }

    func testSlitInOnePieceCloses() throws {
        // A tall box whose front face has its own vertices a hair off its neighbours: one piece with a long slit.
        let box = try Mesh.cube().transformed(scale: V3(1, 4, 1))
        var vertices = box.vertices
        for i in vertices.indices where vertices[i].normal.z > 0.9 && vertices[i].position.x > 0.49 {
            vertices[i].position.x -= 1e-4
        }
        let slit = Mesh(vertices: vertices, indices: box.indices)
        let soup = try VoxelSoup([VoxelSoup.triangles(slit)])
        XCTAssertTrue(soup.sheet.allSatisfy { $0 }, "without joining, the slit's border makes the box a sheet")
        let result = try slit.voxelRemeshed(VoxelRemeshOptions(resolution: 32))
        XCTAssertNil(result.shell)
        XCTAssertEqual(result.joinedPieces, 0, "one piece, so nothing joins; its slit closes")
        XCTAssertEqual(result.mesh.eulerCharacteristic, 2)
        // As solid as the box without the slit.
        let whole = try box.voxelRemeshed(VoxelRemeshOptions(resolution: 32))
        XCTAssertEqual(result.mesh.volume, whole.mesh.volume, accuracy: 0.005 * whole.mesh.volume)
    }

    func testSheetsThatOnlyTouchOrCrossStaySheets() throws {
        let quad = [SIMD3<UInt32>(0, 1, 2), SIMD3(0, 2, 3)]
        let voxel: Float = 2.0 / 64
        // A T: a flat sheet with an upright one standing on its middle, touching and a hair below.
        for drop: Float in [0, 0.3 * voxel] {
            let top = [V3(-1, 0, -0.5), V3(1, 0, -0.5), V3(1, 0, 0.5), V3(-1, 0, 0.5)]
            let stem = [V3(0, -1, -0.5), V3(0, -1, 0.5), V3(0, -drop, 0.5), V3(0, -drop, -0.5)]
            let result = try patches([top, stem], [quad, quad]).voxelRemeshed(VoxelRemeshOptions(resolution: 64))
            XCTAssertEqual(result.joinedPieces, 0)
            XCTAssertNotNil(result.shell)
            XCTAssertEqual(result.mesh.volume, 3 * result.shell!, accuracy: 0.25 * 3 * result.shell!)
        }
        // Two leaf cards crossing, and a flag a hair from a pole.
        let a = [V3(-0.5, -0.5, 0), V3(0.5, -0.5, 0), V3(0.5, 0.5, 0), V3(-0.5, 0.5, 0)]
        let b = [V3(0, -0.5, -0.5), V3(0, -0.5, 0.5), V3(0, 0.5, 0.5), V3(0, 0.5, -0.5)]
        let cards = try patches([a, b], [quad, quad]).voxelRemeshed(VoxelRemeshOptions(resolution: 64))
        XCTAssertEqual(cards.joinedPieces, 0)
        XCTAssertNotNil(cards.shell)
        let ring = (0..<32).map { i -> V2 in V2(0.05 * cosf(Float(i) / 32 * 2 * .pi), -0.05 * sinf(Float(i) / 32 * 2 * .pi)) }
        let pole = try VoxelTestSolid(ring, height: 2, fromMiddle: true, sharpSides: false, yaw: 0, pitch: 0, roll: 0).mesh
        let flagVoxel: Float = 2.0 / 64
        let near = 0.05 + 0.3 * flagVoxel
        let flag = [V3(near, 0.2, 0), V3(near + 0.8, 0.2, 0), V3(near + 0.8, 0.9, 0), V3(near, 0.9, 0)]
        let flagMesh = Mesh(vertices: flag.map { Vertex(position: $0, normal: V3(0, 0, 1), uv: .zero) }, indices: [0, 1, 2, 0, 2, 3])
        let flown = try PolyMesh.voxelRemeshed([pole, flagMesh], VoxelRemeshOptions(resolution: 64))
        XCTAssertEqual(flown.joinedPieces, 0)
        XCTAssertNotNil(flown.shell)
    }
}
