import Foundation

extension PolyMesh {
    /// Mirror with `clip`: first cut the mesh at the plane and drop whatever
    /// crossed it, on the side away from the mesh's centroid, so the two
    /// halves meet exactly on the plane and weld there.
    func mirroredClipped(_ edit: PolyEdit) throws -> PolyMesh {
        var plain = edit
        plain.modifier = PolyModifierFields()
        guard edit.modifier.clip == true else { return try mirrored(plain) }
        let k = ["x", "y", "z"].firstIndex(of: edit.axis!)!, plane = edit.point?[k] ?? 0
        var normal = V3.zero, point = V3.zero
        normal[k] = centroid([Bool](repeating: true, count: vertexCount))[k] >= plane ? 1 : -1
        point[k] = plane
        let cut = try bisecting([Bool](repeating: true, count: faceCount),
                                PolyEdit(kind: "bisect", point: point, normal: normal, mode: "above", fill: false))
        guard cut.faceCount > 0 else { throw ModelingError("mirror clip removed the whole mesh; it lies across the plane") }
        return try cut.mirrored(plain)
    }

    /// Array with a per-copy `scale` step, or `mode` `radial`: `count` copies
    /// spread over `sweep` (default a full turn) about `axis` (default y)
    /// through `pivot`. Offset, rotation and scale still apply per step.
    func arrayedStepped(_ edit: PolyEdit) throws -> PolyMesh {
        let count = edit.count!, pivot = edit.pivot ?? .zero, scale = edit.scale ?? V3(repeating: 1)
        let angles = edit.rotation ?? .zero, offset = edit.offset ?? .zero
        guard count > 1 else { return self }
        var turn: (V3) -> V3 = { $0 }
        if edit.mode == "radial" {
            var axis = V3.zero
            axis[["x", "y", "z"].firstIndex(of: edit.axis ?? "y")!] = 1
            let sweep = edit.modifier.sweep ?? 2 * .pi
            let step = abs(abs(sweep) - 2 * .pi) < 1e-5 ? sweep / Float(count) : sweep / Float(count - 1)
            turn = { rotate($0, about: axis, angle: step) }
        }
        var builder = PolyBuilder(self, faces: true), copy = positions
        for _ in 1..<count {
            copy = copy.map { pivot + turn(rotate(($0 - pivot) * scale, by: angles)) + offset }
            let base = builder.positions.count
            builder.positions += copy
            for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
                let (a, b) = edgeVertices(e)
                builder.setFlag(base + a, base + b, EdgeFlags(crease: creases[e], sharp: sharp[e]))
            }
            for f in 0..<faceCount { builder.copy(f, of: self) { base + $0 } }
        }
        let result = try builder.build(keepingUnused: true)
        guard let threshold = edit.amount, threshold > 0 else { return result }
        let open = (0..<result.vertexCount).map { result.isBoundary(vertex: $0) }
        return try result.remapped(result.weldMap(open, threshold: threshold), positions: result.positions)
    }

    /// Solidify with `side` (−1 the shell grows inward, 1 outward, 0 centered),
    /// `even` thickness across corners and optional `rim`s on open boundaries.
    func solidifiedShell(_ edit: PolyEdit) throws -> PolyMesh {
        let thickness = edit.amount ?? 0.1, side = edit.modifier.side ?? -1
        let outer = thickness * (1 + side) / 2, inner = outer - thickness
        var builder = PolyBuilder(self, faces: true)
        let base = vertexCount, normals = (0..<vertexCount).map(vertexNormal)
        var factor = [Float](repeating: 1, count: vertexCount)
        if edit.modifier.even == true {
            // Divide by the cosine to the steepest neighboring face so every face plane moves the full distance.
            for v in 0..<vertexCount {
                let lowest = vertexFaces(v).map { dot(faceNormal($0), normals[v]) }.min() ?? 1
                factor[v] = 1 / max(0.25, lowest)
            }
        }
        for v in 0..<vertexCount {
            builder.positions[v] = positions[v] + normals[v] * (outer * factor[v])
            _ = builder.vertex(positions[v] + normals[v] * (inner * factor[v]))
        }
        for e in 0..<edgeCount where creases[e] != 0 || sharp[e] {
            let (a, b) = edgeVertices(e)
            builder.setFlag(base + a, base + b, EdgeFlags(crease: creases[e], sharp: sharp[e]))
        }
        for f in 0..<faceCount { builder.copy(f, of: self, reversed: true) { base + $0 } }
        if edit.modifier.rim != false {
            for h in corners.indices where twins[h] < 0 {
                let a = corners[h], b = target(h), ua = uvs[h], ub = uvs[next(h)]
                let d = ub - ua, span = length(positions[b] - positions[a])
                let lift = span > 0 ? V2(-d.y, d.x) * (abs(thickness) / span) : .zero
                builder.face([b, a, base + a, base + b], [ub, ua, ua + lift, ub + lift], part: parts[cornerFaces[h]])
            }
        }
        return try builder.build()
    }
}
