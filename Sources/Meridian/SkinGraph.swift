import Foundation

/// What a `skin` shape is made from: points, each with a radius, joined by
/// links into one or more trees. Skinning wraps every run of links in a tube
/// of square rings, joins the tubes where three or more links meet with the
/// convex hull of their ends and a box of the joint's radius, and wraps the
/// free ends, giving a closed cage of quads made for subdivision and fitted
/// so the subdivided surface lies a radius from every point. The same graph
/// gives a skeleton.
public struct SkinGraph: Codable, Sendable, Equatable {
    public static let maximumPoints = 1024
    /// Links meeting at one point.
    public static let maximumBranches = 16

    public var points: [V3]
    /// How far the subdivided surface lies from each point, in meters: half
    /// the width of the tube there, the reach of a joint in every direction
    /// no link leaves in, and how far a free end reaches past its point.
    public var radii: [Float]
    /// Pairs of point indices.
    public var links: [[Int]]
    /// Joint names for the skeleton, one per point; default `joint<index>`.
    public var names: [String]?
    /// Points of one link whose end is cut flat at the point, as a sleeve or a
    /// pipe ends, instead of wrapped a radius past it. Per point, because one
    /// figure may want a flat neck stub and round fingertips.
    public var flatEnds: [Int]?
    /// Optional second radius per point, in meters, along the graph's intrinsic
    /// through axis (the mirror normal crossed with the major in-plane axis when
    /// mirrored, or the smallest principal axis of the radius-weighted points
    /// when unmirrored; coincides with world Z on upright figures, hands, and
    /// isolated points). Along a tube it is projected square to the link tangent,
    /// falling back to the primary graph axis when within about 18 degrees of the
    /// through axis. A `nil` entry matches `radii[i]` (round). Saved only when at
    /// least one point differs from `radii`.
    public var secondRadii: [Float?]?

