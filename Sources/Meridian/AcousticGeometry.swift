import Foundation

extension Game {
    /// An invisible collision piece is a contact face of its enclosing
    /// shell, even if its coating is a different material. Independently
    /// moving objects and visible subassemblies keep their own geometry.
    func structuralShell(of entity: Entity) -> Entity {
        var part = entity
        while part.wallThickness == nil, part.vibration == nil, part.body == nil, !part.moves, part.hidden == true,
              let id = part.parent, let parent = worldEntity(id) {
            part = parent
        }
        return part.wallThickness == nil && part.vibration == nil ? entity : part
    }

    /// Both OBJ meshes and imported or generated GLBs have metric bounds.
    /// The rest pose is the reference frame for structural modes.
    func shellBounds(_ key: String) -> (low: V3, high: V3)? {
        if let mesh = mesh(key) { return mesh.bounds }
        guard let parts = model(key)?.parts, var bounds = parts.first?.mesh.bounds else { return nil }
        for part in parts.dropFirst() {
            bounds.low = pointwiseMin(bounds.low, part.mesh.bounds.low)
            bounds.high = pointwiseMax(bounds.high, part.mesh.bounds.high)
        }
        return bounds
    }

    /// Recognize a circular horizontal rim even when the lathe recipe is
    /// absent. Require near-constant outer support in all angular sectors.
    /// Bound the sample count independently of the render triangle count.
    func isRoundShell(_ key: String, _ bounds: (low: V3, high: V3)) -> Bool {
        if let shape = shapes[key], shape.edits == nil, shape.source == nil {
            return ["lathe", "tube", "cylinder", "torus"].contains(shape.kind)
        }
        let center = (bounds.low + bounds.high) * 0.5
        let half = (bounds.high - bounds.low) * 0.5
        guard min(half.x, half.z) > 0 else { return false }
        let meshes = model(key)?.parts.map(\.mesh) ?? [mesh(key)].compactMap { $0 }
        let samples = max(1, 1024 / max(1, meshes.count))
        var sectors: UInt16 = 0
        for mesh in meshes {
            let count = mesh.vertices.count
            for i in 0..<min(samples, count) {
                let p = (mesh.vertices[i * count / min(samples, count)].position - center)
                let x = p.x / half.x, z = p.z / half.z, r2 = x*x + z*z
                guard r2 < 1.12 else { return false }
                if r2 > 0.87 {
                    let angle = atan2f(z, x) * (8 / .pi)
                    sectors |= 1 << (Int(angle.rounded()) & 15)
                }
            }
        }
        return sectors.nonzeroBitCount >= 15
    }
}
