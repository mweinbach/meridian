import Foundation

/// What a `skin` shape is made from: points, each with a radius, joined by
/// links into one or more trees. Skinning wraps every run of links in a tube
/// of square rings, joins the tubes where three or more links meet with the
/// convex hull of their ends, and closes the free ends, giving a closed cage
/// of quads made for subdivision. The same graph gives a skeleton.
public struct SkinGraph: Codable, Sendable, Equatable {
    public static let maximumPoints = 1024
    /// Links meeting at one point.
    public static let maximumBranches = 16

    public var points: [V3]
    /// Half the width of the square ring at each point, in meters.
    public var radii: [Float]
    /// Pairs of point indices.
    public var links: [[Int]]
    /// Joint names for the skeleton, one per point; default `joint<index>`.
    public var names: [String]?

    public init(points: [V3], radii: [Float], links: [[Int]], names: [String]? = nil) {
        self.points = points
        self.radii = radii
        self.links = links
        self.names = names
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case points, radii, links, names }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "skin")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([V3].self, forKey: .points)
        radii = try c.decode([Float].self, forKey: .radii)
        links = try c.decodeIfPresent([[Int]].self, forKey: .links) ?? []
        names = try c.decodeIfPresent([String].self, forKey: .names)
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
    }

    /// The closed quad cage.
    public func polygons() throws -> PolyMesh {
        try validate()
        return try SkinMesher(self).build()
    }

    /// A joint at every point, each the child of its neighbour toward the
    /// middle of its tree. The middle is the point whose farthest point along
    /// the links is nearest; among equals, one on the mirror plane of a
    /// symmetric graph, then the lowest index. Rotations are identity; a tip
    /// joint gets a tail as long as its radius, pointing on along its link.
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
        let label = names ?? (0..<n).map { "joint\($0)" }
        let joints = order.map { v -> SkeletonJoint in
            let up = parent[v]
            var joint = SkeletonJoint(name: label[v], parent: up >= 0 ? label[up] : nil,
                                      position: up >= 0 ? points[v] - points[up] : points[v])
            if up >= 0 && neighbours[v].count == 1 { joint.tail = normalized(points[v] - points[up]) * radii[v] }
            return joint
        }
        return try Skeleton(joints: joints).validated()
    }
}
