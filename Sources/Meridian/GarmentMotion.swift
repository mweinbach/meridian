import Foundation

/// Per-instance state. Anchors and offsets are in the current model frame.
/// Velocity includes the carrier's motion, in model units per fixed tick.
struct GarmentMotion: Codable, Sendable {
    struct Particle: Codable, Sendable {
        var anchor, offset, velocity: V3
    }

    private(set) var particles = [Particle]()
    private(set) var saturation: Float = 0
    private(set) var soak: FabricSoak?
    private var origin = D3.zero
    private var angles = V3.zero
    private var scale = V3(repeating: 1)
    private var priorCapsules: [CollisionCapsule]?

    mutating func placeAfterCut(_ entity: Entity) {
        priorCapsules = nil
        origin = entity.position
        angles = V3(entity.pitch ?? 0, entity.yaw, entity.roll ?? 0)
    }

    func valid(for settings: GarmentSettings) -> Bool {
        guard origin.inWorld, (0...1).contains(saturation), angles.x.isFinite, angles.y.isFinite, angles.z.isFinite,
              soak?.valid(saturation: saturation) != false,
              priorCapsules.map({ $0.count <= 16 && $0.allSatisfy(\.isValid) }) != false,
              scale.min() >= 0.000001, scale.max() <= 1e9, particles.count == GarmentRig.count else { return false }
        for (i, p) in particles.enumerated() {
            let limit = settings.maxDisplacement * Float(i / GarmentRig.columns) / Float(GarmentRig.spans)
            guard length(p.anchor) <= 1e8, length(p.velocity) <= 1e8, length(p.offset) <= limit * 1.0001,
                  i >= GarmentRig.columns || (p.offset == .zero && p.velocity == .zero) else { return false }
        }
        return true
    }

