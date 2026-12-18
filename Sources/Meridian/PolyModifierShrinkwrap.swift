import Foundation

extension PolyMesh {
    /// Pull selected vertices onto another asset's surface, placed by `offset`,
    /// `rotation` and `scale` as a boolean operand is.
    ///
    /// - `nearest` (default) moves each vertex to the closest surface point, then `gap` out along the target's normal.
    /// - `surface` does the same but keeps the side each vertex started on: inside stays `gap` inside.
    /// - `project` casts a ray along `normal` (default each vertex's own normal), `both` ways and taking
    ///   the nearer hit, or only `forward` or `backward`; vertices whose rays miss stay where they are.
    ///
    /// `amount` blends from the start (0) to the target point (1); vertices whose target lies
    /// farther than `limit` stay. The target's normal is interpolated across its triangles,
    /// so a `gap` follows a curved surface smoothly.
    func shrinkwrapped(_ chosen: [Bool], _ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        let target = try inputs.operand(edit).placed(offset: edit.offset, rotation: edit.rotation, scale: edit.scale)
        guard target.faceCount > 0 else { throw ModelingError("shrinkwrap target \(edit.modifier.operand ?? "") has no faces") }
        let tree = SurfaceTree(target), normals = (0..<target.vertexCount).map(target.vertexNormal)
        let mode = edit.mode ?? "nearest", gap = edit.modifier.gap ?? 0, blend = edit.amount ?? 1
        let reach = edit.modifier.limit ?? .greatestFiniteMagnitude, sides = edit.modifier.sides ?? "both"
        let own = mode == "project" && edit.normal == nil ? (0..<vertexCount).map(vertexNormal) : []
        let fixed = edit.normal.map(normalized)
        func smooth(_ hit: SurfaceTree.Hit) -> V3 {
            let t = tree.triangles[hit.triangle]
            let n = normals[Int(t.x)] * hit.weights.x + normals[Int(t.y)] * hit.weights.y + normals[Int(t.z)] * hit.weights.z
            return length(n) > 1e-12 ? normalized(n) : hit.normal
        }
        var out = positions
        for v in 0..<vertexCount where chosen[v] {
            let p = positions[v]
            var goal: V3?
            switch mode {
            case "project":
                let d = fixed ?? own[v]
                guard d != .zero else { continue }
                let ahead = sides == "backward" ? nil : tree.raycast(from: p, direction: d, within: reach)
                let behind = sides == "forward" ? nil : tree.raycast(from: p, direction: -d, within: reach)
                var hit = ahead
                if let back = behind, hit.map({ back.distance < $0.distance }) != false { hit = back }
                if let hit { goal = hit.position + smooth(hit) * gap }
            default:
                guard let hit = tree.closest(to: p, within: reach) else { continue }
                let n = smooth(hit)
                let inside = mode == "surface" && dot(p - hit.position, hit.normal) < 0
                goal = hit.position + n * (inside ? -gap : gap)
            }
            if let goal { out[v] = p + (goal - p) * blend }
        }
        return try moving(out)
    }
}
