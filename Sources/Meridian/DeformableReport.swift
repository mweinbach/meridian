import Foundation

/// The state of a deformable in numbers a script can check: how far it is
/// stretched, how fast it moves and whether it has come to rest.
public struct DeformableReport: Codable, Equatable, Sendable {
    public let kind: Deformable.Kind
    public let particles: Int
    /// Particles held in place, and particles tied to a dynamic body.
    public let pinned, attached: Int
    public let substeps: Int
    public let mass: Double
    /// Largest and mean change of an edge's length over its rest length.
    public let maxStrain, meanStrain: Double
    /// Joules, and the fastest particle in metres per second.
    public let kineticEnergy, peakSpeed: Double
    /// Asleep: still for half a second with nothing around it moving.
    public let atRest: Bool
    public let center, low, high: D3
    /// Surface area now and at rest, for a cloth or a soft body.
    public let area, restArea: Double?
    /// Length now and at rest, for a rope.
    public let length, restLength: Double?
    /// Enclosed volume now and at rest, for a soft body.
    public let volume, restVolume: Double?
}

extension Game {
    public func deformableReport(_ id: String) -> DeformableReport? {
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return nil }
        let state = deformableState(id, rig, settings, at: world), x = state.points
        var pinned = Set<Int>(), attached = Set<Int>()
        for pin in settings.pins ?? [] {
            let tied = pin.attach == true && pin.to.flatMap { dynamicOwner(of: $0) } != nil
            for vertex in pin.vertices {
                guard let particle = rig.particle(ofVertex: vertex), !pinned.contains(particle),
                      !attached.contains(particle) else { continue }
                if tied { attached.insert(particle) } else { pinned.insert(particle) }
            }
        }
        var worst = 0.0, total = 0.0, length = 0.0
        for link in rig.stretch {
            let now = (x[Int(link.a)] - x[Int(link.b)]).norm, strain = abs(now - link.rest) / link.rest
            worst = max(worst, strain)
            total += strain
            length += now
        }
        var energy = 0.0, peak = 0.0, center = D3.zero, low = x[0], high = x[0]
        for i in 0..<rig.count {
            let speed = (state.velocities[i] * state.velocities[i]).sum(), mass = 1 / rig.inverseMass[i]
            energy += 0.5 * mass * speed
            peak = max(peak, speed)
            center += x[i] * mass
            low = pointwiseMin(low, x[i])
            high = pointwiseMax(high, x[i])
        }
        var area = 0.0, volume = 0.0
        let t = rig.triangles
        for k in stride(from: 0, to: t.count, by: 3) {
            let a = x[Int(t[k])] - x[0], b = x[Int(t[k + 1])] - x[0], c = x[Int(t[k + 2])] - x[0]
            area += (b - a).crossed(with: c - a).norm / 2
            volume += (a * b.crossed(with: c)).sum() / 6
        }
        let surface = rig.kind != .rope, solid = rig.kind == .soft
        return DeformableReport(kind: rig.kind, particles: rig.count, pinned: pinned.count, attached: attached.count,
                                substeps: settings.resolvedSubsteps, mass: rig.mass, maxStrain: worst,
                                meanStrain: total / Double(max(1, rig.stretch.count)), kineticEnergy: energy,
                                peakSpeed: peak.squareRoot(), atRest: state.asleep != nil,
                                center: center / rig.mass, low: low, high: high,
                                area: surface ? area : nil, restArea: surface ? rig.area : nil,
                                length: surface ? nil : length, restLength: surface ? nil : rig.length,
                                volume: solid ? volume : nil, restVolume: solid ? rig.volume : nil)
    }

    /// Why an entity's deformable would be refused, before it is stored.
    public func deformableFault(for entity: Entity) -> DeformableFault? {
        var all = entities
        all[entity.id] = entity
        return Self.deformableFault(entity, in: all, assets: assets)
    }

    /// The particles inside a world box now, as a pin names them: one mesh
    /// vertex for each, or a rope's particle indices.
    public func deformableSelection(_ id: String, low: D3, high: D3) -> [Int]? {
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return nil }
        let points = deformableState(id, rig, settings, at: world).points
        func inside(_ p: D3) -> Bool { !(0..<3).contains { p[$0] < low[$0] || p[$0] > high[$0] } }
        if rig.kind == .rope { return points.indices.filter { inside(points[$0]) } }
        var taken = Set<Int32>(), vertices = [Int]()
        for (vertex, particle) in rig.particleOf.enumerated() where inside(points[Int(particle)]) {
            if taken.insert(particle).inserted { vertices.append(vertex) }
        }
        return vertices
    }
}