    @discardableResult
    mutating func step(_ entity: Entity, settings: GarmentSettings, rig: GarmentRig, anchors: [V3],
                       capsules: [CollisionCapsule], weather: Weather?, worldGravity: Double = WorldPhysics.standardGravity,
                       water: FabricWater? = nil, contacts: WearableContacts? = nil,
                       export: Bool = false) -> WearableSurface? {
        let width = GarmentRig.columns, count = GarmentRig.count
        let basis = Basis(entity), prior = Basis(pitch: angles.x, yaw: angles.y, roll: angles.z)
        let shift = V3(basis.inverse(origin - entity.position)) / entity.scale
        let reset = particles.isEmpty || scale != entity.scale || length(shift) > max(1, 4 * settings.radius)
        let fabric = FabricSettings(preset: settings.fabric)
        let previousSaturation = particles.isEmpty ? nil : saturation
        // Rebase before narrowing any world position to Float. A rotating
        // actor carries the waistband but leaves the free hem with inertia.
        let frame = GLTFAffine(x: V3(basis.inverse(prior.x)) * scale.x / entity.scale,
                               y: V3(basis.inverse(prior.y)) * scale.y / entity.scale,
                               z: V3(basis.inverse(prior.z)) * scale.z / entity.scale, t: shift)
        origin = entity.position
        angles = V3(entity.pitch ?? 0, entity.yaw, entity.roll ?? 0)
        scale = entity.scale
        if reset { particles = anchors.map { Particle(anchor: $0, offset: .zero, velocity: .zero) } }

        var immersed: Float = 0
        let samples = water.map { sea in
            anchors.indices.map { i in
                let local = anchors[i] + frame.direction(particles[i].offset)
                let wet = sea.sample(V3(basis.rotate(D3(local * scale))), thickness: fabric.thickness)
                // End rings cover half as much material as interior rings.
                immersed += (i < width || i >= count - width) ? 0.5 * wet.fraction : wet.fraction
                return wet
            }
        }
        immersed = saturate(immersed / Float(count - width))
        saturation = fabric.saturation(after: previousSaturation, weather: weather, immersed: immersed,
                                       porosity: water?.porosity, soak: &soak)
        let mass = fabric.arealDensity(at: saturation)
        let solve = contacts?.solve
        var hits = [WearableHit?](repeating: nil, count: solve == nil ? 0 : count)
        var weights = [Float]()
        if let solve, let contacts {
            solve.friction *= fabric.friction * (1 + 0.5 * saturation)
            let old = reset ? nil : priorCapsules
            solve.volumes = capsules.enumerated().map { i, cap in
                guard let old, old.indices.contains(i) else { return WearableVolume(cap, from: cap) }
                let prior = CollisionCapsule(start: frame.point(old[i].start), end: frame.point(old[i].end),
                                             radius: old[i].radius)
                return WearableVolume(cap, from: prior)
            }
            // Lump each posed face's wet mass onto its three controls. UV
            // seams, trim and render subdivision do not add another load.
            weights = [Float](repeating: 0, count: count)
            for face in rig.triangles {
                let a = Int(face.x), b = Int(face.y), c = Int(face.z)
                let u = contacts.world(anchors[b] - anchors[a]), v = contacts.world(anchors[c] - anchors[a])
                let share = length(cross(u, v)) * (mass / 6)
                weights[a] += share
                weights[b] += share
                weights[c] += share
            }
        }
        priorCapsules = solve == nil || capsules.isEmpty ? nil : capsules
        let wind = V3(basis.inverse(D3(weather?.wind ?? .zero)))
        let gravity = V3(basis.inverse(D3(0, -worldGravity, 0)))
        // Half the air density times the pressure coefficient, reduced for
        // the portion of the airflow shielded by the wearer and outer folds.
        let air = 0.27 * fabric.drag * settings.windResponse / mass
        let attenuation = (1 - settings.damping) / (1 + 0.3 * fabric.absorbency * saturation)
        let drape = 0.018 + 0.10 * settings.stiffness
        let distance = settings.maxDisplacement / Float(GarmentRig.spans)
        var points = anchors
        var previous = anchors
        for i in 0..<width {
            if !reset && (export || settings.selfCollision || solve != nil) { previous[i] = frame.point(particles[i].anchor) }
            particles[i] = Particle(anchor: anchors[i], offset: .zero, velocity: .zero)
        }
        for i in width..<count {
            let p = particles[i], anchor = anchors[i]
            let oldAnchor = reset ? anchor : frame.point(p.anchor)
            let offset = reset ? .zero : frame.direction(p.offset)
            let velocity = reset ? .zero : frame.direction(p.velocity)
            previous[i] = oldAnchor + offset
            let relative = velocity - (anchor - oldAnchor)
            let inertia = limited(relative, to: settings.maxDisplacement * 0.65)
            let tangent = (anchors[rig.right(i)] - anchors[rig.left(i)]) * scale
            let vertical = (anchors[i - width] - anchors[i + width < count ? i + width : i]) * scale
            let normal = normalized(cross(tangent, vertical))
            let airflow = limited(wind - velocity * scale * 60, to: 28)
            let incidence = dot(airflow, normal)
            let pressure = normal * (incidence * abs(incidence)) + airflow * 0.45
            let prediction: V3
            if let wet = samples?[i], wet.fraction > 0 {
                let load = FabricWaterLoad(material: fabric, massPerArea: mass,
                                           waterDensity: wet.density, porosity: water?.porosity)
                let lift = load.buoyancy * wet.fraction
                let weight = wet.pressureGravity.map { gravity - V3(basis.inverse(D3($0))) * lift }
                    ?? (gravity * (1 - lift))
                let acceleration = (weight + air * pressure * (1 - wet.fraction)) / (3600 * scale)
                let carry = anchor - oldAnchor
                // Drag sees absolute cloth velocity, including the animated
                // joint's travel. Return to offsets only after integration.
                let travel = (carry + inertia * attenuation + acceleration) * scale
                let current = V3(basis.inverse(D3(wet.current)))
                let result = load.damp(travel, normal: normal, current: current, fraction: wet.fraction,
                                       dt: Float(Game.timeStep))
                prediction = offset + result / scale - carry
            } else {
                let acceleration = (gravity + air * pressure) / (3600 * scale)
                prediction = offset + inertia * attenuation + acceleration
            }
            let depth = Float(i / width) / Float(GarmentRig.spans)
            let delta = prediction * (1 - drape * (1.6 - depth))
            points[i] += limited(delta, to: distance * Float(i / width))
        }

        // Project against the animated lengths. Rest-pose distances would
        // fight the stride every time the legs separate.
        let lengths = rig.links.map { length(anchors[$0.a] - anchors[$0.b]) }
        let skin = 0.5 * fabric.thickness
        for pass in 0..<4 {
            for j in rig.links.indices {
                let k = pass.isMultiple(of: 2) ? j : rig.links.count - 1 - j
                let link = rig.links[k]
                let d = points[link.a] - points[link.b]
                let size = length(d)
                guard size > 1e-10 else { continue }
                let correction = d * (1 - lengths[k] / size)
                points[link.a] -= correction * link.weightA
                points[link.b] += correction * link.weightB
            }
            if settings.selfCollision {
                rig.separateFolds(&points, previous: previous, gap: fabric.thickness, solve: solve)
            }
            for i in width..<count {
                var point = points[i]
                if let contacts, solve != nil {
                    if pass == 1 {
                        let left = rig.left(i)
                        for j in [i - width, left] where j != i {
                            let push = contacts.probeEdge(point, attachedTo: points[j], from: previous[i],
                                                         priorBase: previous[j], pinned: j < width,
                                                         padding: skin, hit: &hits[i])
                            if j >= width { points[j] += push }
                            point += push
                        }
                    }
                    point = contacts.resolve(point, from: previous[i], padding: skin, hit: &hits[i])
                } else {
                    for cap in capsules { point = cap.project(point, padding: 0.5 * fabric.thickness) }
                    if let contacts { point = contacts.project(point, from: previous[i], padding: skin) }
                }
                points[i] = anchors[i] + limited(point - anchors[i], to: distance * Float(i / width))
            }
        }
        for i in width..<count {
            let offset = limited(points[i] - anchors[i], to: distance * Float(i / width))
            var travel = points[i] - previous[i]
            if let solve, let contacts, let hit = hits[i] {
                let priorOffset = reset ? V3.zero : frame.direction(particles[i].offset)
                let carry = anchors[i] - previous[i] + priorOffset
                let relative = contacts.local(solve.velocity(hit, mass: weights[i])) - carry
                // An unreachable prop cannot inject an arbitrary speed into
                // the next prediction. The anchor's own travel is unrestricted.
                travel = carry + limited(relative, to: settings.maxDisplacement)
            }
            particles[i] = Particle(anchor: anchors[i], offset: offset, velocity: travel)
        }
        guard export else { return nil }
        func world(_ p: V3) -> V3 { V3(basis.rotate(D3(p * entity.scale))) }
        // Pinned controls have zero solver velocity but a moving joint may
        // sweep them through the outer layer. Export their actual travel too.
        return WearableSurface(origin: entity.position, positions: points.map(world),
                               travel: points.indices.map { world(points[$0] - previous[$0]) }, faces: rig.triangles,
                               padding: skin * entity.scale.max(), layer: settings.contactLayer,
                               friction: fabric.friction * (1 + 0.5 * saturation))
    }

