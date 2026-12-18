import Foundation

/// Make one half of a sculpt the mirror image of the other.
///
/// Where the surface was built symmetric, each vertex is paired with the one
/// across the plane and takes its mirrored place and mask, so nothing slides.
/// Vertices without a partner, as on a surface that was never symmetric, move
/// onto the mirror image of the kept half instead. Vertices on the plane are
/// set on it. The mask is copied like the shape and holds nothing back; face
/// groups stay as they are.
public struct SculptSymmetrize: Codable, Sendable, Equatable {
    public enum Side: String, Codable, Sendable, CaseIterable { case positive, negative }

    /// `x`, `y` or `z`: the normal of the mirror plane.
    public var axis: String
    /// The half that stays as it is and is copied to the other.
    public var keep: Side
    /// A point the plane passes through.
    public var pivot: V3

    public init(axis: String = "x", keep: Side = .positive, pivot: V3 = .zero) {
        self.axis = axis
        self.keep = keep
        self.pivot = pivot
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case axis, keep, pivot }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt symmetrize")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(axis: try c.decodeIfPresent(String.self, forKey: .axis) ?? "x",
                  keep: try StrictKeys.optionalChoice(Side.self, in: c, forKey: .keep, as: "symmetrize side") ?? .positive,
                  pivot: try c.decodeIfPresent(V3.self, forKey: .pivot) ?? .zero)
    }

    public func validate() throws {
        guard ["x", "y", "z"].contains(axis) else { throw ModelingError("Unknown symmetrize axis \(axis). Use one of: x, y, z") }
        guard PolyBuilder.valid(pivot) else { throw ModelingError("symmetrize pivot must be within ±1000000 m") }
    }
}

extension Sculpt {
    /// Mirror the kept half onto the other. The same sculpt and edit give the same bytes.
    @discardableResult
    public mutating func apply(_ edit: SculptSymmetrize) throws -> SculptChange {
        try edit.validate()
        if dynamic != nil {
            let before = self
            var plain = try compacted()
            _ = try plain.apply(edit)
            _ = try plain.enableDynamicTopology(symmetry: BrushSymmetry(mirror: [edit.axis], pivot: edit.pivot))
            let change = SculptChange(from: before, to: &plain)
            self = plain
            return change
        }
        let a = edit.axis == "x" ? 0 : edit.axis == "y" ? 1 : 2
        let sign: Float = edit.keep == .positive ? 1 : -1, plane = edit.pivot[a]
        let tolerance = 0.05 * topology.edgeLength, limit = tolerance * tolerance
        // The form the surface was built in says which vertices are partners, however far the sculpt has moved since.
        let rest = Sculpt(topology: topology, vertices: base, groups: groups), now = self
        let home = rest.view, view = view
        @Sendable func mirrored(_ p: V3) -> V3 {
            var q = p
            q[a] = 2 * plane - p[a]
            return q
        }
        let next = formParallelMap(pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> [V4] in
            view.range(p).map { v -> V4 in
                let old = view.vertex(v), built = home.position(v), side = (built[a] - plane) * sign
                if abs(side) <= tolerance {
                    var q = old
                    q[a] = plane
                    return q
                }
                let target = mirrored(built)
                var partner = -1, gap = limit
                for page in rest.pages(within: tolerance, of: target) {
                    for u in home.range(page) {
                        let offset = home.position(u) - target, d = dot(offset, offset)
                        if d <= limit, partner < 0 || d < gap { (partner, gap) = (u, d) }
                    }
                }
                if partner >= 0 {
                    guard side < 0 else { return old }
                    let source = view.vertex(partner)
                    return V4(mirrored(source.xyz), source.w)
                }
                guard (old[a] - plane) * sign < 0, let hit = now.closest(to: mirrored(old.xyz)) else { return old }
                var q = hit.position
                if (q[a] - plane) * sign < 0 { q[a] = plane }
                let c = hit.vertices, w = hit.weights
                let mask = view.vertex(Int(c.x)).w * w.x + view.vertex(Int(c.y)).w * w.y + view.vertex(Int(c.z)).w * w.z
                return V4(mirrored(q), min(1, max(0, mask)))
            }
        }
        guard next.allSatisfy({ $0.allSatisfy { PolyBuilder.valid($0.xyz) } }) else {
            throw ModelingError("Mirroring about that pivot would move the surface beyond ±1000000 meters")
        }
        return rewrite { v, _ in next[v >> 8][v & 255] }
    }
}
