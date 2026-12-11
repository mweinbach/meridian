import Foundation

/// The pressure chart is wider than the overtopping bed. Cut its own
/// grid links at the intersection of each fixed triangle with the datum.
/// A bridge can be dry above the flow and a channel can remain open.
struct BreakerBoundary: Sendable {
    private static let n = BreakerWake.side
    private static let open = [UInt8](repeating:0,count:n*n)
    private var closed = open
    private var contours = [Int:[Cut]]()

    init(_ obstacles: [OceanObstacle] = []) {
        for solid in obstacles where solid.velocity == .zero && solid.spin == .zero {
            let d = solid.draw
            guard abs(d.offset.y) <= d.radius,
                  max(abs(d.offset.x),abs(d.offset.z)) <= d.radius + BreakerWake.reach else { continue }
            let b = d.mesh.bounds
            let half = (b.high-b.low)*0.5*d.scale
            let center = d.transform((b.low+b.high)*0.5)
            guard abs(center.y) <= abs(half.y),
                  max(abs(center.x),abs(center.z)) <= hypotf(half.x,half.z)+BreakerWake.reach else { continue }
            solid.forEachShoreSpan(reach:BreakerWake.reach,band:0) { span in
                let base = span.vertices.lowerBound
                let points = d.mesh.vertices[span.vertices].map { d.transform($0.position) }
                let index = d.mesh.indices
                for k in stride(from:span.indices.lowerBound,to:span.indices.upperBound,by:3) {
                    let a = points[Int(index[k])-base], b = points[Int(index[k+1])-base], c = points[Int(index[k+2])-base]
                    let pa = a.y < 0, pb = b.y < 0, pc = c.y < 0
                    if pa == pb && pa == pc { continue }
                    let (u,v,w) = pb == pc ? (a,b,c) : (pa == pc ? (b,c,a) : (c,a,b))
                    func atSea(_ p: V3) -> V2 {
                        let q = u+(p-u)*(u.y/(u.y-p.y))
                        return V2(q.x,q.z)*BreakerWake.density+Float(Self.n)/2
                    }
                    add(atSea(v),atSea(w))
                }
            }
        }
    }

    private struct Cut: Sendable {
        let start, edge: V2
        func blocks(_ a: V2, _ b: V2) -> Bool {
            let u = b-a, d = start-a
            let det = u.x*edge.y-u.y*edge.x
            if abs(det) < 1e-8 { return false }
            let t = (d.x*edge.y-d.y*edge.x)/det
            let v = (d.x*u.y-d.y*u.x)/det
            return t > 0 && t <= 1 && v >= -1e-5 && v <= 1.00001
        }
    }

    private mutating func add(_ a: V2, _ b: V2) {
        let n = Self.n
        let low = pointwiseMax(.zero,pointwiseMin(a,b))
        let high = pointwiseMin(V2(repeating:Float(n-1)),pointwiseMax(a,b))
        guard low.x <= high.x, low.y <= high.y, a != b else { return }
        let edge = b-a
        // Only the two links heading right and down belong to this cell.
        // Mirror both bits so pressure sees the same face from either side.
        for j in Int(low.y)...Int(high.y) {
            for i in Int(low.x)...Int(high.x) {
                let k = j*n+i, p = V2(Float(i),Float(j))
                let s = a-p
                let side = s.x*edge.y-s.y*edge.x
                if side < min(0,edge.y)-max(0,edge.x) || side > max(0,edge.y)-min(0,edge.x) { continue }
                if edge.x != 0, p.x >= min(a.x,b.x), p.x <= max(a.x,b.x) {
                    let z = -side/edge.x
                    if z >= 0 && z < 1 && j < n-1 { closed[k] |= 8; closed[k+n] |= 4 }
                }
                if edge.y != 0, p.y >= min(a.y,b.y), p.y <= max(a.y,b.y) {
                    let x = side/edge.y
                    if x >= 0 && x < 1 && i < n-1 { closed[k] |= 2; closed[k+1] |= 1 }
                }
                closed[k] |= 16
                contours[k,default:[]].append(Cut(start:s,edge:edge))
            }
        }
    }

    /// Zero normal flux. A blocked neighbour mirrors the current column
    /// rather than drawing momentum or foam into the rock.
    @inline(__always) func neighbors(_ k: Int) -> SIMD4<Int> {
        let flags = closed[k], n = Self.n
        return SIMD4(flags & 1 == 0 ? k-1 : k, flags & 2 == 0 ? k+1 : k,
                     flags & 4 == 0 ? k-n : k, flags & 8 == 0 ? k+n : k)
    }

    /// Apply the same cut to the four corners of impact splats, height,
    /// tangents and foam. Mirror covered weights onto visible corners to
    /// preserve volume right against a face.
    @inline(__always) func taps(_ k: Int, _ f: V2) -> SIMD4<Int> {
        let n = Self.n
        let taps = SIMD4(k,k+1,k+n,k+n+1)
        guard closed[k] & 16 != 0 else { return taps }
        return clipped(taps,f)
    }

    private func clipped(_ taps: SIMD4<Int>, _ f: V2) -> SIMD4<Int> {
        var visible = 15
        for cut in contours[taps.x]! {
            if cut.blocks(f,.zero) { visible &= 14 }
            if cut.blocks(f,V2(1,0)) { visible &= 13 }
            if cut.blocks(f,V2(0,1)) { visible &= 11 }
            if cut.blocks(f,V2(1,1)) { visible &= 7 }
        }
        if visible == 15 { return taps }
        // No connected grid corner exists inside a sub-cell pocket.
        // Sample the dry border instead of the water across its walls.
        if visible == 0 { return .zero }
        var result = taps
        for i in 0..<4 where visible & (1 << i) == 0 {
            let neighbor = visible & (1 << (i^1)) != 0 ? i^1 : visible & (1 << (i^2)) != 0 ? i^2 : i^3
            result[i] = taps[neighbor]
        }
        return result
    }
}