    public init(points: [V3], radii: [Float], links: [[Int]], names: [String]? = nil, flatEnds: [Int]? = nil,
                secondRadii: [Float?]? = nil) {
        self.points = points
        self.radii = radii
        self.links = links
        self.names = names
        self.flatEnds = flatEnds
        self.secondRadii = secondRadii
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case points, radii, links, names, flatEnds, secondRadii }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "skin")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([V3].self, forKey: .points)
        radii = try c.decode([Float].self, forKey: .radii)
        links = try c.decodeIfPresent([[Int]].self, forKey: .links) ?? []
        names = try c.decodeIfPresent([String].self, forKey: .names)
        flatEnds = try c.decodeIfPresent([Int].self, forKey: .flatEnds)
        secondRadii = try c.decodeIfPresent([Float?].self, forKey: .secondRadii)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try c.encode(radii, forKey: .radii)
        try c.encode(links, forKey: .links)
        try c.encodeIfPresent(names, forKey: .names)
        try c.encodeIfPresent(flatEnds, forKey: .flatEnds)
        try c.encodeIfPresent(keepingSecondRadii(secondRadii), forKey: .secondRadii)
    }

    /// Check every value; the message names the first problem.
    public func validate() throws {
        guard (1...Self.maximumPoints).contains(points.count) else { throw ModelingError("skin needs 1...\(Self.maximumPoints) points") }
        guard radii.count == points.count else { throw ModelingError("skin needs one radius per point: \(points.count), got \(radii.count)") }
        for (i, p) in points.enumerated() where !(max(abs(p.x), abs(p.y), abs(p.z)) <= 1e6) {
            throw ModelingError("skin point \(i) must lie within ±1000000 meters")
        }
        for (i, r) in radii.enumerated() where !(r >= 0.0001 && r <= 1e6) {
            throw ModelingError("skin radius \(i) must be within 0.0001...1000000 meters")
        }
        guard links.count < points.count else { throw ModelingError("skin links form a loop; a skin is one or more trees") }
        var root = Array(points.indices), degree = [Int](repeating: 0, count: points.count)
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i { root[i] = root[root[i]]; i = root[i] }
            return i
        }
        for link in links {
            guard link.count == 2, link.allSatisfy(points.indices.contains), link[0] != link[1] else {
                throw ModelingError("skin link \(link) must join two different points of 0...\(points.count - 1)")
            }
            let (a, b) = (link[0], link[1])
            guard length(points[a] - points[b]) >= 0.0001 else { throw ModelingError("skin link \(link) joins points at the same place") }
            guard find(a) != find(b) else { throw ModelingError("skin link \(link) closes a loop; a skin is one or more trees") }
            root[find(a)] = find(b)
            degree[a] += 1
            degree[b] += 1
        }
        if let i = degree.firstIndex(where: { $0 > Self.maximumBranches }) {
            throw ModelingError("skin point \(i) has \(degree[i]) links; at most \(Self.maximumBranches) may meet")
        }
        if let names {
            guard names.count == points.count else { throw ModelingError("skin needs one name per point: \(points.count), got \(names.count)") }
            guard names.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.count <= 160 }) else {
                throw ModelingError("skin names must be 1...160 characters")
            }
            guard Set(names).count == names.count else { throw ModelingError("skin names must differ") }
        }
        for i in flatEnds ?? [] where !points.indices.contains(i) || degree[i] != 1 {
            throw ModelingError("skin flat end \(i) must be a point with exactly one link")
        }
        if let flatEnds, Set(flatEnds).count != flatEnds.count { throw ModelingError("skin flat ends must differ") }
        if let secondRadii {
            guard secondRadii.count == points.count else {
                throw ModelingError("skin needs one second radius per point: \(points.count), got \(secondRadii.count)")
            }
            for (i, r) in secondRadii.enumerated() {
                if let r, !(r >= 0.0001 && r <= 1e6) {
                    throw ModelingError("skin second radius \(i) must be within 0.0001...1000000 meters")
                }
            }
        }
    }

    /// The closed quad cage.
    public func polygons() throws -> PolyMesh {
        try validate()
        return try SkinMesher(self).build()
    }

    /// A joint at every point, each the child of its neighbour toward the
    /// middle of its tree. The middle is the point whose farthest point along
    /// the links is nearest; among equals, one on the mirror plane of a
    /// symmetric graph, then the lowest index. Rotations are identity. A round
    /// tip joint sits at its point with a tail as long as its radius along its
    /// link. A flat-end tip joint (in `flatEnds`) is pulled inward along its
    /// link by 25% of the link length with a tail of 15% (ending 10% inside,
    /// past the 13/162 Catmull-Clark cap pullback), and a root flat end is
    /// pulled inward by 10%, so every joint and tail stays strictly inside both
    /// the cage and the subdivided surface.
    public func skeleton() throws -> Skeleton {
        try validate()
        let n = points.count
        var neighbours = [[(Int, Float)]](repeating: [], count: n)
        for link in links {
            let d = length(points[link[0]] - points[link[1]])
            neighbours[link[0]].append((link[1], d))
            neighbours[link[1]].append((link[0], d))
        }
        // Farthest distance along the links from every point, by a walk from each one: n is at most 1024.
        func distances(from s: Int) -> [Float] {
            var far = [Float](repeating: -1, count: n), stack = [s]
            far[s] = 0
            while let v = stack.popLast() {
                for (w, d) in neighbours[v] where far[w] < 0 { far[w] = far[v] + d; stack.append(w) }
            }
            return far
        }
        let onPlane = SkinMesher.mirror(of: self).map { m in Set(points.indices.filter { m.map[$0] == $0 }) } ?? []
        var component = [Int](repeating: -1, count: n), parent = [Int](repeating: -1, count: n), order: [Int] = []
        for start in 0..<n where component[start] < 0 {
            let reach = distances(from: start), members = (0..<n).filter { reach[$0] >= 0 }
            for m in members { component[m] = start }
            var best = members[0], bestKey = (Float.infinity, true)
            for m in members {
                let key = (distances(from: m).max()!, !onPlane.contains(m))
                // A thousandth of a millimetre decides nothing, so mirrored candidates tie.
                if key.0 < bestKey.0 - 1e-6 || (abs(key.0 - bestKey.0) <= 1e-6 && !key.1 && bestKey.1) { (best, bestKey) = (m, key) }
            }
            var queue = [best], head = 0
            var seen = Set([best])
            while head < queue.count {
                let v = queue[head]
                head += 1
                order.append(v)
                for (w, _) in neighbours[v].sorted(by: { $0.0 < $1.0 }) where !seen.contains(w) {
                    seen.insert(w)
                    parent[w] = v
                    queue.append(w)
                }
            }
        }
        let flatSet = Set(flatEnds ?? [])
        var worldPos = points
        for v in flatSet where neighbours[v].count == 1 {
            let (nb, linkLen) = neighbours[v][0]
            let dir = normalized(points[v] - points[nb])
            let inset: Float = parent[v] >= 0 ? 0.25 : 0.10
            worldPos[v] = points[v] - dir * (inset * linkLen)
        }
        let label = names ?? (0..<n).map { "joint\($0)" }
        let joints = order.map { v -> SkeletonJoint in
            let up = parent[v]
            var joint = SkeletonJoint(name: label[v], parent: up >= 0 ? label[up] : nil,
                                      position: up >= 0 ? worldPos[v] - worldPos[up] : worldPos[v])
            if up >= 0 && neighbours[v].count == 1 {
                let delta = points[v] - points[up]
                let dir = normalized(delta)
                joint.tail = flatSet.contains(v) ? dir * (0.15 * length(delta)) : dir * radii[v]
            }
            return joint
        }
        return try Skeleton(joints: joints).validated()
    }
}

