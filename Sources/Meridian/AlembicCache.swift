import Foundation

/// Consecutive samples share one triangle buffer only while their original
/// point correspondence, polygon boundaries and winding agree.
struct AlembicCache: Sendable {
    static let clip = "Alembic"
    let tracks: [Track]
    let start, duration: Double
    let warnings: [String]

    struct Track: Sendable {
        let name: String
        let times: [Double]
        let frames: [Mesh]

        static func interpolate(_ a: Mesh, _ b: Mesh, _ t: Float) -> Mesh {
            if t <= 0 { return a }
            if t >= 1 { return b }
            // A cut can reorder points without changing the triangle count.
            // Hold the outgoing sample even during a clip crossfade.
            guard a.topology === b.topology else { return a }
            let second = b.vertices
            var vertices = a.vertices
            for i in vertices.indices {
                let v = vertices[i]
                vertices[i].position = mix(v.position, second[i].position, t)
                vertices[i].normal = normalized(mix(v.normal, second[i].normal, t))
                vertices[i].uv = v.uv + (second[i].uv - v.uv) * t
            }
            return Mesh(deforming: a, vertices: vertices)
        }

        func sample(_ time: Double) -> Model.Part {
            var lo = 0, hi = times.count
            while lo + 1 < hi {
                let mid = (lo + hi) / 2
                // The entity clip clock uses Float seconds, while Ogawa stores
                // Double. An exact tick rounded down to Float still owns its cut.
                if times[mid] <= time || Float(times[mid] - times[0]) == Float(time - times[0]) { lo = mid }
                else { hi = mid }
            }
            var mesh = frames[lo]
            if hi < frames.count, time > times[lo] {
                let t = Float((time - times[lo]) / (times[hi] - times[lo]))
                mesh = Self.interpolate(mesh, frames[hi], t)
            }
            return Model.Part(mesh: mesh, material: Material(), nodeName: name)
        }
    }

    init(_ data: Data) throws {
        let archive = try ABCArchive(data)
        var budget = 8_388_608
        tracks = try archive.meshes.map { try $0.decode(budget: &budget) }
        let cuts = tracks.filter { track in
            zip(track.frames, track.frames.dropFirst()).contains { $0.topology !== $1.topology }
        }
        warnings = archive.warnings + cuts.map { "\($0.name) changes connectivity or UV indexing. Playback holds the preceding mesh until each cut." }
        let animated = tracks.filter { $0.times.count > 1 }
        let first = animated.compactMap { $0.times.first }.min() ?? 0
        start = first
        duration = (animated.compactMap { $0.times.last }.max() ?? first) - first
        guard start.isFinite, duration.isFinite, duration <= 86_400 else { throw ModelingError("Alembic exceeds 24 hours of animation") }
    }

    func parts(for pose: PoseSample, rest: [Model.Part]) -> [Model.Part] {
        func baked(_ key: ClipSample) -> [Model.Part] {
            key.clip == Self.clip ? sample(key.time, loop: key.loop) : rest
        }
        let current = baked(pose.current)
        guard let previous = pose.previous, pose.weight < 1 else { return current }
        let old = baked(previous)
        return zip(old, current).map { a, b in
            let mesh = Track.interpolate(a.mesh, b.mesh, pose.weight)
            return Model.Part(mesh: mesh, material: b.material, nodeName: b.nodeName)
        }
    }

    func sample(_ time: Float, loop: Bool) -> [Model.Part] {
        var seconds = time.isFinite ? Double(time) : 0
        if loop && duration > 0 {
            seconds.formTruncatingRemainder(dividingBy: duration)
            if seconds < 0 { seconds += duration }
        }
        return tracks.map { $0.sample(start + seconds) }
    }
}

