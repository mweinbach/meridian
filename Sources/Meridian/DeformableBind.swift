import Foundation

/// A pin target's own axes in the world: where a point given in them lies.
/// The axes carry the target's scale, as a child entity's position does.
struct DeformableAnchor {
    let origin, x, y, z: D3

    func world(_ local: D3) -> D3 { origin + x * local.x + y * local.y + z * local.z }

    func local(_ point: D3) -> D3 {
        let d = point - origin, yz = y.crossed(with: z), det = (x * yz).sum()
        guard abs(det) > 1e-300 else { return .zero }
        return D3((d * yz).sum(), (d * z.crossed(with: x)).sum(), (d * x.crossed(with: y)).sum()) / det
    }
}

extension Game {
    /// The frame a pin follows: an entity as it is presented, or one of its
    /// model's joints as the pose places a child attached to it.
    func deformableAnchor(of id: String, joint: String?) -> DeformableAnchor? {
        guard let joint else {
            guard let target = presentedEntity(id) else { return nil }
            let basis = Basis(target), size = D3(target.scale)
            return DeformableAnchor(origin: target.position, x: basis.x * size.x, y: basis.y * size.y, z: basis.z * size.z)
        }
        guard entities[id] != nil else { return nil }
        // The joint's map is affine, so four children placed in it give all of it.
        func placed(_ point: D3) -> D3? {
            var child = Entity(id: "", position: point)
            child.parent = id
            child.joint = joint
            return child.resolved(in: entities, models: assets.models, clock: poseClock)?.position
        }
        guard let origin = placed(.zero), let x = placed(D3(1, 0, 0)), let y = placed(D3(0, 1, 0)),
              let z = placed(D3(0, 0, 1)) else { return nil }
        return DeformableAnchor(origin: origin, x: x - origin, y: y - origin, z: z - origin)
    }

    /// A pin to another entity without offsets takes them from where its
    /// particles are now, and keeps them on the entity, so that the hold is
    /// the same after a save, a load or a fork.
    func bindDeformable(_ id: String) {
        guard let pins = entities[id]?.deformable?.pins, pins.contains(where: { $0.to != nil && $0.offsets == nil }),
              let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return }
        let points = deformableState(id, rig, settings, at: world).points
        var bound = pins
        for (k, pin) in pins.enumerated() where pin.offsets == nil {
            guard let to = pin.to, let anchor = deformableAnchor(of: to, joint: pin.joint) else { continue }
            bound[k].offsets = pin.vertices.map { vertex in
                rig.particle(ofVertex: vertex).map { anchor.local(points[$0]) } ?? .zero
            }
        }
        guard bound != pins else { return }
        carry(id) { $0.deformable?.pins = bound }
    }

    /// Particles that ignore a collider because they are held inside it: a
    /// rope's end buried in a post, and the stretch of rope still within it.
    func deformableExemptions(_ id: String, _ settings: Deformable, _ rig: DeformableRig) -> [String: [Bool]] {
        if let cached = deformables.exempt[id] { return cached }
        var result = [String: [Bool]]()
        let skin = settings.resolvedThickness
        for pin in settings.pins ?? [] {
            guard let to = pin.to, let offsets = pin.offsets, let target = worldEntity(to), target.collides,
                  let anchor = deformableAnchor(of: to, joint: pin.joint) else { continue }
            let body = RigidBody(target, prescribed: RigidMotion(), shape: colliderShape(of: target))
            var mask = result[to] ?? [Bool](repeating: false, count: rig.count)
            var held = [Int](), reach = 0.0
            for (k, vertex) in pin.vertices.enumerated() where k < offsets.count {
                guard let particle = rig.particle(ofVertex: vertex) else { continue }
                mask[particle] = true
                held.append(particle)
                let gap = body.surface(at: anchor.world(offsets[k])).distance
                if gap < skin { reach = max(reach, 2 * skin - gap + rig.spacing) }
            }
            if reach > 0 {
                for i in 0..<rig.count where !mask[i] {
                    mask[i] = held.contains { (rig.rest[i] - rig.rest[$0]).norm <= reach }
                }
            }
            result[to] = mask
        }
        deformables.exempt[id] = result
        return result
    }
}

/// A fingerprint of everything around a sleeping deformable. FNV-1a over
/// the bits, so it is the same number on every run and after a load.
struct DeformableDigest {
    var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ bits: UInt64) { value = (value ^ bits) &* 0x100_0000_01b3 }
    mutating func add(_ x: Double) { add(x.bitPattern) }
    mutating func add(_ v: D3) { add(v.x); add(v.y); add(v.z) }
    mutating func add(_ text: String) { for byte in text.utf8 { add(UInt64(byte)) } }
}
