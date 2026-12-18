import Foundation

/// Finds the point that best fits a set of surface planes, one per place the
/// surface crosses the edges of a cell. On a flat or gently curved patch the
/// planes agree in one direction only and the point stays near their middle;
/// where two or three faces meet it lands on the edge or corner, which is what
/// keeps creases sharp.
struct FormQEF {
    /// Sum of n nᵀ as xx, xy, xz, yy, yz, zz.
    private var a = SIMD8<Double>.zero
    /// Sums of the points, the normals, and n (n · p).
    private var centre = D3.zero, normalSum = D3.zero, weighted = D3.zero
    private var count = 0.0

    var meanNormal: V3 { normalized(V3(normalSum)) }
    /// The mean of the normals as it is: short when they disagree.
    var leaning: V3 { count > 0 ? V3(normalSum / count) : .zero }
    /// The middle of the points given.
    var middle: V3 { count > 0 ? V3(centre / count) : .zero }

    mutating func add(_ point: V3, _ normal: V3) {
        let p = D3(point), n = D3(normal)
        count += 1
        centre += p
        normalSum += n
        weighted += n * (n * p).sum()
        a += SIMD8(n.x * n.x, n.x * n.y, n.x * n.z, n.y * n.y, n.y * n.z, n.z * n.z, 0, 0)
    }

    /// Eigenvalues and vectors of the symmetric matrix by Jacobi rotations.
    /// Both come back as rows of three in a flat vector, so nothing is allocated.
    private func eigen() -> (values: D3, vectors: SIMD16<Double>) {
        var m = SIMD16<Double>(a[0], a[1], a[2], a[1], a[3], a[4], a[2], a[4], a[5], 0, 0, 0, 0, 0, 0, 0)
        var v = SIMD16<Double>(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0)
        for _ in 0..<12 {
            if abs(m[1]) + abs(m[2]) + abs(m[5]) < 1e-14 { break }
            for pair in 0..<3 {
                let p = pair == 2 ? 1 : 0, q = pair == 0 ? 1 : 2
                let pq = m[p * 3 + q]
                if abs(pq) < 1e-300 { continue }
                let theta = (m[q * 3 + q] - m[p * 3 + p]) / (2 * pq)
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<3 {
                    let kp = m[k * 3 + p], kq = m[k * 3 + q]
                    m[k * 3 + p] = c * kp - s * kq
                    m[k * 3 + q] = s * kp + c * kq
                }
                for k in 0..<3 {
                    let pk = m[p * 3 + k], qk = m[q * 3 + k]
                    m[p * 3 + k] = c * pk - s * qk
                    m[q * 3 + k] = s * pk + c * qk
                }
                for k in 0..<3 {
                    let kp = v[k * 3 + p], kq = v[k * 3 + q]
                    v[k * 3 + p] = c * kp - s * kq
                    v[k * 3 + q] = s * kp + c * kq
                }
            }
        }
        return (D3(m[0], m[4], m[8]), v)
    }

    /// The best point, held inside the box so a vertex never leaves its cell.
    func solve(low: V3, high: V3) -> V3 {
        guard count > 0 else { return (low + high) * 0.5 }
        let mass = centre / count
        // Σ n (n · (p − mass)), from the running sums.
        let b = weighted - D3(a[0] * mass.x + a[1] * mass.y + a[2] * mass.z,
                              a[1] * mass.x + a[3] * mass.y + a[4] * mass.z,
                              a[2] * mass.x + a[4] * mass.y + a[5] * mass.z)
        let (values, vectors) = eigen()
        // Directions the planes barely constrain are left alone: following
        // them would throw the vertex far along a nearly flat surface.
        let floor = max(values.max(), 1e-12) * 0.01
        var x = mass
        for i in 0..<3 where values[i] > floor {
            let axis = D3(vectors[i], vectors[3 + i], vectors[6 + i])
            x += axis * ((axis * b).sum() / values[i])
        }
        return pointwiseMax(low, pointwiseMin(high, V3(x)))
    }

