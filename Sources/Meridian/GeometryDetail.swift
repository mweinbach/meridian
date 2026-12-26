import Foundation

/// An immutable alternative for rasterization. Error is an upper bound
/// on the displacement of a source vertex through the chain, in mesh units.
public struct GeometryDetailLevel: Sendable {
    public let mesh: Mesh
    public let error: Float
}

extension Mesh {
    static let detailTriangleThreshold = 131_072

    private var payloadBytes: Int {
        vertices.count * MemoryLayout<Vertex>.stride + indices.count * MemoryLayout<UInt32>.stride
    }

    /// Build once on static import. Share the original arrays and topology
    /// with the caller and keep at most half their size or 32 MiB of levels.
    /// Never build a new level while constructing a frame.
    public func preparingDetail() -> Mesh {
        guard rasterPartition == nil, indices.count / 3 >= Self.detailTriangleThreshold, topology.strandColumns == 0,
              vertices.count <= 8_388_608, indices.count <= 25_165_824 else { return self }
        var budget = min(payloadBytes / 2, 32 * 1024 * 1024) - RasterPartition.storageBytes(indices: indices.count)
        var levels = [GeometryDetailLevel]()
        var source = self, error: Float = 0
        // Unshared flat corners cannot be clustered across their hard edges,
        // but the software renderer can still skip blocks outside the lens.
        while source.indices.count / 3 >= 4096, source.vertices.count < source.indices.count / 3,
              let next = source.detailStep(budget: budget) {
            error += next.error
            levels.append(GeometryDetailLevel(mesh: next.mesh, error: error))
            budget -= next.mesh.payloadBytes
            source = next.mesh
        }
        return Mesh(sharing: self, detailLevels: levels, partition: RasterPartition(self))
    }

    /// A rigid transform or UV projection must affect the whole chain.
    /// Arbitrary deformations, in contrast, discard the precomputed levels.
    func carryingDetail(from source: Mesh, stretch: Float = 1, position: ((V3) -> V3)? = nil,
                        transform: (Mesh) -> Mesh) -> Mesh {
        guard let original = source.rasterPartition else { return self }
        let levels = source.detailLevels.map { GeometryDetailLevel(mesh: transform($0.mesh), error: $0.error * stretch) }
        let partition: RasterPartition
        if let position { partition = original.transformed(position) }
        else if topology === source.topology { partition = original }
        else { partition = RasterPartition(self) }
        return Mesh(sharing: self, detailLevels: levels, partition: partition)
    }