extension SkinGraph {
    /// A small standing figure: pelvis, chest and head on the x = 0 plane, two arms and two legs.
    public static let figure = SkinGraph(
        points: [V3(0, 0.95, 0), V3(0, 1.4, 0), V3(0, 1.62, 0), V3(0, 1.85, 0),
                 V3(-0.3, 1.5, 0), V3(-0.58, 1.3, 0.02), V3(-0.82, 1.12, 0.05), V3(0.3, 1.5, 0), V3(0.58, 1.3, 0.02), V3(0.82, 1.12, 0.05),
                 V3(-0.14, 0.86, 0), V3(-0.15, 0.48, 0.03), V3(-0.15, 0.08, 0), V3(0.14, 0.86, 0), V3(0.15, 0.48, 0.03), V3(0.15, 0.08, 0)],
        radii: [0.2, 0.24, 0.07, 0.15, 0.08, 0.065, 0.055, 0.08, 0.065, 0.055, 0.11, 0.085, 0.065, 0.11, 0.085, 0.065],
        links: [[0, 1], [1, 2], [2, 3], [1, 4], [4, 5], [5, 6], [1, 7], [7, 8], [8, 9], [0, 10], [10, 11], [11, 12],
                [0, 13], [13, 14], [14, 15]])

    /// The points linked to point `i`, in link order.
    public func neighbours(of i: Int) -> [Int] {
        links.compactMap { $0[0] == i ? $0[1] : $0[1] == i ? $0[0] : nil }
    }

    /// A new point linked to point `i`, a little smaller, placed on past it away
    /// from its neighbours, or above it when it has none. Its index is the last.
    public func branching(from i: Int) throws -> SkinGraph {
        try validate()
        guard points.indices.contains(i) else { throw ModelingError("skin has no point \(i)") }
        guard points.count < Self.maximumPoints else { throw ModelingError("skin already has \(Self.maximumPoints) points") }
        let around = neighbours(of: i)
        guard around.count < Self.maximumBranches else { throw ModelingError("skin point \(i) already has \(Self.maximumBranches) links") }
        var away = around.reduce(V3.zero) { $0 + normalized(points[i] - points[$1]) }
        if length(away) < 1e-4 { away = V3(0, 1, 0) }
        var next = self
        next.points.append(points[i] + normalized(away) * max(radii[i] * 3, 1e-3))
        next.radii.append(radii[i] * 0.8)
        next.links.append([i, points.count])
        if names != nil { next.names!.append("joint\(points.count)") }
        if var values = secondRadii {
            values.append(values[i].map { $0 * 0.8 })
            next.secondRadii = next.keepingSecondRadii(values)
        }
        next.flatEnds = next.keepingFlatEnds(flatEnds?.filter { $0 != i })
        try next.validate()
        return next
    }

