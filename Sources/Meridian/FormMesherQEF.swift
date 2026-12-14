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
}
