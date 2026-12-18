import Foundation

/// Generalised winding numbers of a triangle surface: about 1 inside a closed
/// surface wound outward, 0 outside, and a smooth blend near holes, so a gap in
/// a scan or a missing face does not turn the inside out. Triangles near the
/// query count exactly by their solid angle; groups of triangles far from it
/// count by a second-order expansion of their tree node (Barill et al. 2018),
/// which keeps a query close to logarithmic in the triangle count. The answer
/// depends only on the geometry and the tree, never on the thread that asks.
public struct SurfaceWinding: Sendable {
    /// Per node, 16 floats: area-weighted centre, the squared distance beyond
    /// which the expansion is used, the summed area vector, the trace of the
    /// second moment, its six symmetric entries, then the node's first child or
    /// first triangle slot and its triangle count as bit patterns.
    private let nodes: [SIMD16<Float>]
    /// Triangle corners in tree order, three per triangle.
    private let corners: [V3]

    /// How many node radii away a node must be before its expansion stands in
    /// for its triangles. Two keeps the error near a thousandth of a turn.
    public static let accuracy: Float = 2

    public init(_ surface: SurfaceTree) {
        let tree = surface.tree, order = tree.indices, count = tree.nodes.count
        var corners: [V3] = []
        corners.reserveCapacity(3 * order.count)
        for t in order {
            let i = surface.triangles[t]
            corners += [surface.positions[Int(i.x)], surface.positions[Int(i.y)], surface.positions[Int(i.z)]]
        }
        var centre = [V3](repeating: .zero, count: count), area = [Float](repeating: 0, count: count)
        var normal = [V3](repeating: .zero, count: count), radius = [Float](repeating: 0, count: count)
        var moment = [SIMD8<Float>](repeating: .zero, count: count)
        func symmetric(_ n: V3, _ d: V3) -> SIMD8<Float> {
            SIMD8(n.x * d.x, (n.x * d.y + n.y * d.x) * 0.5, (n.x * d.z + n.z * d.x) * 0.5, n.y * d.y,
                  (n.y * d.z + n.z * d.y) * 0.5, n.z * d.z, 0, 0)
        }
        // Children always follow their parent, so a reverse sweep sees them first.
        for n in stride(from: count - 1, through: 0, by: -1) {
            let node = tree.nodes[n]
            if node.count > 0 {
                var weighted = V3.zero, total: Float = 0, sum = V3.zero
                for s in node.start..<(node.start + node.count) {
                    let a = corners[3 * s], b = corners[3 * s + 1], c = corners[3 * s + 2]
                    let vector = cross(b - a, c - a) * 0.5, size = length(vector)
                    weighted += (a + b + c) / 3 * size
                    total += size
                    sum += vector
                }
                let middle = total > 0 ? weighted / total : (corners[3 * node.start] + corners[3 * node.start + 1]) * 0.5
                var m = SIMD8<Float>.zero, reach: Float = 0
                for s in node.start..<(node.start + node.count) {
                    let a = corners[3 * s], b = corners[3 * s + 1], c = corners[3 * s + 2]
                    m += symmetric(cross(b - a, c - a) * 0.5, (a + b + c) / 3 - middle)
                    reach = max(reach, length(a - middle), length(b - middle), length(c - middle))
                }
                (centre[n], area[n], normal[n], radius[n], moment[n]) = (middle, total, sum, reach, m)
            } else {
                let l = node.start, r = node.start + 1, total = area[l] + area[r]
                let middle = total > 0 ? (centre[l] * area[l] + centre[r] * area[r]) / total : (centre[l] + centre[r]) * 0.5
                var m = moment[l] + moment[r]
                m += symmetric(normal[l], centre[l] - middle) + symmetric(normal[r], centre[r] - middle)
                let reach = max(length(centre[l] - middle) + radius[l], length(centre[r] - middle) + radius[r])
                (centre[n], area[n], normal[n], radius[n], moment[n]) = (middle, total, normal[l] + normal[r], reach, m)
            }
        }
        let beta = Self.accuracy
        nodes = (0..<count).map { n in
            let c = centre[n], s = normal[n], m = moment[n], node = tree.nodes[n], far = beta * radius[n]
            return SIMD16(c.x, c.y, c.z, far * far, s.x, s.y, s.z, m[0] + m[3] + m[5], m[0], m[1], m[2], m[3], m[4], m[5],
                          Float(bitPattern: UInt32(node.start)), Float(bitPattern: UInt32(node.count)))
        }
        self.corners = corners
    }

    /// The winding number at a point: the solid angle the surface subtends
    /// there, counted positive from behind its faces, over 4π.
    public func number(at q: V3) -> Float {
        guard !nodes.isEmpty else { return 0 }
        return nodes.withUnsafeBufferPointer { nodes in
            corners.withUnsafeBufferPointer { corners in
                withUnsafeTemporaryAllocation(of: Int32.self, capacity: 128) { stack in
                    var top = 1, sum: Float = 0
                    stack[0] = 0
                    while top > 0 {
                        top -= 1
                        let node = nodes[Int(stack[top])]
                        let r = V3(node[0], node[1], node[2]) - q, d2 = dot(r, r)
                        let first = Int(node[14].bitPattern), count = Int(node[15].bitPattern)
                        if d2 > node[3] {
                            // Second-order far field: n·r/|r|³ + M : ∇(r/|r|³).
                            let inverse = 1 / d2.squareRoot(), i3 = inverse * inverse * inverse, i5 = i3 * inverse * inverse
                            let mr = V3(node[8] * r.x + node[9] * r.y + node[10] * r.z, node[9] * r.x + node[11] * r.y + node[12] * r.z,
                                        node[10] * r.x + node[12] * r.y + node[13] * r.z)
                            sum += dot(r, V3(node[4], node[5], node[6])) * i3 + node[7] * i3 - 3 * dot(r, mr) * i5
                        } else if count > 0 {
                            for s in first..<(first + count) {
                                sum += Self.solidAngle(corners[3 * s] - q, corners[3 * s + 1] - q, corners[3 * s + 2] - q)
                            }
                        } else {
                            stack[top] = Int32(first + 1)
                            stack[top + 1] = Int32(first)
                            top += 2
                        }
                    }
                    return sum / (4 * .pi)
                }
            }
        }
    }

    /// Signed solid angle of a triangle seen from the origin (Van Oosterom and Strackee).
    @inline(__always)
    static func solidAngle(_ a: V3, _ b: V3, _ c: V3) -> Float {
        let la = length(a), lb = length(b), lc = length(c)
        let numerator = dot(a, cross(b, c))
        let denominator = la * lb * lc + dot(a, b) * lc + dot(b, c) * la + dot(c, a) * lb
        guard numerator != 0 || denominator > 0 else { return 0 }
        return 2 * atan2f(numerator, denominator)
    }
}
