import Foundation

/// Why a collider could not be built from an entity's mesh.
public enum ColliderFault: Error, Equatable, Sendable {
    case noVolume, noTriangles, tooManyTriangles(Int)

    public var message: String {
        switch self {
        case .noVolume:
            return "The mesh encloses no volume, so it has no convex hull. Use collider \"mesh\" for a flat surface, or \"box\"."
        case .noTriangles: return "The mesh has no triangle with an area to collide with."
        case .tooManyTriangles(let limit):
            return "A decomposition reads at most \(limit) triangles. Decimate the mesh first, or use collider \"hull\"."
        }
    }
}

extension ColliderShape {
    /// Geometry of a hull, a decomposition or a triangle mesh from mesh
    /// positions already multiplied by the entity's scale. A dynamic body's
    /// geometry is moved into its centre of mass and principal axes.
    static func build(_ shape: Body.Shape, settings: ColliderSettings?, positions: [D3], indices: [UInt32],
                      dynamic: Bool) throws(ColliderFault) -> (shape: ColliderShape, report: ColliderReport) {
        let surface = TriangleMesh(positions: positions, indices: indices, twoSided: settings?.twoSided == true)
        var report = ColliderReport(shape: shape, sourceVertices: surface?.vertices.count ?? Set(positions.map {
            SIMD3($0.x.bitPattern, $0.y.bitPattern, $0.z.bitPattern)
        }).count, sourceTriangles: indices.count / 3, volume: 0, centerOfMass: .zero, gyration: .zero, low: .zero, high: .zero)
        report.sourceVolume = surface?.enclosedVolume
        if shape == .mesh {
            guard let surface else { throw .noTriangles }
            report.triangles = surface.count
            report.activeEdges = surface.activeEdges
            report.low = surface.low
            report.high = surface.high
            // Bounds are symmetric about the entity. A floor has no height,
            // and the solver takes its tolerances from the thinnest extent.
            let half = pointwiseMax(pointwiseMax(surface.low.absolute, surface.high.absolute), D3(repeating: 0.01))
            return (ColliderShape(form: .mesh(surface), half: half, gyration: D3(repeating: 1), volume: 0), report)
        }
        let budget = settings?.vertices ?? ColliderSettings.defaultVertices
        var hulls = [ConvexHull]()
        if shape == .decomposed {
            guard indices.count / 3 <= ConvexDecomposition.triangleLimit else {
                throw .tooManyTriangles(ConvexDecomposition.triangleLimit)
            }
            var corners = [D3]()
            if let surface {
                corners.reserveCapacity(surface.count * 3)
                for t in 0..<surface.count {
                    let (a, b, c) = surface.triangle(t)
                    corners += [a, b, c]
                }
            }
            hulls = ConvexDecomposition.hulls(corners, parts: settings?.parts ?? ColliderSettings.defaultParts, vertices: budget,
                                              enclosed: report.sourceVolume)
        } else if let built = ConvexHull.build(surface?.vertices ?? positions, budget: budget) {
            hulls = [built.hull]
            report.error = built.error
        }
        guard !hulls.isEmpty else { throw .noVolume }
        var mass = MassProperties()
        for hull in hulls { mass.add(MassProperties(vertices: hull.vertices, faces: hull.faces, loops: hull.loops)) }
        let frame = mass.principal
        let center = dynamic ? mass.center : .zero, tilt = dynamic ? frame.tilt : nil
        var low = hulls[0].low, high = hulls[0].high
        for hull in hulls {
            low = pointwiseMin(low, hull.low)
            high = pointwiseMax(high, hull.high)
        }
        report.parts = hulls.map { ColliderReport.Part(vertices: $0.vertices.count, faces: $0.faces.count, volume: $0.volume) }
        report.volume = mass.volume
        report.excess = report.sourceVolume.map { mass.volume / $0 - 1 }
        report.centerOfMass = mass.center
        report.gyration = frame.gyration
        report.low = low
        report.high = high
        hulls = hulls.map { $0.moved(center: center, tilt: tilt) }
        var half = D3.zero
        for hull in hulls { half = pointwiseMax(half, pointwiseMax(hull.low.absolute, hull.high.absolute)) }
        // An uncentred shape still turns about its entity's origin, with
        // the inertia it would have about its own axes there.
        let gyration = dynamic ? frame.gyration : D3(repeating: 1)
        let form: Form = shape == .decomposed ? .compound(hulls) : .hull(hulls[0])
        return (ColliderShape(form: form, half: half, center: center, tilt: tilt, gyration: gyration, volume: mass.volume), report)
    }
}

/// Colliders built from meshes, kept for as long as the mesh object they
/// were built from is the one in the library. A build is a pure function of
/// the mesh, the scale and the options, so a fork or a reload that builds
/// again arrives at the same geometry to the last bit.
final class ColliderShapeCache {
    private struct Key: Hashable {
        let mesh: String
        let scale: SIMD3<UInt32>
        let shape: Body.Shape
        let settings: ColliderSettings?
        let dynamic: Bool

