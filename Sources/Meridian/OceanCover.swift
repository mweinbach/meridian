import Foundation

/// A closed member can hide part of another member's waterline. The BVH
/// remains in mesh space while the compound body translates and rolls.
struct OceanCover: Sendable {
    struct Member: Sendable {
        let id: String
        let geometry: RayMesh
    }

    let geometry: RayMesh
    let offset: D3
    let axes: Basis
    let scale: V3

    /// Intersect a line in the original segment units. Walk back from the
    /// outside at +infinity so a segment entirely inside the hull is also
    /// rejected. Coincident hits on a shared triangle edge toggle only once.
    func occluded(_ x: V3, _ y: V3, normal: V3, into intervals: inout [Range<Float>]) {
        let start = V3(axes.inverse(D3(x + normal * 0.00002)-offset)) / scale
        let delta = V3(axes.inverse(D3(y-x))) / scale
        let bounds = geometry.mesh.bounds
        let low = pointwiseMin(start,start+delta), high = pointwiseMax(start,start+delta)
        guard (low-bounds.high).max() < 0, (high-bounds.low).min() > 0, delta != .zero else { return }
        let ray = TriangleRay(start,delta)
        let indices = geometry.mesh.indices, vertices = geometry.mesh.vertices
        var hits = [Float](), limit = Float.infinity
        _ = geometry.tree.visit(RaySlabs(start,delta),minimum:0,maximum:&limit) { i,_ in
            let a = vertices[Int(indices[i])].position
            let b = vertices[Int(indices[i+1])].position
            let c = vertices[Int(indices[i+2])].position
            if let (t,_) = ray.intersect(a,b,c,0,.infinity) { hits.append(t) }
            return false
        }
        var previous = Float.infinity, inside = false
        for t in hits.sorted(by: >) {
            if previous - t <= max(1,t) * 8 * Float.ulpOfOne { continue }
            if inside && t < 1 { intervals.append(t..<min(previous,1)) }
            inside.toggle()
            previous = t
        }
        if inside && previous > 0 { intervals.append(0..<min(previous,1)) }
    }
}

extension Game {
    /// Build closed-shape tests only for compound displacers. Open sheets
    /// may receive water but have no interior with which to mask a sibling.
    private var oceanCovers: [String:[OceanCover.Member]] {
        if let cachedOceanCovers { return cachedOceanCovers }
        var groups = [String:[Entity]]()
        for id in oceanMembers {
            guard let e = entities[id], e.hidden != true, let body = Physics.dynamicOwner(e,in:entities),
                  entities[body]?.body?.displacesWater == true else { continue }
            groups[body, default:[]].append(e)
        }
        var covers = [String:[OceanCover.Member]]()
        var geometry = [String:RayMesh]()
        for group in groups.values where group.count > 1 {
            var members = [OceanCover.Member]()
            for e in group {
                if geometry[e.mesh] == nil, let mesh = assets.meshes[e.mesh],
                   (try? RitzGeometry([mesh],scale:D3(repeating:1),thickness:nil)) != nil {
                    geometry[e.mesh] = RayMesh(mesh)
                }
                if let solid = geometry[e.mesh] { members.append(.init(id:e.id,geometry:solid)) }
            }
            for e in group { covers[e.id] = members }
        }
        cachedOceanCovers = covers
        return covers
    }

    func waterlineCovers(_ id: String, relativeTo origin: D3) -> [OceanCover] {
        guard let group = oceanCovers[id] else { return [] }
        return group.compactMap { other in
            guard other.id != id, let member = presentedEntity(other.id), member.hidden != true else { return nil }
            return OceanCover(geometry:other.geometry, offset:member.position-origin, axes:Basis(member),
                              scale:member.visualScale)
        }
    }

    func compoundWaterline(_ id: String) -> [String]? {
        guard let members = oceanCovers[id], members.count > 1, members.contains(where: { $0.id == id }) else {
            return nil
        }
        return members.map(\.id)
    }
}
