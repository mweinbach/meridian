import XCTest
@testable import Meridian

/// A closed prism turned off the lattice, with the edges and corners it should keep.
struct VoxelTestSolid {
    let mesh: Mesh
    let edges: [(V3, V3)]
    let corners: [V3]
    let volume: Float

    /// A profile in xz extruded along y and turned. The caps fan from the
    /// profile's first point, or with `fromMiddle` from its middle. With
    /// `sharpSides` the side edges and the profile's corners are kept too.
    init(_ profile: [V2], height: Float, fromMiddle: Bool = false, sharpSides: Bool, yaw: Float, pitch: Float, roll: Float) throws {
        var positions: [V3] = [], indices: [UInt32] = []
        let n = profile.count
        func add(_ p: V3) -> UInt32 {
            positions.append(p)
            return UInt32(positions.count - 1)
        }
        let bottom = profile.map { add(V3($0.x, -height / 2, $0.y)) }, top = profile.map { add(V3($0.x, height / 2, $0.y)) }
        if fromMiddle {
            let middle = profile.reduce(V2.zero, +) / Float(n)
            let ct = add(V3(middle.x, height / 2, middle.y)), cb = add(V3(middle.x, -height / 2, middle.y))
            for i in 0..<n { indices += [ct, top[(i + 1) % n], top[i], cb, bottom[i], bottom[(i + 1) % n]] }
        } else {
            for i in 1..<(n - 1) { indices += [top[0], top[i + 1], top[i], bottom[0], bottom[i], bottom[i + 1]] }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            indices += [bottom[i], top[i], top[j], bottom[i], top[j], bottom[j]]
        }
        var signed: Float = 0
        for t in stride(from: 0, to: indices.count, by: 3) {
            signed += dot(positions[Int(indices[t])], cross(positions[Int(indices[t + 1])], positions[Int(indices[t + 2])]))
        }
        if signed < 0 { for t in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(t + 1, t + 2) } }
        let raw = Mesh(vertices: positions.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) }, indices: indices)
        mesh = try raw.transformed(yaw: yaw, pitch: pitch, roll: roll)
        let moved = mesh.vertices.map(\.position)
        var edges: [(V3, V3)] = []
        for i in 0..<n {
            let j = (i + 1) % n
            edges.append((moved[Int(bottom[i])], moved[Int(bottom[j])]))
            edges.append((moved[Int(top[i])], moved[Int(top[j])]))
            if sharpSides { edges.append((moved[Int(bottom[i])], moved[Int(top[i])])) }
        }
        self.edges = edges
        corners = sharpSides ? (bottom + top).map { moved[Int($0)] } : []
        var area: Float = 0
        for i in 0..<n { area += profile[i].x * profile[(i + 1) % n].y - profile[i].y * profile[(i + 1) % n].x }
        volume = abs(area) / 2 * height
    }

    static func brick() throws -> VoxelTestSolid {
        try VoxelTestSolid([V2(-0.5, -0.5), V2(0.5, -0.5), V2(0.5, 0.5), V2(-0.5, 0.5)], height: 0.4, sharpSides: true,
                           yaw: 0.5, pitch: 0.3, roll: 0.2)
    }

    /// An L whose inner corner is a reflex edge.
    static func bracket() throws -> VoxelTestSolid {
        let l = [V2(0, 0), V2(1, 0), V2(1, 0.3), V2(0.3, 0.3), V2(0.3, 1), V2(0, 1)].map { V2($0.x - 0.4, 0.4 - $0.y) }.reversed()
        return try VoxelTestSolid(Array(l), height: 0.5, sharpSides: true, yaw: 0.7, pitch: 0.45, roll: 0.25)
    }

    /// A cylinder of 96 sides, whose cap rims are the only sharp edges.
    static func cylinder() throws -> VoxelTestSolid {
        let circle = (0..<96).map { i -> V2 in
            let a = Float(i) / 96 * 2 * .pi
            return V2(0.4 * cosf(a), -0.4 * sinf(a))
        }
        return try VoxelTestSolid(circle, height: 0.7, fromMiddle: true, sharpSides: false, yaw: 0.35, pitch: 0.6, roll: 0.15)
    }

    /// Farthest point of the true edges from the result, sampled every tenth of a voxel, and of the corners, in voxels.
    func misses(_ result: PolyMesh, voxel h: Float) -> (edge: Float, corner: Float) {
        let tree = SurfaceTree(result)
        var edge: Float = 0, corner: Float = 0
        for (a, b) in edges {
            let count = max(2, Int(length(b - a) / (0.1 * h)))
            for k in 1..<count { edge = max(edge, tree.closest(to: a + (b - a) * (Float(k) / Float(count)))!.distance / h) }
        }
        for c in corners { corner = max(corner, tree.closest(to: c)!.distance / h) }
        return (edge, corner)
    }

    /// Quads with a corner turned against the quad or split into two halves facing apart. A corner whose sides
    /// run on in a line, as three vertices on a crease do, is straight, not turned.
    static func folds(_ mesh: PolyMesh) -> Int {
        var count = 0
        for f in 0..<mesh.faceCount {
            let q = mesh.faceVertices(f).map { mesh.positions[$0] }
            guard q.count == 4 else { continue }
            let n = cross(q[2] - q[0], q[3] - q[1])
            var c = [V3](repeating: .zero, count: 4), straight = [false, false, false, false], turned = false
            for i in 0..<4 {
                let a = q[(i + 1) % 4] - q[i], b = q[(i + 3) % 4] - q[i]
                c[i] = cross(a, b)
                straight[i] = dot(a, b) < 0 && length(c[i]) <= 0.17 * length(a) * length(b)
                if !(dot(c[i], n) > 0) && !straight[i] { turned = true }
            }
            if !straight[1] && !straight[3] && !(dot(c[1], c[3]) > 0) { turned = true }
            if !straight[0] && !straight[2] && !(dot(c[0], c[2]) > 0) { turned = true }
            if turned { count += 1 }
        }
        return count
    }
}

