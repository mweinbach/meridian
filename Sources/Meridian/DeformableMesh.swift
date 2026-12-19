import Foundation

/// What a deformable is drawn as: the entity's own mesh with its vertices
/// moved to the particles, or a tube swept along a rope.
extension Game {
    /// The draw of a deformable entity. Its vertices are already in world
    /// axes about an anchor, so the draw carries no rotation or scale.
    func deformableDraw(_ entity: Entity, _ settings: Deformable, material: Material, eye: D3) -> Draw? {
        guard let world = presentedEntity(entity.id), let rig = deformableRig(world, settings) else { return nil }
        var material = material
        if settings.kind == .cloth && entity.shading == nil { material.kind = .fabric }
        let stamp = deformables.stamps[entity.id] ?? 0
        if deformables.states[entity.id] != nil, let drawn = deformables.drawn[entity.id], drawn.stamp == stamp {
            return Draw(mesh: drawn.mesh, material: material, offset: V3(drawn.anchor - eye))
        }
        let state = deformableState(entity.id, rig, settings, at: world)
        let points = state.points
        var low = points[0], high = points[0]
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let anchor = (low + high) * 0.5
        let mesh: Mesh
        if rig.kind == .rope {
            let sides = settings.rope?.sides ?? 8
            if let torn = state.tornLinks, !torn.isEmpty {
                guard let built = DeformableRig.tornTubeMesh(
                    points, tornLinks: torn, anchor: anchor, radius: settings.resolvedThickness, sides: sides)
                else { return nil }
                mesh = built
            } else {
                let template = deformables.tubes[entity.id] ?? Mesh(
                    vertices: DeformableRig.tubeVertices(points, anchor: anchor, radius: settings.resolvedThickness, sides: sides),
                    indices: DeformableRig.tubeIndices(particles: points.count, sides: sides))
                deformables.tubes[entity.id] = template
                mesh = Mesh(deforming: template, vertices: DeformableRig.tubeVertices(
                    points, anchor: anchor, radius: settings.resolvedThickness, sides: sides))
            }
        } else {
            guard let rest = assets.meshes[entity.mesh], rest.vertices.count == rig.particleOf.count else { return nil }
            if let topology = deformableTopology(entity.id, rig: rig, state: state) {
                mesh = rig.skinTorn(rest, topology: topology, to: points, anchor: anchor)
            } else {
                mesh = Mesh(deforming: rest, vertices: rig.skin(rest, to: points, anchor: anchor))
            }
        }
        // Before the first tick the shape follows the entity, so it is not kept.
        if deformables.states[entity.id] != nil { deformables.drawn[entity.id] = (stamp, anchor, mesh) }
        return Draw(mesh: mesh, material: material, offset: V3(anchor - eye))
    }
}

extension DeformableRig {
    /// The mesh's vertices at their particles, with normals from the
    /// triangles as they lie now. Vertices split along a texture seam sit
    /// on one particle and take one normal, so no crack or crease shows;
    /// a vertex split to make a hard edge keeps its own.
    func skin(_ rest: Mesh, to points: [D3], anchor: D3) -> [Vertex] {
        var vertices = rest.vertices
        var normals = [D3](repeating: .zero, count: groups)
        let indices = rest.indices
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let i = Int(indices[t]), j = Int(indices[t + 1]), k = Int(indices[t + 2])
            let a = points[Int(particleOf[i])], b = points[Int(particleOf[j])], c = points[Int(particleOf[k])]
            // The cross product is twice the area, so wide triangles count for more.
            let face = (b - a).crossed(with: c - a)
            normals[Int(normalGroup[i])] += face
            normals[Int(normalGroup[j])] += face
            normals[Int(normalGroup[k])] += face
        }
        for v in vertices.indices {
            vertices[v].position = V3(points[Int(particleOf[v])] - anchor)
            let normal = normals[Int(normalGroup[v])], length = normal.norm
            if length > 1e-18 { vertices[v].normal = V3(normal / length) }
        }
        return vertices
    }

    /// Build a fresh mesh for a torn cloth, duplicating only render vertices
    /// split across a rip while preserving UVs and isolating smooth normals on
    /// each side of the tear.
    func skinTorn(_ rest: Mesh, topology: DeformableTopology, to points: [D3], anchor: D3) -> Mesh {
        let restVertices = rest.vertices
        let restIndices = rest.indices
        let triCount = topology.triangles.count / 3
        var outVertices = [Vertex]()
        var outGroups = [Int]()
        var outIndices = [UInt32]()
        outVertices.reserveCapacity(restVertices.count + topology.splits.count)
        outGroups.reserveCapacity(restVertices.count + topology.splits.count)
        outIndices.reserveCapacity(topology.triangles.count)
        var vertexSlot = [UInt64: UInt32]()
        var groupSlot = [UInt64: Int]()
        var normals = [D3]()
        func emit(restVertex rv: Int, particle p: Int32) -> (vertex: UInt32, group: Int) {
            let vKey = UInt64(UInt32(rv)) << 32 | UInt64(UInt32(p))
            if let existing = vertexSlot[vKey] {
                return (existing, outGroups[Int(existing)])
            }
            let gKey = UInt64(UInt32(normalGroup[rv])) << 32 | UInt64(UInt32(p))
            let group: Int
            if let existingGroup = groupSlot[gKey] {
                group = existingGroup
            } else {
                group = normals.count
                groupSlot[gKey] = group
                normals.append(.zero)
            }
            var vertex = restVertices[rv]
            vertex.position = V3(points[Int(p)] - anchor)
            let slot = UInt32(outVertices.count)
            outVertices.append(vertex)
            outGroups.append(group)
            vertexSlot[vKey] = slot
            return (slot, group)
        }
        for t in 0..<triCount {
            let src = Int(sourceTriangles[t]) * 3
            let ri = Int(restIndices[src]), rj = Int(restIndices[src + 1]), rk = Int(restIndices[src + 2])
            let base = t * 3
            let pi = topology.triangles[base], pj = topology.triangles[base + 1], pk = topology.triangles[base + 2]
            let a = points[Int(pi)], b = points[Int(pj)], c = points[Int(pk)]
            let face = (b - a).crossed(with: c - a)
            let ei = emit(restVertex: ri, particle: pi)
            let ej = emit(restVertex: rj, particle: pj)
            let ek = emit(restVertex: rk, particle: pk)
            normals[ei.group] += face
            normals[ej.group] += face
            normals[ek.group] += face
            outIndices.append(ei.vertex)
            outIndices.append(ej.vertex)
            outIndices.append(ek.vertex)
        }
        for i in outVertices.indices {
            let normal = normals[outGroups[i]]
            let length = normal.norm
            if length > 1e-18 { outVertices[i].normal = V3(normal / length) }
        }
        return Mesh(vertices: outVertices, indices: outIndices)
    }
}
