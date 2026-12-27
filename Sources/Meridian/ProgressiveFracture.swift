import Foundation

extension CellFractureResult {
    /// Density still defines a static asset's weight. When replacing a dynamic
    /// source, distribute its actual mass over the surviving cells. Account for
    /// dropped slivers, inset margins and Float storage before inheriting spin.
    func partition(_ id: String, mass: Float?, density: Float) throws -> [Float] {
        guard let mass else {
            return shards.map { Float(min(1e6, max(0.001, Double(density) * $0.volume))) }
        }
        let total = Double(mass), floor = Double(Float(0.001))
        guard total >= floor * Double(shards.count), fragmentVolume > 0 else {
            throw SceneError.invalidEntity(id, reason: "needs at least 0.001 kg per surviving shard to conserve mass")
        }
        // Reserve the minimum only on pieces that actually need it.
        var left = total, volume = fragmentVolume
        var masses = Array(repeating: Float.zero, count: shards.count)
        let ordered = shards.sorted { $0.volume != $1.volume ? $0.volume < $1.volume : $0.index < $1.index }
        for (n, shard) in ordered.enumerated() {
            let share = n == ordered.count - 1 ? max(floor, left) : max(floor, left * shard.volume / volume)
            masses[shard.index] = Float(share)
            left -= share
            volume -= shard.volume
        }
        return masses
    }
}

extension RigidBody {
    private func spinMomentum(_ omega: D3) -> D3 {
        basis.rotate(basis.inverse(omega) / inverseMoments)
    }

    /// Transport momentum using the solver's hull centres and principal
    /// moments, which can differ from the render mesh's signed-volume values.
    /// Locks then open without changing any of these velocities.
    func transferMotion(to shards: inout [Entity], in game: Game) throws {
        let pieces = shards.map { game.rigidBody($0) }
        let kg = pieces.map { Double($0.material.mass) }
        let mass = kg.reduce(0, +)
        let momentum = motion.linear * Double(material.mass)
        var centre = D3.zero
        for i in pieces.indices { centre += (pieces[i].position - position) * (kg[i] / mass) }
        let arms = pieces.map { $0.position - position - centre }
        // The total inertia is the sum about each cell's own centre plus the
        // parallel-axis term. Solve its three columns for the common spin.
        func inertia(_ spin: D3) -> D3 {
            var result = D3.zero
            for i in pieces.indices {
                let orbital = spin.crossed(with: arms[i]) * kg[i]
                result += pieces[i].spinMomentum(spin) + arms[i].crossed(with: orbital)
            }
            return result
        }
        let x = inertia(D3(1, 0, 0)), y = inertia(D3(0, 1, 0)), z = inertia(D3(0, 0, 1))
        let target = spinMomentum(motion.angular) - centre.crossed(with: momentum)
        let determinant = x.projected(on: y.crossed(with: z))
        guard determinant > 0 && determinant.isFinite else {
            throw SceneError.invalidEntity(id, reason: "shard assembly has no invertible inertia")
        }
        let spin = V3(D3(target.projected(on: y.crossed(with: z)),
                         target.projected(on: z.crossed(with: x)),
                         target.projected(on: x.crossed(with: y))) / determinant)
        for i in shards.indices {
            shards[i].velocity = momentum / mass + D3(spin).crossed(with: arms[i])
            shards[i].body?.angularVelocity = spin == .zero ? nil : spin
        }
    }
}

extension Game {
    /// Complete the load pass before removing any constraint. The next 60 Hz
    /// solve redistributes weight through the remaining paths. No recursive
    /// flood, new bodies or separation kicks. Simultaneous failures are ordered
    /// by joint ID, independent of dictionary, contact and island visitation.
    static let bondReleaseLimit = 4

    /// Stage local damage pulses alongside solver reactions. Several strikes in
    /// one frame add energy, but only the fixed-tick pass can start a cascade.
    func strikeBonds(at point: D3, radius: Double, energy: Double) -> Set<String> {
        var affected = Set<String>()
        for name in mechanisms.bondNames {
            guard let joint = mechanisms.joints[name], let material = joint.bond,
                  joint.bondDamage?.cause == nil, let a = worldEntity(joint.a) else { continue }
            let anchor = a.position + a.rotation.rotate(joint.frameA.position)
            let distance = (anchor - point).norm
            guard distance < radius else { continue }
            let weight = 1 - distance / radius
            var history = joint.bondDamage ?? BondDamage()
            history.strike(energy * weight * weight / material.impactEnergy)
            mechanisms.joints[name]?.bondDamage = history
            affected.formUnion(joint.endpoints)
        }
        return affected
    }