    /// The best point with no box, how many directions the planes fix, and
    /// when they fix two, the direction left free: the line two faces meet on.
    func fit() -> (point: V3, rank: Int, free: V3) {
        guard count > 0 else { return (.zero, 0, .zero) }
        let mass = centre / count
        let b = weighted - D3(a[0] * mass.x + a[1] * mass.y + a[2] * mass.z,
                              a[1] * mass.x + a[3] * mass.y + a[4] * mass.z,
                              a[2] * mass.x + a[4] * mass.y + a[5] * mass.z)
        let (values, vectors) = eigen()
        let floor = max(values.max(), 1e-12) * 0.01
        var x = mass, rank = 0, free = D3.zero
        for i in 0..<3 {
            let axis = D3(vectors[i], vectors[3 + i], vectors[6 + i])
            if values[i] > floor {
                x += axis * ((axis * b).sum() / values[i])
                rank += 1
            } else {
                free = axis
            }
        }
        return (V3(x), rank, V3(free))
    }
}

extension FormBlockMesher {
    /// A vertex further than this from the surface, in cells, is moved onto it.
    static let settled: Float = 0.05

    /// The vertex for one sheet of surface in a cell: the solver's best point, brought onto the surface when that
    /// is off it. The solver knows only the planes at the cell's edges. A third face that cuts a corner inside
    /// the cell crosses none of them, and an edge that passes just outside the cell leaves a point held at the
    /// cell's side on neither face; either way the point can stand half a cell away from anything.
    func settle(_ solver: FormQEF, _ field: FormField, low: V3, high: V3) -> V3 {
        let first = solver.solve(low: low, high: high), close = grid.cell * FormBlockMesher.settled
        let miss = Swift.abs(field.distance(first))
        guard miss > close else { return first }
        var best = first, least = miss
        // Ask the surface nearest the point for its plane, and solve again with that one too. A corner comes out exact.
        var fuller = solver, at = first
        for _ in 0..<3 {
            guard let (p, normal) = land(field, at, solver, low: low, high: high) else { break }
            fuller.add(p, normal)
            at = fuller.solve(low: low, high: high)
            let off = Swift.abs(field.distance(at))
            if off < least { (best, least) = (at, off) }
            if off <= close { return at }
        }
        // No point of the cell lies on every plane: take the nearest that lies on the surface. A round surface can
        // cross the ends of a cell's edge and bulge clear of the cell between them, so the last try may step just outside.
        for (start, room) in [(first, Float(0)), (solver.middle, 0), (first, 0.2)] {
            let room = V3(repeating: grid.cell * room)
            guard let (p, _) = land(field, start, solver, low: low - room, high: high + room) else { continue }
            let off = Swift.abs(field.distance(p))
            if off < least { (best, least) = (p, off) }
            if off <= close { return p }
        }
        return best
    }

    /// The middle of a sheet's crossings, or the surface beside it when the sheet turns a corner and its middle is off it.
    func rest(_ solver: FormQEF, _ field: FormField, low: V3) -> V3 {
        let inset = V3(repeating: grid.cell * 0.002), middle = solver.middle
        guard Swift.abs(field.distance(middle)) > grid.cell * FormBlockMesher.settled else { return middle }
        return land(field, middle, solver, low: low + inset, high: low + V3(repeating: grid.cell) - inset)?.0 ?? middle
    }

    /// Step from a point to the surface without leaving the cell. Nil when that comes to a
    /// surface facing the other way: the far side of a thin wall or slot, which is another sheet's.
    private func land(_ field: FormField, _ start: V3, _ solver: FormQEF, low: V3, high: V3) -> (V3, V3)? {
        var p = start, way = V3.zero
        for _ in 0..<8 {
            let off = field.distance(p)
            way = formGradient(field, p, grid.cell * 0.02)
            if way == .zero || Swift.abs(off) < grid.cell * 1e-3 { break }
            p = pointwiseMax(low, pointwiseMin(high, p - way * off))
        }
        return way != .zero && dot(way, solver.leaning) > -0.3 ? (p, way) : nil
    }
}
