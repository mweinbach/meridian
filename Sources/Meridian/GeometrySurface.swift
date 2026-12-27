import Foundation

/// Counts for one authored shape. The byte counts cover persistent source
/// vertex/index buffers and placement records, excluding renderer caches.
public struct GeometryStorage: Equatable, Encodable, Sendable {
    public let prototypes, instances, storedTriangles, drawnTriangles: Int
    public let meshBytes, placementBytes: Int
    /// Conservative local-space extent including the full motion cycle.
    public let radius: Float
}

struct GeometrySurface: Sendable {
    struct Batch: Sendable {
        let mesh: Mesh
        let placements: [GeometryPlacement]
    }

    let batches: [Batch]
    let storage: GeometryStorage
    let hasRotation: Bool
    let requiresRealize: Bool

    init(_ groups: [GeometryBatch], smoothing: Float?) throws {
        var surfaces = [Batch]()
        // Repeated wires and group inputs share PolyMesh's immutable snapshot.
        var sources = [ObjectIdentifier: Mesh]()
        var copies = 0, stored = 0, drawn = 0, bytes = 0
        var rotated = false
        var radius: Float = 0
        for group in groups {
            let id = ObjectIdentifier(group.source.digestBox)
            let mesh: Mesh
            if let cached = sources[id] {
                mesh = cached
            } else {
                mesh = try group.source.mesh(smoothingAngle: smoothing ?? .pi / 6)
                sources[id] = mesh
                stored += mesh.indexCount / 3
                bytes += mesh.vertexCount * MemoryLayout<Vertex>.stride + mesh.indexCount * MemoryLayout<UInt32>.stride
            }
            surfaces.append(Batch(mesh: mesh, placements: group.placements))
            copies += group.placements.count
            drawn += group.triangles
            for point in group.placements {
                rotated = rotated || point.rotation != 0
                let center = length(point.position) + abs(point.wave?.amplitude ?? 0)
                radius = max(radius, center + point.scale * mesh.radius)
            }
        }
        batches = surfaces
        hasRotation = rotated
        requiresRealize = groups.contains(where: \.requiresRealize)
        storage = GeometryStorage(prototypes: sources.count, instances: copies, storedTriangles: stored, drawnTriangles: drawn,
                                  meshBytes: bytes, placementBytes: copies * MemoryLayout<GeometryPlacement>.stride, radius: radius)
    }

    func validate(_ entity: Entity) throws {
        if hasRotation && (entity.visualScale.x != entity.visualScale.z || (entity.pitch ?? 0) != 0 || (entity.roll ?? 0) != 0) {
            throw SceneError.invalidEntity(entity.id, reason: "Rotated point instances need a level parent with equal X and Z scale. Realize before tilting or stretching across the rotation.")
        }
        if entity.deformable != nil || entity.fracture != nil || entity.body?.shape?.needsMesh == true {
            throw SceneError.invalidEntity(entity.id, reason: "Realize instances before using mesh topology for deformation, fracture or collision")
        }
    }
}

extension Game {
    public func geometryStorage(_ name: String) -> GeometryStorage? {
        assets.instanceShapes[name]?.storage
    }

    /// Draw records are small and individually culled. Ray worlds, software
    /// rasterization and GPU buffers all see the same immutable source Mesh.
    func appendGeometry(_ surface: GeometrySurface, for entity: Entity, material: Material, eye: D3, to draws: inout [Draw]) {
        let basis = Basis(entity)
        let scale = entity.visualScale
        let origin = entity.position - eye
        for (part, batch) in surface.batches.enumerated() {
            let source = draw(entity, mesh: batch.mesh, material: material, part: part, eye: eye)
            let batchID = GeometryDrawGroup()
            for placement in batch.placements {
                let local = placement.offset(atTick: tick) * scale
                let relative = V3(origin + basis.rotate(D3(local)))
                var look = source.material
                look.color *= placement.color
                var copy = Draw(mesh: source.mesh, material: look, offset: relative,
                                scale: source.scale * placement.scale, yaw: source.yaw - placement.rotation,
                                lightMask: source.lightMask)
                copy.display = source.display
                copy.geometryGroup = batchID
                draws.append(copy)
            }
        }
    }
}

extension Assets {
    /// Count all owners, including hidden collections and off-camera casters.
    /// Do this in the proposed scene, never halfway through rendering a view.
    func checkGeometryBudget(_ entities: [String: Entity], replacing change: Entity? = nil) throws {
        guard !instanceShapes.isEmpty else { return }
        var copies = 0, triangles = 0
        func include(_ entity: Entity) {
            guard let stats = instanceShapes[entity.mesh]?.storage else { return }
            copies += stats.instances
            triangles += stats.drawnTriangles
        }
        for entity in entities.values where entity.id != change?.id { include(entity) }
        if let change { include(change) }
        guard copies <= 4 * GeometryGraph.maximumPoints, triangles <= 4 * GeometryGraph.maximumDrawnTriangles else {
            throw ModelingError("Scene instance budget exceeded (\(copies) placements, \(triangles) triangles). Reduce the point count or number of owners.")
        }
    }
}

/// Identity indicates a common author, material resources and prototype for
/// consecutive draws, even when two entities use the very same source mesh.
final class GeometryDrawGroup: Sendable {}

extension Draw {
    /// Group only consecutive siblings that survived this pass's culling.
    /// Classic Metal's inline byte limit is 4 KiB. Direct Metal uses the same
    /// runs with its existing 256-byte per-object uniform arena.
    static func geometryRun(in draws: [Draw], from start: Int) -> Range<Int> {
        let first = draws[start]
        var end = start + 1
        guard let group = first.geometryGroup, first.spans == nil, first.display == nil,
              first.irradiance == nil, first.material.kind == .standard, first.material.boxBlend == nil,
              !first.material.forked, !first.material.usesPrincipledRaster,
              first.material.emission == .zero else { return start..<end }
        while end < draws.count, end - start < 15 {
            let item = draws[end]
            guard item.geometryGroup === group, item.mesh === first.mesh, item.spans == nil,
                  item.irradiance == nil, item.display == nil, item.lightMask == first.lightMask,
                  item.material.kind == .standard, item.material.albedo === first.material.albedo else { break }
            end += 1
        }
        return start..<end
    }
}