    private func limited(_ vector: V3, to limit: Float) -> V3 {
        let size = dot(vector, vector)
        return size > limit * limit ? vector * (limit / size.squareRoot()) : vector
    }

    /// Transport the imported split normals with the cage. Interpolate the
    /// vector part of a quaternion divided by w (the half-angle tangent).
    /// One rotation per control preserves small folds and hard metal edges.
    private func rotations(_ rig: GarmentRig, fromRest: Bool = false) -> [V3] {
        let width = GarmentRig.columns
        var result = Array(repeating: V3.zero, count: particles.count)
        for i in (fromRest ? 0 : width)..<particles.count {
            let a = particles[rig.left(i)], b = particles[rig.right(i)]
            let above = i < width ? i : i - width
            let below = i + width < particles.count ? i + width : i
            let c = particles[above], d = particles[below]
            let across = b.anchor - a.anchor, vertical = d.anchor - c.anchor
            let tangent = fromRest ? rig.rest[rig.right(i)] - rig.rest[rig.left(i)] : across
            let down = fromRest ? rig.rest[below] - rig.rest[above] : vertical
            let x = normalized(tangent), z = normalized(cross(x, down)), y = cross(z, x)
            let u = normalized(across + (b.offset - a.offset))
            let w = normalized(cross(u, vertical + (d.offset - c.offset))), v = cross(w, u)
            let divisor = max(0.5, 1 + dot(x, u) + dot(y, v) + dot(z, w))
            result[i] = (cross(x, u) + cross(y, v) + cross(z, w)) / divisor
        }
        return result
    }

    func deform(_ parts: [Model.Part], rig: GarmentRig) -> [Model.Part] {
        var result = parts
        let offsets = particles.map(\.offset), rotations = self.rotations(rig)
        let frames = rig.rigid.isEmpty ? [] : self.rotations(rig, fromRest: true)
        let shifts = rig.rigid.isEmpty ? [] : particles.indices.map { particles[$0].anchor - rig.rest[$0] + offsets[$0] }
        for (index, bindings, refinement) in rig.layers {
            let part = parts[index]
            var vertices = part.mesh.vertices
            vertices.withUnsafeMutableBufferPointer { buffer in
                if let (mount, rest) = rig.rigid[index], buffer.count <= rest.vertices.count {
                    // An unskinned buckle needs the carrier's full animated
                    // transform. Reusing a skinned buckle would stretch it.
                    let pivot = rest.vertices[Int(mount.vertex)].position
                    let spin = mount.interpolate(frames), origin = mount.interpolate(rig.rest)
                    func rotate(_ p: V3) -> V3 {
                        let turn = cross(spin, p)
                        return p + (turn + cross(spin, turn)) * (2 / (1 + dot(spin, spin)))
                    }
                    let target = origin + mount.interpolate(shifts) + rotate(pivot - origin)
                    for i in buffer.indices {
                        buffer[i].position = target + rotate(rest.vertices[i].position - pivot)
                        buffer[i].normal = rotate(rest.vertices[i].normal)
                    }
                    return
                }
                for binding in bindings {
                    let i = Int(binding.vertex)
                    // Control vertices form the unchanged prefix. Bindings
                    // are stored in increasing vertex order.
                    if i >= buffer.count { break }
                    let spin = binding.interpolate(rotations)
                    let turn = cross(spin, buffer[i].normal)
                    buffer[i].position += binding.interpolate(offsets)
                    // Both endpoints have already moved. Only adjust a
                    // midpoint if the garment actually drives that vertex.
                    if let refinement, i >= refinement.baseCount {
                        let edge = refinement.edges[i - refinement.baseCount]
                        buffer[i].position = edge.bounded(buffer[i].position) { buffer[$0].position }
                    }
                    buffer[i].normal += (turn + cross(spin, turn)) * (2 / (1 + dot(spin, spin)))
                }
            }
            let mesh = Mesh(deforming: part.mesh, vertices: vertices)
            result[index] = Model.Part(mesh: mesh, material: part.material, materialName: part.materialName)
        }
        return result
    }
}
