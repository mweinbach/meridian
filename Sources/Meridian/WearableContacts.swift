import Foundation

/// A solved, two-sided sheet, relative to its own double precision origin.
/// Use the motion of the triangle at the contact, including character pose.
struct WearableSurface {
    let origin: D3
    let tree: SurfaceTree
    let travel: [V3]
    let padding: Float
    let layer: Int

    func project(_ p: V3, from old: V3, skin: Float) -> V3 {
        let gap = skin + padding
        guard let hit = tree.closest(to: p, within: gap + length(p - old) + maxTravel) else { return p }
        let face = tree.triangles[hit.triangle], w = hit.weights
        let carry = travel[Int(face.x)] * w.x + travel[Int(face.y)] * w.y + travel[Int(face.z)] * w.z
        let start = old + carry, step = p - start
        if let crossed = tree.raycast(from: start, direction: step, within: length(step)) {
            let n = dot(crossed.normal, step) > 0 ? -crossed.normal : crossed.normal
            return p + n * (gap - dot(p - crossed.position, n))
        }
        guard hit.distance < gap else { return p }
        let n = hit.distance > 1e-7 ? (p - hit.position) / hit.distance :
            (dot(start - hit.position, hit.normal) < 0 ? -hit.normal : hit.normal)
        return hit.position + n * gap
    }

    let maxTravel: Float

    init(origin: D3, positions: [V3], travel: [V3], faces: [SIMD3<Int32>], padding: Float, layer: Int = 0) {
        self.origin = origin
        tree = SurfaceTree(positions: positions, triangles: faces)
        self.travel = travel
        maxTravel = travel.reduce(Float.zero) { max($0, length($1)) }
        self.padding = padding
        self.layer = layer
    }
}

/// Immutable inputs to one fixed tick. Resolve in world metres, with the
/// wearer as floating origin. No render meshes, camera state or contact cache.
struct WearableContacts {
    let origin: D3
    let basis: Basis
    let scale: V3
    let ground: TerrainStream?
    let props: [RigidBody]
    let surfaces: [WearableSurface]

    init(_ entity: Entity, game: Game, reach: Float, solids: Bool, surfaces: [WearableSurface]) {
        let center = entity.position
        origin = center
        basis = Basis(entity)
        scale = entity.scale
        ground = solids ? game.terrain : nil
        let radius = Double(reach) + 0.025
        let range = D3(repeating: radius)
        self.surfaces = Array(surfaces.lazy.filter { sheet in
            guard let box = sheet.tree.bounds else { return false }
            let shift = sheet.origin - center, r = radius + Double(sheet.padding)
            return (shift + D3(box.low)).max() <= r && (shift + D3(box.high)).min() >= -r
        }.prefix(8))
        var nearby = [RigidBody]()
        if solids {
            game.collisionIndex.visit(game, low: center - range, high: center + range) { e in
                guard e.id != entity.id, e.body?.kind != .trigger, e.cloth == nil else { return }
                if e.id == entity.parent && e.garment != nil { return }
                let motion = Physics.inheritedMotion(e, in: game.entities)
                // The rigid step already finished. Sample the current pose
                // and use its inherited velocity only for relative sweeps.
                var body = RigidBody(e, prescribed: RigidMotion(), shape: game.colliderShape(of: e))
                body.motion = motion
                body.position -= center
                nearby.append(body)
            }
            nearby.sort { a, b in
                let x = (a.position.absolute - a.extent).max(), y = (b.position.absolute - b.extent).max()
                return x == y ? a.id < b.id : x < y
            }
        }
        props = Array(nearby.prefix(16))
    }

    func project(_ point: V3, from previous: V3, padding: Float) -> V3 {
        let skin = Double(max(0.0001, padding * scale.max()))
        let a = basis.rotate(D3(previous * scale))
        let end = basis.rotate(D3(point * scale))
        var p = end
        for surface in surfaces {
            let shift = origin - surface.origin
            let q = V3(shift + p)
            p += D3(surface.project(q, from: V3(shift + a), skin: Float(skin)) - q)
        }
        for body in props {
            let start = a + body.motion.velocity(at: a - body.position) * Game.timeStep
            let reach = (body.radius > 0 ? body.radius : body.half.norm) + skin + (p - start).norm
            guard (p - body.position).norm <= reach else { continue }
            if let mesh = body.triangleSurface {
                if let hit = body.meshTouch(mesh, from: start, to: p, skin: skin) { p = hit.point }
                continue
            }
            let hit = body.surface(at: p)
            guard hit.distance <= skin + (p - start).norm else { continue }
            if let touch = body.firstTouch(from: start, to: p, skin: skin) {
                let delta = p - start
                p -= touch.normal * min(0, (delta * touch.normal).sum() * (1 - touch.fraction))
            }
            let contact = body.surface(at: p)
            if contact.distance < skin { p += contact.normal * (skin - contact.distance) }
        }
        if let ground {
            let world = origin + p
            p.y = max(p.y, ground.height(x: world.x, z: world.z) - origin.y + skin)
        }
        return p == end ? point : V3(basis.inverse(p)) / scale
    }
}

extension Game {
    /// The fixed sheet solver stores world-aligned points relative to its
    /// carrier. Read the solved grid directly, before any hem or camera LOD.
    func appendSheetSurfaces(to surfaces: inout [WearableSurface]) {
        for id in clothIDs ?? [] {
            guard let sheet = presentedEntity(id), let state = clothMotion[id], let grid = clothGrids[id] else { continue }
            let side = grid.side
            var faces = [SIMD3<Int32>]()
            faces.reserveCapacity(2 * (side - 1) * (side - 1))
            for row in 1..<side {
                for col in 1..<side {
                    let i = Int32(row * side + col), above = i - Int32(side)
                    faces.append(SIMD3(above - 1, i - 1, above))
                    faces.append(SIMD3(above, i - 1, i))
                }
            }
            let gap = sheet.cloth?.fabric.map { 0.5 * $0.thickness } ?? grid.padding
            surfaces.append(WearableSurface(origin: sheet.position, positions: state.particles.map(\.point),
                                            travel: state.particles.map { $0.point - $0.prior }, faces: faces,
                                            padding: gap))
        }
    }
}