    // Unlike offline scan clustering, draw-time alternatives must meet an
    // unreduced adjacent part exactly. Keep all open boundaries fixed, join
    // only indexed neighbors and stop once the boundary dominates the cost.
    private func detailStep(budget: Int) -> GeometryDetailLevel? {
        let strideBytes = MemoryLayout<Vertex>.stride
        let limit = min(vertices.count / 2, budget / (strideBytes + 24), 327_680)
        guard limit >= 256 else { return nil }
        var parent = [UInt32](repeating: .max, count: vertices.count)
        var cell = [UInt32](repeating: 0, count: vertices.count)
        var area = D3.zero
        var lower = V3(repeating: .infinity), upper = V3(repeating: -.infinity)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = indices[i], b = indices[i + 1], c = indices[i + 2]
            parent[Int(a)] = a
            parent[Int(b)] = b
            parent[Int(c)] = c
            // At an interior manifold vertex, every neighbor occurs twice.
            // A triangle strip's edge, including a split normal or UV chart,
            // leaves two unmatched neighbors. Reuse this array for cell keys.
            cell[Int(a)] ^= b ^ c
            cell[Int(b)] ^= a ^ c
            cell[Int(c)] ^= a ^ b
            let p = vertices[Int(a)].position
            let n = cross(vertices[Int(b)].position - p, vertices[Int(c)].position - p)
            area += D3(pointwiseMax(n, -n)) * 0.5
            lower = pointwiseMin(lower, n)
            upper = pointwiseMax(upper, n)
        }
        // When every face has the same projected winding, quantize that
        // footprint instead of slicing a rough height field into layers. A
        // small ridge can otherwise produce folded triangles and tiny islands.
        // The measured error below always includes the full 3D displacement.
        let axis = (0..<3).filter { lower[$0] > 0 || upper[$0] < 0 }.max { area[$0] < area[$1] }
        let projected = axis.map { area[$0] } ?? area.sum()
        let target = min(vertices.count / 5, limit / 2)
        let extent = (bounds.high - bounds.low).max()
        guard area.sum().isFinite, extent.isFinite else { return nil }
        let side = max(extent / 1022, Float(sqrt(projected / Double(target))))
        guard side.isFinite, side > 0 else { return nil }
        let low = bounds.low
        var pinned = 0
        for i in vertices.indices where parent[i] != .max {
            if cell[i] != 0 {
                pinned += 1
                if pinned > limit { return nil }
                cell[i] = .max
            } else {
                var p = (vertices[i].position - low) / side
                if let axis { p[axis] = 0 }
                guard p.min() >= 0, p.max() < 1024 else { return nil }
                cell[i] = UInt32(p.x) | (UInt32(p.y) << 10) | (UInt32(p.z) << 20)
            }
        }
        func root(_ v: Int) -> Int {
            var i = v
            while Int(parent[i]) != i {
                parent[i] = parent[Int(parent[i])]
                i = Int(parent[i])
            }
            return i
        }
        func join(_ a: Int, _ b: Int) {
            guard cell[a] != .max, cell[a] == cell[b] else { return }
            let x = root(a), y = root(b)
            parent[max(x, y)] = UInt32(min(x, y))
        }
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            join(a, b)
            join(b, c)
            join(c, a)
        }
        // Every parent precedes its children. Reuse parent as the complete
        // source-to-level remap, and the start of cell for cluster counts.
        var reduced: [Vertex] = []
        reduced.reserveCapacity(min(limit, target + pinned))
        for (i, vertex) in vertices.enumerated() where parent[i] != .max {
            let owner = Int(parent[i])
            if owner == i {
                guard reduced.count < limit else { return nil }
                parent[i] = UInt32(reduced.count)
                cell[reduced.count] = 1
                reduced.append(vertex)
            } else {
                let j = Int(parent[owner])
                parent[i] = UInt32(j)
                cell[j] += 1
                let weight = 1 / Float(cell[j])
                var v = reduced[j]
                v.position += (vertex.position - v.position) * weight
                v.uv += (vertex.uv - v.uv) * weight
                v.normal += vertex.normal
                reduced[j] = v
            }
        }
        for i in reduced.indices {
            if cell[i] > 1 { reduced[i].normal = normalized(reduced[i].normal) }
            cell[i] = 0
        }
        let maxCount = min((budget - reduced.count * strideBytes) / 4, indices.count / 2)
        var faces = [UInt32]()
        faces.reserveCapacity(min(maxCount, reduced.count * 6))
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = parent[Int(indices[i])], b = parent[Int(indices[i + 1])], c = parent[Int(indices[i + 2])]
            guard a != b, b != c, c != a else { continue }
            guard faces.count + 3 <= maxCount else { return nil }
            cell[Int(a)] = 1
            cell[Int(b)] = 1
            cell[Int(c)] = 1
            faces.append(a)
            faces.append(b)
            faces.append(c)
        }
        guard !faces.isEmpty else { return nil }
        if cell.prefix(reduced.count).contains(0) {
            // A displaced peak surrounded by one cluster leaves only
            // zero-area triangles. Attach it to that neighbor and measure
            // the whole displacement. Never erase a disconnected shell.
            var map = [UInt32](repeating: .max, count: reduced.count)
            var kept = 0
            for i in reduced.indices where cell[i] != 0 {
                map[i] = UInt32(kept)
                reduced[kept] = reduced[i]
                kept += 1
            }
            reduced.removeLast(reduced.count - kept)
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = Int(parent[Int(indices[i])]), b = Int(parent[Int(indices[i + 1])])
                let c = Int(parent[Int(indices[i + 2])])
                // A dropped face has at most two distinct representatives.
                let other = a == b ? c : b
                if cell[a] == 0 && cell[other] != 0 { map[a] = map[other] }
                if cell[other] == 0 && cell[a] != 0 { map[other] = map[a] }
            }
            guard !map.contains(.max) else { return nil }
            for i in faces.indices { faces[i] = map[Int(faces[i])] }
            for i in parent.indices where parent[i] != .max { parent[i] = map[Int(parent[i])] }
        }
        var displacement: Float = 0
        for i in vertices.indices where parent[i] != .max {
            let delta = vertices[i].position - reduced[Int(parent[i])].position
            displacement = max(displacement, dot(delta, delta))
        }
        guard displacement.isFinite else { return nil }
        let mesh = Mesh(vertices: reduced, indices: faces)
        return GeometryDetailLevel(mesh: mesh, error: displacement.squareRoot())
    }
}

