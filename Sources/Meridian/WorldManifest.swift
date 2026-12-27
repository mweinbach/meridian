import Foundation

/// Scene-relative keys never enter vertex buffers. Split before converting
/// to Float, including when the mesh origin is far from its actual shape.
struct WorldBounds: Sendable {
    var low, high: D3
    var center: D3 { low + (high - low) * 0.5 }

    func distance(from eye: D3) -> Double {
        let d = pointwiseMax(pointwiseMax(low - eye, eye - high), .zero)
        return (d * d).sum().squareRoot()
    }

    func visible(_ camera: Camera, aspect: Float?) -> Bool {
        let p = V3(center - camera.position)
        let r = length(V3((high - low) * 0.5))
        let z = dot(p, camera.forward)
        guard z + r >= camera.near, z - r <= camera.far else { return false }
        func inside(_ axis: V3, _ slope: Float) -> Bool {
            let reach = camera.isOrthographic ? slope + r : z * slope + r * (1 + slope * slope).squareRoot()
            return abs(dot(p, axis)) <= reach
        }
        guard inside(camera.up, camera.verticalExtent) else { return false }
        guard let aspect, aspect > 0 else { return true }
        return inside(camera.right, camera.verticalExtent * aspect)
    }
}

/// Immutable shared asset handles and transforms only. The expanded geometry
/// for a batch exists solely while its page is admitted or being prepared.
struct WorldProp: Sendable {
    let source: Mesh
    let basis: Basis
    let scale: D3
    let position: D3
    let bounds: WorldBounds
    let material: Material

    init(_ entity: Entity, mesh: Mesh, material: Material) {
        source = mesh
        self.material = material
        let axes = Basis(entity)
        let size = D3(entity.visualScale)
        basis = axes
        scale = size
        position = entity.position
        let low = D3(mesh.bounds.low) * size, high = D3(mesh.bounds.high) * size
        let center = entity.position + axes.rotate((low + high) * 0.5)
        let half = (high - low) * 0.5
        let x = axes.x * half.x, y = axes.y * half.y, z = axes.z * half.z
        let extent = pointwiseMax(x, -x) + pointwiseMax(y, -y) + pointwiseMax(z, -z)
        bounds = WorldBounds(low: center - extent, high: center + extent)
    }

    var proxyMaterial: Material { Material(color: material.color, roughness: material.roughness) }
    func proxy(_ cube: Mesh, eye: D3) -> Draw {
        Draw(mesh: cube, material: proxyMaterial, offset: V3(bounds.center - eye),
             scale: pointwiseMax(V3(bounds.high - bounds.low), V3(repeating: 0.001)))
    }
}

struct WorldCell: Sendable {
    let props: [WorldProp]
    let objects: Int
    let bounds: WorldBounds
    let detailBytes, proxyBytes: Int

    init(_ props: [WorldProp], objects: Int) {
        self.props = props
        self.objects = objects
        var box = props[0].bounds
        var cost = 0, proxy = 0
        for prop in props {
            box.low = pointwiseMin(box.low, prop.bounds.low)
            box.high = pointwiseMax(box.high, prop.bounds.high)
            cost += prop.source.pageBytes
            proxy += prop.geometry(.proxy).pageBytes
        }
        bounds = box
        detailBytes = cost
        proxyBytes = proxy
    }

    func bytes(_ level: WorldPage.Level) -> (cpu: Int, gpu: Int) {
        let payload = level == .detail ? detailBytes : proxyBytes
        // At most one Draw per prop, before material coalescing.
        return (payload + props.count * MemoryLayout<Draw>.stride, payload)
    }
}

extension Mesh {
    var pageBytes: Int {
        vertexCount * MemoryLayout<Vertex>.stride + indexCount * MemoryLayout<UInt32>.stride
    }
}

struct WorldManifest {
    var direct = [String]()
    var actionTargets = Set<String>()
    var cells = [WorldCell]()
    var tree = BoundsTree()

    init(game: Game, policy: WorldStreaming, pins: Set<String>, mask: CollectionVisibilityFilter?) {
        var keep = pins
        // Actions can change visibility during a tick. Keep their targets direct
        // and collect them once instead of scanning every graph for every prop.
        for binding in game.triggers.values {
            if let enter = binding.enter { actionTargets.formUnion(enter.entityTargets) }
            if let exit = binding.exit { actionTargets.formUnion(exit.entityTargets) }
        }
        for component in game.logic.values {
            for node in component.graph.nodes {
                if let action = node.action { actionTargets.formUnion(action.entityTargets) }
            }
        }
        keep.formUnion(actionTargets)
        // A batch has no single collection owner. Leave members of light
        // links on the path that resolves masks using the entity matte.
        if let collections = game.collections {
            let linked = game.environment.lights.contains { $0.isLightLinked } || game.entities.values.contains {
                $0.light?.isLightLinked == true || $0.areaLight?.includeCollections != nil || $0.areaLight?.excludeCollections != nil
            }
            if linked {
                for collection in collections { keep.formUnion(collection.entities) }
            }
        }
        var constraints = [PoseStack]()
        for e in game.entities.values {
            if let parent = e.parent { keep.insert(parent) }
            if let focus = e.camera?.focusTarget { keep.insert(focus) }
            if let stack = e.poseStack { constraints.append(stack) }
        }
        var groups = [SIMD3<Int64>: Int]()
        var members = [[WorldProp]]()
        var counts = [Int]()
        for id in game.orderedIDs {
            guard let entity = game.entities[id], entity.streamed == true,
                  mask?.isHidden(id) != true, let parts = game.streamSources(entity, protected: keep),
                  !constraints.contains(where: { $0.references(anyOf: [id]) }) else {
                direct.append(id)
                continue
            }
            let p = entity.position / policy.cellSize
            guard let x = Int64(exactly: floor(p.x)), let y = Int64(exactly: floor(p.y)),
                  let z = Int64(exactly: floor(p.z)) else {
                direct.append(id)
                continue
            }
            let key = SIMD3<Int64>(x, y, z)
            let slot = groups[key] ?? members.count
            if slot == members.count {
                groups[key] = slot
                members.append([])
                counts.append(0)
            }
            counts[slot] += 1
            for part in parts {
                members[slot].append(WorldProp(entity, mesh: part.mesh, material: part.material))
            }
        }
        // First authored ID in each cell sets a stable tie-break for the
        // Morton tree, the admission queue and the order of emitted draws.
        cells = members.indices.map { WorldCell(members[$0], objects: counts[$0]) }
        tree = BoundsTree(low: cells.map(\.bounds.low), high: cells.map(\.bounds.high))
    }
}
