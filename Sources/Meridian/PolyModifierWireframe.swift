import Foundation

extension PolyMesh {
    /// Turn every edge into a strut `amount` thick. Each face is inset by half
    /// the thickness, its middle is dropped, and the remaining frame is
    /// solidified by the thickness (`side` −1 inside … 1 outside, default
    /// centred), so struts meet at each vertex in one clean joint with no
    /// overlapping solids. The inset never passes a face's middle: a face too
    /// small for the thickness keeps a small opening. Open boundaries get
    /// walls, so the result is closed. UVs, parts, creases and sharp edges of
    /// the original edges carry over; `even` (default true) keeps the
    /// thickness at sharp corners.
    func wireframed(_ edit: PolyEdit) throws -> PolyMesh {
        let thickness = edit.amount ?? 0.02, half = thickness / 2
        var builder = PolyBuilder(self)
        for f in 0..<faceCount {
            let range = face(f), n = faceNormal(f), center = faceCenter(f)
            var uvCenter = V2.zero
            for h in range { uvCenter += uvs[h] }
            uvCenter /= Float(range.count)
            var inner: [Int] = [], innerUV: [V2] = []
            for h in range {
                let p = positions[corners[h]], a = normalized(positions[target(h)] - p), b = normalized(positions[corners[prev(h)]] - p)
                // Along the bisector until half the thickness from both edges, in the face's plane.
                var dir = a + b
                let sine = length(cross(a, normalized(dir)))
                var reach: Float
                if length(dir) < 1e-6 || sine < 1e-6 {
                    dir = cross(n, a)
                    reach = half
                } else {
                    dir = normalized(dir)
                    if dot(cross(a, dir), n) < 0 { dir = -dir }
                    reach = half / sine
                }
                let room = length(center - p)
                let t = min(reach, 0.9 * room)
                inner.append(builder.vertex(p + dir * t))
                innerUV.append(uvs[h] + (uvCenter - uvs[h]) * (room > 0 ? t / room : 0))
            }
            let k = range.count
            for (i, h) in range.enumerated() {
                let j = (i + 1) % k
                builder.face([corners[h], target(h), inner[j], inner[i]], [uvs[h], uvs[next(h)], innerUV[j], innerUV[i]], part: parts[f])
            }
        }
        let frame = try builder.build()
        var solid = PolyEdit(kind: "solidify", amount: thickness)
        solid.modifier.side = edit.modifier.side ?? 0
        solid.modifier.even = edit.modifier.even ?? true
        return try frame.solidifiedShell(solid)
    }
}