extension Model {
    static func preparingDetail(_ parts: [Part]) -> [Part] {
        var result = parts
        var prepared = [ObjectIdentifier: Mesh]()
        for (i, part) in parts.enumerated() where part.mesh.indices.count / 3 >= Mesh.detailTriangleThreshold &&
            part.material.kind == .standard && part.material.alphaCutoff == 0 {
            let key = ObjectIdentifier(part.mesh)
            let mesh = prepared[key] ?? part.mesh.preparingDetail()
            prepared[key] = mesh
            if mesh !== part.mesh {
                result[i] = Part(mesh: mesh, material: part.material, materialName: part.materialName, nodeName: part.nodeName)
            }
        }
        return result
    }
}

extension Draw {
    func selectedDetail(worldError: Float) -> Draw {
        // A modeling view shows the surface being worked, never a stand-in.
        guard material.kind == .standard, material.alphaCutoff == 0, display == nil,
              worldError > 0, worldError.isFinite else { return self }
        let stretch = max(abs(scale.x), abs(scale.y), abs(scale.z))
        guard let level = mesh.detailLevels.last(where: { $0.error * stretch <= worldError }) else { return self }
        var draw = Draw(mesh: level.mesh, material: material, offset: offset, scale: scale, yaw: yaw, lightMask: lightMask)
        draw.irradiance = irradiance
        return draw
    }

    func rasterDetail(camera: Camera, slopes: V2, pixelSlope: Float) -> Draw? {
        // Use the oriented bounds rather than pivot distance. A wide floor
        // can pass under the eye while its origin is hundreds of metres away.
        let view = RasterFrustum(self, right: camera.right, up: camera.up, forward: camera.forward,
                                 slopes: slopes, near: camera.near, far: camera.far, orthographic: camera.isOrthographic)
        guard let box = view.coverage(mesh.bounds) else { return nil }
        if camera.isOrthographic { return selectedDetail(worldError: pixelSlope) }
        guard box.depth > camera.near, pixelSlope > 0 else { return self }
        // Radial motion also changes pixel position away from the optical
        // axis. Bound the projection derivative over the whole object.
        let offset = box.extent / box.depth
        return selectedDetail(worldError: pixelSlope * box.depth / sqrtf(1 + (offset * offset).sum()))
    }
}

extension RenderScene {
    /// Independent orthographic tolerance, including off-camera casters.
    /// Stay within the shadow comparison bias to avoid self-shadow artifacts.
    @_spi(MeridianShaders) public func shadowCaster(_ draw: Draw, texel: Float) -> Draw {
        guard geometryError > 0, !draw.mesh.detailLevels.isEmpty else { return draw }
        return draw.selectedDetail(worldError: 0.1 * texel * min(1, geometryError))
    }
}
