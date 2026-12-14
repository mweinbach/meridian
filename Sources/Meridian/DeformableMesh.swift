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
        let points = deformableState(entity.id, rig, settings, at: world).points
        var low = points[0], high = points[0]
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let anchor = (low + high) * 0.5
        let mesh: Mesh
        if rig.kind == .rope {
            let sides = settings.rope?.sides ?? 8
            let template = deformables.tubes[entity.id] ?? Mesh(
                vertices: DeformableRig.tubeVertices(points, anchor: anchor, radius: settings.resolvedThickness, sides: sides),
                indices: DeformableRig.tubeIndices(particles: points.count, sides: sides))
            deformables.tubes[entity.id] = template
            mesh = Mesh(deforming: template, vertices: DeformableRig.tubeVertices(
                points, anchor: anchor, radius: settings.resolvedThickness, sides: sides))
        } else {
            guard let rest = assets.meshes[entity.mesh], rest.vertices.count == rig.particleOf.count else { return nil }
            mesh = Mesh(deforming: rest, vertices: rig.skin(rest, to: points, anchor: anchor))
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
}
