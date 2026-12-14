import Foundation

extension PhysicsWorld {
    /// Only the two named shapes stop touching, as for a distance joint.
    func filter(_ joint: Joint) -> UInt64? {
        guard !joint.collideConnected, let b = joint.b, let i = layout.first[joint.a], let j = layout.first[b]
        else { return nil }
        return pairKey(i, j)
    }

    /// A frame authored on an entity, restated on the body that carries it:
    /// the root of a compound, or a hull's own centre of mass and principal axes.
    private func frame(_ frame: Joint.Frame, on index: Int) -> Joint.Frame {
        let shape = bodies[index]
        guard let owner = shape.owner else {
            guard let tilt = shape.shape?.tilt else {
                return Joint.Frame(position: shape.local(frame.position), rotation: frame.rotation)
            }
            let rotation = tilt.conjugate * frame.rotation
            return Joint.Frame(position: shape.local(frame.position), rotation: rotation.normalized ?? rotation)
        }
        let rotation = bodies[owner].orientation.conjugate * shape.entityOrientation * frame.rotation
        return Joint.Frame(position: anchor(frame.position, on: index), rotation: rotation.normalized ?? rotation)
    }

    mutating func connect(_ definitions: Mechanisms) {
        guard !definitions.isEmpty || !mechanism.isEmpty else { return }
        var state = MechanismState()
        swap(&state, &mechanism)
        state.bind(definitions, kept: jointLoads) { joint in
            guard let i = layout.first[joint.a], let j = joint.b.map({ layout.first[$0] }) ?? 0 else { return nil }
            let a = slot(i), b = slot(j)
            let freeA = bodies[a].inverseMass > 0, freeB = b != 0 && bodies[b].inverseMass > 0
            guard freeA || freeB, a != b else { return nil }
            var bound = joint
            bound.frameA = frame(joint.frameA, on: i)
            bound.frameB = frame(joint.frameB, on: j)
            return (a, b, freeA, freeB, bound)
        }
        state.grouped.removeAll(keepingCapacity: true)
        for members in definitions.groups.values {
            let shapes = members.compactMap { layout.first[$0] }
            for (n, i) in shapes.enumerated() {
                for j in shapes[(n + 1)...] { state.grouped.insert(pairKey(i, j)) }
            }
        }
        mechanism = state
        for link in mechanism.links {
            if let key = filter(link.joint) { suppressed.insert(key) }
        }
        suppressed.formUnion(mechanism.grouped)
    }

    /// Whether a six-axis joint or a group still keeps this pair apart.
    func mechanismHolds(_ key: UInt64) -> Bool {
        if mechanism.isEmpty { return false }
        if mechanism.grouped.contains(key) { return true }
        return mechanism.links.indices.contains { mechanism.alive($0) && filter(mechanism.links[$0].joint) == key }
    }

    mutating func retireBrokenMechanisms() {
        for index in mechanism.fresh {
            let link = mechanism.links[index]
            broken.insert(link.name)
            guard let key = filter(link.joint), !mechanismHolds(key) else { continue }
            if !links.contains(where: { !broken.contains($0.name) && filter($0.joint) == key }) { suppressed.remove(key) }
        }
        mechanism.fresh.removeAll(keepingCapacity: true)
    }

    /// File this tick's loads by name, where a save and the next tick find them.
    mutating func storeMechanismLoads() {
        for (n, link) in mechanism.links.enumerated() {
            let loads = mechanism.loads[n]
            jointLoads[link.name] = mechanism.alive(n) && loads.contains(where: { $0 != 0 }) ? loads : nil
        }
        for (n, link) in mechanism.couplings.enumerated() {
            let loads = mechanism.couplingLoads[n]
            jointLoads[link.name] = loads.contains(where: { $0 != 0 }) ? loads : nil
        }
    }
}