        func hash(into hasher: inout Hasher) {
            hasher.combine(mesh)
            hasher.combine(scale)
            hasher.combine(shape)
            hasher.combine(dynamic)
        }
    }

    private struct Entry {
        /// Holding the meshes keeps their identities from being reused.
        let sources: [Mesh]
        let built: Result<(shape: ColliderShape, report: ColliderReport), ColliderFault>
    }

    private var entries = [Key: Entry]()

    /// The collider of a world-space entity whose shape is built from its
    /// mesh. Throws what stopped the build; nil for every other shape.
    func built(for entity: Entity, in assets: Assets) throws(ColliderFault) -> (shape: ColliderShape, report: ColliderReport)? {
        guard let body = entity.body, let shape = body.shape, shape.needsMesh else { return nil }
        let sources = assets.meshes[entity.mesh].map { [$0] } ?? assets.models[entity.mesh]?.parts.map(\.mesh) ?? []
        let key = Key(mesh: entity.mesh, scale: SIMD3(entity.scale.x.bitPattern, entity.scale.y.bitPattern, entity.scale.z.bitPattern),
                      shape: shape, settings: body.collider, dynamic: body.kind == .dynamic)
        if let entry = entries[key], entry.sources.count == sources.count,
           zip(entry.sources, sources).allSatisfy({ $0 === $1 }) {
            return try entry.built.get()
        }
        var positions = [D3](), indices = [UInt32]()
        let scale = D3(entity.scale)
        for mesh in sources {
            let base = UInt32(positions.count)
            for vertex in mesh.vertices { positions.append(D3(vertex.position) * scale) }
            for index in mesh.indices { indices.append(base + index) }
        }
        let built: Result<(shape: ColliderShape, report: ColliderReport), ColliderFault>
        do {
            built = .success(try ColliderShape.build(shape, settings: body.collider, positions: positions, indices: indices,
                                                     dynamic: body.kind == .dynamic))
        } catch { built = .failure(error) }
        if entries.count >= 4096 { entries.removeAll() }
        entries[key] = Entry(sources: sources, built: built)
        return try built.get()
    }

    func shape(for entity: Entity, in assets: Assets) -> ColliderShape? {
        (try? built(for: entity, in: assets))?.shape
    }
}

/// What the rigid-body step needs to give a body its mesh collider.
struct ColliderSource {
    let cache: ColliderShapeCache
    let assets: Assets

    func shape(for entity: Entity) -> ColliderShape? { cache.shape(for: entity, in: assets) }
}

extension Game {
    var colliderSource: ColliderSource { ColliderSource(cache: colliderShapes, assets: assets) }

    /// Collision geometry of a world-space entity, for queries outside the
    /// step. Nil for a box or a sphere, which need none.
    func colliderShape(of world: Entity) -> ColliderShape? {
        guard let shape = world.body?.shape, shape != .box, shape != .sphere else { return nil }
        return shape.needsMesh ? colliderShapes.shape(for: world, in: assets) : ColliderShape(primitive: world)
    }

    /// The rigid body of a world-space entity with its real collider.
    func rigidBody(_ world: Entity) -> RigidBody { RigidBody(world, shape: colliderShape(of: world)) }

    /// A hull, a decomposition or a mesh collider must be buildable from
    /// the entity's mesh at its world scale, or the entity is not accepted.
    func validateCollider(_ entity: Entity, in entities: [String: Entity], assets: Assets) throws {
        guard entity.body?.shape?.needsMesh == true else { return }
        guard let world = entity.resolved(in: entities, models: assets.models) else { return }
        do { _ = try colliderShapes.built(for: world, in: assets) } catch {
            throw SceneError.invalidEntity(entity.id, reason: "its \(entity.body?.shape?.rawValue ?? "") collider cannot be built from mesh \(entity.mesh)"
                + " (\(error)). Use a closed mesh with volume, or a box, sphere, capsule or cylinder collider")
        }
    }

    /// A mesh was replaced under its name. Colliders built from it are
    /// rebuilt on demand; what was indexed or asleep around them is stale.
    func refreshColliders(using key: String) {
        guard entities.values.contains(where: { $0.mesh == key && $0.body?.shape?.needsMesh == true }) else { return }
        spatialIndex = nil
        wakePhysics()
    }

    /// Why the entity's collider cannot be built, before it is stored.
    public func colliderFault(for entity: Entity) -> ColliderFault? {
        guard entity.body?.shape?.needsMesh == true else { return nil }
        var all = entities
        all[entity.id] = entity
        guard let world = entity.resolved(in: all) else { return nil }
        do { _ = try colliderShapes.built(for: world, in: assets) } catch { return error }
        return nil
    }

    /// What the collider of an entity kept of its mesh: the fit of a hull,
    /// the parts of a decomposition, the triangles of a mesh. Nil for a
    /// shape that follows from the scale alone.
    public func colliderReport(_ id: String) -> ColliderReport? {
        guard let world = worldEntity(id) else { return nil }
        return (try? colliderShapes.built(for: world, in: assets))?.report
    }
}
