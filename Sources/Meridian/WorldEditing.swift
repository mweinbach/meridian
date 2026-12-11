import Foundation

/// A camera ray on the posed entity mesh. Triangle numbers are local
/// to a rendered part and both normals face the ray origin.
public struct SurfaceHit: Encodable, Equatable, Sendable {
    public let id: String
    public let part, triangle: Int
    public let point: D3
    public let distance: Float
    public let normal, faceNormal: V3
    public let meshUV: V2
    public let shading: String
    public let surface: FootstepSurface?
}

/// The first solid or water surface along a camera ray, before optical
/// refraction. A wet film still identifies the mesh beneath it.
public struct OceanTarget: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable { case entity, terrain, ocean }
    public let kind: Kind
    public let point: D3
    public let mesh: SurfaceHit?
}

public enum WorldEditError: LocalizedError, Equatable {
    case noTerrain, invalidBrush, historyFull, invalidImpact

    public var errorDescription: String {
        switch self {
        case .noTerrain: return "Sculpting requires a scene with terrain."
        case .invalidBrush: return "Invalid terrain brush position, radius, falloff or value."
        case .historyFull: return "The terrain layer accepts at most \(TerrainEdit.maximumCount) edits."
        case .invalidImpact: return "Invalid impact coordinates, radius or energy."
        }
    }
}

extension Game {
    public var terrainEdits: [TerrainEdit] { terrain?.edits ?? [] }

    /// Replace an entire brush layer as one edit. Invalid histories never alter the live terrain.
    public func replaceTerrainEdits(_ edits: [TerrainEdit]) throws {
        guard let terrain else { throw WorldEditError.noTerrain }
        guard edits.count <= TerrainEdit.maximumCount else { throw WorldEditError.historyFull }
        guard edits.allSatisfy(\.isValid) else { throw WorldEditError.invalidBrush }
        if edits != terrain.edits {
            if terrain.replaceEdits(edits), environment.ocean?.hasCoastalSurface == true { invalidateOcean() }
            rainField = nil
            wakePhysics()
        }
    }

    public func sculpt(_ edit: TerrainEdit) throws {
        guard let terrain else { throw WorldEditError.noTerrain }
        guard terrain.edits.count < TerrainEdit.maximumCount else { throw WorldEditError.historyFull }
        guard edit.isValid else { throw WorldEditError.invalidBrush }
        if terrain.replaceEdits(terrain.edits + [edit]), environment.ocean?.hasCoastalSurface == true { invalidateOcean() }
        rainField = nil
        wakePhysics()
    }

    @discardableResult public func sculpt(uv: V2, aspect: Float, radius: Double = 4, delta: Double) throws -> Bool {
        guard let point = terrainPoint(uv: uv, aspect: aspect) else { return false }
        try sculpt(TerrainEdit(center: SIMD2(point.x, point.z), radius: radius, mode: .raise, value: delta))
        return true
    }

    // Intersect clip planes rather than spheres about the camera, including off-axis clicks.
    private func screenRay(_ uv: V2, _ aspect: Float) -> (direction: V3, near: Float, far: Float)? {
        let camera = viewCamera
        guard camera.isValid, aspect.isFinite, aspect > 0, (0...1).contains(uv.x), (0...1).contains(uv.y) else { return nil }
        let ray = camera.ray(through: uv, aspect: aspect)
        let depth = dot(ray, camera.forward)
        guard depth > 0, (camera.far / depth).isFinite else { return nil }
        return (ray, camera.near / depth, camera.far / depth)
    }

    /// Intersect the rendered terrain itself, even under water or an authored object.
    public func terrainPoint(uv: V2, aspect: Float) -> D3? {
        let camera = viewCamera
        guard let terrain, let ray = screenRay(uv, aspect) else { return nil }
        let direction = D3(ray.direction)
        return terrain.surfacePoint(origin: camera.position + direction * Double(ray.near),
                                    direction: direction, maximum: Double(ray.far - ray.near))
    }