    func advanceBonds() -> [String] {
        var failures = [String]()
        for name in mechanisms.bondNames.sorted() {
            guard let joint = mechanisms.joints[name], let material = joint.bond, !joint.separated else { continue }
            let rows = keptLoads(name)
            let load = physicsWorld.mechanism.bondPeaks[name] ?? joint.restingLoad(rows)
            let force = rows.flatMap { $0.count == 6 ? D3($0[0], $0[1], $0[2]) : nil } ?? .zero
            var history = joint.bondDamage ?? BondDamage()
            let previous = history.slip
            history.advance(load: load, material: material, reaction: joint.frameB.rotation.rotate(force))
            if history.slip != previous { for id in joint.endpoints { wakeIsland(of: id) } }
            if history != joint.bondDamage { mechanisms.joints[name]?.bondDamage = history }
            if history.cause != nil { failures.append(name) }
        }
        guard !failures.isEmpty else { return [] }
        // A queued failure is latched in the joint, so even saving between
        // waves and unloading a span cannot bring a severed face back to life.
        let released = Array(failures.prefix(Self.bondReleaseLimit))
        for name in released { separateBond(name, at: tick + 1) }
        return released
    }

    private func separateBond(_ name: String, at tick: Int) {
        guard let joint = mechanisms.joints[name] else { return }
        var history = joint.bondDamage ?? BondDamage()
        history.release(at: tick)
        mechanisms.joints[name]?.bondDamage = history
        physicsWorld.forget(joint: name)
        for id in joint.endpoints { wakeIsland(of: id) }
        if let a = worldEntity(joint.a) {
            let point = a.position + a.rotation.rotate(joint.frameA.position)
            if point.inWorld {
                recordFracture(at: point, released: 1, energy: Float(min(4, history.load)), color: a.color)
            }
        }
    }

    /// Remove this load path immediately, retaining the two ends for inspection.
    public func cutBond(named name: String) throws {
        guard let joint = mechanisms.joints[name], joint.bond != nil else { throw JointError("No bond named \(name)") }
        if !joint.separated { separateBond(name, at: tick) }
    }

    /// Clear damage. If the ends have come apart, capture their current pose,
    /// avoiding a sudden correction back across the gap. Restart restores the
    /// original authored layout as well.
    public func resetBond(named name: String) throws {
        guard var joint = mechanisms.joints[name], joint.bond != nil, let a = worldEntity(joint.a)
        else { throw JointError("No bond named \(name)") }
        if joint.separated || (joint.bondDamage?.slip ?? .zero) != .zero {
            let point = a.position + a.rotation.rotate(joint.frameA.position)
            let rotation = a.rotation * joint.frameA.rotation
            if let id = joint.b, let b = worldEntity(id) {
                joint.frameB = Joint.Frame(position: b.rotation.conjugate.rotate(point - b.position),
                                           rotation: b.rotation.conjugate * rotation)
            } else {
                joint.frameB = Joint.Frame(position: point, rotation: rotation)
            }
        }
        joint.bondDamage = nil
        try setBodyJoint(joint, named: name)
    }

    /// Dynamic fragments with no path through intact fixed links to a
    /// kinematic or static body or the world. Ground contacts can still hold
    /// a detached assembly up. They are deliberately not structural anchors.
    public var unsupportedFragments: [String] {
        var edges = [String: [String]](), anchored = Set<String>(), fragments = Set<String>()
        guard !mechanisms.bondNames.isEmpty else { return [] }
        for joint in mechanisms.joints.values where joint.kind == .fixed {
            let a = dynamicOwner(of: joint.a), b = joint.b.flatMap { dynamicOwner(of: $0) }
            if joint.bond != nil {
                if let a { fragments.insert(a) }
                if let b { fragments.insert(b) }
            }
            if joint.separated { continue }
            if let a, let b {
                edges[a, default: []].append(b)
                edges[b, default: []].append(a)
            } else if let end = a ?? b {
                anchored.insert(end)
            }
        }
        var frontier = Array(anchored)
        while let id = frontier.popLast() {
            for other in edges[id] ?? [] where anchored.insert(other).inserted { frontier.append(other) }
        }
        return fragments.subtracting(anchored).sorted()
    }
}