extension VoxelRemeshShapeTests {
    func testFeaturesAcrossTheLatticeKeepTheirEdgesAndCorners() throws {
        // Edges within a tenth of a voxel and corners within 0.15, flat quads, and the volume within 0.2%.
        for (name, solid) in [("brick", try VoxelTestSolid.brick()), ("bracket", try .bracket()), ("cylinder", try .cylinder())] {
            let result = try solid.mesh.voxelRemeshed(VoxelRemeshOptions(resolution: 64, sharpAngle: 30 * .pi / 180, threads: 4))
            let (edge, corner) = solid.misses(result.mesh, voxel: result.size)
            XCTAssertLessThanOrEqual(edge, 0.1, "\(name) edge \(edge)")
            XCTAssertLessThanOrEqual(corner, 0.15, name)
            XCTAssertEqual(VoxelTestSolid.folds(result.mesh), 0, name)
            XCTAssertEqual(result.mesh.volume / solid.volume, 1, accuracy: 0.002, name)
            XCTAssertTrue(result.mesh.isClosed, name)
            XCTAssertEqual(result.mesh.eulerCharacteristic, 2, name)
        }
        // Without sharpAngle the brick's edges round over by most of a voxel.
        let brick = try VoxelTestSolid.brick()
        let smooth = try brick.mesh.voxelRemeshed(VoxelRemeshOptions(resolution: 64, threads: 4))
        XCTAssertGreaterThan(brick.misses(smooth.mesh, voxel: smooth.size).edge, 0.3)
    }

    func testFeatureFitIsTheSameOnAnyThreadCount() throws {
        let bracket = try VoxelTestSolid.bracket()
        let one = try bracket.mesh.voxelRemeshed(VoxelRemeshOptions(resolution: 48, sharpAngle: 0.5, threads: 1))
        let many = try bracket.mesh.voxelRemeshed(VoxelRemeshOptions(resolution: 48, sharpAngle: 0.5, threads: 7))
        XCTAssertEqual(one.mesh.positions, many.mesh.positions)
        XCTAssertEqual(one.mesh.corners, many.mesh.corners)
        XCTAssertEqual(one.heldVertices, many.heldVertices)
    }

    func testEvenFeaturesSpacesLineVerticesAndLeavesAnAlignedBoxAlone() throws {
        func spacing(_ solid: Mesh, _ options: VoxelRemeshOptions, even: Bool) throws -> (spread: Float, skin: VoxelSkin) {
            let remesher = try VoxelRemesher(VoxelSoup([VoxelSoup.triangles(solid)]), options)
            let cell = try remesher.size()
            let made = try remesher.field(cell: cell, repair: true)
            var skin = made.extract(sharp: options.sharpAngle, tree: remesher.tree)
            skin.fitted = skin.positions
            let finish = VoxelFinish(tree: remesher.tree, cell: cell, axis: nil, lattice: made.field.lattice, threads: 4, flipped: false)
            let moved = finish.unfoldFeatures(&skin)
            if even { _ = finish.evenFeatures(&skin, held: moved, sharpAngle: options.sharpAngle!) }
            // Lengths of quad sides joining two vertices on one feature line, relative to their mean.
            var spans: [Float] = []
            for q in skin.quads {
                for i in 0..<4 {
                    let a = Int(q[i]), b = Int(q[(i + 1) % 4])
                    guard a < b, skin.lines[a] != .zero, skin.lines[b] != .zero, abs(dot(skin.lines[a], skin.lines[b])) > 0.99 else { continue }
                    spans.append(length(skin.positions[a] - skin.positions[b]))
                }
            }
            let mean = spans.reduce(0, +) / Float(spans.count)
            let spread = (spans.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(spans.count)).squareRoot() / mean
            return (spread, skin)
        }
        let options = VoxelRemeshOptions(resolution: 64, sharpAngle: 30 * .pi / 180, threads: 4)
        let brick = try VoxelTestSolid.brick().mesh
        let before = try spacing(brick, options, even: false), after = try spacing(brick, options, even: true)
        XCTAssertGreaterThan(before.spread, 0.3)
        XCTAssertLessThan(after.spread, 0.75 * before.spread)
        // Every vertex on a line stays on it.
        let tree = SurfaceTree(brick)
        for v in after.skin.positions.indices where after.skin.lines[v] != .zero {
            XCTAssertLessThan(tree.closest(to: after.skin.positions[v])!.distance, 1e-4)
        }
        // On a box along the lattice's axes the vertices are already even and none moves.
        for (box, boxOptions) in [(try Mesh.cube().transformed(scale: V3(repeating: 2)), VoxelRemeshOptions(resolution: 32, sharpAngle: 0.5)),
                                  (try Mesh.cube().transformed(translation: V3(0.13, 0.07, -0.21), scale: V3(2, 1, 0.6)),
                                   VoxelRemeshOptions(resolution: 37, sharpAngle: 0.5))] {
            XCTAssertEqual(try spacing(box, boxOptions, even: false).skin.positions, try spacing(box, boxOptions, even: true).skin.positions)
        }
    }
}
