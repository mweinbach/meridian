import Foundation

/// Multiplication adds two monomial keys. The radix must exceed the
/// maximum degree of any product in the mass matrix.
struct RitzPower {
    static let radix = 2 * MeshModes.maximumOrder + 1
    static let steps = SIMD3<Int>(1, radix, radix * radix)
    let degrees: SIMD3<Int>
    let key: Int

    static func through(_ order: Int) -> [Self] {
        var terms = [Self]()
        for d in 0...order {
            for x in stride(from: d, through: 0, by: -1) {
                for y in stride(from: d-x, through: 0, by: -1) {
                    let z = d-x-y
                    terms.append(Self(degrees: SIMD3(x,y,z), key: x + steps.y*y + steps.z*z))
                }
            }
        }
        return terms
    }
}

extension RitzGeometry {
    /// Integrate normalized Cartesian monomials exactly on each simplex.
    /// For a tetrahedron the generating series is the product of four
    /// factors 1/(1 - p·t). Multiplication by a factor is one recurrence
    /// over lower degrees. Barycentric factorials are applied only once.
    func moments(order: Int) throws -> (moments: [Double], volume: Double) {
        let terms = RitzPower.through(2 * order)
        var indices = Array(repeating: 0, count: RitzPower.radix * RitzPower.steps.z)
        var previous = [SIMD3<Int>](repeating: .zero, count: terms.count + 1)
        for (offset, term) in terms.enumerated() {
            let i = offset + 1
            indices[term.key] = i
            for d in 0..<3 where term.degrees[d] > 0 {
                previous[i][d] = indices[term.key - RitzPower.steps[d]]
            }
        }
        @inline(__always) func factor(_ p: D3, _ v: inout [Double]) {
            for i in 2..<v.count {
                let s = previous[i]
                let product = p.x * v[s.x] + p.y * v[s.y] + p.z * v[s.z]
                v[i] += product
            }
        }
        func local(_ p: D3) -> D3 {
            D3(axes[0].projected(on: p), axes[1].projected(on: p), axes[2].projected(on: p)) / halfSize
        }
        var a = Array(repeating: 0.0, count: terms.count + 1)
        var b = a, sums = a, correction = a
        for (index, f) in triangles.enumerated() {
            if index.isMultiple(of: 2048) { try Task.checkCancellation() }
            let p = positions[f.x] - origin, q = positions[f.y] - origin, r = positions[f.z] - origin
            let cross = (q-p).crossed(with: r-p)
            let x = local(p), y = local(q), z = local(r)
            let weight: Double
            for i in 2..<a.count { a[i] = 0 }
            a[1] = 1
            if let thickness {
                // A symmetric prism ABC-DEF is three equal-volume tetrahedra
                // ABCF, ABEF, ADEF. Reuse factors A,F and the common edges.
                let length = cross.norm
                let shift = local(cross * (0.5 * thickness / length))
                for i in 2..<b.count { b[i] = 0 }
                b[1] = 1
                factor(z - shift, &a)
                factor(y + shift, &b)
                for i in 1..<a.count { a[i] += b[i] }
                factor(y - shift, &a)
                factor(x + shift, &b)
                for i in 1..<a.count { a[i] += b[i] }
                factor(x - shift, &a)
                factor(z + shift, &a)
                weight = length * thickness / 6
            } else {
                // Signed tetrahedra about a nearby origin integrate a
                // nonconvex closed boundary without filling its concavities.
                factor(x, &a)
                factor(y, &a)
                factor(z, &a)
                weight = p.projected(on: cross) / 6
            }
            for i in 1..<a.count {
                let add = weight * a[i] - correction[i]
                let next = sums[i] + add
                correction[i] = (next - sums[i]) - add
                sums[i] = next
            }
        }
        let signed = sums[1]
        guard signed.isFinite, abs(signed) > 0 else { throw ModelingError("Modal input encloses no volume") }
        var factorial = [1.0]
        for k in 1...(2 * order + 3) { factorial.append(factorial[k-1] * Double(k)) }
        var result = [Double](repeating: 0, count: indices.count)
        for term in terms {
            let n = term.degrees
            let coeff = 6 * factorial[n.x] * factorial[n.y] * factorial[n.z] / factorial[n.x+n.y+n.z+3]
            result[term.key] = sums[indices[term.key]] * coeff / signed
        }
        return (result, abs(signed))
    }
}
