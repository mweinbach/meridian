import Foundation

/// Leaves on a growth's last twigs, as open blades in a material slot of
/// their own. Each leaf's shading normal is bent outward from the middle of
/// the crown, so the canopy lights as one soft volume, not as scattered cards.
struct GrowthFoliage: Sendable {
    enum Shape: String, CaseIterable { case leaf, card, needle }

    var count: Int
    var size: V2
    var start, scatter, droop, bend: Float
    var shape: Shape

    static let defaultSize = V2(0.12, 0.06)

    init(_ leaves: GrowthLeaves) throws {
        func value(_ v: Float?, _ fallback: Float, _ field: String) throws -> Float {
            let x = v ?? fallback
            guard x.isFinite, (0...1).contains(x) else { throw ModelingError("leaves.\(field) must be within 0...1") }
            return x
        }
        count = leaves.count ?? 12
        guard (1...200).contains(count) else { throw ModelingError("leaves.count is leaves on each twig, within 1...200") }
        size = leaves.size ?? GrowthFoliage.defaultSize
        guard size.x > 0, size.y > 0, size.x <= 100, size.y <= 100 else { throw ModelingError("leaves.size is [length, width] in metres, each above zero") }
        start = try value(leaves.start, 0.3, "start")
        scatter = try value(leaves.scatter, 0.25, "scatter")
        droop = try value(leaves.droop, 0.3, "droop")
        bend = try value(leaves.bend, 0.6, "bend")
        guard let kind = Shape(rawValue: leaves.shape ?? "leaf") else {
            throw ModelingError("leaves.shape is one of: \(Shape.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        shape = kind
        if let cutoff = leaves.alphaCutoff, !(cutoff.isFinite && (0...1).contains(cutoff)) {
            throw ModelingError("leaves.alphaCutoff must be within 0...1")
        }
    }

    /// Triangles in one leaf.
    var trianglesPerLeaf: Int { shape == .leaf ? 12 : shape == .card ? 2 : 4 }

    /// Leaves on the given twigs. `share` keeps that fraction of the leaves
    /// on each twig, each scaled up so the crown stays as full; `seed` makes
    /// the same leaves every time.
    func build(on twigs: [GrowthBranch], floor: Float, share: Float = 1, seed: UInt32) -> (vertices: [Vertex], indices: [UInt32]) {
        let up = V3(0, 1, 0)
        let per = max(1, Int((Float(count) * share).rounded()))
        let grow = (Float(count) / Float(per)).squareRoot()
        var low = V3(repeating: .infinity), high = -low
        for t in twigs { for p in t.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
        let middle = (low + high) * 0.5
        var vertices: [Vertex] = [], indices: [UInt32] = []
        vertices.reserveCapacity(twigs.count * per * 10)
        indices.reserveCapacity(twigs.count * per * trianglesPerLeaf * 3)
        for (k, twig) in twigs.enumerated() {
            var random = GrowthRandom(seed &+ UInt32(truncatingIfNeeded: k &* 7919))
            let phase = random.unit() * 2 * .pi
            for j in 0..<per {
                let f = start + (1 - start) * (Float(j) + 0.5 + random.signed() * 0.3) / Float(per)
                let frame = twig.at(f)
                let turn = phase + Float(j) * 2.39996
                let radial = frame.normal * cosf(turn) + cross(frame.tangent, frame.normal) * sinf(turn)
                var d = normalized(radial * 0.75 + frame.tangent * 0.6 + random.direction() * 0.15)
                d = normalized(d - up * (droop * 1.4 * max(0, d.y + 0.6)))
                var width = cross(d, radial)
                if dot(width, width) < 1e-6 { width = cross(d, abs(d.y) < 0.9 ? up : V3(1, 0, 0)) }
                width = normalized(width)
                var face = normalized(cross(width, d))
                if dot(face, up) < 0 { face = -face; width = -width }
                let scale = grow * (1 + scatter * random.signed())
                let length = size.x * scale, half = size.y * scale * 0.5
                let base = frame.point + radial * (max(frame.radius, floor) * 0.8)
                let out = normalized(base - middle + up * 1e-4)
                let normal = normalized((dot(face, out) < 0 ? -face : face) * (1 - bend) + out * bend)
                add(base: base, along: d, across: width, face: face, length: length, half: half, normal: normal,
                    vertices: &vertices, indices: &indices)
            }
        }
        return (vertices, indices)
    }

    /// One leaf. Texture coordinates run 0...1 across and along it, base at v = 1.
    private func add(base: V3, along d: V3, across w: V3, face: V3, length: Float, half: Float, normal: V3,
                     vertices: inout [Vertex], indices: inout [UInt32]) {
        let first = UInt32(vertices.count)
        func put(_ p: V3, _ u: Float, _ v: Float) { vertices.append(Vertex(position: p, normal: normal, uv: V2(u, v))) }
        switch shape {
        case .card:
            put(base - w * half, 0, 1); put(base + w * half, 1, 1)
            put(base + d * length + w * half, 1, 0); put(base + d * length - w * half, 0, 0)
            indices += [first, first + 1, first + 2, first, first + 2, first + 3]
        case .needle:
            let tip = base + d * length, mid = base + d * (length * 0.5)
            put(base, 0.5, 1); put(mid - w * half, 0, 0.5); put(mid + w * half, 1, 0.5); put(tip, 0.5, 0)
            put(mid + face * half, 0.5, 0.5)
            indices += [first, first + 1, first + 4, first, first + 4, first + 2,
                        first + 4, first + 1, first + 3, first + 2, first + 4, first + 3]
        case .leaf:
            // A midrib of five points and two edges of three, the edges folded
            // a little below the rib so the blade is not flat.
            let stations: [Float] = [0, 0.25, 0.5, 0.75, 1]
            for t in stations { put(base + d * (length * t), 0.5, 1 - t) }
            for side: Float in [-1, 1] {
                for t in stations[1...3] {
                    let span = half * powf(sinf(.pi * min(1, t * 1.15)), 0.7)
                    put(base + d * (length * t) + w * (span * side) - face * (span * 0.25), 0.5 + 0.5 * side, 1 - t)
                }
            }
            for (s, side) in [(UInt32(5), true), (UInt32(8), false)] {
                func e(_ i: Int) -> UInt32 { i == 0 ? first : i == 4 ? first + 4 : first + s + UInt32(i - 1) }
                func m(_ i: Int) -> UInt32 { first + UInt32(i) }
                var list: [UInt32] = [m(0), m(1), e(1)]
                for i in 1...2 { list += [m(i), m(i + 1), e(i + 1), m(i), e(i + 1), e(i)] }
                list += [m(3), m(4), e(3)]
                if !side { for t in stride(from: 0, to: list.count, by: 3) { list.swapAt(t + 1, t + 2) } }
                indices += list
            }
        }
    }
}