extension ABCMeshSource {
    func decode(budget: inout Int) throws -> AlembicCache.Track {
        guard let positions = properties["P"], let faces = properties[".faceCounts"], let corners = properties[".faceIndices"] else {
            throw ModelingError("Alembic \(path) lacks P, .faceCounts or .faceIndices")
        }
        var times = Set<Double>()
        let channels = [positions, faces, corners, properties["N"], properties["N.indices"], properties["uv"], properties["uv.indices"]]
        for property in channels + transforms.map({ $0[".vals"] }) {
            if let property, property.times.count > 1 { times.formUnion(property.times) }
        }
        let clock = times.isEmpty ? [positions.times[0]] : times.sorted()

        // GeomParams may be indexed independently of the position stream.
        func attribute(_ name: String, width: Int, time: Double, counts: [Int32], indices: [Int]) throws -> [Float]? {
            guard let field = properties[name] else { return nil }
            guard field.bytes(at: time) <= 128 << 20 else { throw ModelingError("Oversized Alembic attribute") }
            let values = try field.values(Float.self, pod: 10, extent: width, sample: field.index(at: time))
            guard values.allSatisfy(\.isFinite) else { throw ModelingError("Non-finite \(name) in \(path)") }
            var lookup: [Int]
            switch field.metadata.split(separator: ";").first(where: { $0.hasPrefix("geoScope=") }) {
            case "geoScope=fvr": lookup = Array(indices.indices)
            case "geoScope=uni": lookup = counts.enumerated().flatMap { Array(repeating: $0.offset, count: Int($0.element)) }
            case "geoScope=con": lookup = Array(repeating: 0, count: indices.count)
            default: lookup = indices
            }
            if let table = properties[name + ".indices"] {
                guard table.bytes(at: time) <= 32 << 20 else { throw ModelingError("Oversized Alembic attribute indices") }
                let map = try table.values(UInt32.self, pod: 5, extent: 1, sample: table.index(at: time))
                guard lookup.allSatisfy(map.indices.contains) else { throw ModelingError("Invalid \(name) index count in \(path)") }
                lookup = lookup.map { Int(map[$0]) }
            }
            guard lookup.allSatisfy({ $0 < values.count / width }) else { throw ModelingError("Invalid \(name) values in \(path)") }
            return lookup.flatMap { values[($0 * width)..<(($0 + 1) * width)] }
        }

        var frames: [Mesh] = []
        var previousCounts: [Int32] = [], previousIndices: [Int] = []
        var previousPoints = 0, previousMirror = false
        for (frame, time) in clock.enumerated() {
            try Task.checkCancellation()
            guard faces.bytes(at: time) <= budget * 4 / 3, corners.bytes(at: time) <= budget * 4,
                  positions.bytes(at: time) <= budget * 12 else {
                throw ModelingError("Alembic cache exceeds 8M sampled corners. Shorten the range or decimate the mesh.")
            }
            let counts = try faces.values(Int32.self, pod: 6, extent: 1, sample: faces.index(at: time))
            let indices = try corners.values(Int32.self, pod: 6, extent: 1, sample: corners.index(at: time)).map(Int.init)
            guard !counts.isEmpty, counts.allSatisfy({ (3...512).contains($0) }),
                  counts.reduce(0, { $0 + Int($1) }) == indices.count else {
                throw ModelingError("Alembic \(path) has invalid polygon counts at \(time)s")
            }
            let xyz = try positions.values(Float.self, pod: 10, extent: 3, sample: positions.index(at: time))
            let pointCount = xyz.count / 3
            guard xyz.count == pointCount * 3, xyz.allSatisfy(\.isFinite), indices.allSatisfy({ $0 >= 0 && $0 < pointCount }) else {
                throw ModelingError("Alembic \(path) has invalid points or connectivity at \(time)s")
            }
            budget -= max(pointCount, indices.count)
            let matrix = try transform(at: time)
            let normal = matrix.normals
            let uv = try attribute("uv", width: 2, time: time, counts: counts, indices: indices)
            let authored = try attribute("N", width: 3, time: time, counts: counts, indices: indices)
            var vertices: [Vertex] = []
            vertices.reserveCapacity(indices.count)
            for (corner, point) in indices.enumerated() {
                let offset = point * 3
                let p = matrix.point(V3(xyz[offset], xyz[offset + 1], xyz[offset + 2]))
                guard dot(p, p).isFinite else { throw ModelingError("Non-finite Alembic point in \(path)") }
                var n = V3.zero, tex = V2.zero
                if let authored {
                    let i = corner * 3
                    n = normalized(normal.matrix.direction(V3(authored[i], authored[i + 1], authored[i + 2])))
                    guard dot(n, n).isFinite else { throw ModelingError("Invalid Alembic normal in \(path)") }
                }
                if let uv { tex = V2(uv[corner * 2], 1 - uv[corner * 2 + 1]) }
                vertices.append(Vertex(position: p, normal: n, uv: tex))
            }
            let seam = frame > 0 && properties["uv.indices"]?.changed(from: clock[frame - 1], to: time) == true
            let compatible = !seam && pointCount == previousPoints && counts == previousCounts
                && indices == previousIndices && normal.reversed == previousMirror
            let shared = compatible ? frames.last : nil
            let topology = try shared?.indices ?? triangulate(counts, vertices, mirrored: normal.reversed)
            if authored == nil {
                for j in stride(from: 0, to: topology.count, by: 3) {
                    let a = Int(topology[j]), b = Int(topology[j + 1]), c = Int(topology[j + 2])
                    let ab = vertices[b].position - vertices[a].position, ac = vertices[c].position - vertices[a].position
                    let n = cross(ab, ac)
                    vertices[a].normal += n
                    vertices[b].normal += n
                    vertices[c].normal += n
                }
                for i in vertices.indices { vertices[i].normal = normalized(vertices[i].normal) }
            }
            if let shared { frames.append(Mesh(deforming: shared, vertices: vertices)) }
            else { frames.append(Mesh(vertices: vertices, indices: topology)) }
            previousCounts = counts
            previousIndices = indices
            previousPoints = pointCount
            previousMirror = normal.reversed
        }
        return AlembicCache.Track(name: path, times: clock, frames: frames)
    }

