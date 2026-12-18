import XCTest
@testable import Meridian

/// Surfaces and strokes the sculpting tests share.
enum SculptFixtures {
    /// A ball of quads, `n` to each side of the cube it is blown up from.
    /// Its vertices are exact mirror images across all three axis planes.
    static func ball(_ n: Int, radius: Float = 1, center: V3 = .zero, round: Bool = true) throws -> PolyMesh {
        var index: [SIMD3<Int>: Int] = [:], positions: [V3] = [], faces: [[Int]] = []
        func vertex(_ c: SIMD3<Int>) -> Int {
            if let i = index[c] { return i }
            let p = V3(Float(2 * c.x - n), Float(2 * c.y - n), Float(2 * c.z - n)) / Float(n)
            index[c] = positions.count
            positions.append(center + (round ? normalized(p) : p) * radius)
            return positions.count - 1
        }
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            for side in [0, n] {
                for a in 0..<n {
                    for b in 0..<n {
                        func corner(_ da: Int, _ db: Int) -> Int {
                            var c = SIMD3<Int>.zero
                            c[axis] = side
                            c[u] = a + da
                            c[v] = b + db
                            return vertex(c)
                        }
                        let quad = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
                        faces.append(side == n ? quad : quad.reversed())
                    }
                }
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// A flat square sheet in the XZ plane facing +Y, `n` quads to a side, with an open border.
    static func sheet(_ n: Int, size: Float = 2) throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        for j in 0...n { for i in 0...n { positions.append(V3(Float(2 * i - n) / Float(n), 0, Float(2 * j - n) / Float(n)) * (size / 2)) } }
        for j in 0..<n {
            for i in 0..<n {
                let a = j * (n + 1) + i
                faces.append([a, a + n + 1, a + n + 2, a + 1])
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// Samples along a great circle of a ball about the origin: from angle `from` to `to`
    /// in the plane spanned by `a` and `b`, with the outward normal.
    static func arc(_ a: V3, _ b: V3, from: Float, to: Float, radius: Float = 1, count: Int = 9, pressure: Float = 1) -> [BrushSample] {
        (0..<count).map { i in
            let t = from + (to - from) * Float(i) / Float(max(1, count - 1))
            let n = normalized(a * cosf(t) + b * sinf(t))
            return BrushSample(n * radius, normal: n, pressure: pressure)
        }
    }

    /// For each vertex, the one at its mirror image across the plane x = 0.
    static func mirrorPairs(_ sculpt: Sculpt) -> [Int] {
        var at: [SIMD3<UInt32>: Int] = [:]
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3((p.x == 0 ? 0 : p.x).bitPattern, p.y.bitPattern, p.z.bitPattern) }
        let positions = sculpt.positions
        for (i, p) in positions.enumerated() { at[key(p)] = i }
        return positions.map { at[key(V3(-$0.x, $0.y, $0.z))] ?? -1 }
    }

    /// The same for a surface that is its own mirror image only to within `tolerance`, as a subdivided one
    /// is: the vertex nearest each vertex's mirror image, or -1 when none is that near.
    static func mirrorPairs(_ sculpt: Sculpt, within tolerance: Float) -> [Int] {
        let positions = sculpt.positions, cell = max(tolerance * 4, 1e-5)
        func key(_ p: V3) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }
        var at: [SIMD3<Int32>: [Int]] = [:]
        for (i, p) in positions.enumerated() { at[key(p), default: []].append(i) }
        return positions.map { p in
            let q = V3(-p.x, p.y, p.z), middle = key(q)
            var best = -1, least = tolerance
            for dx in Int32(-1)...1 {
                for dy in Int32(-1)...1 {
                    for dz in Int32(-1)...1 {
                        for i in at[middle &+ SIMD3(dx, dy, dz)] ?? [] where length(positions[i] - q) <= least {
                            least = length(positions[i] - q)
                            best = i
                        }
                    }
                }
            }
            return best
        }
    }

    /// How bumpy a surface is: the mean distance of a vertex from the middle of its neighbors, along its normal.
    static func roughness(_ s: Sculpt) -> Float {
        let view = s.view
        return (0..<s.vertexCount).map { abs(dot(view.average($0) - s.position($0), s.normal($0))) }.reduce(0, +) / Float(s.vertexCount)
    }

    /// How far a ball about the origin is from round: the spread of its vertices' distances from the middle.
    static func unevenness(_ s: Sculpt) -> Float {
        let radii = s.positions.map { length($0) }, mean = radii.reduce(0, +) / Float(radii.count)
        return (radii.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(radii.count)).squareRoot()
    }

    /// The largest distance any vertex moved between two states of one sculpt.
    static func largestMove(_ a: Sculpt, _ b: Sculpt) -> Float {
        zip(a.positions, b.positions).map { length($0 - $1) }.max() ?? 0
    }

    /// Fails unless every position, normal and mask is a number, normals are unit and the tree holds the surface.
    static func assertSound(_ s: Sculpt, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        var bad = 0
        for v in 0..<s.vertexSlotCount where s.isVertexAlive(v) {
            let p = s.position(v), n = s.normal(v), m = s.mask(v)
            if !(p.x.isFinite && p.y.isFinite && p.z.isFinite && abs(length(n) - 1) < 1e-3 && m >= 0 && m <= 1) { bad += 1 }
        }
        XCTAssertEqual(bad, 0, "\(what): vertices with a broken position, normal or mask", file: file, line: line)
        if let d = s.dynamic {
            var liveV = 0, liveF = 0
            for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 { liveV += 1 }
            for f in 0..<d.faceSlotCount where d.faces[f].x >= 0 { liveF += 1 }
            XCTAssertEqual(liveV, d.liveVertexCount, "\(what): liveVertexCount mismatch", file: file, line: line)
            XCTAssertEqual(liveF, d.liveFaceCount, "\(what): liveFaceCount mismatch", file: file, line: line)
            var normals = s
            normals.updateNormals(Array(0..<s.pageCount))
            let staleN = (0..<s.vertexSlotCount).filter { s.isVertexAlive($0) && normals.normal($0) != s.normal($0) }.count
            XCTAssertEqual(staleN, 0, "\(what): dynamic normals out of date", file: file, line: line)
            return
        }
        let view = s.view
        var stale = 0
        for p in 0..<s.pageCount {
            let box = view.box(p), kept = s.boxes[s.leafBase + p]
            if box.low != kept.low || box.high != kept.high { stale += 1 }
        }
        XCTAssertEqual(stale, 0, "\(what): pages whose box is out of date", file: file, line: line)
        var fresh = s
        fresh.refit(Array(0..<s.pageCount))
        XCTAssertTrue(fresh.boxes[1].low == s.boxes[1].low && fresh.boxes[1].high == s.boxes[1].high, "\(what): the tree is out of date", file: file, line: line)
        var normals = s
        normals.updateNormals(Array(0..<s.pageCount))
        XCTAssertEqual((0..<s.vertexCount).filter { normals.normal($0) != s.normal($0) }.count, 0, "\(what): normals out of date", file: file, line: line)
    }

    /// Folder for pictures to look at, when `MERIDIAN_SCULPT_PICTURES` names one. Tests that only draw skip without it.
    static var pictures: URL? {
        ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// A picture of a sculpt on the stage `previewAsset` uses, so it shows what an agent would see.
    static func picture(_ sculpt: Sculpt, yaw: Float = 0.26, pitch: Float = -0.065, zoom: Float = 1, target: V3? = nil,
                        size: Int = 640, color: V3 = V3(repeating: 0.52), raking: Bool = false, key: V3? = nil,
                        plain: Bool = false) throws -> Data {
        let (lo, hi) = sculpt.bounds
        var view = InspectionView(framing: lo, hi, yaw: yaw, pitch: pitch, zoom: zoom, width: size, height: size)
        if let target { view.target = target }
        let extent = (hi - lo).max(), scale = V3(repeating: 1 / extent), camera = view.camera
        let offset = -view.target * scale - V3(camera.position)
        // Faces are drawn in up to twelve lots so that the mask shows dark and face groups show as tints, unless `plain`.
        let tints = [V3(1, 1, 1), V3(1, 0.55, 0.45), V3(0.5, 0.8, 1), V3(0.6, 1, 0.55), V3(1, 0.9, 0.4), V3(0.85, 0.6, 1)]
        var lots = [(vertices: [Vertex], indices: [UInt32])](repeating: ([], []), count: 2 * tints.count)
        let positions = sculpt.positions, masks = sculpt.masks, groups = sculpt.faceGroups
        let normals = (0..<sculpt.vertexCount).map(sculpt.normal)
        for f in 0..<sculpt.faceCount {
            let c = sculpt.topology.faces[f], count = c.w < 0 ? 3 : 4
            var mask: Float = 0
            for k in 0..<count { mask += masks[Int(c[k])] }
            let lot = plain ? 0 : (mask / Float(count) > 0.5 ? tints.count : 0) + Int(groups[f]) % tints.count
            let first = UInt32(lots[lot].vertices.count)
            for k in 0..<count { lots[lot].vertices.append(Vertex(position: positions[Int(c[k])], normal: normals[Int(c[k])], uv: .zero)) }
            lots[lot].indices += [first, first + 1, first + 2]
            if count == 4 { lots[lot].indices += [first, first + 2, first + 3] }
        }
        var draws = lots.indices.filter { !lots[$0].indices.isEmpty }.map { lot -> Draw in
            let tint = color * tints[lot % tints.count] * (lot >= tints.count ? 0.3 : 1)
            return Draw(mesh: Mesh(vertices: lots[lot].vertices, indices: lots[lot].indices), material: Material(color: tint, roughness: 0.55),
                        offset: offset, scale: scale)
        }
        var wall = Material(color: .zero, roughness: 1, emission: V3(0.034, 0.043, 0.06))
        wall.emissionLight = false
        draws.append(Draw(mesh: Mesh.cube(), material: wall, offset: camera.forward * 10, scale: V3(25, 25, 0.01), yaw: view.yaw))
        let fill = PointLight(position: D3(1.7, 1.24, -0.77), color: V3(0.61, 0.77, 1), intensity: 12, radius: 6)
        // Light from the side shows relief that the stage's own light, close to the camera, flattens.
        // `key` places the light by hand: to the camera's right, up, and toward the camera.
        let aim = key ?? (raking ? V3(-0.85, 0.45, 0.3) : nil)
        let sun = aim.map { normalized(camera.right * $0.x + camera.up * $0.y - camera.forward * $0.z) } ?? normalized(V3(-0.5, 0.72, 0.87))
        var stage = RenderScene(camera: camera, draws: draws, sunDirection: sun,
                                sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0, lights: aim == nil ? [fill] : [])
        stage.shadowRadius = 2.8
        let settings = try RenderSettings(width: size, height: size)
        return SoftwareRenderer().render(stage, settings: settings).png(settings: settings, compress: true)
    }

    /// The surface itself with no renderer between: seen straight on along `direction`, lit from the upper left
    /// with no shadows. The left half of the picture shades each triangle flat, which shows every vertex out of
    /// place; the right half shades with the smooth normals the renderer uses.
    static func relief(_ sculpt: Sculpt, direction: V3, center: V3, span: Float, size: Int = 400) -> Data {
        let forward = normalized(direction), side = normalized(cross(forward, V3(0, 1, 0))), up = cross(side, forward)
        let light = normalized(-side * 0.6 + up * 0.5 - forward * 0.62)
        let rows = formParallelMap(size, threads: ProcessInfo.processInfo.activeProcessorCount) { y -> [UInt8] in
            var row = [UInt8](repeating: 40, count: 6 * size)
            for x in 0..<size {
                let u = (Float(x) + 0.5) / Float(size) - 0.5, v = 0.5 - (Float(y) + 0.5) / Float(size)
                let origin = center + (side * u + up * v) * span - forward * 100
                guard let hit = sculpt.raycast(from: origin, direction: forward, frontOnly: true) else { continue }
                let a = sculpt.position(Int(hit.vertices.x)), b = sculpt.position(Int(hit.vertices.y)), c = sculpt.position(Int(hit.vertices.z))
                var flat = normalized(cross(b - a, c - a))
                if dot(flat, forward) > 0 { flat = -flat }
                for (k, n) in [flat, hit.normal].enumerated() {
                    let shade = UInt8(min(255, 30 + 225 * max(0, dot(n, light)).squareRoot()))
                    for channel in 0..<3 { row[3 * (x + k * size) + channel] = shade }
                }
            }
            return row
        }
        return HDRFrame.png(width: 2 * size, height: size, rgb: rows.flatMap { $0 }, compress: true)
    }

    /// Write a picture when a folder was asked for. Returns where it went.
    @discardableResult
    static func show(_ sculpt: Sculpt, _ name: String, yaw: Float = 0.26, pitch: Float = -0.065, zoom: Float = 1, target: V3? = nil,
                     size: Int = 640, raking: Bool = false, key: V3? = nil, plain: Bool = false) throws -> URL? {
        guard let folder = pictures else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        try picture(sculpt, yaw: yaw, pitch: pitch, zoom: zoom, target: target, size: size, raking: raking, key: key, plain: plain)
            .write(to: url, options: .atomic)
        return url
    }
}
