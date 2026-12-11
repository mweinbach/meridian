import Foundation

/// Fixed, world-aligned triangles shared by the breaker bed, live crossings
/// and probes. Batch by the ground response instead of picking one material
/// for a whole cliff, its gravel apron and the sand underneath.
struct TerrainShore {
    let center: D3
    let meshes: [(FootstepSurface,Mesh)]

    init(_ part: TerrainPart, terrain: TerrainStream) {
        center = part.center
        let mesh = part.mesh, vertices = mesh.vertices, index = mesh.indices
        var batches = [FootstepSurface:[UInt32]]()
        for k in stride(from:0,to:index.count,by:3) {
            let a = vertices[Int(index[k])].position
            let b = vertices[Int(index[k+1])].position
            let c = vertices[Int(index[k+2])].position
            let kind = terrain.footing(at:part.center+D3((a+b+c)/3))
            batches[kind,default:[]].append(contentsOf:index[k...k+2])
        }
        meshes = FootstepSurface.allCases.compactMap { kind in
            guard let ids = batches[kind] else { return nil }
            return (kind,ids.count == index.count ? mesh : Mesh(vertices:vertices,indices:ids))
        }
    }
}

extension TerrainStream {
    func appendShore(to result: inout [OceanObstacle], origin: D3, band: Float, bed: Bool,
                     probe: Bool, projection: ShoreProjection?) {
        // Point probes only require the local crossing and its reflected
        // pressure fan. A breaker can strike an entire dry cliff face.
        guard origin.inWorld else { return }
        let reach = Double(probe ? OceanContact.terrainProbeReach : OceanContact.reach)
        let x = origin.x+12, z = origin.z-12
        let x0 = Int(floor((x-reach)/24)), x1 = Int(floor((x+reach)/24))
        let z0 = Int(floor((z-reach)/24)), z1 = Int(floor((z+reach)/24))
        for j in z0...z1 {
            for i in x0...x1 {
                let tile = shoreTile(x:Double(i),z:Double(j))
                let offset = V3(tile.center-origin)
                for (surface,mesh) in tile.meshes {
                    let bounds = mesh.bounds
                    guard offset.y + bounds.high.y >= (bed ? -0.48 : -band),
                          bed || offset.y + bounds.low.y <= band else { continue }
                    let draw = Draw(mesh:mesh,material:Material(kind:.terrain),offset:offset)
                    let center = offset + (bounds.low+bounds.high)*0.5
                    let half = (bounds.high-bounds.low)*0.5
                    if let projection, !projection.includes(draw,center:center,half:half) { continue }
                    result.append(OceanObstacle(draw:draw,surface:surface))
                }
            }
        }
    }
}