    private func triangulate(_ counts: [Int32], _ vertices: [Vertex], mirrored: Bool) throws -> [UInt32] {
        var offset = 0, triangles: [UInt32] = []
        for size in counts {
            let face = offset..<(offset + Int(size))
            offset = face.upperBound
            // Alembic's front winding is clockwise. A reflected parent
            // already reversed it. Project concave polygons before ear clipping.
            let ids = mirrored ? Array(face) : Array(face.reversed())
            if size == 3 { triangles += ids.map(UInt32.init); continue }
            var n = V3.zero
            for j in ids.indices { n += cross(vertices[ids[j]].position, vertices[ids[(j + 1) % ids.count]].position) }
            let drop = (0..<3).max { abs(n[$0]) < abs(n[$1]) } ?? 2
            let x = (drop + 1) % 3, y = (drop + 2) % 3
            var polygon = ids.map { id in
                let p = vertices[id].position
                return ProjectedCorner(x: Double(p[x]), y: Double(p[y]), index: UInt32(id))
            }
            let start = triangles.count
            if n[drop] < 0 { polygon.reverse() }
            try ProjectedCorner.triangulate(&polygon, into: &triangles)
            if n[drop] < 0 {
                for i in stride(from: start, to: triangles.count, by: 3) { triangles.swapAt(i, i + 1) }
            }
        }
        return triangles
    }

    private func transform(at time: Double) throws -> GLTFAffine {
        var world = GLTFAffine.identity
        for layer in transforms {
            guard let ops = layer[".ops"] else { continue }
            guard ops.samples.count == 1, let data = layer[".vals"] else { throw ModelingError("Unsupported Alembic transform stack in \(path)") }
            let codes = try ops.values(UInt8.self, pod: 1)
            guard codes.count <= 1024, data.samples.allSatisfy({ $0.count <= 1024 * 16 * 8 }) else {
                throw ModelingError("Oversized Alembic transform in \(path)")
            }
            let values = try data.values(Double.self, pod: 11, sample: data.index(at: time)).map(Float.init)
            var i = 0
            for op in codes {
                let type = op >> 4
                let count = [3, 3, 4, 16, 1, 1, 1]
                guard type < 7, i + count[Int(type)] <= values.count else { throw ModelingError("Invalid Xform channels in \(path)") }
                let next = i + count[Int(type)]
                let v = Array(values[i..<next])
                i = next
                var local = GLTFAffine.identity
                switch type {
                case 0: local.x.x = v[0]; local.y.y = v[1]; local.z.z = v[2]
                case 1: local.t = V3(v[0], v[1], v[2])
                case 3:
                    guard v[3] == 0, v[7] == 0, v[11] == 0, v[15] == 1 else { throw ModelingError("Projective Alembic Xform in \(path)") }
                    local.x = V3(v[0], v[1], v[2])
                    local.y = V3(v[4], v[5], v[6])
                    local.z = V3(v[8], v[9], v[10])
                    local.t = V3(v[12], v[13], v[14])
                default:
                    let axis = type == 2 ? normalized(V3(v[0], v[1], v[2])) : [local.x, local.y, local.z][Int(type) - 4]
                    let half = v.last! * (.pi / 360)
                    local = .trs(.zero, V4(axis * sinf(half), cosf(half)), V3(repeating: 1))
                }
                world = world.applied(to: local)
            }
            guard i == values.count else { throw ModelingError("Unexpected Alembic Xform channels in \(path)") }
        }
        return world
    }
}