    /// Restrict acceleration structure construction to candidate instances along the ray.
    /// As with normal rendering, only camera-relative values are narrowed to Float.
    public func surfaceHit(uv: V2, aspect: Float) -> SurfaceHit? {
        let camera = viewCamera
        guard let ray = screenRay(uv, aspect) else { return nil }
        var candidates: [Draw] = []
        var owners: [(id: String, part: Int)] = []
        for id in orderedIDs {
            guard let entity = presentedEntity(id), entity.hidden != true else { continue }
            for (part, draw) in draws(for: entity, eye: camera.position).enumerated() {
                let along = dot(draw.offset, ray.direction), radius = draw.radius
                guard along + radius >= ray.near, along - radius <= ray.far else { continue }
                let delta = draw.offset - ray.direction * along
                guard dot(delta, delta) <= radius * radius else { continue }
                candidates.append(draw)
                owners.append((id, part))
            }
        }
        guard !candidates.isEmpty,
              let hit = queryCache.world(candidates).hit(origin: .zero, direction: ray.direction,
                                                          minimum: ray.near, maximum: ray.far) else { return nil }
        let point = camera.position + D3(ray.direction) * Double(hit.distance)
        let owner = owners[hit.draw], material = candidates[hit.draw].material
        let surface = entities[owner.id].flatMap { entity in
            material.kind == .standard ? surfaceMaterial(of: entity, part: material) : surfaceTag(of: entity)
        }
        return SurfaceHit(id: owner.id, part: owner.part, triangle: hit.triangle / 3,
                          point: point, distance: hit.distance, normal: hit.normal, faceNormal: hit.geometric,
                          meshUV: hit.uv, shading: String(describing: material.kind), surface: surface)
    }

    /// Use the displaced sea for inspection and the stable mean level
    /// when placing a breaker that must stay fixed through the tide.
    public func oceanTarget(uv: V2, aspect: Float, displaced: Bool = true) -> OceanTarget? {
        guard let sea = environment.ocean, let ray = screenRay(uv,aspect) else { return nil }
        let eye = viewCamera.position, direction = D3(ray.direction)
        let mesh = surfaceHit(uv:uv,aspect:aspect)
        var limit = mesh?.distance ?? ray.far
        var target = mesh.map { OceanTarget(kind:.entity,point:$0.point,mesh:$0) }
        if let ground = terrainPoint(uv:uv,aspect:aspect) {
            let t = Float(((ground-eye)*direction).sum())
            if t < limit {
                limit = t
                target = OceanTarget(kind:.terrain,point:ground,mesh:nil)
            }
        }
        let distance: Float?
        if displaced {
            _ = scene(indirect:false,aspect:aspect)
            distance = oceanSurface?.distance(along:ray.direction,minimum:ray.near,maximum:limit)
        } else if direction.y != 0 {
            distance = Float((sea.level-eye.y)/direction.y)
        } else {
            distance = nil
        }
        if let distance, distance >= ray.near, distance < limit {
            return OceanTarget(kind:.ocean,point:eye+direction*Double(distance),mesh:nil)
        }
        return target
    }

    /// Unlike a radial damage event, the interaction cannot pass through an intervening object.
    @discardableResult public func impact(uv: V2, aspect: Float, radius: Double = 1, energy: Float = 2) throws -> DamageReport {
        let camera = viewCamera
        guard DamageReport.valid(radius: radius, energy: energy), let ray = screenRay(uv, aspect) else {
            throw WorldEditError.invalidImpact
        }
        guard hasFractures, let hit = surfaceHit(uv: uv, aspect: aspect), entities[hit.id]?.fracture != nil else {
            return DamageReport()
        }
        if let terrain {
            let direction = D3(ray.direction)
            if terrain.surfacePoint(origin: camera.position + direction * Double(ray.near), direction: direction,
                                    maximum: Double(hit.distance - ray.near)) != nil { return DamageReport() }
        }
        return try damage(at: hit.point, radius: radius, energy: energy)
    }
}
