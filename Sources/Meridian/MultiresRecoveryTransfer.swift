import Foundation

extension PolyMesh {
    func validateRecoveryCage() throws {
        guard faceCount > 0, vertexCorners.allSatisfy({ $0 >= 0 }) else {
            throw ModelingError("The recovery cage needs faces and no isolated vertices")
        }
        for e in 0..<edgeCount where edgeLength(e) == 0 {
            throw ModelingError("The recovery cage has a collapsed edge at \(e)")
        }
        for f in 0..<faceCount where faceArea(f) <= 0 {
            throw ModelingError("The recovery cage has a degenerate face at \(f)")
        }
    }

    /// Use the same chart-aware transfer as remeshing. Do not mix a partial or
    /// back-facing paint layout into a new UV atlas. Keep the new cage's layout instead.
    func preparingRecovery(from source: Sculpt, original: PolyMesh, reach: Float, options: MultiresRecoveryOptions)
        throws -> (mesh: PolyMesh, uvs: Bool, parts: Bool, rejected: Bool) {
        var paint = self, tookUVs = false, tookParts = false
        let needUVs = options.transferPaint && source.hasUVs && !uvs.contains(where: { $0 != .zero })
        let needParts = options.transferPaint && source.topology.parts.count > 0 && !parts.contains(where: { $0 != 0 })
        if needUVs || needParts {
            let settings = AttributeTransferOptions(parts: needParts, uvs: needUVs, edges: false,
                                                    distance: min(1e6, reach), normalAngle: min(.pi, options.normalAngle))
            let result = try transferringAttributes(from: source.polyMesh(), settings)
            if result.unmatched == 0 && result.unfacing == 0 {
                paint = result.mesh
                tookUVs = needUVs
                tookParts = needParts
            }
        }
        var weights = creases, hard = sharp
        if options.preserveFeatures {
            if original.creases.contains(where: { $0 > 0 }) || original.sharp.contains(true) {
                let edgeOptions = AttributeTransferOptions(parts: false, uvs: false, edges: true, distance: min(1e6, reach))
                let carried = try transferringAttributes(from: original, edgeOptions).mesh
                for e in 0..<edgeCount {
                    weights[e] = max(weights[e], carried.creases[e])
                    hard[e] = hard[e] || carried.sharp[e]
                }
            }
            for e in 0..<edgeCount {
                if hard[e] || (options.featureAngle.map { (dihedral(e) ?? 0) >= $0 } ?? false) {
                    weights[e] = 1
                }
            }
        }
        let rejected = (needUVs && !tookUVs) || (needParts && !tookParts)
        if paint.parts == parts, paint.uvs == uvs, weights == creases, hard == sharp {
            return (self, tookUVs, tookParts, rejected)
        }
        var result = PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: paint.uvs,
                              parts: paint.parts, creases: weights, sharp: hard, seams: seams, twins: twins,
                              cornerFaces: cornerFaces, edges: edges, edgeCorners: edgeCorners, vertexCorners: vertexCorners)
        result.groups = groups
        result.normalWeighting = normalWeighting
        return (result, tookUVs, tookParts, rejected)
    }
}

extension MultiresSculpt {
    /// Pin the subdivided border and descendants of marked cage edges. At level
    /// one edge ids refer to the polygon cage, including on n-gons. Above it
    /// they are the hierarchy's own Catmull-Clark edge ids.
    func recoveryPins(at k: Int, options: MultiresRecoveryOptions) throws -> SculptArray<UInt8> {
        let pins = SculptArray<UInt8>(count: hierarchy.counts[k].vertices, 0)
        let top = try hierarchy.topology(at: k)
        if options.preserveBoundary {
            for v in 0..<top.vertexCount where top.isBorder(v) { pins.base[v] = 1 }
        }
        guard options.preserveFeatures, k > 0, cage.creases.contains(where: { $0 > 0 }) else { return pins }
        let first = try hierarchy.level(1)
        func pin(_ vertex: Int32, at level: Int) throws {
            var id = Int(vertex)
            for j in (level + 1)..<(k + 1) { id = Int(try hierarchy.level(j).fromParentVertex[id]) }
            pins.base[id] = 1
        }
        for e in 0..<cage.edgeCount where cage.creases[e] > 0 {
            let (a, b) = cage.edgeVertices(e)
            try pin(hierarchy.cageToSculpt[a], at: 0)
            try pin(hierarchy.cageToSculpt[b], at: 0)
            try pin(first.fromParentEdge[e], at: 1)
        }
        if k > 1 {
            for j in 2...k {
                let level = try hierarchy.level(j)
                guard let creases = level.parentCreases else { break }
                for e in 0..<level.parentEdgeCount where creases[e] > 0 {
                    try pin(level.fromParentEdge[e], at: j)
                }
            }
        }
        return pins
    }