    /// The graph without point `i`. Its neighbours stay joined: the first one
    /// takes over its other links. Later points move down one index.
    public func removing(point i: Int) throws -> SkinGraph {
        try validate()
        guard points.indices.contains(i) else { throw ModelingError("skin has no point \(i)") }
        guard points.count > 1 else { throw ModelingError("skin needs at least one point") }
        let around = neighbours(of: i)
        var links = self.links.filter { !$0.contains(i) }
        if let hub = around.first { links += around.dropFirst().map { [hub, $0] } }
        func shifted(_ k: Int) -> Int { k > i ? k - 1 : k }
        var next = self
        next.points.remove(at: i)
        next.radii.remove(at: i)
        next.names?.remove(at: i)
        if var values = next.secondRadii {
            values.remove(at: i)
            next.secondRadii = next.keepingSecondRadii(values)
        }
        next.links = links.map { $0.map(shifted) }
        next.flatEnds = next.keepingFlatEnds(flatEnds?.filter { $0 != i }.map(shifted))
        try next.validate()
        return next
    }

    /// The graph with point `i`'s end flat or wrapped; only a point with one link has an end.
    public func settingFlatEnd(_ i: Int, _ isFlat: Bool) throws -> SkinGraph {
        try validate()
        guard points.indices.contains(i) else { throw ModelingError("skin has no point \(i)") }
        guard neighbours(of: i).count == 1 else { throw ModelingError("skin point \(i) has no free end: it has \(neighbours(of: i).count) links") }
        var next = self
        next.flatEnds = keepingFlatEnds((flatEnds ?? []).filter { $0 != i } + (isFlat ? [i] : []))
        try next.validate()
        return next
    }

    /// The ends among `ends` that are still ends of this graph, sorted; nil when none is.
    func keepingFlatEnds(_ ends: [Int]?) -> [Int]? {
        let kept = (ends ?? []).filter { points.indices.contains($0) && neighbours(of: $0).count == 1 }.sorted()
        return kept.isEmpty ? nil : kept
    }

    /// The second radius at point `i`, falling back to `radii[i]` when the point is round.
    public func secondRadius(at i: Int) -> Float { secondRadii?[i] ?? radii[i] }

    /// The graph with point `i`'s second radius set, or cleared back to round when `nil` or equal to `radii[i]`.
    public func settingSecondRadius(_ i: Int, _ radius: Float?) throws -> SkinGraph {
        try validate()
        guard points.indices.contains(i) else { throw ModelingError("skin has no point \(i)") }
        if let radius, !(radius >= 0.0001 && radius <= 1e6) {
            throw ModelingError("skin second radius \(i) must be within 0.0001...1000000 meters")
        }
        var next = self
        var values = secondRadii ?? [Float?](repeating: nil, count: points.count)
        values[i] = radius == radii[i] ? nil : radius
        next.secondRadii = next.keepingSecondRadii(values)
        try next.validate()
        return next
    }

    /// Clears entries equal to `radii` and returns `nil` when every point is round.
    func keepingSecondRadii(_ values: [Float?]?) -> [Float?]? {
        guard var values else { return nil }
        for i in values.indices where i < radii.count && values[i] == radii[i] { values[i] = nil }
        return values.allSatisfy({ $0 == nil }) ? nil : values
    }
}

extension Game {
    /// The skeleton of skin shape `key`'s graph: one joint per point, rooted at the graph's middle.
    public func skeleton(ofSkin key: String) throws -> Skeleton {
        guard let skin = shapes[key]?.skin else { throw ModelingError("Shape \(key) is not a skin") }
        return try skin.skeleton()
    }
}