    /// Store canonical layers once, on the new finest level. Writes allocate
    /// only pages with nonzero weights or labels, including on a sparse source.
    mutating func recoverLayers(from source: Sculpt, target: MultiresReprojectTarget,
                                matches: SculptArray<UInt8>, reach: Float, options: MultiresRecoveryOptions)
        throws -> (vertices: Int, faces: Int) {
        let copyMasks = options.transferMasks && source.vertices.pages.contains { page in
            (0..<Sculpt.pageSize).contains { page.base[$0].w != 0 }
        }
        let copyGroups = options.transferGroups && source.groups.pages.contains { $0 !== Self.zeroGroupPage }
        guard copyMasks || copyGroups else { return (0, 0) }
        let positions = try evaluatePositions(at: maxLevel)
        let top = try hierarchy.topology(at: maxLevel)
        let minDot = cosf(options.normalAngle)
        func match(_ p: V3, _ n: V3) -> SurfaceTree.Hit? {
            guard let hit = target.tree.closest(to: p, within: reach),
                  target.aligned(hit, with: n, minDot: minDot) else { return nil }
            return hit
        }
        var lostVertices = 0, lostFaces = 0
        if copyMasks {
            var values = SculptPages<Float>(count: top.vertexCount, shared: Self.zeroMaskPage)
            for v in 0..<top.vertexCount {
                let frame = multiresTangentFrame(at: v, in: positions, topology: top)
                guard matches[v] == 1, let hit = match(positions[v].xyz, V3(frame.normal)) else {
                    lostVertices += 1
                    continue
                }
                let t = target.tree.triangles[hit.triangle]
                let weights = V3(source.mask(Int(t.x)), source.mask(Int(t.y)), source.mask(Int(t.z)))
                let value = min(1, max(0, dot(hit.weights, weights)))
                if value != 0 { values[v] = value }
            }
            masks = values
            maskLevel = maxLevel
        }
        if copyGroups {
            var values = SculptPages<Int32>(count: top.faceCount, shared: Self.zeroGroupPage)
            for f in 0..<top.faceCount {
                // Every level above the base is all quads. Labels are categorical.
                let face = top.faces[f]
                let a = positions[Int(face.x)].xyz, b = positions[Int(face.y)].xyz
                let c = positions[Int(face.z)].xyz, d = positions[Int(face.w)].xyz
                let normal = normalized(cross(c - a, d - b))
                guard let hit = match((a + b + c + d) * 0.25, normal) else {
                    lostFaces += 1
                    continue
                }
                let group = source.group(Int(target.triFace[hit.triangle]))
                if group != 0 { values[f] = group }
            }
            groups = values
            groupLevel = maxLevel
        }
        return (lostVertices, lostFaces)
    }
}

/// Unmoved pages share their smooth positions just like zero displacement pages.
/// Avoid retaining two dense position layers for a local edit on a large surface.
func multiresProjectedPositions(_ smooth: SculptPages<V4>, deltas: SculptArray<V3>) -> SculptPages<V4> {
    let count = smooth.pages.count
    let pages = formParallelMap(count, threads: sculptWorkers(count)) { p -> SculptPages<V4>.Page? in
        let range = smooth.range(p)
        guard range.contains(where: { deltas[$0] != .zero }) else { return nil }
        let page = SculptPages<V4>.Page(.zero)
        for v in range { page.base[v - range.lowerBound] = V4(smooth[v].xyz + deltas[v], 0) }
        return page
    }
    var projected = smooth
    for (p, page) in pages.enumerated() {
        if let page { projected.replace(p, with: page) }
    }
    return projected
}
